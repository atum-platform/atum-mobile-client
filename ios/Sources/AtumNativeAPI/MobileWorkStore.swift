import AtumChat
import Foundation
import Observation

// MARK: - Store State Matrix (Plan §11 + Astra R3)

public struct MobileWorkViewKey: Hashable, Sendable {
    public let accountID: String
    public let phoneID: NativeID
    public let deviceServiceID: NativeID
    public let enrollmentEpoch: Int64
    public let grantGen: Int64
    public let view: String

    public init(accountID: String, phoneID: NativeID, deviceServiceID: NativeID,
                enrollmentEpoch: Int64, grantGen: Int64, view: String) {
        self.accountID = accountID
        self.phoneID = phoneID
        self.deviceServiceID = deviceServiceID
        self.enrollmentEpoch = enrollmentEpoch
        self.grantGen = grantGen
        self.view = view
    }
}

public enum MobileWorkHostRowState: Equatable, Sendable {
    case ready
    case needsSetupOnMac(pairingCode: String?)
    case workNotSetUp
    case needsWorkUpdate
    case restricted
    case offline(lastSeenAt: String?)
    case sleeping(lastSeenAt: String?)
    case unavailable
    case removed
}

public enum MobileWorkListState: Equatable, Sendable {
    case idle
    case loading
    case empty
    case noProjectsShared
    case live
    case refreshing
    case unavailable
    case offline
    case asleep
    case denied
    case updateRequired
}

public enum MobileWorkDetailState: Equatable, Sendable {
    case idle
    case loading
    case live
    case refreshing
    case replaced
    case withdrawn
    case offline
    case unavailable
    case denied
}

/// Three-layer + Astra R3 approval outcome tracking.
public enum MobileWorkApprovalOutcome: Equatable, Sendable {
    case idle
    case confirming
    case recordedPending(decision: MobileWorkDecision, at: String, promptCancelled: Bool)
    case delivered(decision: MobileWorkItemDecision)
    case deliveryFailed(decision: MobileWorkItemDecision)
    case deliveryUnknown(decision: MobileWorkItemDecision)
    case resolvedThisPhone(decision: MobileWorkItemDecision)
    case resolvedElsewhere(decision: MobileWorkItemDecision)
    /// Astra R3: accepted-but-pruned outcome (`committed: true, reason: events_pruned`).
    /// Must NEVER be auto-retried; instruct user to check the Mac.
    case actionOutcomeUnknown
    /// Astra R3: Mac refused/rejected the action; never credited to this phone.
    case actionRejected(MobileWorkClientFailure)
    case expired
    case cancelled

    public var allowsRetry: Bool {
        switch self {
        case .actionOutcomeUnknown, .recordedPending, .delivered,
             .resolvedThisPhone, .resolvedElsewhere:
            return false
        default:
            return true
        }
    }
}

public enum MobileWorkQuestionOutcome: Equatable, Sendable {
    case idle
    case submitting
    case recordedPending(at: String)
    case delivered
    case deliveryFailed
    case deliveryUnknown
    case resolvedThisPhone
    case resolvedElsewhere
    case actionOutcomeUnknown
    case actionRejected(MobileWorkClientFailure)

    public var allowsRetry: Bool {
        switch self {
        case .actionOutcomeUnknown, .recordedPending, .delivered,
             .resolvedThisPhone, .resolvedElsewhere:
            return false
        default:
            return true
        }
    }
}

public enum MobileWorkReplyOutcome: Equatable, Sendable {
    case idle
    case sending
    case started(messageID: NativeID, at: String)
    case queued(messageID: NativeID, at: String)
    case actionOutcomeUnknown
    case failed(MobileWorkClientFailure, preservedText: String)
    case notGranted
}

public struct MobileWorkGroupListSnapshot: Equatable, Sendable {
    public var state: MobileWorkListState = .idle
    public var viewKey: MobileWorkViewKey?
    public var verifiedAtMonotonic: TimeInterval?
    public var rows: [MobileWorkThreadRow] = []
    public var nextCursor: String?

    public init() {}
}

public struct MobileWorkDetailSnapshot: Equatable, Sendable {
    public var hostID: NativeID?
    public var threadID: String?
    public var state: MobileWorkDetailState = .idle
    public var viewKey: MobileWorkViewKey?
    public var verifiedAtMonotonic: TimeInterval?
    public var thread: MobileWorkThreadRow?
    public var items: [MobileWorkItem] = []
    public var historyCursor: String?
    public var eventsCursor: String?
    public var partial: Bool = false
    public var lastAppliedSeq: Int64 = 0

    public init() {}
}

/// Cached short-lived assertion session for one `(hostID, purpose)`.
struct MobileWorkCachedAssertion: Sendable {
    let endpoint: String
    let assertion: String
    let claims: MobileWorkAssertionClaims
    let expiresAtEpoch: Int64
}

/// Account-scoped `@MainActor @Observable` store for RD-7 Mobile Work v1.
///
/// Guarantees:
/// - Strict generation fencing on account switch / sign-out (`rebind` / `reset`): zero cross-account leakage,
///   zero stale writes after switch, and immediate cancellation of active event polling.
/// - Memory-only thread content with per-view 90-second maximum age (Plan §10); unrelated traffic never renews
///   another view; background/offline immediately wipes all thread rows, items, counts, and cursors (D-3).
/// - Fresh list counts on every first-page refresh, retiring later pages & cursors (Astra R2 P1-2).
/// - Monotonic event sequence ordering on detail streams.
/// - Three-layer approval/answer tracking + Astra R3 `actionOutcomeUnknown` (never auto-retried) and
///   `actionRejected` (never credited to this phone).
@available(macOS 14.0, *)
@MainActor @Observable
public final class MobileWorkStore {
    public private(set) var accountID: String?
    public private(set) var ownerPrincipal: NativeID?
    public private(set) var phoneID: NativeID?
    public private(set) var phoneEpoch: Int64 = 1
    public private(set) var accountGeneration: UInt64 = 0
    public private(set) var keyWipePending: Bool = false

