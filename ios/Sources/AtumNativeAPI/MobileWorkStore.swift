import AtumChat
import CryptoKit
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

/// Three-layer + Astra R3 approval outcome tracking with explicit monotonic precedence.
public enum MobileWorkApprovalOutcome: Equatable, Sendable {
    case idle
    case confirming
    case submitting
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
        case .confirming, .submitting, .actionOutcomeUnknown, .recordedPending, .delivered,
             .resolvedThisPhone, .resolvedElsewhere, .expired, .cancelled:
            return false
        case .idle, .deliveryFailed, .deliveryUnknown, .actionRejected:
            return true
        }
    }

    /// Monotonic precedence rank so a slower HTTP response (e.g. `.recordedPending`)
    /// can never regress a newer event-feed delivery or terminal resolution.
    public var precedenceRank: Int {
        switch self {
        case .idle: return 0
        case .confirming: return 1
        case .submitting: return 2
        case .recordedPending: return 3
        case .actionRejected: return 4
        case .resolvedThisPhone: return 5
        case .deliveryFailed, .deliveryUnknown: return 6
        case .actionOutcomeUnknown: return 7
        case .delivered, .resolvedElsewhere, .expired, .cancelled: return 8
        }
    }

    public static func merge(
        _ current: MobileWorkApprovalOutcome?,
        with incoming: MobileWorkApprovalOutcome
    ) -> MobileWorkApprovalOutcome {
        guard let current else { return incoming }
        return incoming.precedenceRank > current.precedenceRank ? incoming : current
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
    case expired
    case cancelled

    public var allowsRetry: Bool {
        switch self {
        case .submitting, .actionOutcomeUnknown, .recordedPending, .delivered,
             .resolvedThisPhone, .resolvedElsewhere, .expired, .cancelled:
            return false
        case .idle, .deliveryFailed, .deliveryUnknown, .actionRejected:
            return true
        }
    }

    /// Monotonic precedence rank so a slower HTTP response (e.g. `.recordedPending`)
    /// can never regress a newer event-feed delivery or terminal resolution.
    public var precedenceRank: Int {
        switch self {
        case .idle: return 0
        case .submitting: return 1
        case .recordedPending: return 2
        case .actionRejected: return 3
        case .resolvedThisPhone: return 4
        case .deliveryFailed, .deliveryUnknown: return 5
        case .actionOutcomeUnknown: return 6
        case .delivered, .resolvedElsewhere, .expired, .cancelled: return 7
        }
    }

    public static func merge(
        _ current: MobileWorkQuestionOutcome?,
        with incoming: MobileWorkQuestionOutcome
    ) -> MobileWorkQuestionOutcome {
        guard let current else { return incoming }
        return incoming.precedenceRank > current.precedenceRank ? incoming : current
    }
}

public struct MobileWorkThreadTarget: Equatable, Hashable, Sendable {
    public let hostID: NativeID
    public let threadID: String

    public init(hostID: NativeID, threadID: String) {
        self.hostID = hostID
        self.threadID = threadID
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

/// Persistent, owner-scoped tracking for failed phone-approval key wipes (Plan §8.2).
///
/// Stores ONLY SHA-256 digests of owner identifiers (never raw user IDs or principal strings)
/// so unresolved wipes survive account rebind and app restart without leaking account identities.
public struct MobileWorkPendingWipeStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "atum.mobile-work.pending-key-wipe.v1."
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    public static func ownerDigest(for owner: String) -> String {
        SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func storageKey(for owner: String) -> String {
        keyPrefix + Self.ownerDigest(for: owner)
    }

    public func isWipePending(for owner: String) -> Bool {
        defaults.bool(forKey: storageKey(for: owner))
    }

    public func markWipePending(for owner: String) {
        defaults.set(true, forKey: storageKey(for: owner))
    }

    public func clearWipePending(for owner: String) {
        defaults.removeObject(forKey: storageKey(for: owner))
    }
}

/// Cached short-lived assertion session for one `(hostID, purpose)`.
struct MobileWorkCachedAssertion: Sendable {
    let endpoint: String
    let assertion: String
    let claims: MobileWorkAssertionClaims
    let expiresAtEpoch: Int64
}

/// Captures account generation + global/per-host invalidation epochs for strict D-3 fencing.
private struct MobileWorkHostFence: Equatable, Sendable {
    let generation: UInt64
    let globalEpoch: UInt64
    let hostEpoch: UInt64
    let hostID: NativeID
}

private enum MobileWorkHostWideRefusal {
    case allHosts(listState: MobileWorkListState, detailState: MobileWorkDetailState)
    case singleHost(listState: MobileWorkListState, detailState: MobileWorkDetailState)
}

private enum ActionDispatchPhase {
    case beforeMutationDispatch
    case mutationDispatched
}

@MainActor
private final class MainActorPhaseBox {
    var phase: ActionDispatchPhase = .beforeMutationDispatch
}

/// Account-scoped `@MainActor @Observable` store for RD-7 Mobile Work v1.
///
/// Guarantees:
/// - Strict generation + host-invalidation epoch fencing on account switch, sign-out, background,
///   offline, and host-wide refusals (`rebind` / `reset` / `invalidateHostContent` / `invalidateAllHostsContent`):
///   zero cross-account leakage, zero stale writes or outcome repopulation after D-3 wipe.
/// - Memory-only thread content with auto-scheduled per-view 90-second maximum age (Plan §10);
///   unrelated traffic never renews another view; first-page expiry also clears shared `counts`.
/// - Immediate cursor invalidation on first-page refresh and strict snapshot-token + input-cursor binding.
/// - Distinct monotonic poll identity (`activePollID`) preventing cancelled polls from killing replacements
///   or rewinding cursors.
/// - Strictly one decision in flight per approval request, with same-challenge assertion refresh when
///   binding is unchanged.
/// - Monotonic action acknowledgement merge across HTTP responses and event-feed updates.
/// - Persistent, owner-scoped (SHA-256 hashed) pending key-wipe tracking across rebind and restart.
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
    public private(set) var replyOutcomeTarget: MobileWorkThreadTarget?

    @ObservationIgnored private var platform: (any MobileWorkPlatformAPI)?
    @ObservationIgnored private var door: (any MobileWorkDoorAPI)?
    @ObservationIgnored private var keys: (any PhoneApprovalKeyStore)?
    @ObservationIgnored private var assertions: [String: MobileWorkCachedAssertion] = [:]

    @ObservationIgnored private var globalInvalidationEpoch: UInt64 = 0
    @ObservationIgnored private var hostInvalidationEpochs: [NativeID: UInt64] = [:]
    @ObservationIgnored private var inFlightHostCounts: [NativeID: Int] = [:]
    @ObservationIgnored private var activeListsHostID: NativeID?
    @ObservationIgnored private var activeOutcomesHostID: NativeID?

    @ObservationIgnored private var eventPollTask: Task<Void, Never>?
    @ObservationIgnored private var pollIDCounter: UInt64 = 0
    @ObservationIgnored private var activePollID: UInt64 = 0
    @ObservationIgnored private var pollLoopIDCounter: UInt64 = 0
    @ObservationIgnored private var activePollLoopID: UInt64 = 0

    @ObservationIgnored private var detailRevision: UInt64 = 0
    @ObservationIgnored private var listRevisions: [MobileWorkThreadGroup: UInt64] = [:]
    @ObservationIgnored private var listSnapshotTokens: [MobileWorkThreadGroup: UInt64] = [:]
    @ObservationIgnored private var listContentTokens: [MobileWorkThreadGroup: UInt64] = [:]

    @ObservationIgnored private var listExpiryTasks: [MobileWorkThreadGroup: Task<Void, Never>] = [:]
    @ObservationIgnored private var detailExpiryTask: Task<Void, Never>?
    @ObservationIgnored private var countsSourceGroup: MobileWorkThreadGroup?
    @ObservationIgnored private var countsSourceToken: UInt64?
    @ObservationIgnored private var countsVerifiedAtMonotonic: TimeInterval?

    @ObservationIgnored private var actionTokenCounter: UInt64 = 0
    @ObservationIgnored private var inFlightApprovalTokens: [String: UInt64] = [:]
    @ObservationIgnored private var inFlightQuestionTokens: [String: UInt64] = [:]
    @ObservationIgnored private var inFlightReplyToken: UInt64 = 0
    @ObservationIgnored private var activeApprovalPrompts: [String: (token: UInt64, hostID: NativeID, handle: PhoneApprovalCancellationHandle)] = [:]

    @ObservationIgnored private let monotonicNow: @Sendable () -> TimeInterval
    @ObservationIgnored private let wallNow: @Sendable () -> Date
    @ObservationIgnored private let nonceGenerator: @Sendable () -> String
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private let pendingWipeStore: MobileWorkPendingWipeStore

    public init(
        monotonicNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        wallNow: @escaping @Sendable () -> Date = { Date() },
        nonceGenerator: @escaping @Sendable () -> String = {
            var bytes = [UInt8](repeating: 0, count: 18)
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
            return Data(bytes).phoneBase64URL
        },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            guard seconds > 0 else { return }
            let nanoseconds = UInt64((seconds * 1_000_000_000).rounded(.up))
            try await Task.sleep(nanoseconds: nanoseconds)
        },
        pendingWipeStore: MobileWorkPendingWipeStore = MobileWorkPendingWipeStore()
    ) {
        self.monotonicNow = monotonicNow
        self.wallNow = wallNow
        self.nonceGenerator = nonceGenerator
        self.sleep = sleep
        self.pendingWipeStore = pendingWipeStore
    }

    // MARK: - Account Binding, Reset & Privacy Lifecycle

    /// Account discovery is allowed before the user chooses to enroll this phone.
    /// No device identity, Door transport or signing keys are available in this state.
    public func bindForDiscovery(accountID: String, ownerPrincipal: NativeID,
                                 platform: any MobileWorkPlatformAPI) {
        reset()
        self.accountID = accountID
        self.ownerPrincipal = ownerPrincipal
        self.platform = platform
        self.keyWipePending = hasPendingWipeForBoundOwner()
    }

    public func rebind(
        accountID: String,
        ownerPrincipal: NativeID,
        phoneID: NativeID,
        phoneEpoch: Int64 = 1,
        platform: any MobileWorkPlatformAPI,
        door: any MobileWorkDoorAPI,
        keys: any PhoneApprovalKeyStore
    ) {
        bindForDiscovery(accountID: accountID, ownerPrincipal: ownerPrincipal, platform: platform)
        bindPhone(phoneID: phoneID, phoneEpoch: phoneEpoch, door: door, keys: keys)
    }

