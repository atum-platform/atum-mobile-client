import Foundation
import Observation

/// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: one per process, owned by the app
/// model. Composes the fail-closed lifecycle (P1-G), the host bridge and a
/// per-generation `WorkPeerBridge` (P1-A), and exposes what the Work tab
/// draws. The app injects the expo-brownfield runtime and transport; tests
/// inject fakes.
@available(macOS 14.0, *)
@MainActor @Observable
public final class WorkGraftController {
    public enum Phase: Equatable, Sendable {
        /// Eligible and clean; the Work tab mounts on appearance.
        case idle
        case mounting
        case mounted(generation: UInt64, ownerToken: String)
        /// Teardown or an incomplete cleanup is running ("Finishing sign-out…").
        case finishingSignOut
        /// Cleanup could not finish; Work stays locked for every account.
        case cleanupIncomplete
        /// The runtime is only released by the next process launch.
        case relaunchRequired
        /// Signed out, not entitled, or no platform client yet.
        case unavailable

        public var isMounted: Bool { if case .mounted = self { true } else { false } }
    }

    public enum Notice: Equatable, Sendable { case linkHeld, previewOnMac }

    public private(set) var phase: Phase = .unavailable
    public private(set) var chrome: WorkGraftChromeState = .root
    /// What T3's root screen offers the native "+" menu.
    public private(set) var rootState: WorkGraftRootState = .initial
    /// The native header's search: the field's own text, and whether it is being
    /// edited. T3 receives both as `chrome.search`.
    public private(set) var searchQuery = ""
    @ObservationIgnored private var searchEditing = false
    public private(set) var notice: Notice?
    public private(set) var browserURL: URL?

    public struct ReconnectPrompt: Identifiable, Sendable {
        public let id = UUID()
        public let displayName: String
    }

    public private(set) var reconnectPrompt: ReconnectPrompt?
    @ObservationIgnored private var reconnectTimeout: Task<Void, Never>?
    @ObservationIgnored private var reconnectDecision: CheckedContinuation<Bool, Never>?

    @ObservationIgnored public let lifecycle: WorkGraftLifecycle
    @ObservationIgnored public let bridge: WorkGraftHostBridge
    @ObservationIgnored private let tunnel: (any WorkMobileSyncTunnelAPI)?
    @ObservationIgnored private let policyStore: any WorkPeerPolicyStore
    @ObservationIgnored private let nowMs: @MainActor @Sendable () -> Int64
    /// The last access decision the app model reported.
    @ObservationIgnored public private(set) var access: WorkGraftAccess?
    @ObservationIgnored private var platform: (any WorkMobileSyncPlatformAPI)?
    @ObservationIgnored private var cleanups = 0
    @ObservationIgnored private var mountTask: Task<Void, Never>?