    public private(set) var capabilities: MobileWorkMeCapabilities?
    public private(set) var hostsRevision: Int64 = 0
    public private(set) var hosts: [MobileWorkHostSummary] = []
    public private(set) var hostsLoadFailed: Bool = false
    public private(set) var isOffline: Bool = false

    public private(set) var selectedHostID: NativeID?
    public private(set) var counts = MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0)
    public private(set) var doorGranted = MobileWorkDoorGranted(reply: false, decide: false)
    public private(set) var doorProjectsCount: Int64 = 0
    public private(set) var groupLists: [MobileWorkThreadGroup: MobileWorkGroupListSnapshot] = [
        .needsYou: MobileWorkGroupListSnapshot(),
        .running: MobileWorkGroupListSnapshot(),
        .recent: MobileWorkGroupListSnapshot(),
    ]
    public private(set) var detail = MobileWorkDetailSnapshot()

    public private(set) var approvalOutcomes: [String: MobileWorkApprovalOutcome] = [:]
    public private(set) var questionOutcomes: [String: MobileWorkQuestionOutcome] = [:]
    public private(set) var replyOutcome: MobileWorkReplyOutcome = .idle

    @ObservationIgnored private var platform: (any MobileWorkPlatformAPI)?
    @ObservationIgnored private var door: (any MobileWorkDoorAPI)?
    @ObservationIgnored private var keys: (any PhoneApprovalKeyStore)?
    @ObservationIgnored private var assertions: [String: MobileWorkCachedAssertion] = [:]
    @ObservationIgnored private var eventPollTask: Task<Void, Never>?
    @ObservationIgnored private var detailRevision: UInt64 = 0
    @ObservationIgnored private var listRevisions: [MobileWorkThreadGroup: UInt64] = [:]

    @ObservationIgnored private let monotonicNow: @Sendable () -> TimeInterval
    @ObservationIgnored private let wallNow: @Sendable () -> Date
    @ObservationIgnored private let nonceGenerator: @Sendable () -> String

    public init(
        monotonicNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        wallNow: @escaping @Sendable () -> Date = { Date() },
        nonceGenerator: @escaping @Sendable () -> String = {
            var bytes = [UInt8](repeating: 0, count: 18)
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
            return Data(bytes).phoneBase64URL
        }
    ) {
        self.monotonicNow = monotonicNow
        self.wallNow = wallNow
        self.nonceGenerator = nonceGenerator
    }

    // MARK: - Account Binding, Reset & Privacy Lifecycle

    public func rebind(
        accountID: String,
        ownerPrincipal: NativeID,
        phoneID: NativeID,
        phoneEpoch: Int64 = 1,
        platform: any MobileWorkPlatformAPI,
        door: any MobileWorkDoorAPI,
        keys: any PhoneApprovalKeyStore
    ) {
        reset()
        self.accountID = accountID
        self.ownerPrincipal = ownerPrincipal
        self.phoneID = phoneID
        self.phoneEpoch = phoneEpoch
        self.platform = platform
        self.door = door
        self.keys = keys
    }

    /// Immediately fences all in-flight operations, cancels live polling, and clears all memory-only state.
    public func reset() {
        accountGeneration &+= 1
        cancelEventPolling()
        accountID = nil
        ownerPrincipal = nil
        phoneID = nil
        phoneEpoch = 1
        platform = nil
        door = nil
        keys = nil
        capabilities = nil
        hostsRevision = 0
        hosts = []
        hostsLoadFailed = false
        selectedHostID = nil
        assertions.removeAll()
        clearAllThreadContent(listState: .idle, detailState: .idle)
        approvalOutcomes.removeAll()
        questionOutcomes.removeAll()
        replyOutcome = .idle
    }

    /// Plan §10: on background entry, immediately clear all memory-only thread rows, items, counts, and cursors.
    /// Host list metadata (names, liveness, access state — zero thread content) is retained.
    public func handleEnterBackground() {
        cancelEventPolling()
        assertions.removeAll()
        clearAllThreadContent(listState: .idle, detailState: .idle)
    }

    /// Plan §10 & D-3: when offline, clear all memory-only thread content immediately (never show cached rows).
    public func handleConnectivityChanged(isOffline: Bool) {
        self.isOffline = isOffline
        if isOffline {
            cancelEventPolling()
            clearAllThreadContent(listState: .offline, detailState: .offline)
        }
    }

    /// Plan §8.2: wipes phone approval keys on account deletion and checks the Boolean return value.
    /// A `false` return retries once; if still `false`, marks `keyWipePending` and keeps access off.
    @discardableResult
    public func wipeForAccountDeletion(owner: String, vault: any PhoneApprovalKeyVault) -> Bool {
        reset()
        var wiped = vault.wipe(owner: owner)
        if !wiped { wiped = vault.wipe(owner: owner) }
        keyWipePending = !wiped
        return wiped
    }

    /// Enforces the per-view 90-second maximum age (Plan §10) using the monotonic clock.
    public func expireStaleViews() {
        let now = monotonicNow()
        let maxAge = MobileWorkContract.phoneViewMaxAgeSeconds
        for group in MobileWorkThreadGroup.allCases {
            if let snapshot = groupLists[group],
               let verified = snapshot.verifiedAtMonotonic,
               now - verified > maxAge {
                var cleared = MobileWorkGroupListSnapshot()
                cleared.state = .refreshing
                groupLists[group] = cleared
            }
        }
        if let verified = detail.verifiedAtMonotonic, now - verified > maxAge {
            cancelEventPolling()
            let hostID = detail.hostID
            let threadID = detail.threadID
            var cleared = MobileWorkDetailSnapshot()
            cleared.hostID = hostID
            cleared.threadID = threadID
            cleared.state = .refreshing
            detail = cleared
        }
    }

    public func closeThread() {
        cancelEventPolling()
        detailRevision &+= 1
        detail = MobileWorkDetailSnapshot()
    }

    // MARK: - Host Presentation & Capabilities

    public func hostRowState(for host: MobileWorkHostSummary) -> MobileWorkHostRowState {
        if host.access == .restricted { return .restricted }
        if host.work == .notSetUp { return .workNotSetUp }
        if host.work == .needsUpdate { return .needsWorkUpdate }
        if host.access == .needsSetupOnMac {
            let code = pairingCode(for: host)
            return .needsSetupOnMac(pairingCode: code)
        }
        if host.access == .unavailable { return .unavailable }
        switch host.liveness.state {
        case .offline: return .offline(lastSeenAt: host.liveness.lastSeenAt)
        case .sleeping: return .sleeping(lastSeenAt: host.liveness.lastSeenAt)
        case .online: return .ready
        }
    }

    public func pairingCode(for host: MobileWorkHostSummary) -> String? {
        guard let keys,
              let idSPKI = try? keys.publicKey(.identity),
              let appSPKI = try? keys.publicKey(.approval),
              let macSPKI = try? MobileWorkCrypto.decodeBase64URL(host.identityKey),
              let epochU32 = UInt32(exactly: host.enrollmentEpoch) else {
            return nil
        }
        return try? MobileWorkCrypto.pairingCode(
            phoneIdentitySPKI: idSPKI,
            phoneApprovalSPKI: appSPKI,
            macIdentitySPKI: macSPKI,
            deviceServiceID: host.deviceServiceId,
            enrollmentEpoch: epochU32
        ).code
    }

    public func refreshCapabilities(account: OIDCRestoredAccount? = nil) async {
        guard let platform else { return }
        let gen = accountGeneration
        let gate = makeGate(generation: gen)
        do {
            let me = try await platform.fetchWorkCapabilities(account: account, dispatchGate: gate)
            guard accountGeneration == gen else { return }
            capabilities = me.capabilities
        } catch {
            guard accountGeneration == gen else { return }
            // Fail closed on any refresh error.
            capabilities = nil
        }
    }

    public func refreshHosts() async {
        guard let platform, let phoneID, !keyWipePending else { return }
        if isOffline {
            clearAllThreadContent(listState: .offline, detailState: .offline)
            return
        }
        let gen = accountGeneration
        let gate = makeGate(generation: gen)
        do {
            let response = try await platform.workPhoneHosts(phoneID: phoneID, dispatchGate: gate)
            guard accountGeneration == gen else { return }
            hostsLoadFailed = false
            hostsRevision = response.revision
            hosts = response.hosts
            // If selected host disappeared or went offline/sleeping/restricted, drop its thread content immediately.
            if let selected = selectedHostID {
                if let host = hosts.first(where: { $0.deviceServiceId == selected }) {
                    switch hostRowState(for: host) {
                    case .ready: break
                    case .offline:
                        clearAllThreadContent(listState: .offline, detailState: .offline)
                    case .sleeping:
                        clearAllThreadContent(listState: .asleep, detailState: .offline)
                    case .restricted, .needsSetupOnMac:
                        clearAllThreadContent(listState: .denied, detailState: .denied)
                    case .needsWorkUpdate:
                        clearAllThreadContent(listState: .updateRequired, detailState: .unavailable)
                    case .workNotSetUp, .unavailable, .removed:
                        clearAllThreadContent(listState: .unavailable, detailState: .unavailable)
                    }
                } else {
                    selectedHostID = nil
                    clearAllThreadContent(listState: .unavailable, detailState: .withdrawn)
                }
            }
        } catch {
            guard accountGeneration == gen else { return }
            hostsLoadFailed = true
            if isTransportFailure(error) {
                clearAllThreadContent(listState: .offline, detailState: .offline)
            }
        }
    }

    // MARK: - Thread List (Fresh First Page, Retiring Later Pages)

    public func selectHost(_ hostID: NativeID) {
        if selectedHostID != hostID {
            cancelEventPolling()
            selectedHostID = hostID
            clearAllThreadContent(listState: .idle, detailState: .idle)
        }
    }

    /// Always computes first page and counts afresh, retiring all later pages & list cursors (Astra R2 P1-2).
    public func refreshThreadsFirstPage(hostID: NativeID, group: MobileWorkThreadGroup) async {
        guard !keyWipePending else { return }
        if isOffline {
            setGroupState(group, state: .offline, clearRows: true)
            return
        }
        if let host = hosts.first(where: { $0.deviceServiceId == hostID }) {
            switch hostRowState(for: host) {
            case .ready: break
            case .offline:
                setGroupState(group, state: .offline, clearRows: true)
                return
            case .sleeping:
                setGroupState(group, state: .asleep, clearRows: true)
                return
            case .restricted, .needsSetupOnMac:
                setGroupState(group, state: .denied, clearRows: true)
                return
            case .needsWorkUpdate:
                setGroupState(group, state: .updateRequired, clearRows: true)
                return
            case .workNotSetUp, .unavailable, .removed:
                setGroupState(group, state: .unavailable, clearRows: true)
                return
            }
        }
        guard let door, let boundAccountID = accountID, let phoneID else { return }
        let gen = accountGeneration
        let listRev = (listRevisions[group] ?? 0) &+ 1
        listRevisions[group] = listRev
        setGroupState(group, state: .loading, clearRows: false)

        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, generation: gen)
            let gate = makeGate(generation: gen)
            let status = try await door.status(endpoint: session.endpoint, assertion: session.assertion, dispatchGate: gate)
            guard accountGeneration == gen, listRevisions[group] == listRev else { return }
            doorGranted = status.granted
            doorProjectsCount = status.projects
            if status.visibility == .unavailable {
                setGroupState(group, state: .unavailable, clearRows: true)
                return
            }
            if status.projects == 0 {
                counts = MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0)
                setGroupState(group, state: .noProjectsShared, clearRows: true)
                return
            }
            let page = try await door.threadsFirstPage(
                endpoint: session.endpoint, assertion: session.assertion, group: group, dispatchGate: gate
            )
            guard accountGeneration == gen, listRevisions[group] == listRev else { return }
            let viewKey = MobileWorkViewKey(
                accountID: boundAccountID, phoneID: phoneID,
                deviceServiceID: hostID, enrollmentEpoch: session.claims.mac.epoch,
                grantGen: session.claims.grantGen, view: page.view
            )
            // Fresh first-page answer updates counts and retires all prior later pages & cursors for this group.
            counts = page.counts
            var snapshot = MobileWorkGroupListSnapshot()
            snapshot.state = page.threads.isEmpty ? .empty : .live
            snapshot.viewKey = viewKey
            snapshot.verifiedAtMonotonic = monotonicNow()
            snapshot.rows = page.threads
            snapshot.nextCursor = page.next
            groupLists[group] = snapshot
        } catch {
            guard accountGeneration == gen, listRevisions[group] == listRev else { return }
            handleListFailure(error, group: group)
        }
    }

    public func loadThreadsNextPage(hostID: NativeID, group: MobileWorkThreadGroup) async {
        guard !keyWipePending, !isOffline, let door,
              let existing = groupLists[group],
              let cursor = existing.nextCursor,
              let expectedViewKey = existing.viewKey else { return }
        let gen = accountGeneration
        let listRev = listRevisions[group] ?? 0
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, generation: gen)
            let gate = makeGate(generation: gen)
            let page = try await door.threadsNextPage(
                endpoint: session.endpoint, assertion: session.assertion, group: group, cursor: cursor, dispatchGate: gate
            )
            guard accountGeneration == gen, listRevisions[group] == listRev,
                  var current = groupLists[group],
                  current.viewKey == expectedViewKey else { return }
            guard page.view == expectedViewKey.view else {
                setGroupState(group, state: .refreshing, clearRows: true)
                return
            }
            let existingIDs = Set(current.rows.map(\.id))
            current.rows.append(contentsOf: page.threads.filter { !existingIDs.contains($0.id) })
            current.nextCursor = page.next
            // Plan §10: only a first-page answer renews a list view's verifiedAt.
            groupLists[group] = current
        } catch {
            guard accountGeneration == gen, listRevisions[group] == listRev else { return }
            handleListFailure(error, group: group)
        }
    }

    // MARK: - Thread Detail, History & Live Events Polling

    public func openThread(hostID: NativeID, threadID: String) async {
        guard !keyWipePending else { return }
        cancelEventPolling()
        detailRevision &+= 1
        let rev = detailRevision
        let gen = accountGeneration

        if isOffline {
            var next = MobileWorkDetailSnapshot()
            next.hostID = hostID
            next.threadID = threadID
            next.state = .offline
            detail = next
            return
        }
        guard let door, let boundAccountID = accountID, let phoneID else { return }
        var loading = MobileWorkDetailSnapshot()
        loading.hostID = hostID
        loading.threadID = threadID
        loading.state = .loading
        detail = loading

        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, generation: gen)
            let gate = makeGate(generation: gen)
            let response = try await door.threadDetail(
                endpoint: session.endpoint, assertion: session.assertion, threadID: threadID, dispatchGate: gate
            )
            guard accountGeneration == gen, detailRevision == rev else { return }
            let viewKey = MobileWorkViewKey(
                accountID: boundAccountID, phoneID: phoneID,
                deviceServiceID: hostID, enrollmentEpoch: session.claims.mac.epoch,
                grantGen: session.claims.grantGen, view: response.view
            )
            var loaded = MobileWorkDetailSnapshot()
            loaded.hostID = hostID
            loaded.threadID = threadID
            loaded.state = .live
            loaded.viewKey = viewKey
            loaded.verifiedAtMonotonic = monotonicNow()
            loaded.thread = response.thread
            loaded.items = response.items
            loaded.historyCursor = response.history
            loaded.eventsCursor = response.events
            loaded.partial = response.partial
            loaded.lastAppliedSeq = 0
            detail = loaded
            reconcileItemOutcomes(from: response.items)
        } catch {
            guard accountGeneration == gen, detailRevision == rev else { return }
            handleDetailFailure(error, hostID: hostID, threadID: threadID)
        }
    }

    public func loadOlderHistory() async {
        guard !keyWipePending, !isOffline, let door,
              let hostID = detail.hostID, let threadID = detail.threadID,
              let cursor = detail.historyCursor,
              let expectedViewKey = detail.viewKey else { return }
        let gen = accountGeneration
        let rev = detailRevision
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, generation: gen)
            let gate = makeGate(generation: gen)
            let page = try await door.threadHistory(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, cursor: cursor, dispatchGate: gate
            )
            guard accountGeneration == gen, detailRevision == rev, detail.viewKey == expectedViewKey else { return }
            guard page.view == expectedViewKey.view else {
                clearDetailPreservingTarget(state: .refreshing)
                return
            }
            let existingIDs = Set(detail.items.map(\.id))
            let prepended = page.items.filter { !existingIDs.contains($0.id) }
            detail.items = prepended + detail.items
            detail.historyCursor = page.history
            reconcileItemOutcomes(from: prepended)
        } catch {
            guard accountGeneration == gen, detailRevision == rev else { return }
            handleDetailFailure(error, hostID: hostID, threadID: threadID)
        }
    }

    /// Executes one bounded long-poll events step, enforcing sequence monotonicity & view equality.
    @discardableResult
    public func pollEventsOnce(waitSeconds: Int = MobileWorkContract.eventsWaitMaxSeconds) async -> Bool {
        guard !keyWipePending, !isOffline, let door,
              let hostID = detail.hostID, let threadID = detail.threadID,
              let cursor = detail.eventsCursor,
              let expectedViewKey = detail.viewKey else { return false }
        let gen = accountGeneration
        let rev = detailRevision
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, generation: gen)
            let gate = makeGate(generation: gen)
            let response = try await door.threadEvents(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, after: cursor, waitSeconds: waitSeconds, dispatchGate: gate
            )
            guard accountGeneration == gen, detailRevision == rev, detail.viewKey == expectedViewKey else {
                return false
            }
            switch response {
            case .withdrawn:
                cancelEventPolling()
                clearDetailPreservingTarget(state: .withdrawn)
                return false
            case .replaced:
                cancelEventPolling()
                clearDetailPreservingTarget(state: .replaced)
                return false
            case let .events(view, events, nextCursor):
                guard view == expectedViewKey.view else {
                    cancelEventPolling()
                    clearDetailPreservingTarget(state: .refreshing)
                    return false
                }
                // Even an empty events answer renews THIS detail view's verifiedAt (Plan §10).
                detail.verifiedAtMonotonic = monotonicNow()
                detail.eventsCursor = nextCursor
                applyMonotonicEvents(events)
                return true
            }
        } catch {
            guard accountGeneration == gen, detailRevision == rev else { return false }
            cancelEventPolling()
            handleDetailFailure(error, hostID: hostID, threadID: threadID)
            return false
        }
    }

    /// Starts bounded long-polling for the currently open thread; automatically cancelled on thread switch,
    /// background, offline, withdrawal, or account reset.
    public func startEventPolling(waitSeconds: Int = MobileWorkContract.eventsWaitMaxSeconds, maxIterations: Int? = nil) {
        cancelEventPolling()
        let gen = accountGeneration
        let rev = detailRevision
        eventPollTask = Task { [weak self] in
            var iteration = 0
            while !Task.isCancelled {
                if let maxIterations, iteration >= maxIterations { break }
                guard let self, self.accountGeneration == gen, self.detailRevision == rev else { break }
                let keepGoing = await self.pollEventsOnce(waitSeconds: waitSeconds)
                iteration += 1
                if !keepGoing { break }
            }
        }
    }

    public func cancelEventPolling() {
        eventPollTask?.cancel()
        eventPollTask = nil
    }

    // MARK: - Signed Actions (Approvals, Questions, Replies)

    /// Approves (`allowOnce`) or denies (`deny`) a pending approval request.
    ///
    /// Enforces:
    /// - Byte-exact local SHA-256 verification of `evidence` before allowing `allowOnce`.
    /// - Fresh challenge fetch before signing.
    /// - Approval key (`.userPresence` — Face ID or passcode) for `allowOnce`; identity key for `deny`.
    /// - Cancelled user-presence prompt automatically submits `deny` with `cause: .promptCancelled`
    ///   on the same live challenge using the identity key (Plan §9.6).
    /// - Never auto-retries an `.actionOutcomeUnknown` outcome; never credits rejected actions to this phone.
    public func decideApproval(
        hostID: NativeID,
        threadID: String,
        requestItem: MobileWorkRequestItem,
        decision: MobileWorkDecision,
        userPresenceReason: String
    ) async {
        guard !keyWipePending, !isOffline, let door, let keys, let ownerPrincipal else { return }
        if let current = approvalOutcomes[requestItem.id], !current.allowsRetry {
            return
        }
        let gen = accountGeneration
        let gate = makeGate(generation: gen)

        // Verify byte-exact evidence locally before prompting for allow_once.
        let expectedEvidenceSha: String?
        if decision == .allowOnce {
            guard let wireEvidence = requestItem.evidence,
                  let verified = try? MobileWorkApprovalEvidence.decodeAndVerify(wire: wireEvidence) else {
                approvalOutcomes[requestItem.id] = .actionRejected(.door(.simple(.evidenceRequired)))
                return
            }
            expectedEvidenceSha = verified.sha256
        } else {
            expectedEvidenceSha = requestItem.evidence?.sha256
        }

        approvalOutcomes[requestItem.id] = .confirming
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .decide, generation: gen)
            let challenge = try await door.requestChallenge(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, requestID: requestItem.id, dispatchGate: gate
            )
            guard accountGeneration == gen else { return }
            if challenge.evidenceSha256 != expectedEvidenceSha {
                approvalOutcomes[requestItem.id] = .actionRejected(.door(.simple(.evidenceChanged)))
                return
            }
            let nowSec = Int64(wallNow().timeIntervalSince1970)
            let expSec = min(challenge.expiresAt, nowSec + MobileWorkContract.challengeTTLSeconds)
            let signedRequest: MobileWorkDecisionRequest
            var wasPromptCancelled = false
            do {
                signedRequest = try MobileWorkCrypto.signDecision(
                    owner: ownerPrincipal,
                    mac: session.claims.mac,
                    env: session.claims.env,
                    phone: session.claims.phone,
                    thread: threadID,
                    requestID: requestItem.id,
                    challenge: challenge.challenge,
                    evidenceSha256: challenge.evidenceSha256,
                    decision: decision,
                    cause: .user,
                    iat: nowSec,
                    exp: expSec,
                    keys: keys,
                    userPresenceReason: userPresenceReason
                )
            } catch PhoneApprovalFailure.cancelled where decision == .allowOnce {
                // Plan §9.6: cancelled system prompt sends `deny` with `cause: "prompt_cancelled"`
                // on the SAME live challenge using the identity key.
                wasPromptCancelled = true
                signedRequest = try MobileWorkCrypto.signDecision(
                    owner: ownerPrincipal,
                    mac: session.claims.mac,
                    env: session.claims.env,
                    phone: session.claims.phone,
                    thread: threadID,
                    requestID: requestItem.id,
                    challenge: challenge.challenge,
                    evidenceSha256: challenge.evidenceSha256,
                    decision: .deny,
                    cause: .promptCancelled,
                    iat: nowSec,
                    exp: expSec,
                    keys: keys,
                    userPresenceReason: ""
                )
            }
            let response = try await door.submitDecision(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, requestID: requestItem.id,
                request: signedRequest, dispatchGate: gate
            )
            guard accountGeneration == gen else { return }
            switch response {
            case let .recorded(recordedDecision, at, _):
                approvalOutcomes[requestItem.id] = .recordedPending(
                    decision: recordedDecision, at: at, promptCancelled: wasPromptCancelled
                )
            case .unknownCommitted:
                approvalOutcomes[requestItem.id] = .actionOutcomeUnknown
            }
        } catch let failure as MobileWorkClientFailure {
            guard accountGeneration == gen else { return }
            switch failure {
            case let .door(.alreadyResolved(resolvedDecision, resolver)):
                // Never credit to this phone unless door explicitly reports `this_phone`.
                approvalOutcomes[requestItem.id] = resolver == .thisPhone
                    ? .resolvedThisPhone(decision: resolvedDecision)
                    : .resolvedElsewhere(decision: resolvedDecision)
            default:
                approvalOutcomes[requestItem.id] = .actionRejected(failure)
            }
        } catch {
            guard accountGeneration == gen else { return }
            approvalOutcomes[requestItem.id] = .actionRejected(.transportUnavailable)
        }
    }

    public func submitAnswer(
        hostID: NativeID,
        threadID: String,
        requestItem: MobileWorkRequestItem,
        answers: [String: MobileWorkQuestionAnswerValue],
        keyOrder: [String]? = nil
    ) async {
        guard !keyWipePending, !isOffline, let door, let keys, let ownerPrincipal else { return }
        if let current = questionOutcomes[requestItem.id], !current.allowsRetry {
            return
        }
        guard requestItem.kind == .question, requestItem.remote.answer, let questions = requestItem.questions else {
            questionOutcomes[requestItem.id] = .actionRejected(.door(.simple(.answerUnsupported)))
            return
        }
        // Local validation against wire question specs before signing.
        let specs = questions.map { q in
            MobileWorkQuestionSpec(
                id: q.id, multiSelect: q.multiSelect, required: q.required,
                allowCustomAnswer: q.allowCustom,
                options: q.options.map { MobileWorkQuestionSpec.Option(label: $0.label) }
            )
        }
        do {
            _ = try MobileWorkAnswerBuilder.buildDrafts(questions: specs, answers: answers)
        } catch MobileWorkCryptoFailure.answerUnsupported {
            questionOutcomes[requestItem.id] = .actionRejected(.door(.simple(.answerUnsupported)))
            return
        } catch {
            questionOutcomes[requestItem.id] = .actionRejected(.door(.simple(.invalidAnswer)))
            return
        }

        let gen = accountGeneration
        let gate = makeGate(generation: gen)
        questionOutcomes[requestItem.id] = .submitting
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .reply, generation: gen)
            let nowSec = Int64(wallNow().timeIntervalSince1970)
            let signed = try MobileWorkCrypto.signAnswer(
                owner: ownerPrincipal,
                mac: session.claims.mac,
                env: session.claims.env,
                phone: session.claims.phone,
                thread: threadID,
                requestID: requestItem.id,
                answers: answers,
                keyOrder: keyOrder,
                iat: nowSec,
                keys: keys
            )
            let response = try await door.submitAnswer(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, requestID: requestItem.id,
                wireBody: signed.wireBody, dispatchGate: gate
            )
            guard accountGeneration == gen else { return }
            switch response {
            case let .recorded(at, _):
                questionOutcomes[requestItem.id] = .recordedPending(at: at)
            case .unknownCommitted:
                questionOutcomes[requestItem.id] = .actionOutcomeUnknown
            }
        } catch let failure as MobileWorkClientFailure {
            guard accountGeneration == gen else { return }
            switch failure {
            case let .door(.alreadyResolved(_, resolver)):
                questionOutcomes[requestItem.id] = resolver == .thisPhone ? .resolvedThisPhone : .resolvedElsewhere
            default:
                questionOutcomes[requestItem.id] = .actionRejected(failure)
            }
        } catch {
            guard accountGeneration == gen else { return }
            questionOutcomes[requestItem.id] = .actionRejected(.transportUnavailable)
        }
    }

    /// Sends a non-steering reply (`started` vs `queued`) preserving failed text in `replyOutcome`.
    public func sendReply(
        hostID: NativeID,
        threadID: String,
        text: String,
        messageID: NativeID? = nil
    ) async {
        guard !keyWipePending, !isOffline, let door, let keys, let ownerPrincipal else {
            replyOutcome = .failed(.transportUnavailable, preservedText: text)
            return
        }
        guard !text.isEmpty, text.utf8.count <= MobileWorkContract.replyTextMaxUTF8Bytes else {
            replyOutcome = .failed(.door(.simple(.bodyTooLarge)), preservedText: text)
            return
        }
        let gen = accountGeneration
        let gate = makeGate(generation: gen)
        replyOutcome = .sending
        do {
            let msgID = try messageID ?? NativeID(UUID().uuidString.lowercased())
            let session = try await assertionSession(hostID: hostID, purpose: .reply, generation: gen)
            let nowSec = Int64(wallNow().timeIntervalSince1970)
            let request = try MobileWorkCrypto.signReply(
                owner: ownerPrincipal,
                mac: session.claims.mac,
                env: session.claims.env,
                phone: session.claims.phone,
                thread: threadID,
                messageID: msgID,
                text: text,
                iat: nowSec,
                keys: keys
            )
            let response = try await door.sendReply(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, request: request, dispatchGate: gate
            )
            guard accountGeneration == gen else { return }
            switch response {
            case let .recorded(state, recordedID, at):
                replyOutcome = state == .started
                    ? .started(messageID: recordedID, at: at)
                    : .queued(messageID: recordedID, at: at)
            case .unknownCommitted:
                replyOutcome = .actionOutcomeUnknown
            }
        } catch let failure as MobileWorkClientFailure {
            guard accountGeneration == gen else { return }
            if case .door(.simple(.purposeDenied)) = failure {
                replyOutcome = .notGranted
            } else {
                replyOutcome = .failed(failure, preservedText: text)
            }
        } catch {
            guard accountGeneration == gen else { return }
            replyOutcome = .failed(.transportUnavailable, preservedText: text)
        }
    }

    // MARK: - Internals

    private func makeGate(generation: UInt64) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.accountGeneration == generation && self.accountID != nil && !self.keyWipePending
        }
    }

    private func assertionSession(
        hostID: NativeID, purpose: MobileWorkPurpose, generation: UInt64
    ) async throws -> MobileWorkCachedAssertion {
        let cacheKey = "\(hostID.rawValue):\(purpose.rawValue)"
        let nowSec = Int64(wallNow().timeIntervalSince1970)
        // Reuse cached assertion only while at least 10 s of lifetime remain.
        if let cached = assertions[cacheKey], cached.expiresAtEpoch - nowSec > 10 {
            return cached
        }
        guard let platform, let keys, let phoneID else {
            throw MobileWorkClientFailure.authenticationRefused
        }
        let mintReq = try MobileWorkCrypto.signMintRequest(
            phoneID: phoneID,
            deviceServiceID: hostID,
            purpose: purpose,
            iat: nowSec,
            nonce: nonceGenerator(),
            keys: keys
        )
        let response = try await platform.mintWorkPhoneAssertion(
            phoneID: phoneID, request: mintReq, dispatchGate: makeGate(generation: generation)
        )
        let claims = try Self.parseUnverifiedClaims(response.assertion)
        let session = MobileWorkCachedAssertion(
            endpoint: response.endpoint,
            assertion: response.assertion,
            claims: claims,
            expiresAtEpoch: response.expiresAt
        )
        if accountGeneration == generation {
            assertions[cacheKey] = session
        }
        return session
    }

    private static func parseUnverifiedClaims(_ jwt: String) throws -> MobileWorkAssertionClaims {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { throw MobileWorkClientFailure.invalidResponse }
        let headerData = try MobileWorkCrypto.decodeBase64URL(parts[0])
        _ = try MobileWorkAssertionHeader.decode(headerData)
        let payloadData = try MobileWorkCrypto.decodeBase64URL(parts[1])
        return try MobileWorkAssertionClaims.decode(payloadData)
    }

    private func applyMonotonicEvents(_ events: [MobileWorkEvent]) {
        let sorted = events.sorted { $0.seq < $1.seq }
        var updatedItems: [MobileWorkItem] = []
        for event in sorted {
            guard event.seq > detail.lastAppliedSeq else { continue }
            detail.lastAppliedSeq = event.seq
            switch event {
            case let .row(_, row):
                detail.thread = row
            case let .item(_, item):
                updatedItems.append(item)
                if let index = detail.items.firstIndex(where: { $0.id == item.id }) {
                    detail.items[index] = item
                } else {
                    detail.items.append(item)
                }
            }
        }
        if !updatedItems.isEmpty {
            reconcileItemOutcomes(from: updatedItems)
        }
    }

    private func reconcileItemOutcomes(from items: [MobileWorkItem]) {
        for item in items {
            guard case let .request(req) = item else { continue }
            switch req.kind {
            case .approval:
                switch req.status {
                case .pending: break
                case .expired:
                    approvalOutcomes[req.id] = .expired
                case .cancelled:
                    approvalOutcomes[req.id] = .cancelled
                case .resolved:
                    let decision = req.decision ?? .other
                    if req.resolver == .elsewhere {
                        approvalOutcomes[req.id] = .resolvedElsewhere(decision: decision)
                    } else if let delivery = req.delivery {
                        switch delivery {
                        case .delivered:
                            approvalOutcomes[req.id] = .delivered(decision: decision)
                        case .failed:
                            approvalOutcomes[req.id] = .deliveryFailed(decision: decision)
                        case .unknown:
                            approvalOutcomes[req.id] = .deliveryUnknown(decision: decision)
                        case .pending:
                            if req.resolver == .thisPhone {
                                approvalOutcomes[req.id] = .resolvedThisPhone(decision: decision)
                            }
                        }
                    } else if req.resolver == .thisPhone {
                        approvalOutcomes[req.id] = .resolvedThisPhone(decision: decision)
                    }
                }
            case .question:
                guard req.status == .resolved else { continue }
                if req.resolver == .elsewhere {
                    questionOutcomes[req.id] = .resolvedElsewhere
                } else if let delivery = req.delivery {
                    switch delivery {
                    case .delivered: questionOutcomes[req.id] = .delivered
                    case .failed: questionOutcomes[req.id] = .deliveryFailed
                    case .unknown: questionOutcomes[req.id] = .deliveryUnknown
                    case .pending:
                        if req.resolver == .thisPhone {
                            questionOutcomes[req.id] = .resolvedThisPhone
                        }
                    }
                } else if req.resolver == .thisPhone {
                    questionOutcomes[req.id] = .resolvedThisPhone
                }
            }
        }
    }

    private func setGroupState(_ group: MobileWorkThreadGroup, state: MobileWorkListState, clearRows: Bool) {
        var snapshot = groupLists[group] ?? MobileWorkGroupListSnapshot()
        snapshot.state = state
        if clearRows {
            snapshot.rows = []
            snapshot.nextCursor = nil
            snapshot.viewKey = nil
            snapshot.verifiedAtMonotonic = nil
        }
        groupLists[group] = snapshot
    }

    private func clearDetailPreservingTarget(state: MobileWorkDetailState) {
        let hostID = detail.hostID
        let threadID = detail.threadID
        var next = MobileWorkDetailSnapshot()
        next.hostID = hostID
        next.threadID = threadID
        next.state = state
        detail = next
    }

    private func clearAllThreadContent(listState: MobileWorkListState, detailState: MobileWorkDetailState) {
        counts = MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0)
        doorGranted = MobileWorkDoorGranted(reply: false, decide: false)
        doorProjectsCount = 0
        for group in MobileWorkThreadGroup.allCases {
            var cleared = MobileWorkGroupListSnapshot()
            cleared.state = listState
            groupLists[group] = cleared
            listRevisions[group] = (listRevisions[group] ?? 0) &+ 1
        }
        detailRevision &+= 1
        var clearedDetail = MobileWorkDetailSnapshot()
        clearedDetail.state = detailState
        detail = clearedDetail
    }

    private func handleListFailure(_ error: Error, group: MobileWorkThreadGroup) {
        switch error as? MobileWorkClientFailure {
        case .door(.simple(.viewChanged)), .door(.simple(.cursorStale)):
            setGroupState(group, state: .refreshing, clearRows: true)
        case .door(.simple(.visibilityUnavailable)), .door(.simple(.unavailable)),
             .platform(MobileWorkPlatformError(error: .hostUnavailable)),
             .platform(MobileWorkPlatformError(error: .unavailable)):
            setGroupState(group, state: .unavailable, clearRows: true)
        case .door(.simple(.grantRevoked)), .door(.simple(.purposeDenied)),
             .platform(MobileWorkPlatformError(error: .notPaired)),
             .platform(MobileWorkPlatformError(error: .phoneRevoked)),
             .platform(MobileWorkPlatformError(error: .hostRevoked)),
             .platform(MobileWorkPlatformError(error: .hostRestricted)),
             .platform(MobileWorkPlatformError(error: .capabilityOff)):
            assertions.removeAll()
            setGroupState(group, state: .denied, clearRows: true)
        case .door(.simple(.contractUnsupported)),
             .platform(MobileWorkPlatformError(error: .contractUnsupported)):
            setGroupState(group, state: .updateRequired, clearRows: true)
        case .transportUnavailable:
            setGroupState(group, state: .offline, clearRows: true)
        default:
            setGroupState(group, state: isTransportFailure(error) ? .offline : .unavailable, clearRows: true)
        }
    }

    private func handleDetailFailure(_ error: Error, hostID: NativeID, threadID: String) {
        var next = MobileWorkDetailSnapshot()
        next.hostID = hostID
        next.threadID = threadID
        switch error as? MobileWorkClientFailure {
        case .door(.simple(.notAvailable)):
            next.state = .withdrawn
        case .door(.simple(.viewChanged)), .door(.simple(.cursorStale)):
            next.state = .refreshing
        case .door(.simple(.grantRevoked)), .door(.simple(.purposeDenied)),
             .platform(MobileWorkPlatformError(error: .notPaired)),
             .platform(MobileWorkPlatformError(error: .phoneRevoked)),
             .platform(MobileWorkPlatformError(error: .hostRevoked)),
             .platform(MobileWorkPlatformError(error: .hostRestricted)),
             .platform(MobileWorkPlatformError(error: .capabilityOff)):
            assertions.removeAll()
            next.state = .denied
        case .transportUnavailable:
            next.state = .offline
        default:
            next.state = isTransportFailure(error) ? .offline : .unavailable
        }
        detail = next
    }

    private func isTransportFailure(_ error: Error) -> Bool {
        if let client = error as? MobileWorkClientFailure, client == .transportUnavailable { return true }
        if let domain = error as? NativeDomainClientFailure, domain == .transportUnavailable { return true }
        return error is URLError
    }
}