    /// Upgrade discovery only after this account's live /me has authorized Work.
    public func activateEnrolledPhone(phoneID: NativeID, phoneEpoch: Int64,
                                      door: any MobileWorkDoorAPI, keys: any PhoneApprovalKeyStore) {
        guard capabilities != nil, !isOffline, self.phoneID == nil, !isCurrentOwnerKeyWipePending else { return }
        bindPhone(phoneID: phoneID, phoneEpoch: phoneEpoch, door: door, keys: keys)
    }

    private func bindPhone(phoneID: NativeID, phoneEpoch: Int64,
                           door: any MobileWorkDoorAPI, keys: any PhoneApprovalKeyStore) {
        self.phoneID = phoneID
        self.phoneEpoch = phoneEpoch
        self.door = door
        self.keys = keys
    }

    /// Immediately fences all in-flight operations, cancels live polling & expiry timers,
    /// and clears all memory-only state.
    public func reset() {
        accountGeneration &+= 1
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
        keyWipePending = false
        invalidateAllHostsContent(listState: .idle, detailState: .idle, clearAssertions: true)
    }

    /// Unified D-3 invalidation for ALL hosts: wipes all memory-only thread content, counts,
    /// outcomes (including failed reply text), pending prompts, cancels polling & expiry timers,
    /// and bumps the global invalidation epoch to fence every in-flight operation.
    /// Host list metadata (names, liveness, access state — zero thread content) is retained.
    public func invalidateAllHostsContent(
        listState: MobileWorkListState = .idle,
        detailState: MobileWorkDetailState = .idle,
        clearAssertions: Bool = true
    ) {
        globalInvalidationEpoch &+= 1
        cancelAllApprovalPrompts()
        cancelEventPolling()
        cancelAllExpiryTimers()
        if clearAssertions {
            assertions.removeAll()
        }
        clearListStateAndCounts(listState: listState)
        detailRevision &+= 1
        var clearedDetail = MobileWorkDetailSnapshot()
        clearedDetail.state = detailState
        detail = clearedDetail
        clearAllOutcomes()
        activeListsHostID = nil
        activeOutcomesHostID = nil
    }

    /// Unified D-3 invalidation for a single host: bumps that host's invalidation epoch,
    /// drops its cached assertions, and if any rendered list/detail/outcome belongs to that host,
    /// wipes all sibling lists, counts, detail, outcomes (including failed reply text), pending prompts,
    /// polling, and expiry timers.
    public func invalidateHostContent(
        hostID: NativeID,
        listState: MobileWorkListState = .idle,
        detailState: MobileWorkDetailState = .idle,
        preserveDetailTarget: Bool = false
    ) {
        hostInvalidationEpochs[hostID, default: 0] &+= 1
        cancelApprovalPrompts(for: hostID)
        removeCachedAssertions(for: hostID)

        let ownsLists = selectedHostID == hostID
            || activeListsHostID == hostID
            || groupLists.values.contains(where: { $0.viewKey?.deviceServiceID == hostID })
            || (selectedHostID == nil && activeListsHostID == nil)
        let ownsDetail = detail.hostID == hostID
            || (detail.hostID == nil && selectedHostID == hostID)
        let ownsOutcomes = activeOutcomesHostID == hostID
            || selectedHostID == hostID
            || detail.hostID == hostID
            || activeListsHostID == hostID
            || activeOutcomesHostID == nil

        if ownsLists {
            cancelAllListExpiryTimers()
            clearListStateAndCounts(listState: listState)
            activeListsHostID = nil
        }
        if ownsDetail {
            cancelEventPolling()
            cancelDetailExpiryTimer()
            detailRevision &+= 1
            var clearedDetail = MobileWorkDetailSnapshot()
            if preserveDetailTarget {
                clearedDetail.hostID = detail.hostID ?? hostID
                clearedDetail.threadID = detail.threadID
            }
            clearedDetail.state = detailState
            detail = clearedDetail
        }
        if ownsOutcomes {
            cancelAllApprovalPrompts()
            clearAllOutcomes()
            activeOutcomesHostID = nil
        }
    }

    /// Plan §10 & D-3: on background entry, immediately clear all memory-only thread rows, items,
    /// counts, cursors, and action outcomes (including failed reply text) and fence in-flight work.
    /// Host list metadata (names, liveness, access state — zero thread content) is retained.
    public func handleEnterBackground() {
        invalidateAllHostsContent(listState: .idle, detailState: .idle, clearAssertions: true)
    }

    /// Plan §10 & D-3: when offline, clear all memory-only thread content and action outcomes immediately
    /// (never show cached rows or preserved drafts) and fence in-flight work.
    public func handleConnectivityChanged(isOffline: Bool) {
        self.isOffline = isOffline
        if isOffline {
            // A reconnect must negotiate a new entitlement before restoring any host.
            accountGeneration &+= 1
            capabilities = nil
            hostsRevision = 0
            hosts = []
            hostsLoadFailed = false
            selectedHostID = nil
            invalidateAllHostsContent(listState: .offline, detailState: .offline, clearAssertions: true)
        }
    }

    /// Returns whether `owner` currently has an unresolved persisted key wipe pending.
    public func isKeyWipePending(for owner: String) -> Bool {
        pendingWipeStore.isWipePending(for: owner)
    }

    /// Plan §8.2: wipes phone approval keys on account deletion and checks the Boolean return value.
    /// A `false` return retries once; if still `false`, records an owner-scoped hashed pending wipe
    /// that survives rebind and app restart without blocking other owners.
    @discardableResult
    public func wipeForAccountDeletion(owner: String, vault: any PhoneApprovalKeyVault) -> Bool {
        // Persist the owner-scoped pending-wipe digest BEFORE the first attempt so process
        // termination mid-wipe still leaves recovery state persisted.
        pendingWipeStore.markWipePending(for: owner)
        let affectsBoundOwner = ownerPrincipal == nil
            || ownerPrincipal?.rawValue == owner
            || accountID == owner
        if affectsBoundOwner {
            reset()
            keyWipePending = true
        }
        var wiped = vault.wipe(owner: owner)
        if !wiped { wiped = vault.wipe(owner: owner) }
        if wiped {
            pendingWipeStore.clearWipePending(for: owner)
        }
        if affectsBoundOwner {
            keyWipePending = !wiped
        } else {
            keyWipePending = hasPendingWipeForBoundOwner()
        }
        return wiped
    }

    /// Retries a previously persisted pending key wipe for `owner` without affecting other owners.
    @discardableResult
    public func retryPendingKeyWipe(owner: String, vault: any PhoneApprovalKeyVault) -> Bool {
        guard pendingWipeStore.isWipePending(for: owner) else {
            keyWipePending = hasPendingWipeForBoundOwner()
            return true
        }
        var wiped = vault.wipe(owner: owner)
        if !wiped { wiped = vault.wipe(owner: owner) }
        if wiped {
            pendingWipeStore.clearWipePending(for: owner)
        } else {
            pendingWipeStore.markWipePending(for: owner)
        }
        keyWipePending = hasPendingWipeForBoundOwner()
        return wiped
    }

    /// Enforces the per-view 90-second maximum age (Plan §10) using the monotonic clock.
    /// Also expires `counts` when the first-page response that supplied them expires.
    public func expireStaleViews() {
        let now = monotonicNow()
        let maxAge = MobileWorkContract.phoneViewMaxAgeSeconds
        for group in MobileWorkThreadGroup.allCases {
            if let snapshot = groupLists[group],
               let verified = snapshot.verifiedAtMonotonic,
               now - verified >= maxAge {
                expireGroupContentPreservingLoadingIfNeeded(group)
            }
        }
        if let countsVerified = countsVerifiedAtMonotonic, now - countsVerified >= maxAge {
            clearCounts()
        }
        if let verified = detail.verifiedAtMonotonic, now - verified >= maxAge {
            cancelDetailExpiryTimer()
            cancelEventPolling()
            detailRevision &+= 1
            clearDetailPreservingTarget(state: .refreshing)
        }
    }