    public init(runtime: any WorkGraftRuntime, store: any WorkGraftMarkerStore, storage: any WorkGraftNativeStorage,
                tunnel: (any WorkMobileSyncTunnelAPI)? = nil,
                policyStore: (any WorkPeerPolicyStore)? = nil,
                requiresRelaunchAfterDisposal: Bool = false,
                nowMs: @escaping @MainActor @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                manifestData: @escaping @MainActor () throws -> Data) {
        let bridge = WorkGraftHostBridge(hooks: .init(recordOrigin: { _, _ in false }))
        self.bridge = bridge
        let policies = policyStore ?? (store as? any WorkPeerPolicyStore) ?? WorkInMemoryPeerPolicyStore()
        self.lifecycle = WorkGraftLifecycle(runtime: runtime, bridge: bridge, store: store, storage: storage, policyStore: policies,
                                            requiresRelaunchAfterDisposal: requiresRelaunchAfterDisposal,
                                            manifestData: manifestData)
        self.tunnel = tunnel
        self.policyStore = policies
        self.nowMs = nowMs
        bridge.hooks = .init(
            recordOrigin: { [weak self] origin, generation in
                guard let self else { return false }
                return (try? self.lifecycle.recordTunnelOrigin(origin, generation: generation)) != nil
            },
            cleanupRequired: { [weak self] in
                guard let self else { return }
                self.follow(self.lifecycle.teardown(reason: .ownerMismatch))
            },
            openLink: { [weak self] action in self?.open(action) },
            chromeChanged: { [weak self] state in self?.chrome = state },
            invalidated: { [weak self] in self?.syncPhase() })
        bridge.hooks.rootStateChanged = { [weak self] state in self?.rootState = state }
        bridge.hooks.dismissReconnect = { [weak self] in
            if let prompt = self?.reconnectPrompt { self?.resolveReconnect(prompt.id, approved: false) }
        }
        bridge.hooks.confirmReconnect = { [weak self] name in
            guard let self, self.phase.isMounted, self.reconnectPrompt == nil else { return false }
            let prompt = ReconnectPrompt(displayName: name)
            return await withCheckedContinuation { continuation in
                self.reconnectDecision = continuation
                self.reconnectPrompt = prompt
                // Retire unanswered prompts before JS abandons its 60-second request.
                self.reconnectTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(40)) } catch { return }
                    self?.resolveReconnect(prompt.id, approved: false)
                }
            }
        }
    }

    // MARK: Inputs from the app model

    /// Fence requests before recovery can suspend. Resuming requires
    /// a new capability decision for this same installation.
    public func beginSignOutPreflight(owner: UUID) {
        mountTask?.cancel()
        platform = nil
        access = nil
        clearSearch()
        if let operation = lifecycle.beginSignOutPreflight(owner: owner) {
            follow(operation)
        } else {
            syncPhase()
        }
    }

    /// Call synchronously from the session observer on every change of
    /// sign-in, account, entitlement or fence, even while Work is hidden.
    public func accessChanged(_ access: WorkGraftAccess, platform: (any WorkMobileSyncPlatformAPI)?) {
        // Invalidate before the next account's client can serve a request. The
        // same denial again (each sync while signed out) is not a new teardown.
        let repeated = access.denial != nil && self.access?.denial == access.denial
            && self.access?.ownerToken == access.ownerToken
        // One account's search never shows in, or reaches, another's Work.
        if self.access?.ownerToken != access.ownerToken { clearSearch() }
        let operation = repeated ? nil : lifecycle.accessChanged(access)
        self.access = access
        self.platform = access.denial == nil ? platform : nil
        if let operation { follow(operation) } else { syncPhase() }
    }

    /// The Work tab is visible and the phase is `idle`: mount for the current account.
    public func appear() async {
        if let mountTask { return await mountTask.value }
        guard let access, access.denial == nil, platform != nil, !phase.isMounted else { return syncPhase() }
        let operation = Task { await self.mount(access) }
        mountTask = operation
        syncPhase()
        await operation.value
        mountTask = nil
        syncPhase()
    }

    private func mount(_ access: WorkGraftAccess) async {
        // The account can change between scheduling the mount and this task running.
        guard self.access?.ownerToken == access.ownerToken, self.access?.denial == nil,
              platform != nil, await lifecycle.mount(access), case let .ready(generation, token) = lifecycle.state,
              self.access?.ownerToken?.uuidString == token, let owner = UUID(uuidString: token) else { return }
        guard bridge.generation != generation else { return }
        let bridge = self.bridge
        let peers = WorkPeerBridge(
            generation: generation, owner: owner, platform: PlatformRelay(self, generation: generation), tunnel: tunnel,
            policyStore: policyStore,
            nowMs: nowMs,
            onSnapshot: { [weak bridge] snapshot in bridge?.publish(snapshot) })
        bridge.bind(generation: generation, peers: peers)
        syncSearch() // Typed while the runtime was still mounting.
        bridge.refresh(.discovery) // Prefetch /hosts in parallel with RN boot.
    }

    public func retry(_ trigger: WorkGraftRetryTrigger) {
        cleanups += 1
        syncPhase()
        Task {
            await lifecycle.retryCleanup(on: trigger)
            cleanups -= 1
            syncPhase()
        }
    }

    public func foreground() {
        retry(.foreground)
        bridge.refresh(.foreground)
    }

    public func resolveReconnect(_ id: UUID, approved: Bool) {
        guard reconnectPrompt?.id == id else { return }
        reconnectTimeout?.cancel()
        reconnectTimeout = nil
        reconnectPrompt = nil
        let decision = reconnectDecision
        reconnectDecision = nil
        decision?.resume(returning: approved)
    }

    public func leaveWork() {
        bridge.cancelReconnect()
    }

    public func background() {
        leaveWork()
        bridge.enterBackground()
    }
    public func networkRestored() { bridge.refresh(.networkRestored) }
    public func protectedDataAvailable() { retry(.protectedDataDidBecomeAvailable) }

    public func dismissNotice() { notice = nil }
    public func dismissBrowser() { browserURL = nil }

    /// `initialProps` for the React Native root view of the mounted generation.
    public func initialProps(bottomTabBarInset: Double, topHeaderInset: Double) -> [String: Any]? {
        guard case let .mounted(generation, token) = phase else { return nil }
        return WorkGraftHostBridge.initialProps(generation: generation, ownerToken: token,
                                                bottomTabBarInset: bottomTabBarInset, topHeaderInset: topHeaderInset)
    }

    public func hidesTabBar(workSelected: Bool) -> Bool {
        WorkGraftChromeState.hidesTabBar(chrome, workSelected: workSelected, mounted: phase.isMounted)
    }

    /// Without a mounted runtime the header always stands, so Team Space and
    /// Settings stay reachable while Work connects, cleans up or is locked.
    public func showsRootHeader(workSelected: Bool) -> Bool {
        !phase.isMounted || WorkGraftChromeState.showsRootHeader(chrome, workSelected: workSelected, mounted: true)
    }

    // MARK: The native root header

    public func setSearchQuery(_ query: String) {
        if searchQuery != query { searchQuery = query }
        syncSearch()
    }

    public func setSearchEditing(_ editing: Bool) {
        searchEditing = editing
        syncSearch()
    }

    /// Leaving the Work tab, a teardown or another account ends the search.
    public func clearSearch() {
        searchEditing = false
        setSearchQuery("")
    }

    /// Asks T3's root screen to act. False when it cannot: not mounted, not
    /// reporting yet, or it said it cannot create a task or project now.
    @discardableResult
    public func perform(_ action: WorkGraftChromeAction) -> Bool {
        switch action {
        case .newTask where !rootState.canNewTask, .newProject where !rootState.canNewProject: false
        default: phase.isMounted && bridge.sendAction(action)
        }
    }

    // MARK: Internals

    private func syncSearch() {
        bridge.sendSearch(WorkGraftSearch(query: searchQuery, active: searchEditing || !searchQuery.isEmpty))
    }

    private func follow(_ operation: Task<Void, Never>) {
        cleanups += 1
        syncPhase()
        Task {
            await operation.value
            cleanups -= 1
            syncPhase()
        }
    }

    private func open(_ action: WorkGraftLinkAction) {
        switch action {
        case .openInApp(let url): browserURL = url
        case .held: notice = .linkHeld
        case .previewOnMac: notice = .previewOnMac
        case .refuse: break
        }
    }

    private func syncPhase() {
        let next: Phase
        switch lifecycle.state {
        case let .ready(generation, token):
            if platform == nil { next = .unavailable }
            else { next = bridge.generation == generation ? .mounted(generation: generation, ownerToken: token) : .mounting }
        case .tearingDown:
            next = .finishingSignOut
        case .locked(.cleanupPending):
            next = cleanups > 0 ? .finishingSignOut : .cleanupIncomplete
        case .locked(.relaunchRequired):
            next = .relaunchRequired
        case .absent:
            if access?.denial != nil || platform == nil { next = .unavailable }
            else if mountTask != nil { next = .mounting }
            else { next = .idle }
        }
        let unmounted = phase.isMounted && !next.isMounted
        if phase != next { phase = next }
        if next.isMounted, chrome != bridge.chrome { chrome = bridge.chrome }
        if !next.isMounted {
            leaveWork()
            if unmounted { clearSearch() }
            if chrome != .root { chrome = .root }
            if rootState != .initial { rootState = .initial }
            if browserURL != nil { browserURL = nil }
            if notice != nil { notice = nil }
        }
    }

    /// Serves one generation's peer bridge with the account's current platform
    /// client (a renewal may replace it). Another account's client is never
    /// reachable: an owner change invalidates the generation first.
    @MainActor
    private final class PlatformRelay: WorkMobileSyncPlatformAPI {
        private weak var controller: WorkGraftController?
        private let generation: UInt64

        init(_ controller: WorkGraftController, generation: UInt64) {
            self.controller = controller
            self.generation = generation
        }

        private func current() throws -> any WorkMobileSyncPlatformAPI {
            guard let controller, controller.bridge.generation == generation, let platform = controller.platform
            else { throw WorkMobileSyncError.cancelled }
            return platform
        }

        func fetchWorkMobileSyncHosts(dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncHostsResponse {
            try await current().fetchWorkMobileSyncHosts(dispatchGate: dispatchGate)
        }

        func mintWorkMobileSyncAssertion(targetDeviceServiceId: String,
                                         dispatchGate: @escaping NativeDispatchGate) async throws
            -> WorkMobileSyncAssertionResponse {
            try await current().mintWorkMobileSyncAssertion(targetDeviceServiceId: targetDeviceServiceId,
                                                            dispatchGate: dispatchGate)
        }
    }
}