    public func closeThread() {
        cancelDetailExpiryTimer()
        cancelEventPolling()
        detailRevision &+= 1
        detail = MobileWorkDetailSnapshot()
        clearReplyOutcome()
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

    public func refreshCapabilities(account: OIDCRestoredAccount? = nil,
                                    onAccessDenied: @MainActor () -> Void = {}) async {
        guard let platform, !isOffline, !Task.isCancelled else { return }
        let gen = accountGeneration
        let gate = makeAccountGate(generation: gen, allowWhileWipePending: true)
        let me = try? await platform.fetchWorkCapabilities(account: account, dispatchGate: gate)
        guard accountGeneration == gen, !Task.isCancelled else { return }
        // The shell's beta flag can come from a previous session. Require the
        // live answer for the bound principal to agree before exposing Work.
        guard let me, me.principal == ownerPrincipal else {
            capabilities = nil
            return
        }
        guard me.betaFeatures,
              MobileWorkCapabilityGate.evaluate(me: me, accountSignedIn: true, space: .personal).isEnabled else {
            capabilities = nil
            // Missing capabilities can mean negotiation is still unavailable.
            // Only an explicit negative answer authorizes destructive cleanup.
            if !me.betaFeatures || (me.capabilities != nil && me.capabilities?.account.workRelay?.entitled != true) {
                onAccessDenied()
            }
            return
        }
        capabilities = me.capabilities
    }

    public func refreshHosts() async {
        guard let platform, let phoneID, !isCurrentOwnerKeyWipePending else { return }
        if isOffline {
            invalidateAllHostsContent(listState: .offline, detailState: .offline, clearAssertions: true)
            return
        }
        let gen = accountGeneration
        let gate = makeAccountGate(generation: gen, allowWhileWipePending: false)
        do {
            let response = try await platform.workPhoneHosts(phoneID: phoneID, dispatchGate: gate)
            guard accountGeneration == gen, !isCurrentOwnerKeyWipePending else { return }
            hostsLoadFailed = false
            hostsRevision = response.revision
            hosts = response.hosts
            // Drop content immediately for any host that went offline/sleeping/restricted/removed.
            let knownIDs = Set(hosts.map(\.deviceServiceId))
            for host in hosts {
                let rowState = hostRowState(for: host)
                if let states = invalidationStates(for: rowState) {
                    invalidateHostContent(
                        hostID: host.deviceServiceId,
                        listState: states.listState,
                        detailState: states.detailState
                    )
                }
            }
            var trackedHostIDs = Set([selectedHostID, activeListsHostID, detail.hostID, activeOutcomesHostID].compactMap { $0 })
            trackedHostIDs.formUnion(inFlightHostCounts.keys)
            for snapshot in groupLists.values {
                if let id = snapshot.viewKey?.deviceServiceID { trackedHostIDs.insert(id) }
            }
            for tracked in trackedHostIDs where !knownIDs.contains(tracked) {
                if selectedHostID == tracked { selectedHostID = nil }
                invalidateHostContent(hostID: tracked, listState: .unavailable, detailState: .withdrawn)
            }
        } catch {
            guard accountGeneration == gen else { return }
            if isCancellationOrBlocked(error) { return }
            hostsLoadFailed = true
            if let refusal = hostWideRefusal(for: error, isReadOperation: true) {
                switch refusal {
                case let .allHosts(listState, detailState),
                     let .singleHost(listState, detailState):
                    invalidateAllHostsContent(listState: listState, detailState: detailState, clearAssertions: true)
                }
            } else if isTransportFailure(error) {
                invalidateAllHostsContent(listState: .offline, detailState: .offline, clearAssertions: true)
            }
        }
    }

    // MARK: - Thread List (Fresh First Page, Retiring Later Pages)

    public func selectHost(_ hostID: NativeID) {
        if selectedHostID != hostID {
            selectedHostID = hostID
            invalidateAllHostsContent(listState: .idle, detailState: .idle, clearAssertions: false)
        }
    }

    /// Always computes first page and counts afresh, immediately invalidating old pagination cursors
    /// and retiring all later pages (Astra R2 P1-2 + Sol R1 P1 #3).
    public func refreshThreadsFirstPage(hostID: NativeID, group: MobileWorkThreadGroup) async {
        guard !isCurrentOwnerKeyWipePending else { return }
        if isOffline {
            invalidateAllHostsContent(listState: .offline, detailState: .offline, clearAssertions: true)
            return
        }
        if let host = hosts.first(where: { $0.deviceServiceId == hostID }),
           let states = invalidationStates(for: hostRowState(for: host)) {
            if let activeHost = activeListsHostID, activeHost != hostID {
                clearListStateAndCounts(listState: .idle)
                activeListsHostID = nil
            }
            invalidateHostContent(hostID: hostID, listState: states.listState, detailState: states.detailState)
            setGroupState(group, state: states.listState, clearRows: true)
            return
        }
        guard let door, let boundAccountID = accountID, let phoneID else { return }
        if let activeHost = activeListsHostID, activeHost != hostID {
            cancelAllListExpiryTimers()
            clearListStateAndCounts(listState: .idle)
            activeListsHostID = nil
        }

        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        activeListsHostID = hostID

        let fence = captureFence(hostID: hostID)
        let listRev = (listRevisions[group] ?? 0) &+ 1
        listRevisions[group] = listRev
        // Immediately invalidate old pagination cursor & snapshot token so any concurrent next-page
        // cannot use the stale cursor or append stale rows after the fresh first page lands.
        let refreshStartToken = (listSnapshotTokens[group] ?? 0) &+ 1
        listSnapshotTokens[group] = refreshStartToken

        // Preserve the existing 90s expiry timer while old rows/counts remain visible during refresh;
        // if already expired at refresh start, clear the stale rows & counts immediately.
        var loadingSnapshot = groupLists[group] ?? MobileWorkGroupListSnapshot()
        let hadPriorContent = loadingSnapshot.verifiedAtMonotonic != nil
        if let verified = loadingSnapshot.verifiedAtMonotonic,
           monotonicNow() - verified >= MobileWorkContract.phoneViewMaxAgeSeconds {
            cancelListExpiryTimer(for: group)
            loadingSnapshot = MobileWorkGroupListSnapshot()
            listContentTokens[group] = (listContentTokens[group] ?? 0) &+ 1
            if countsSourceGroup == group {
                clearCounts()
            }
        }
        loadingSnapshot.state = .loading
        loadingSnapshot.nextCursor = nil
        groupLists[group] = loadingSnapshot

        let gate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            return self.listRevisions[group] == listRev
        }

        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, fence: fence)
            guard isFenceValid(fence), listRevisions[group] == listRev else { return }
            let status = try await door.status(endpoint: session.endpoint, assertion: session.assertion, dispatchGate: gate)
            guard isFenceValid(fence), listRevisions[group] == listRev else { return }
            doorGranted = status.granted
            doorProjectsCount = status.projects
            if status.visibility == .unavailable {
                invalidateHostContent(hostID: hostID, listState: .unavailable, detailState: .unavailable)
                return
            }
            if status.projects == 0 {
                invalidateHostContent(hostID: hostID, listState: .noProjectsShared, detailState: .withdrawn)
                doorGranted = status.granted
                doorProjectsCount = 0
                return
            }
            let page = try await door.threadsFirstPage(
                endpoint: session.endpoint, assertion: session.assertion, group: group, dispatchGate: gate
            )
            guard isFenceValid(fence), listRevisions[group] == listRev else { return }
            let viewKey = MobileWorkViewKey(
                accountID: boundAccountID, phoneID: phoneID,
                deviceServiceID: hostID, enrollmentEpoch: session.claims.mac.epoch,
                grantGen: session.claims.grantGen, view: page.view
            )
            let verifiedAt = monotonicNow()
            let landedSnapshotToken = (listSnapshotTokens[group] ?? 0) &+ 1
            listSnapshotTokens[group] = landedSnapshotToken
            let landedContentToken = (listContentTokens[group] ?? 0) &+ 1
            listContentTokens[group] = landedContentToken

            // Fresh first-page answer updates counts and retires all prior later pages & cursors for this group.
            activeListsHostID = hostID
            counts = page.counts
            countsSourceGroup = group
            countsSourceToken = landedContentToken
            countsVerifiedAtMonotonic = verifiedAt

            var snapshot = MobileWorkGroupListSnapshot()
            snapshot.state = page.threads.isEmpty ? .empty : .live
            snapshot.viewKey = viewKey
            snapshot.verifiedAtMonotonic = verifiedAt
            snapshot.rows = page.threads
            snapshot.nextCursor = page.next
            groupLists[group] = snapshot
            scheduleListExpiry(
                group: group,
                verifiedAt: verifiedAt,
                contentToken: landedContentToken,
                fence: fence
            )
        } catch {
            guard isFenceValid(fence), listRevisions[group] == listRev else { return }
            if isCancellationOrBlocked(error) {
                if var current = groupLists[group], current.state == .loading {
                    if let verified = current.verifiedAtMonotonic {
                        if monotonicNow() - verified >= MobileWorkContract.phoneViewMaxAgeSeconds {
                            expireGroupNow(group)
                        } else {
                            current.state = current.rows.isEmpty ? .empty : .live
                            groupLists[group] = current
                        }
                    } else {
                        current.state = hadPriorContent ? .refreshing : .idle
                        groupLists[group] = current
                    }
                }
                return
            }
            handleListFailure(error, hostID: hostID, group: group)
        }
    }

    public func loadThreadsNextPage(hostID: NativeID, group: MobileWorkThreadGroup) async {
        guard !isCurrentOwnerKeyWipePending, !isOffline, let door,
              let existing = groupLists[group],
              existing.state == .live,
              let cursor = existing.nextCursor,
              let expectedViewKey = existing.viewKey,
              expectedViewKey.deviceServiceID == hostID,
              let expectedSnapshotToken = listSnapshotTokens[group] else { return }
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        let listRev = listRevisions[group] ?? 0
        let gate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            return self.listRevisions[group] == listRev
                && self.listSnapshotTokens[group] == expectedSnapshotToken
                && self.groupLists[group]?.viewKey == expectedViewKey
                && self.groupLists[group]?.nextCursor == cursor
        }
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, fence: fence)
            guard isFenceValid(fence),
                  listRevisions[group] == listRev,
                  listSnapshotTokens[group] == expectedSnapshotToken,
                  groupLists[group]?.nextCursor == cursor else { return }
            let page = try await door.threadsNextPage(
                endpoint: session.endpoint, assertion: session.assertion, group: group, cursor: cursor, dispatchGate: gate
            )
            guard isFenceValid(fence),
                  listRevisions[group] == listRev,
                  listSnapshotTokens[group] == expectedSnapshotToken,
                  var current = groupLists[group],
                  current.viewKey == expectedViewKey,
                  current.nextCursor == cursor else { return }
            guard page.view == expectedViewKey.view else {
                expireGroupNow(group)
                return
            }
            let existingIDs = Set(current.rows.map(\.id))
            current.rows.append(contentsOf: page.threads.filter { !existingIDs.contains($0.id) })
            current.nextCursor = page.next
            // Plan §10: only a first-page answer renews a list view's verifiedAt.
            groupLists[group] = current
        } catch {
            guard isFenceValid(fence),
                  listRevisions[group] == listRev,
                  listSnapshotTokens[group] == expectedSnapshotToken,
                  groupLists[group]?.nextCursor == cursor else { return }
            if isCancellationOrBlocked(error) { return }
            handleListFailure(error, hostID: hostID, group: group)
        }
    }

    // MARK: - Thread Detail, History & Live Events Polling

    public func openThread(hostID: NativeID, threadID: String) async {
        guard !isCurrentOwnerKeyWipePending else { return }
        cancelDetailExpiryTimer()
        cancelEventPolling()
        detailRevision &+= 1
        let rev = detailRevision
        clearReplyOutcome()

        if isOffline {
            invalidateAllHostsContent(listState: .offline, detailState: .offline, clearAssertions: true)
            return
        }
        if let host = hosts.first(where: { $0.deviceServiceId == hostID }),
           let states = invalidationStates(for: hostRowState(for: host)) {
            invalidateHostContent(hostID: hostID, listState: states.listState, detailState: states.detailState)
            return
        }
        guard let door, let boundAccountID = accountID, let phoneID else { return }
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        var loading = MobileWorkDetailSnapshot()
        loading.hostID = hostID
        loading.threadID = threadID
        loading.state = .loading
        detail = loading

        let gate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            return self.detailRevision == rev
        }

        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, fence: fence)
            guard isFenceValid(fence), detailRevision == rev else { return }
            let response = try await door.threadDetail(
                endpoint: session.endpoint, assertion: session.assertion, threadID: threadID, dispatchGate: gate
            )
            guard isFenceValid(fence), detailRevision == rev else { return }
            let viewKey = MobileWorkViewKey(
                accountID: boundAccountID, phoneID: phoneID,
                deviceServiceID: hostID, enrollmentEpoch: session.claims.mac.epoch,
                grantGen: session.claims.grantGen, view: response.view
            )
            let verifiedAt = monotonicNow()
            var loaded = MobileWorkDetailSnapshot()
            loaded.hostID = hostID
            loaded.threadID = threadID
            loaded.state = .live
            loaded.viewKey = viewKey
            loaded.verifiedAtMonotonic = verifiedAt
            loaded.thread = response.thread
            loaded.items = response.items
            loaded.historyCursor = response.history
            loaded.eventsCursor = response.events
            loaded.partial = response.partial
            loaded.lastAppliedSeq = 0
            detail = loaded
            scheduleDetailExpiry(verifiedAt: verifiedAt, detailRevision: rev, fence: fence)
            reconcileItemOutcomes(from: response.items, hostID: hostID)
        } catch {
            guard isFenceValid(fence), detailRevision == rev else { return }
            if isCancellationOrBlocked(error) { return }
            handleDetailFailure(error, hostID: hostID, threadID: threadID)
        }
    }

    public func loadOlderHistory() async {
        guard !isCurrentOwnerKeyWipePending, !isOffline, let door,
              let hostID = detail.hostID, let threadID = detail.threadID,
              let cursor = detail.historyCursor,
              let expectedViewKey = detail.viewKey else { return }
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        let rev = detailRevision
        let gate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            return self.detailRevision == rev
                && self.detail.viewKey == expectedViewKey
                && self.detail.historyCursor == cursor
        }
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, fence: fence)
            guard isFenceValid(fence),
                  detailRevision == rev,
                  detail.viewKey == expectedViewKey,
                  detail.historyCursor == cursor else { return }
            let page = try await door.threadHistory(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, cursor: cursor, dispatchGate: gate
            )
            guard isFenceValid(fence),
                  detailRevision == rev,
                  detail.viewKey == expectedViewKey,
                  detail.historyCursor == cursor else { return }
            guard page.view == expectedViewKey.view else {
                cancelDetailExpiryTimer()
                cancelEventPolling()
                detailRevision &+= 1
                clearDetailPreservingTarget(state: .refreshing)
                return
            }
            let existingIDs = Set(detail.items.map(\.id))
            let prepended = page.items.filter { !existingIDs.contains($0.id) }
            detail.items = prepended + detail.items
            detail.historyCursor = page.history
            reconcileItemOutcomes(from: prepended, hostID: hostID)
        } catch {
            guard isFenceValid(fence),
                  detailRevision == rev,
                  detail.viewKey == expectedViewKey,
                  detail.historyCursor == cursor else { return }
            if isCancellationOrBlocked(error) { return }
            handleDetailFailure(error, hostID: hostID, threadID: threadID)
        }
    }

    /// Executes one bounded long-poll events step, enforcing distinct monotonic poll identity,
    /// cursor equality, sequence monotonicity, & view equality.
    @discardableResult
    public func pollEventsOnce(waitSeconds: Int = MobileWorkContract.eventsWaitMaxSeconds) async -> Bool {
        await pollEventsOnceInternal(waitSeconds: waitSeconds, expectedLoopID: nil)
    }

    private func pollEventsOnceInternal(
        waitSeconds: Int,
        expectedLoopID: UInt64?
    ) async -> Bool {
        guard !isCurrentOwnerKeyWipePending, !isOffline, let door,
              let hostID = detail.hostID, let threadID = detail.threadID,
              let cursor = detail.eventsCursor,
              let expectedViewKey = detail.viewKey else { return false }
        if let expectedLoopID, activePollLoopID != expectedLoopID {
            return false
        }
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        let rev = detailRevision
        pollIDCounter &+= 1
        let pollID = pollIDCounter
        activePollID = pollID

        func isPollCurrent() -> Bool {
            guard activePollID == pollID,
                  isFenceValid(fence),
                  detailRevision == rev,
                  detail.viewKey == expectedViewKey,
                  detail.eventsCursor == cursor else {
                return false
            }
            if let expectedLoopID, activePollLoopID != expectedLoopID {
                return false
            }
            return true
        }

        let gate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            guard self.activePollID == pollID,
                  self.detailRevision == rev,
                  self.detail.viewKey == expectedViewKey,
                  self.detail.eventsCursor == cursor else {
                return false
            }
            if let expectedLoopID, self.activePollLoopID != expectedLoopID {
                return false
            }
            return true
        }

        do {
            let session = try await assertionSession(hostID: hostID, purpose: .read, fence: fence)
            guard isPollCurrent() else { return false }
            let response = try await door.threadEvents(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, after: cursor, waitSeconds: waitSeconds, dispatchGate: gate
            )
            guard isPollCurrent() else { return false }
            switch response {
            case .withdrawn:
                cancelEventPolling()
                cancelDetailExpiryTimer()
                detailRevision &+= 1
                clearDetailPreservingTarget(state: .withdrawn)
                return false
            case .replaced:
                cancelEventPolling()
                cancelDetailExpiryTimer()
                detailRevision &+= 1
                clearDetailPreservingTarget(state: .replaced)
                return false
            case let .events(view, events, nextCursor):
                guard view == expectedViewKey.view else {
                    cancelEventPolling()
                    cancelDetailExpiryTimer()
                    detailRevision &+= 1
                    clearDetailPreservingTarget(state: .refreshing)
                    return false
                }
                // Even an empty events answer renews THIS detail view's verifiedAt & 90s timer (Plan §10).
                let verifiedAt = monotonicNow()
                detail.verifiedAtMonotonic = verifiedAt
                detail.eventsCursor = nextCursor
                scheduleDetailExpiry(verifiedAt: verifiedAt, detailRevision: rev, fence: fence)
                applyMonotonicEvents(events, hostID: hostID)
                return true
            }
        } catch {
            // A cancelled/superseded poll MUST NEVER cancel a replacement poll, clear detail, or rewind cursor.
            guard isPollCurrent() else { return false }
            if isCancellationOrBlocked(error) { return false }
            cancelEventPolling()
            handleDetailFailure(error, hostID: hostID, threadID: threadID)
            return false
        }
    }

    /// Starts bounded long-polling for the currently open thread; automatically cancelled on thread switch,
    /// background, offline, withdrawal, expiry, or account reset.
    public func startEventPolling(waitSeconds: Int = MobileWorkContract.eventsWaitMaxSeconds, maxIterations: Int? = nil) {
        cancelEventPolling()
        guard let hostID = detail.hostID, detail.eventsCursor != nil else { return }
        let fence = captureFence(hostID: hostID)
        let rev = detailRevision
        pollLoopIDCounter &+= 1
        let loopID = pollLoopIDCounter
        activePollLoopID = loopID
        eventPollTask = Task { [weak self] in
            var iteration = 0
            while !Task.isCancelled {
                if let maxIterations, iteration >= maxIterations { break }
                guard let self,
                      self.activePollLoopID == loopID,
                      self.isFenceValid(fence),
                      self.detailRevision == rev else { break }
                let keepGoing = await self.pollEventsOnceInternal(
                    waitSeconds: waitSeconds,
                    expectedLoopID: loopID
                )
                iteration += 1
                if !keepGoing { break }
            }
        }
    }

    public func cancelEventPolling() {
        pollLoopIDCounter &+= 1
        activePollLoopID = pollLoopIDCounter
        pollIDCounter &+= 1
        activePollID = pollIDCounter
        eventPollTask?.cancel()
        eventPollTask = nil
    }

    // MARK: - Signed Actions (Approvals, Questions, Replies)

    /// Approves (`allowOnce`) or denies (`deny`) a pending approval request.
    ///
    /// Enforces:
    /// - Strictly ONE decision in flight per approval `requestID` (never requests a second challenge).
    /// - Byte-exact local SHA-256 verification of `evidence` before allowing `allowOnce`.
    /// - Fresh challenge fetch before signing.
    /// - Approval key (`.userPresence` — Face ID or passcode) for `allowOnce`; identity key for `deny`.
    /// - Cancelled user-presence prompt automatically submits `deny` with `cause: .promptCancelled`
    ///   on the same live challenge using the identity key (Plan §9.6).
    /// - Post-prompt challenge deadline verification + same-binding assertion refresh if `<= 10 s` remain.
    /// - Strict host/generation fencing + monotonic outcome merge.
    public func decideApproval(
        hostID: NativeID,
        threadID: String,
        requestItem: MobileWorkRequestItem,
        decision: MobileWorkDecision,
        userPresenceReason: String
    ) async {
        guard !isCurrentOwnerKeyWipePending, !isOffline, let door, let keys, let ownerPrincipal else { return }
        // Strictly ONE decision in flight per approval requestID.
        guard inFlightApprovalTokens[requestItem.id] == nil else { return }
        if let current = approvalOutcomes[requestItem.id], !current.allowsRetry {
            return
        }

        let token = nextActionToken()
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        let gate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            return self.inFlightApprovalTokens[requestItem.id] == token
        }

        // Verify byte-exact evidence locally before prompting for allow_once.
        let expectedEvidenceSha: String?
        if decision == .allowOnce {
            guard let wireEvidence = requestItem.evidence,
                  let verified = try? MobileWorkApprovalEvidence.decodeAndVerify(wire: wireEvidence) else {
                activeOutcomesHostID = hostID
                mergeApprovalOutcome(.actionRejected(.door(.simple(.evidenceRequired))), for: requestItem.id)
                return
            }
            expectedEvidenceSha = verified.sha256
        } else {
            expectedEvidenceSha = requestItem.evidence?.sha256
        }

        let previousOutcome = approvalOutcomes[requestItem.id]
        inFlightApprovalTokens[requestItem.id] = token
        defer {
            if inFlightApprovalTokens[requestItem.id] == token {
                inFlightApprovalTokens.removeValue(forKey: requestItem.id)
            }
        }

        func restorePreDispatchApprovalOutcome() {
            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            switch approvalOutcomes[requestItem.id] {
            case .confirming, .submitting:
                if let previousOutcome {
                    approvalOutcomes[requestItem.id] = previousOutcome
                } else {
                    approvalOutcomes.removeValue(forKey: requestItem.id)
                }
            default:
                break
            }
        }

        activeOutcomesHostID = hostID
        // Starting a fresh (or explicitly retried) approval transitions to `.confirming`.
        approvalOutcomes[requestItem.id] = .confirming
        let phaseBox = MainActorPhaseBox()
        let mutationGate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            guard self.inFlightApprovalTokens[requestItem.id] == token, !Task.isCancelled else { return false }
            phaseBox.phase = .mutationDispatched
            return true
        }

        do {
            let initialSession = try await assertionSession(hostID: hostID, purpose: .decide, fence: fence)
            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            let challenge = try await door.requestChallenge(
                endpoint: initialSession.endpoint, assertion: initialSession.assertion,
                threadID: threadID, requestID: requestItem.id, dispatchGate: gate
            )
            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            if challenge.evidenceSha256 != expectedEvidenceSha {
                mergeApprovalOutcome(.actionRejected(.door(.simple(.evidenceChanged))), for: requestItem.id)
                return
            }
            let signNowSec = Int64(wallNow().timeIntervalSince1970)
            guard signNowSec < challenge.expiresAt else {
                mergeApprovalOutcome(.actionRejected(.door(.simple(.challengeExpired))), for: requestItem.id)
                return
            }
            let expSec = min(challenge.expiresAt, signNowSec + MobileWorkContract.challengeTTLSeconds)
            let signedRequest: MobileWorkDecisionRequest
            var wasPromptCancelled = false
            let promptCancel = PhoneApprovalCancellationHandle()
            if decision == .allowOnce {
                activeApprovalPrompts[requestItem.id] = (token: token, hostID: hostID, handle: promptCancel)
            }
            defer {
                if activeApprovalPrompts[requestItem.id]?.token == token {
                    activeApprovalPrompts.removeValue(forKey: requestItem.id)
                }
            }
            let asyncKeys: any AsyncCancellablePhoneApprovalKeyStore =
                (keys as? any AsyncCancellablePhoneApprovalKeyStore) ?? LegacyAsyncPhoneKeyStoreAdapter(keys)
            do {
                signedRequest = try await MobileWorkCrypto.signDecisionAsync(
                    owner: ownerPrincipal,
                    mac: initialSession.claims.mac,
                    env: initialSession.claims.env,
                    phone: initialSession.claims.phone,
                    thread: threadID,
                    requestID: requestItem.id,
                    challenge: challenge.challenge,
                    evidenceSha256: challenge.evidenceSha256,
                    decision: decision,
                    cause: .user,
                    iat: signNowSec,
                    exp: expSec,
                    keys: asyncKeys,
                    userPresenceReason: userPresenceReason,
                    cancellation: promptCancel
                )
            } catch PhoneApprovalFailure.cancelled where decision == .allowOnce {
                guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
                // If cancelled by host/store invalidation or task cancellation (not user Cancel),
                // never send a spurious `prompt_cancelled` deny; restore retryable state if still valid.
                if promptCancel.isCancelled || Task.isCancelled {
                    restorePreDispatchApprovalOutcome()
                    return
                }
                let cancelNowSec = Int64(wallNow().timeIntervalSince1970)
                guard cancelNowSec < challenge.expiresAt else {
                    mergeApprovalOutcome(.actionRejected(.door(.simple(.challengeExpired))), for: requestItem.id)
                    return
                }
                let cancelExpSec = min(challenge.expiresAt, cancelNowSec + MobileWorkContract.challengeTTLSeconds)
                // Plan §9.6: user-cancelled system prompt sends `deny` with `cause: "prompt_cancelled"`
                // on the SAME live challenge using the identity key.
                wasPromptCancelled = true
                signedRequest = try await MobileWorkCrypto.signDecisionAsync(
                    owner: ownerPrincipal,
                    mac: initialSession.claims.mac,
                    env: initialSession.claims.env,
                    phone: initialSession.claims.phone,
                    thread: threadID,
                    requestID: requestItem.id,
                    challenge: challenge.challenge,
                    evidenceSha256: challenge.evidenceSha256,
                    decision: .deny,
                    cause: .promptCancelled,
                    iat: cancelNowSec,
                    exp: cancelExpSec,
                    keys: asyncKeys,
                    userPresenceReason: ""
                )
            }

            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            if promptCancel.isCancelled || Task.isCancelled {
                restorePreDispatchApprovalOutcome()
                return
            }
            mergeApprovalOutcome(.submitting, for: requestItem.id)

            // Check the SAME challenge's deadline after user-presence confirmation or cancellation returns.
            let postSignNowSec = Int64(wallNow().timeIntervalSince1970)
            guard postSignNowSec < challenge.expiresAt else {
                mergeApprovalOutcome(.actionRejected(.door(.simple(.challengeExpired))), for: requestItem.id)
                return
            }

            // If cached assertion is near/past expiry (`<= 10 s` remaining) while the 120s challenge
            // is still live, refresh the assertion ONLY if its binding is unchanged.
            var submitSession = initialSession
            if initialSession.expiresAtEpoch - postSignNowSec <= 10 {
                let refreshed = try await assertionSession(
                    hostID: hostID, purpose: .decide, fence: fence, forceRefresh: true
                )
                guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
                let postRefreshNowSec = Int64(wallNow().timeIntervalSince1970)
                guard postRefreshNowSec < challenge.expiresAt else {
                    mergeApprovalOutcome(.actionRejected(.door(.simple(.challengeExpired))), for: requestItem.id)
                    return
                }
                guard Self.assertionBindingMatches(initialSession.claims, refreshed.claims),
                      refreshed.claims.sub == ownerPrincipal else {
                    mergeApprovalOutcome(.actionRejected(.authenticationRefused), for: requestItem.id)
                    return
                }
                submitSession = refreshed
            }

            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            if Task.isCancelled {
                restorePreDispatchApprovalOutcome()
                return
            }
            let response = try await door.submitDecision(
                endpoint: submitSession.endpoint, assertion: submitSession.assertion,
                threadID: threadID, requestID: requestItem.id,
                request: signedRequest, dispatchGate: mutationGate
            )
            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            switch response {
            case let .recorded(recordedDecision, at, _):
                mergeApprovalOutcome(
                    .recordedPending(decision: recordedDecision, at: at, promptCancelled: wasPromptCancelled),
                    for: requestItem.id
                )
            case .unknownCommitted:
                mergeApprovalOutcome(.actionOutcomeUnknown, for: requestItem.id)
            }
        } catch let failure as MobileWorkClientFailure {
            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            if failure == .cancelled {
                if phaseBox.phase == .beforeMutationDispatch {
                    restorePreDispatchApprovalOutcome()
                } else {
                    await reconcileApprovalAfterUncertainCancel(
                        hostID: hostID,
                        threadID: threadID,
                        requestID: requestItem.id,
                        previousOutcome: previousOutcome,
                        fence: fence,
                        token: token
                    )
                }
                return
            }
            if let refusal = hostWideRefusal(for: failure, isReadOperation: false) {
                applyHostWideRefusal(refusal, hostID: hostID)
                return
            }
            switch failure {
            case let .door(.alreadyResolved(resolvedDecision, resolver)):
                // Never credit to this phone unless door explicitly reports `this_phone`.
                mergeApprovalOutcome(
                    resolver == .thisPhone
                        ? .resolvedThisPhone(decision: resolvedDecision)
                        : .resolvedElsewhere(decision: resolvedDecision),
                    for: requestItem.id
                )
            default:
                mergeApprovalOutcome(.actionRejected(failure), for: requestItem.id)
            }
        } catch {
            guard isFenceValid(fence), inFlightApprovalTokens[requestItem.id] == token else { return }
            if isCancellationOrBlocked(error) {
                if phaseBox.phase == .beforeMutationDispatch || error is NativeDispatchBlocked {
                    restorePreDispatchApprovalOutcome()
                } else {
                    await reconcileApprovalAfterUncertainCancel(
                        hostID: hostID,
                        threadID: threadID,
                        requestID: requestItem.id,
                        previousOutcome: previousOutcome,
                        fence: fence,
                        token: token
                    )
                }
                return
            }
            mergeApprovalOutcome(.actionRejected(.transportUnavailable), for: requestItem.id)
        }
    }

    public func submitAnswer(
        hostID: NativeID,
        threadID: String,
        requestItem: MobileWorkRequestItem,
        answers: [String: MobileWorkQuestionAnswerValue],
        keyOrder: [String]? = nil
    ) async {
        guard !isCurrentOwnerKeyWipePending, !isOffline, let door, let keys, let ownerPrincipal else { return }
        guard inFlightQuestionTokens[requestItem.id] == nil else { return }
        if let current = questionOutcomes[requestItem.id], !current.allowsRetry {
            return
        }
        guard requestItem.kind == .question, requestItem.remote.answer, let questions = requestItem.questions else {
            activeOutcomesHostID = hostID
            mergeQuestionOutcome(.actionRejected(.door(.simple(.answerUnsupported))), for: requestItem.id)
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
            activeOutcomesHostID = hostID
            mergeQuestionOutcome(.actionRejected(.door(.simple(.answerUnsupported))), for: requestItem.id)
            return
        } catch {
            activeOutcomesHostID = hostID
            mergeQuestionOutcome(.actionRejected(.door(.simple(.invalidAnswer))), for: requestItem.id)
            return
        }

        let token = nextActionToken()
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        let previousOutcome = questionOutcomes[requestItem.id]
        inFlightQuestionTokens[requestItem.id] = token
        defer {
            if inFlightQuestionTokens[requestItem.id] == token {
                inFlightQuestionTokens.removeValue(forKey: requestItem.id)
            }
        }

        func restorePreDispatchQuestionOutcome() {
            guard isFenceValid(fence), inFlightQuestionTokens[requestItem.id] == token else { return }
            if case .submitting = questionOutcomes[requestItem.id] {
                if let previousOutcome {
                    questionOutcomes[requestItem.id] = previousOutcome
                } else {
                    questionOutcomes.removeValue(forKey: requestItem.id)
                }
            }
        }

        activeOutcomesHostID = hostID
        questionOutcomes[requestItem.id] = .submitting
        let phaseBox = MainActorPhaseBox()
        let mutationGate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            guard self.inFlightQuestionTokens[requestItem.id] == token, !Task.isCancelled else { return false }
            phaseBox.phase = .mutationDispatched
            return true
        }
        do {
            let session = try await assertionSession(hostID: hostID, purpose: .reply, fence: fence)
            guard isFenceValid(fence), inFlightQuestionTokens[requestItem.id] == token else { return }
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
            guard isFenceValid(fence), inFlightQuestionTokens[requestItem.id] == token else { return }
            if Task.isCancelled {
                restorePreDispatchQuestionOutcome()
                return
            }
            let response = try await door.submitAnswer(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, requestID: requestItem.id,
                wireBody: signed.wireBody, dispatchGate: mutationGate
            )
            guard isFenceValid(fence), inFlightQuestionTokens[requestItem.id] == token else { return }
            switch response {
            case let .recorded(at, _):
                mergeQuestionOutcome(.recordedPending(at: at), for: requestItem.id)
            case .unknownCommitted:
                mergeQuestionOutcome(.actionOutcomeUnknown, for: requestItem.id)
            }
        } catch let failure as MobileWorkClientFailure {
            guard isFenceValid(fence), inFlightQuestionTokens[requestItem.id] == token else { return }
            if failure == .cancelled {
                if phaseBox.phase == .beforeMutationDispatch {
                    restorePreDispatchQuestionOutcome()
                } else {
                    await reconcileQuestionAfterUncertainCancel(
                        hostID: hostID,
                        threadID: threadID,
                        requestID: requestItem.id,
                        previousOutcome: previousOutcome,
                        fence: fence,
                        token: token
                    )
                }
                return
            }
            if let refusal = hostWideRefusal(for: failure, isReadOperation: false) {
                applyHostWideRefusal(refusal, hostID: hostID)
                return
            }
            switch failure {
            case let .door(.alreadyResolved(_, resolver)):
                mergeQuestionOutcome(
                    resolver == .thisPhone ? .resolvedThisPhone : .resolvedElsewhere,
                    for: requestItem.id
                )
            default:
                mergeQuestionOutcome(.actionRejected(failure), for: requestItem.id)
            }
        } catch {
            guard isFenceValid(fence), inFlightQuestionTokens[requestItem.id] == token else { return }
            if isCancellationOrBlocked(error) {
                if phaseBox.phase == .beforeMutationDispatch || error is NativeDispatchBlocked {
                    restorePreDispatchQuestionOutcome()
                } else {
                    await reconcileQuestionAfterUncertainCancel(
                        hostID: hostID,
                        threadID: threadID,
                        requestID: requestItem.id,
                        previousOutcome: previousOutcome,
                        fence: fence,
                        token: token
                    )
                }
                return
            }
            mergeQuestionOutcome(.actionRejected(.transportUnavailable), for: requestItem.id)
        }
    }

    /// Sends a non-steering reply (`started` vs `queued`) preserving failed text in `replyOutcome`
    /// while online; D-3 wipes and host-wide refusals immediately clear `replyOutcome` (including
    /// failed text) and fence late completions.
    public func sendReply(
        hostID: NativeID,
        threadID: String,
        text: String,
        messageID: NativeID? = nil
    ) async {
        guard !isCurrentOwnerKeyWipePending, !isOffline, let door, let keys, let ownerPrincipal else {
            return
        }
        let target = MobileWorkThreadTarget(hostID: hostID, threadID: threadID)
        guard !text.isEmpty, text.utf8.count <= MobileWorkContract.replyTextMaxUTF8Bytes else {
            activeOutcomesHostID = hostID
            replyOutcomeTarget = target
            replyOutcome = .failed(.door(.simple(.bodyTooLarge)), preservedText: text)
            return
        }
        beginHostOperation(hostID)
        defer { endHostOperation(hostID) }
        let fence = captureFence(hostID: hostID)
        let replyToken = nextActionToken()
        inFlightReplyToken = replyToken
        let phaseBox = MainActorPhaseBox()
        let mutationGate = makeHostGate(fence) { [weak self] in
            guard let self else { return false }
            guard self.inFlightReplyToken == replyToken, !Task.isCancelled else { return false }
            phaseBox.phase = .mutationDispatched
            return true
        }
        activeOutcomesHostID = hostID
        replyOutcomeTarget = target
        replyOutcome = .sending
        do {
            let msgID = try messageID ?? NativeID(UUID().uuidString.lowercased())
            let session = try await assertionSession(hostID: hostID, purpose: .reply, fence: fence)
            guard isFenceValid(fence), inFlightReplyToken == replyToken else { return }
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
            guard isFenceValid(fence), inFlightReplyToken == replyToken else { return }
            if Task.isCancelled {
                if case .sending = replyOutcome { replyOutcome = .idle; replyOutcomeTarget = nil }
                return
            }
            let response = try await door.sendReply(
                endpoint: session.endpoint, assertion: session.assertion,
                threadID: threadID, request: request, dispatchGate: mutationGate
            )
            guard isFenceValid(fence), inFlightReplyToken == replyToken else { return }
            replyOutcomeTarget = target
            switch response {
            case let .recorded(state, recordedID, at):
                replyOutcome = state == .started
                    ? .started(messageID: recordedID, at: at)
                    : .queued(messageID: recordedID, at: at)
            case .unknownCommitted:
                replyOutcome = .actionOutcomeUnknown
            }
        } catch let failure as MobileWorkClientFailure {
            guard isFenceValid(fence), inFlightReplyToken == replyToken else { return }
            if failure == .cancelled {
                if case .sending = replyOutcome {
                    if phaseBox.phase == .beforeMutationDispatch {
                        replyOutcome = .idle
                        replyOutcomeTarget = nil
                    } else {
                        replyOutcomeTarget = target
                        replyOutcome = .actionOutcomeUnknown
                    }
                }
                return
            }
            if let refusal = hostWideRefusal(for: failure, isReadOperation: false) {
                applyHostWideRefusal(refusal, hostID: hostID)
                return
            }
            replyOutcomeTarget = target
            if case .door(.simple(.purposeDenied)) = failure {
                replyOutcome = .notGranted
            } else {
                replyOutcome = .failed(failure, preservedText: text)
            }
        } catch {
            guard isFenceValid(fence), inFlightReplyToken == replyToken else { return }
            if isCancellationOrBlocked(error) {
                if case .sending = replyOutcome {
                    if phaseBox.phase == .beforeMutationDispatch || error is NativeDispatchBlocked {
                        replyOutcome = .idle
                        replyOutcomeTarget = nil
                    } else {
                        replyOutcomeTarget = target
                        replyOutcome = .actionOutcomeUnknown
                    }
                }
                return
            }
            replyOutcomeTarget = target
            replyOutcome = .failed(.transportUnavailable, preservedText: text)
        }
    }

    // MARK: - Internals

    private var isCurrentOwnerKeyWipePending: Bool {
        keyWipePending || hasPendingWipeForBoundOwner()
    }

    private func hasPendingWipeForBoundOwner() -> Bool {
        if let ownerPrincipal, pendingWipeStore.isWipePending(for: ownerPrincipal.rawValue) {
            return true
        }
        if let accountID, pendingWipeStore.isWipePending(for: accountID) {
            return true
        }
        return false
    }

    private func captureFence(hostID: NativeID) -> MobileWorkHostFence {
        MobileWorkHostFence(
            generation: accountGeneration,
            globalEpoch: globalInvalidationEpoch,
            hostEpoch: hostInvalidationEpochs[hostID, default: 0],
            hostID: hostID
        )
    }

    private func isFenceValid(_ fence: MobileWorkHostFence) -> Bool {
        accountGeneration == fence.generation
            && accountID != nil
            && !isCurrentOwnerKeyWipePending
            && !isOffline
            && globalInvalidationEpoch == fence.globalEpoch
            && hostInvalidationEpochs[fence.hostID, default: 0] == fence.hostEpoch
    }

    private func makeAccountGate(generation: UInt64, allowWhileWipePending: Bool) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            guard self.accountGeneration == generation, self.accountID != nil else { return false }
            if !allowWhileWipePending, self.isCurrentOwnerKeyWipePending { return false }
            return true
        }
    }

    private func makeHostGate(
        _ fence: MobileWorkHostFence,
        extra: (@MainActor @Sendable () -> Bool)? = nil
    ) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            guard self.isFenceValid(fence) else { return false }
            if let extra { return extra() }
            return true
        }
    }

    private func nextActionToken() -> UInt64 {
        actionTokenCounter &+= 1
        return actionTokenCounter
    }

    private func assertionSession(
        hostID: NativeID,
        purpose: MobileWorkPurpose,
        fence: MobileWorkHostFence,
        forceRefresh: Bool = false
    ) async throws -> MobileWorkCachedAssertion {
        let cacheKey = "\(hostID.rawValue):\(purpose.rawValue)"
        let nowSec = Int64(wallNow().timeIntervalSince1970)
        // Reuse cached assertion only while at least 10 s of lifetime remain and refresh is not forced.
        if !forceRefresh, let cached = assertions[cacheKey], cached.expiresAtEpoch - nowSec > 10 {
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
            phoneID: phoneID, request: mintReq, dispatchGate: makeHostGate(fence)
        )
        let claims = try Self.parseUnverifiedClaims(response.assertion)
        let session = MobileWorkCachedAssertion(
            endpoint: response.endpoint,
            assertion: response.assertion,
            claims: claims,
            expiresAtEpoch: response.expiresAt
        )
        if isFenceValid(fence) {
            assertions[cacheKey] = session
        }
        return session
    }

    private static func assertionBindingMatches(
        _ lhs: MobileWorkAssertionClaims,
        _ rhs: MobileWorkAssertionClaims
    ) -> Bool {
        lhs.sub == rhs.sub
            && lhs.mac == rhs.mac
            && lhs.env == rhs.env
            && lhs.phone == rhs.phone
            && lhs.cnf == rhs.cnf
            && lhs.purpose == rhs.purpose
    }

    private func removeCachedAssertions(for hostID: NativeID) {
        for purpose in MobileWorkPurpose.allCases {
            assertions.removeValue(forKey: "\(hostID.rawValue):\(purpose.rawValue)")
        }
    }

    private static func parseUnverifiedClaims(_ jwt: String) throws -> MobileWorkAssertionClaims {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { throw MobileWorkClientFailure.invalidResponse }
        let headerData = try MobileWorkCrypto.decodeBase64URL(parts[0])
        _ = try MobileWorkAssertionHeader.decode(headerData)
        let payloadData = try MobileWorkCrypto.decodeBase64URL(parts[1])
        return try MobileWorkAssertionClaims.decode(payloadData)
    }

    // MARK: - Host Operation & Prompt Lifecycle Helpers

    private func beginHostOperation(_ hostID: NativeID) {
        inFlightHostCounts[hostID, default: 0] += 1
    }

    private func endHostOperation(_ hostID: NativeID) {
        guard let count = inFlightHostCounts[hostID] else { return }
        if count <= 1 {
            inFlightHostCounts.removeValue(forKey: hostID)
        } else {
            inFlightHostCounts[hostID] = count - 1
        }
    }

    private func cancelAllApprovalPrompts() {
        let prompts = activeApprovalPrompts.values
        activeApprovalPrompts.removeAll()
        for entry in prompts {
            entry.handle.cancel()
        }
    }

    private func cancelApprovalPrompts(for hostID: NativeID) {
        let matching = activeApprovalPrompts.filter { $0.value.hostID == hostID }
        for (requestID, entry) in matching {
            activeApprovalPrompts.removeValue(forKey: requestID)
            entry.handle.cancel()
        }
    }

    /// Reconciles an approval request whose mutation submission was cancelled after dispatch may
    /// have occurred. Runs in an uncancelled task fenced to `fence` so it can query authoritative
    /// door state before either restoring a retryable state (`.pending`), adopting a terminal
    /// resolution, or failing closed to `.actionOutcomeUnknown`.
    private func reconcileApprovalAfterUncertainCancel(
        hostID: NativeID,
        threadID: String,
        requestID: String,
        previousOutcome: MobileWorkApprovalOutcome?,
        fence: MobileWorkHostFence,
        token: UInt64
    ) async {
        await Task { @MainActor [weak self] in
            guard let self,
                  self.isFenceValid(fence),
                  self.inFlightApprovalTokens[requestID] == token,
                  self.approvalOutcomes[requestID] == .submitting,
                  let door = self.door else {
                return
            }
            let gate = self.makeHostGate(fence) { [weak self] in
                guard let self else { return false }
                return self.inFlightApprovalTokens[requestID] == token
            }
            do {
                let session = try await self.assertionSession(hostID: hostID, purpose: .read, fence: fence)
                guard self.isFenceValid(fence), self.inFlightApprovalTokens[requestID] == token else { return }
                let response = try await door.threadDetail(
                    endpoint: session.endpoint,
                    assertion: session.assertion,
                    threadID: threadID,
                    dispatchGate: gate
                )
                guard self.isFenceValid(fence),
                      self.inFlightApprovalTokens[requestID] == token,
                      self.approvalOutcomes[requestID] == .submitting else {
                    return
                }
                if let matched = response.items.compactMap({ item -> MobileWorkRequestItem? in
                    if case let .request(req) = item, req.id == requestID { return req }
                    return nil
                }).first {
                    if matched.status == .pending {
                        if let previousOutcome {
                            self.approvalOutcomes[requestID] = previousOutcome
                        } else {
                            self.approvalOutcomes.removeValue(forKey: requestID)
                        }
                    } else {
                        self.reconcileItemOutcomes(from: [.request(matched)], hostID: hostID)
                        if self.approvalOutcomes[requestID] == .submitting {
                            self.mergeApprovalOutcome(.actionOutcomeUnknown, for: requestID)
                        }
                    }
                } else {
                    self.mergeApprovalOutcome(.actionOutcomeUnknown, for: requestID)
                }
            } catch {
                guard self.isFenceValid(fence), self.inFlightApprovalTokens[requestID] == token else { return }
                if !self.isTransportFailure(error),
                   let refusal = self.hostWideRefusal(for: error, isReadOperation: true) {
                    self.applyHostWideRefusal(refusal, hostID: hostID)
                    return
                }
                if self.approvalOutcomes[requestID] == .submitting {
                    self.mergeApprovalOutcome(.actionOutcomeUnknown, for: requestID)
                }
            }
        }.value
    }

    /// Reconciles a question request whose answer submission was cancelled after dispatch may
    /// have occurred against the authoritative door thread detail before allowing a retry.
    private func reconcileQuestionAfterUncertainCancel(
        hostID: NativeID,
        threadID: String,
        requestID: String,
        previousOutcome: MobileWorkQuestionOutcome?,
        fence: MobileWorkHostFence,
        token: UInt64
    ) async {
        await Task { @MainActor [weak self] in
            guard let self,
                  self.isFenceValid(fence),
                  self.inFlightQuestionTokens[requestID] == token,
                  self.questionOutcomes[requestID] == .submitting,
                  let door = self.door else {
                return
            }
            let gate = self.makeHostGate(fence) { [weak self] in
                guard let self else { return false }
                return self.inFlightQuestionTokens[requestID] == token
            }
            do {
                let session = try await self.assertionSession(hostID: hostID, purpose: .read, fence: fence)
                guard self.isFenceValid(fence), self.inFlightQuestionTokens[requestID] == token else { return }
                let response = try await door.threadDetail(
                    endpoint: session.endpoint,
                    assertion: session.assertion,
                    threadID: threadID,
                    dispatchGate: gate
                )
                guard self.isFenceValid(fence),
                      self.inFlightQuestionTokens[requestID] == token,
                      self.questionOutcomes[requestID] == .submitting else {
                    return
                }
                if let matched = response.items.compactMap({ item -> MobileWorkRequestItem? in
                    if case let .request(req) = item, req.id == requestID { return req }
                    return nil
                }).first {
                    if matched.status == .pending {
                        if let previousOutcome {
                            self.questionOutcomes[requestID] = previousOutcome
                        } else {
                            self.questionOutcomes.removeValue(forKey: requestID)
                        }
                    } else {
                        self.reconcileItemOutcomes(from: [.request(matched)], hostID: hostID)
                        if self.questionOutcomes[requestID] == .submitting {
                            self.mergeQuestionOutcome(.actionOutcomeUnknown, for: requestID)
                        }
                    }
                } else {
                    self.mergeQuestionOutcome(.actionOutcomeUnknown, for: requestID)
                }
            } catch {
                guard self.isFenceValid(fence), self.inFlightQuestionTokens[requestID] == token else { return }
                if !self.isTransportFailure(error),
                   let refusal = self.hostWideRefusal(for: error, isReadOperation: true) {
                    self.applyHostWideRefusal(refusal, hostID: hostID)
                    return
                }
                if self.questionOutcomes[requestID] == .submitting {
                    self.mergeQuestionOutcome(.actionOutcomeUnknown, for: requestID)
                }
            }
        }.value
    }

    // MARK: - Expiry Scheduling (Plan §10, 90-second Per-View Auto-Expiry)

    private func scheduleListExpiry(
        group: MobileWorkThreadGroup,
        verifiedAt: TimeInterval,
        contentToken: UInt64,
        fence: MobileWorkHostFence
    ) {
        cancelListExpiryTimer(for: group)
        let delay = max(0, (verifiedAt + MobileWorkContract.phoneViewMaxAgeSeconds) - monotonicNow())
        let sleeper = self.sleep
        listExpiryTasks[group] = Task { [weak self] in
            do {
                try await sleeper(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.expireGroupIfCurrent(group: group, expectedContentToken: contentToken, fence: fence)
        }
    }

    private func scheduleDetailExpiry(
        verifiedAt: TimeInterval,
        detailRevision expectedRevision: UInt64,
        fence: MobileWorkHostFence
    ) {
        cancelDetailExpiryTimer()
        let delay = max(0, (verifiedAt + MobileWorkContract.phoneViewMaxAgeSeconds) - monotonicNow())
        let sleeper = self.sleep
        detailExpiryTask = Task { [weak self] in
            do {
                try await sleeper(delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.expireDetailIfCurrent(
                expectedRevision: expectedRevision,
                expectedVerifiedAt: verifiedAt,
                fence: fence
            )
        }
    }

    private func expireGroupIfCurrent(
        group: MobileWorkThreadGroup,
        expectedContentToken: UInt64,
        fence: MobileWorkHostFence
    ) {
        guard isFenceValid(fence),
              listContentTokens[group] == expectedContentToken,
              groupLists[group]?.verifiedAtMonotonic != nil else {
            return
        }
        listExpiryTasks[group] = nil
        expireGroupContentPreservingLoadingIfNeeded(group)
    }

    /// Expires stale rows & counts at the 90s deadline; if a fresh first-page refresh is currently
    /// in flight (`.loading`), clears the expired rows and counts immediately without aborting the
    /// in-flight fetch so fresh data can still land cleanly.
    private func expireGroupContentPreservingLoadingIfNeeded(_ group: MobileWorkThreadGroup) {
        if groupLists[group]?.state == .loading {
            cancelListExpiryTimer(for: group)
            var cleared = MobileWorkGroupListSnapshot()
            cleared.state = .loading
            groupLists[group] = cleared
            listSnapshotTokens[group] = (listSnapshotTokens[group] ?? 0) &+ 1
            listContentTokens[group] = (listContentTokens[group] ?? 0) &+ 1
            if countsSourceGroup == group {
                clearCounts()
            }
            return
        }
        expireGroupNow(group)
    }

    private func expireGroupNow(_ group: MobileWorkThreadGroup) {
        cancelListExpiryTimer(for: group)
        var cleared = MobileWorkGroupListSnapshot()
        cleared.state = .refreshing
        groupLists[group] = cleared
        listRevisions[group] = (listRevisions[group] ?? 0) &+ 1
        listSnapshotTokens[group] = (listSnapshotTokens[group] ?? 0) &+ 1
        listContentTokens[group] = (listContentTokens[group] ?? 0) &+ 1
        if countsSourceGroup == group {
            clearCounts()
        }
    }

    private func expireDetailIfCurrent(
        expectedRevision: UInt64,
        expectedVerifiedAt: TimeInterval,
        fence: MobileWorkHostFence
    ) {
        guard isFenceValid(fence),
              detailRevision == expectedRevision,
              detail.verifiedAtMonotonic == expectedVerifiedAt else {
            return
        }
        detailExpiryTask = nil
        cancelEventPolling()
        detailRevision &+= 1
        clearDetailPreservingTarget(state: .refreshing)
    }

    private func cancelListExpiryTimer(for group: MobileWorkThreadGroup) {
        listExpiryTasks[group]?.cancel()
        listExpiryTasks.removeValue(forKey: group)
    }

    private func cancelAllListExpiryTimers() {
        for task in listExpiryTasks.values { task.cancel() }
        listExpiryTasks.removeAll()
    }

    private func cancelDetailExpiryTimer() {
        detailExpiryTask?.cancel()
        detailExpiryTask = nil
    }

    private func cancelAllExpiryTimers() {
        cancelAllListExpiryTimers()
        cancelDetailExpiryTimer()
    }

    // MARK: - Event Application & Monotonic Outcome Merge

    private func applyMonotonicEvents(_ events: [MobileWorkEvent], hostID: NativeID) {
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
            reconcileItemOutcomes(from: updatedItems, hostID: hostID)
        }
    }

    private func reconcileItemOutcomes(from items: [MobileWorkItem], hostID: NativeID) {
        for item in items {
            guard case let .request(req) = item else { continue }
            switch req.kind {
            case .approval:
                let incoming: MobileWorkApprovalOutcome?
                switch req.status {
                case .pending:
                    incoming = nil
                case .expired:
                    incoming = .expired
                case .cancelled:
                    incoming = .cancelled
                case .resolved:
                    let decision = req.decision ?? .other
                    if req.resolver == .elsewhere {
                        incoming = .resolvedElsewhere(decision: decision)
                    } else if let delivery = req.delivery {
                        switch delivery {
                        case .delivered:
                            incoming = .delivered(decision: decision)
                        case .failed:
                            incoming = .deliveryFailed(decision: decision)
                        case .unknown:
                            incoming = .deliveryUnknown(decision: decision)
                        case .pending:
                            incoming = req.resolver == .thisPhone ? .resolvedThisPhone(decision: decision) : nil
                        }
                    } else if req.resolver == .thisPhone {
                        incoming = .resolvedThisPhone(decision: decision)
                    } else {
                        incoming = nil
                    }
                }
                if let incoming {
                    activeOutcomesHostID = hostID
                    mergeApprovalOutcome(incoming, for: req.id)
                }
            case .question:
                let incoming: MobileWorkQuestionOutcome?
                switch req.status {
                case .pending:
                    incoming = nil
                case .expired:
                    incoming = .expired
                case .cancelled:
                    incoming = .cancelled
                case .resolved:
                    if req.resolver == .elsewhere {
                        incoming = .resolvedElsewhere
                    } else if let delivery = req.delivery {
                        switch delivery {
                        case .delivered: incoming = .delivered
                        case .failed: incoming = .deliveryFailed
                        case .unknown: incoming = .deliveryUnknown
                        case .pending:
                            incoming = req.resolver == .thisPhone ? .resolvedThisPhone : nil
                        }
                    } else if req.resolver == .thisPhone {
                        incoming = .resolvedThisPhone
                    } else {
                        incoming = nil
                    }
                }
                if let incoming {
                    activeOutcomesHostID = hostID
                    mergeQuestionOutcome(incoming, for: req.id)
                }
            }
        }
    }

    private func mergeApprovalOutcome(_ incoming: MobileWorkApprovalOutcome, for requestID: String) {
        approvalOutcomes[requestID] = MobileWorkApprovalOutcome.merge(approvalOutcomes[requestID], with: incoming)
    }

    private func mergeQuestionOutcome(_ incoming: MobileWorkQuestionOutcome, for requestID: String) {
        questionOutcomes[requestID] = MobileWorkQuestionOutcome.merge(questionOutcomes[requestID], with: incoming)
    }

    // MARK: - State Clearing & Refusal Classification

    private func setGroupState(_ group: MobileWorkThreadGroup, state: MobileWorkListState, clearRows: Bool) {
        var snapshot = groupLists[group] ?? MobileWorkGroupListSnapshot()
        snapshot.state = state
        if clearRows {
            cancelListExpiryTimer(for: group)
            snapshot.rows = []
            snapshot.nextCursor = nil
            snapshot.viewKey = nil
            snapshot.verifiedAtMonotonic = nil
            listSnapshotTokens[group] = (listSnapshotTokens[group] ?? 0) &+ 1
            listContentTokens[group] = (listContentTokens[group] ?? 0) &+ 1
            if countsSourceGroup == group {
                clearCounts()
            }
        }
        groupLists[group] = snapshot
    }

    private func clearCounts() {
        counts = MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0)
        countsSourceGroup = nil
        countsSourceToken = nil
        countsVerifiedAtMonotonic = nil
    }

    private func clearListStateAndCounts(listState: MobileWorkListState) {
        clearCounts()
        doorGranted = MobileWorkDoorGranted(reply: false, decide: false)
        doorProjectsCount = 0
        for group in MobileWorkThreadGroup.allCases {
            var cleared = MobileWorkGroupListSnapshot()
            cleared.state = listState
            groupLists[group] = cleared
            listRevisions[group] = (listRevisions[group] ?? 0) &+ 1
            listSnapshotTokens[group] = (listSnapshotTokens[group] ?? 0) &+ 1
            listContentTokens[group] = (listContentTokens[group] ?? 0) &+ 1
        }
    }

    private func clearReplyOutcome() {
        inFlightReplyToken = nextActionToken()
        replyOutcome = .idle
        replyOutcomeTarget = nil
    }

    private func clearAllOutcomes() {
        approvalOutcomes.removeAll()
        questionOutcomes.removeAll()
        clearReplyOutcome()
        inFlightApprovalTokens.removeAll()
        inFlightQuestionTokens.removeAll()
    }

    private func clearDetailPreservingTarget(state: MobileWorkDetailState) {
        let hostID = detail.hostID
        let threadID = detail.threadID
        var next = MobileWorkDetailSnapshot()
        next.hostID = hostID
        next.threadID = threadID
        next.state = state
        detail = next
        clearReplyOutcome()
    }

    private func invalidationStates(
        for rowState: MobileWorkHostRowState
    ) -> (listState: MobileWorkListState, detailState: MobileWorkDetailState)? {
        switch rowState {
        case .ready:
            return nil
        case .offline:
            return (.offline, .offline)
        case .sleeping:
            return (.asleep, .offline)
        case .restricted, .needsSetupOnMac:
            return (.denied, .denied)
        case .needsWorkUpdate:
            return (.updateRequired, .unavailable)
        case .workNotSetUp, .unavailable, .removed:
            return (.unavailable, .unavailable)
        }
    }

    private func hostWideRefusal(
        for error: Error,
        isReadOperation: Bool
    ) -> MobileWorkHostWideRefusal? {
        if let clientFailure = error as? MobileWorkClientFailure {
            switch clientFailure {
            case .authenticationRefused:
                return .allHosts(listState: .denied, detailState: .denied)
            case let .platform(platformError):
                switch platformError.error {
                case .phoneRevoked, .phoneUnknown, .capabilityOff:
                    return .allHosts(listState: .denied, detailState: .denied)
                case .notPaired, .hostRevoked, .hostRestricted:
                    return .singleHost(listState: .denied, detailState: .denied)
                case .contractUnsupported:
                    return .singleHost(listState: .updateRequired, detailState: .unavailable)
                case .hostUnavailable, .unavailable, .hostUnknown:
                    return .singleHost(listState: .unavailable, detailState: .unavailable)
                case .badSignature, .rateLimited:
                    return nil
                }
            case let .door(doorError):
                switch doorError {
                case .simple(.grantRevoked):
                    return .singleHost(listState: .denied, detailState: .denied)
                case .simple(.purposeDenied) where isReadOperation:
                    return .singleHost(listState: .denied, detailState: .denied)
                case .simple(.visibilityUnavailable), .simple(.unavailable):
                    return .singleHost(listState: .unavailable, detailState: .unavailable)
                case .simple(.contractUnsupported):
                    return .singleHost(listState: .updateRequired, detailState: .unavailable)
                default:
                    return nil
                }
            case .transportUnavailable:
                return isReadOperation ? .singleHost(listState: .offline, detailState: .offline) : nil
            default:
                return nil
            }
        }
        if isReadOperation, isTransportFailure(error) {
            return .singleHost(listState: .offline, detailState: .offline)
        }
        return nil
    }

    private func applyHostWideRefusal(
        _ refusal: MobileWorkHostWideRefusal,
        hostID: NativeID,
        preserveDetailTarget: Bool = false
    ) {
        switch refusal {
        case let .allHosts(listState, detailState):
            invalidateAllHostsContent(listState: listState, detailState: detailState, clearAssertions: true)
        case let .singleHost(listState, detailState):
            invalidateHostContent(
                hostID: hostID,
                listState: listState,
                detailState: detailState,
                preserveDetailTarget: preserveDetailTarget
            )
        }
    }

    private func handleListFailure(_ error: Error, hostID: NativeID, group: MobileWorkThreadGroup) {
        if let refusal = hostWideRefusal(for: error, isReadOperation: true) {
            applyHostWideRefusal(refusal, hostID: hostID)
            return
        }
        switch error as? MobileWorkClientFailure {
        case .door(.simple(.viewChanged)), .door(.simple(.cursorStale)):
            expireGroupNow(group)
        default:
            invalidateHostContent(
                hostID: hostID,
                listState: isTransportFailure(error) ? .offline : .unavailable,
                detailState: isTransportFailure(error) ? .offline : .unavailable
            )
        }
    }

    private func handleDetailFailure(_ error: Error, hostID: NativeID, threadID: String) {
        if let refusal = hostWideRefusal(for: error, isReadOperation: true) {
            applyHostWideRefusal(refusal, hostID: hostID, preserveDetailTarget: true)
            return
        }
        cancelDetailExpiryTimer()
        cancelEventPolling()
        detailRevision &+= 1
        var next = MobileWorkDetailSnapshot()
        next.hostID = hostID
        next.threadID = threadID
        switch error as? MobileWorkClientFailure {
        case .door(.simple(.notAvailable)):
            next.state = .withdrawn
        case .door(.simple(.viewChanged)), .door(.simple(.cursorStale)):
            next.state = .refreshing
        default:
            invalidateHostContent(
                hostID: hostID,
                listState: isTransportFailure(error) ? .offline : .unavailable,
                detailState: isTransportFailure(error) ? .offline : .unavailable,
                preserveDetailTarget: true
            )
            return
        }
        detail = next
        clearReplyOutcome()
    }

    private func isCancellationOrBlocked(_ error: Error) -> Bool {
        if error is CancellationError || error is NativeDispatchBlocked { return true }
        if let client = error as? MobileWorkClientFailure, client == .cancelled { return true }
        return false
    }

    private func isTransportFailure(_ error: Error) -> Bool {
        if let client = error as? MobileWorkClientFailure, client == .transportUnavailable { return true }
        if let domain = error as? NativeDomainClientFailure, domain == .transportUnavailable { return true }
        return error is URLError
    }
}
