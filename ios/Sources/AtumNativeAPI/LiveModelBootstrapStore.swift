import AtumChat
import Foundation
import Observation
import os

// MARK: - Consolidated Bootstrap Seam

/// Single-agent slice of a consolidated `GET /api/matrix/v1/agents/model-bootstrap` payload.
public struct AgentModelBootstrapRecord: Equatable, Sendable {
    public let agentPrincipal: NativeID
    public let offer: PhoneModelPickerReadResult<ManagedModelSnapshot>?
    public let destination: PhoneModelPickerReadResult<ManagedModelDestinationSnapshot>?
    public let workSelection: WorkModelSelectionSnapshot?
    public let workSelectionState: PhoneModelPickerReadState
    public let planEligibility: WorkPlanEligibilitySnapshot?
    public let planEligibilityState: PhoneModelPickerReadState
    public let planMachines: [AccountPlan: [WorkPlanMachine]]
    public let planMachineStates: [AccountPlan: PhoneModelPickerReadState]
    public let rankedMachineIDs: [AccountPlan: [NativeID]]
    public let homePlacementSummary: AgentHomePlacementSummary?
    public let revision: Int64?

    public init(agentPrincipal: NativeID,
                offer: PhoneModelPickerReadResult<ManagedModelSnapshot>? = nil,
                destination: PhoneModelPickerReadResult<ManagedModelDestinationSnapshot>? = nil,
                workSelection: WorkModelSelectionSnapshot? = nil,
                workSelectionState: PhoneModelPickerReadState = .unavailable,
                planEligibility: WorkPlanEligibilitySnapshot? = nil,
                planEligibilityState: PhoneModelPickerReadState = .unavailable,
                planMachines: [AccountPlan: [WorkPlanMachine]] = [:],
                planMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:],
                rankedMachineIDs: [AccountPlan: [NativeID]] = [:],
                homePlacementSummary: AgentHomePlacementSummary? = nil,
                revision: Int64? = nil) {
        self.agentPrincipal = agentPrincipal
        self.offer = offer
        self.destination = destination
        self.workSelection = workSelection
        self.workSelectionState = workSelectionState
        self.planEligibility = planEligibility
        self.planEligibilityState = planEligibilityState
        self.planMachines = planMachines
        self.planMachineStates = planMachineStates
        self.rankedMachineIDs = rankedMachineIDs
        self.homePlacementSummary = homePlacementSummary
        self.revision = revision
    }
}

/// Consolidated batch payload returned by `GET /api/matrix/v1/agents/model-bootstrap`.
public struct ModelBootstrapBatchResponse: Equatable, Sendable {
    public let agents: [AgentModelBootstrapRecord]
    public let account: PhoneSubscriptionAccount?
    public let planMachines: [AccountPlan: [WorkPlanMachine]]
    public let planMachineStates: [AccountPlan: PhoneModelPickerReadState]
    public let snapshotRevision: Int64?
    public let etag: String?

    public init(agents: [AgentModelBootstrapRecord],
                account: PhoneSubscriptionAccount? = nil,
                planMachines: [AccountPlan: [WorkPlanMachine]] = [:],
                planMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:],
                snapshotRevision: Int64? = nil,
                etag: String? = nil) {
        self.agents = agents
        self.account = account
        self.planMachines = planMachines
        self.planMachineStates = planMachineStates
        self.snapshotRevision = snapshotRevision
        self.etag = etag
    }
}

/// Outcome of the consolidated `GET /api/matrix/v1/agents/model-bootstrap` call.
/// Returning `.unsupported` (HTTP 404/501) is treated as a transient failure that
/// preserves verified cached state read-only and retries under `RetryPolicy`.
public enum ModelBootstrapFetchOutcome: Equatable, Sendable {
    case batch(ModelBootstrapBatchResponse)
    case notModified
    case unsupported
}

/// Transport seam behind `LiveModelBootstrapStore`.
///
/// Consolidated `GET /api/matrix/v1/agents/model-bootstrap` (`fetchBootstrap`) is the
/// sole reader for model, destination, Work, and account bootstrap state.
public struct ModelBootstrapTransport: Sendable {
    public typealias WriteWorkSelection = @MainActor @Sendable (NativeID, WorkModelSelection, Int64,
                                                                 NativeDispatchGate) async throws
        -> WorkModelSelectionWriteResult
    public typealias FetchBootstrap = @MainActor @Sendable (_ principals: [NativeID],
                                                            _ includeAccount: Bool,
                                                            _ sinceRevision: Int64?,
                                                            _ etag: String?,
                                                            _ isCurrent: NativeDispatchGate) async throws
        -> ModelBootstrapFetchOutcome

    public let fetchBootstrap: FetchBootstrap
    public let writeWorkSelection: WriteWorkSelection

    public init(fetchBootstrap: @escaping FetchBootstrap,
                writeWorkSelection: @escaping WriteWorkSelection = { _, _, _, _ in .conflict }) {
        self.fetchBootstrap = fetchBootstrap
        self.writeWorkSelection = writeWorkSelection
    }
}

// MARK: - Shared Account-Scoped LiveModelBootstrapStore

/// Single shared, account-scoped model bootstrap store shared across
/// `ComposerModelChip`, `PhoneConversationModelPicker`, `PhoneModelDestinationsPicker`,
/// `AssistantCard`, and `LiveAssistantProjections`.
///
/// Guarantees:
/// - Sole-reader consolidated `GET /api/matrix/v1/agents/model-bootstrap` with full overall
///   deadline budget and RFC 9110 ETag `304 Not Modified` caching.
/// - Short TTL caching (default 30 s) + in-flight request coalescing per agent and account.
/// - Immediate invalidation and cancellation of pre-write in-flight reads on writes & consent changes.
/// - Preserves last verified snapshots read-only on transient refresh failures with bounded silent retry
///   (never flashing error over a valid cached/active model).
/// - Strict generation + live AI consent fencing on all async completions and durable cache writes.
/// - Clean reset and departing-account durable cache purge on sign-out or account switch.
@available(macOS 14.0, *)
@MainActor @Observable
public final class LiveModelBootstrapStore {
    /// Bounded exponential-backoff + jitter policy for silent background recovery
    /// after transient read failures (`REQ-MOBILE-RELAY-10X-FULL-01`).
    public struct RetryPolicy: Equatable, Sendable {
        public let maxAttempts: Int
        public let baseDelay: Duration
        public let maxDelay: Duration
        public let jitterFactor: Double

        public init(maxAttempts: Int,
                    baseDelay: Duration,
                    maxDelay: Duration,
                    jitterFactor: Double = 0.25) {
            self.maxAttempts = max(0, maxAttempts)
            self.baseDelay = max(.zero, baseDelay)
            self.maxDelay = max(self.baseDelay, maxDelay)
            self.jitterFactor = min(1, max(0, jitterFactor))
        }

        public static let `default` = RetryPolicy(
            maxAttempts: 3,
            baseDelay: .milliseconds(750),
            maxDelay: .seconds(6),
            jitterFactor: 0.25
        )

        public static let disabled = RetryPolicy(
            maxAttempts: 0,
            baseDelay: .zero,
            maxDelay: .zero,
            jitterFactor: 0
        )

        /// Computes the backoff delay for a 1-based retry attempt with bounded jitter.
        public func delay(forAttempt attempt: Int, randomUnit: Double) -> Duration {
            let clampedAttempt = max(1, attempt)
            let baseSeconds = Self.seconds(of: baseDelay)
            let maxSeconds = Self.seconds(of: maxDelay)
            guard baseSeconds > 0, maxSeconds > 0 else { return .zero }
            let exponent = min(clampedAttempt - 1, 20)
            let raw = min(maxSeconds, baseSeconds * pow(2.0, Double(exponent)))
            let unit = min(1.0, max(0.0, randomUnit))
            let jitterScale = 1.0 + (2.0 * unit - 1.0) * jitterFactor
            let finalSeconds = max(0.0, min(maxSeconds, raw * jitterScale))
            return .milliseconds(Int64((finalSeconds * 1_000.0).rounded()))
        }

        private static func seconds(of duration: Duration) -> Double {
            let parts = duration.components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
    }

    public struct AgentEntry: Equatable, Sendable {
        public enum Domain: Hashable, Sendable {
            case offer
            case destination
            case workSelection
            case planEligibility
            case planMachines(AccountPlan)
        }

        public fileprivate(set) var offer: ManagedModelSnapshot?
        public fileprivate(set) var offerState: PhoneModelPickerReadState = .unavailable
        public fileprivate(set) var destination: ManagedModelDestinationSnapshot?
        public fileprivate(set) var destinationState: PhoneModelPickerReadState = .unavailable
        public fileprivate(set) var workSelection: WorkModelSelectionSnapshot?
        public fileprivate(set) var workSelectionState: PhoneModelPickerReadState = .unavailable
        public fileprivate(set) var planEligibility: WorkPlanEligibilitySnapshot?
        public fileprivate(set) var planEligibilityState: PhoneModelPickerReadState = .unavailable
        public fileprivate(set) var planMachines: [AccountPlan: [WorkPlanMachine]] = [:]
        public fileprivate(set) var planMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]
        public fileprivate(set) var homePlacementSummary: AgentHomePlacementSummary?
        /// Domains whose most recent refresh failed transiently (either while
        /// preserving verified cached data or on a cold start).
        public fileprivate(set) var degradedDomains: Set<Domain> = []
        public fileprivate(set) var loadedAt: ContinuousClock.Instant?
        public fileprivate(set) var epoch: UInt64 = 0
        /// True while `LiveModelBootstrapStore` is running a bounded silent
        /// backoff retry loop for this agent. Stored on `AgentEntry` alongside
        /// `retryRevision` so `@Observable` and SwiftUI `.onChange(of: entry)`
        /// are always notified when retries start, cancel, or exhaust — even
        /// across repeated identical failures.
        public fileprivate(set) var isRetrying: Bool = false
        /// Monotonic revision bumped whenever silent retry state transitions
        /// (start, cancel, or exhaustion).
        public fileprivate(set) var retryRevision: UInt64 = 0

        public init() {}

        /// True when this entry has usable renderable model-picker content
        /// (a cloud offer or destination, an active listed Work selection, or at
        /// least one selectable listed Work model). A `nil` Work selection with
        /// empty/unselectable eligibility is NOT renderable content on its own.
        public var hasRenderableModelContent: Bool {
            if offer != nil || destination != nil { return true }
            if let saved = workSelection?.selection,
               SubscriptionModelListing.isListed(saved.model, plan: saved.plan) {
                return true
            }
            if let eligibility = planEligibility {
                for planRow in eligibility.plans where planRow.status == .selectable {
                    guard let plan = AccountPlan(rawValue: planRow.plan) else { continue }
                    if planRow.models.contains(where: { SubscriptionModelListing.isListed($0.id, plan: plan) }) {
                        return true
                    }
                }
            }
            return false
        }

        public var hasVerifiedModelData: Bool {
            hasRenderableModelContent
        }

        public var isOfferAuthoritativeForWrite: Bool {
            offerState == .ready && offer != nil && !degradedDomains.contains(.offer)
        }

        public var isDestinationAuthoritativeForWrite: Bool {
            destinationState == .ready && destination != nil && !degradedDomains.contains(.destination)
        }

        /// Fresh, non-degraded 1.1 offer snapshot eligible to authorize Atum
        /// writes and cloud eligibility; `nil` whenever `offer` is stale,
        /// degraded, loading, or failed (even while `offer` remains populated
        /// for read-only SWR display).
        public var authoritativeOffer: ManagedModelSnapshot? {
            isOfferAuthoritativeForWrite ? offer : nil
        }

        /// Cloud-eligible Atum aliases backed by fresh, non-degraded offer AND
        /// destination authority. Empty whenever either domain lacks fresh
        /// write authority so cached offer rows stay visible read-only without
        /// enabling Atum saves.
        public var authoritativeCloudEligibleAliases: Set<String> {
            guard isDestinationAuthoritativeForWrite, let offer = authoritativeOffer else { return [] }
            return Set(offer.models.lazy.filter { $0.eligibility == .ready }.map(\.alias))
        }

        /// Whether an offer-backed Atum conversation write may proceed against
        /// this entry: requires both fresh destination authority (or confirmed
        /// `.unavailable` with no retained destination) AND fresh offer
        /// authority (or confirmed `.unavailable` with no retained offer).
        public var isAtumWritable: Bool {
            let destinationOK = isDestinationAuthoritativeForWrite
                || (destinationState == .unavailable && destination == nil && !degradedDomains.contains(.destination))
            let offerOK = isOfferAuthoritativeForWrite
                || (offerState == .unavailable && offer == nil && !degradedDomains.contains(.offer))
            return destinationOK && offerOK
        }

        /// Resolves the card destination picker's read state from this entry:
        /// - When `allowSilentRetryLoading` is `true` (initial/passive load)
        ///   and there are zero renderable rows while a bounded silent retry is
        ///   active, stays `.loading` until retries heal or exhaust.
        /// - When `allowSilentRetryLoading` is `false` (explicit forced Retry
        ///   failed with zero rows), settles directly to `.failed` rather than
        ///   leaving a spinner up during background retries.
        public func cardDestinationReadState(hasRenderableContent: Bool,
                                             allowSilentRetryLoading: Bool) -> PhoneModelPickerReadState {
            if !hasRenderableContent, allowSilentRetryLoading, isRetrying {
                return .loading
            }
            if degradedDomains.contains(.destination) || destinationState == .failed {
                return .failed
            }
            if !hasRenderableContent, hasAnyFailure {
                return .failed
            }
            if !hasRenderableContent, !allowSilentRetryLoading, destinationState == .loading, isRetrying {
                return .failed
            }
            return destinationState
        }

        public var isWorkSelectionAuthoritativeForWrite: Bool {
            workSelectionState == .ready && workSelection != nil && !degradedDomains.contains(.workSelection)
        }

        public var isPlanEligibilityAuthoritativeForWrite: Bool {
            planEligibilityState == .ready && planEligibility != nil && !degradedDomains.contains(.planEligibility)
        }

        public func isPlanMachinesAuthoritativeForWrite(_ plan: AccountPlan) -> Bool {
            planMachineStates[plan] == .ready && planMachines[plan] != nil
                && !degradedDomains.contains(.planMachines(plan))
        }

        public var isStale: Bool {
            !degradedDomains.isEmpty
                || (offer != nil && offerState == .failed)
                || (destination != nil && destinationState == .failed)
                || (workSelection != nil && workSelectionState == .failed)
                || (planEligibility != nil && planEligibilityState == .failed)
                || planMachineStates.values.contains(.failed)
        }

        public var hasAnyFailure: Bool {
            offerState == .failed
                || destinationState == .failed
                || workSelectionState == .failed
                || planEligibilityState == .failed
                || planMachineStates.values.contains(.failed)
        }

        public var needsRevalidation: Bool {
            hasAnyFailure || !degradedDomains.isEmpty
        }

        public var isSettled: Bool {
            destinationState != .loading && workSelectionState != .loading && planEligibilityState != .loading
                && (destinationState != .unavailable || workSelectionState != .unavailable || offerState != .unavailable)
        }

        var degradedMachinePlans: Set<AccountPlan> {
            Set(degradedDomains.compactMap { domain in
                if case let .planMachines(plan) = domain { return plan }
                return nil
            })
        }

        mutating func applyOfferResult(_ result: PhoneModelPickerReadResult<ManagedModelSnapshot>,
                                       force: Bool) {
            Self.applySnapshotResult(result, current: &offer, state: &offerState, domain: .offer,
                                     degraded: &degradedDomains, revision: \.revision, force: force)
        }

        mutating func applyDestinationResult(_ result: PhoneModelPickerReadResult<ManagedModelDestinationSnapshot>,
                                             force: Bool) {
            Self.applySnapshotResult(result, current: &destination, state: &destinationState, domain: .destination,
                                     degraded: &degradedDomains, revision: \.revision, force: force)
        }

        private static func applySnapshotResult<Snapshot>(
            _ result: PhoneModelPickerReadResult<Snapshot>,
            current: inout Snapshot?,
            state: inout PhoneModelPickerReadState,
            domain: Domain,
            degraded: inout Set<Domain>,
            revision: (Snapshot) -> Int64,
            force: Bool
        ) {
            switch result {
            case let .value(value):
                if revision(value) >= (current.map(revision) ?? .min) {
                    current = value
                    state = .ready
                    degraded.remove(domain)
                }
            case .unavailable:
                // Never clear degradation while retaining a cached snapshot:
                // stale offers/destinations stay read-only until a fresh `.value` replaces them.
                if current == nil {
                    degraded.remove(domain)
                    state = .unavailable
                } else {
                    degraded.insert(domain)
                }
            case .failed:
                degraded.insert(domain)
                state = (!force && current != nil) ? .ready : .failed
            }
        }

        public func isFresh(at now: ContinuousClock.Instant, ttl: Duration) -> Bool {
            guard let loadedAt, !needsRevalidation else { return false }
            return loadedAt.duration(to: now) < ttl
        }
    }

    public private(set) var accountID: String?
    public let accountState = PhoneModelPickerAccount()
    public private(set) var entries: [NativeID: AgentEntry] = [:]
    public private(set) var accountPlanMachines: [AccountPlan: [WorkPlanMachine]] = [:]
    public private(set) var accountPlanMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]
    /// Agents currently running a bounded silent backoff retry loop.
    public private(set) var retryingAgents: Set<NativeID> = []
    public private(set) var degradedAccountPlans: Set<AccountPlan> = []
    public var isOffline: Bool = false
    public private(set) var isPairingReadInFlight: Bool = false

    @ObservationIgnored public let ttl: Duration
    @ObservationIgnored public let accountWarmTTL: Duration
    @ObservationIgnored public let durableCache: AgentModelBootstrapCache
    @ObservationIgnored public let retryPolicy: RetryPolicy
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private let randomUnit: @Sendable () -> Double
    @ObservationIgnored private var transport: ModelBootstrapTransport?
    @ObservationIgnored private var lastBoundAccountID: String?
    @ObservationIgnored private var scopeGeneration: UInt64 = 0
    @ObservationIgnored private var workGeneration: UInt64 = 0
    @ObservationIgnored private var isScopeCurrent: NativeDispatchGate = { false }
    @ObservationIgnored private var allowsWorkReads: @MainActor () -> Bool = { true }
    @ObservationIgnored private var onWorkSelectionSaved: (@MainActor (NativeID, WorkModelSelectionSnapshot, @escaping NativeDispatchGate) -> Void)?
    @ObservationIgnored private var accountLoadedAt: ContinuousClock.Instant?
    @ObservationIgnored private var planMachinesLoadedAt: [AccountPlan: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var bootstrapValidators: [BootstrapScopeKey: BootstrapCacheValidator] = [:]
    @ObservationIgnored private var accountEpoch: UInt64 = 0
    private struct TrackedTask<Output: Sendable> {
        let id: UUID
        let task: Task<Output, Never>
    }

    @ObservationIgnored private var workPickers: [NativeID: PhoneModelPickerWorkSelection] = [:]
    @ObservationIgnored private var inFlightAgentTasks: [NativeID: TrackedTask<AgentEntry>] = [:]
    @ObservationIgnored private var inFlightAccountTask: TrackedTask<Void>?
    @ObservationIgnored private var inFlightConsolidatedAccountReads: Set<UUID> = []
    @ObservationIgnored private var agentRetryTasks: [NativeID: TrackedTask<Void>] = [:]
    @ObservationIgnored private var accountRetryTask: TrackedTask<Void>?
    /// Active room/presentation lease tokens per agent. Once an agent has opted
    /// into lease ownership via `acquireRetryInterest`, releasing its last lease
    /// cancels any pending retry immediately and prevents late-finishing reads
    /// from scheduling orphaned retries after teardown.
    @ObservationIgnored private var retryInterests: [NativeID: Set<UUID>] = [:]
    @ObservationIgnored private var trackedRetryAgents: Set<NativeID> = []
    @ObservationIgnored private let retryTaskBag = OSAllocatedUnfairLock(initialState: [UUID: Task<Void, Never>]())

    public init(ttl: Duration = .seconds(30),
                accountWarmTTL: Duration? = nil,
                durableCache: AgentModelBootstrapCache = .shared,
                now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock().now },
                retryPolicy: RetryPolicy = .default,
                sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                randomUnit: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.ttl = ttl
        self.accountWarmTTL = max(.zero, accountWarmTTL ?? ttl)
        self.durableCache = durableCache
        self.now = now
        self.retryPolicy = retryPolicy
        self.sleep = sleep
        self.randomUnit = randomUnit
    }

    deinit {
        let tasks = retryTaskBag.withLock { bag -> [Task<Void, Never>] in
            let all = Array(bag.values)
            bag.removeAll()
            return all
        }
        for task in tasks { task.cancel() }
    }

    /// Binds this store to a signed-in account session and transport.
    /// Any previous account's in-memory state, in-flight tasks, Work pickers, and
    /// (when switching accounts) departing durable cache are retired immediately.
    public func bind(accountID: String,
                     transport: ModelBootstrapTransport,
                     allowsWorkReads: @escaping @MainActor () -> Bool = { true },
                     onWorkSelectionSaved: (@MainActor (NativeID, WorkModelSelectionSnapshot, @escaping NativeDispatchGate) -> Void)? = nil,
                     isCurrent: @escaping NativeDispatchGate) {
        let departingAccountID = self.accountID ?? self.lastBoundAccountID
        let switchedAccount = departingAccountID != nil && departingAccountID != accountID
        resetInMemory(resetStartupReads: switchedAccount)
        if switchedAccount, let departingAccountID {
            durableCache.clear(accountID: departingAccountID)
        }
        self.accountID = accountID
        self.lastBoundAccountID = accountID
        self.transport = transport
        self.allowsWorkReads = allowsWorkReads
        self.onWorkSelectionSaved = onWorkSelectionSaved
        let generation = scopeGeneration
        self.isScopeCurrent = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation && isCurrent()
        }
    }

    /// Retires all Work pickers and in-flight reads without touching another account's durable cache.
    /// Pass `clearDurableCache: true` on sign-out to wipe the account's persisted chip snapshots.
    public func reset(clearDurableCache: Bool = false, accountID explicitAccountID: String? = nil) {
        let targetAccount = explicitAccountID ?? accountID
        resetInMemory(resetStartupReads: true)
        accountID = nil
        transport = nil
        onWorkSelectionSaved = nil
        isScopeCurrent = { false }
        if clearDurableCache {
            durableCache.clear(accountID: targetAccount)
            if targetAccount == nil || targetAccount == lastBoundAccountID {
                lastBoundAccountID = nil
            }
        }
    }

    /// Called immediately when AI provider consent is revoked (`REL-B2` / `0605`):
    /// bumps `workGeneration`, retires all shared Work pickers, cancels active reads
    /// and pending silent retries, and clears in-memory Work state so no late acknowledgement can land.
    public func revokeWorkAccess() {
        workGeneration &+= 1
        cancelAllActiveWorkReads()
        for picker in workPickers.values { picker.retire() }
        workPickers.removeAll()
        accountState.retire()
        clearAccountCacheState(resetOffline: true)
        accountPlanMachines.removeAll()
        accountPlanMachineStates.removeAll()
        for key in Array(entries.keys) {
            guard var entry = entries[key] else { continue }
            entry.workSelection = nil
            entry.workSelectionState = .unavailable
            entry.planEligibility = nil
            entry.planEligibilityState = .unavailable
            entry.planMachines = [:]
            entry.planMachineStates = [:]
            entry.degradedDomains = entry.degradedDomains.filter {
                switch $0 {
                case .offer, .destination: true
                case .workSelection, .planEligibility, .planMachines: false
                }
            }
            entry.loadedAt = nil
            entry.epoch &+= 1
            entries[key] = entry
        }
    }

    /// Purges rich durable `.work` chip faces for the active account (e.g. when Work
    /// account consent is revoked via `work_account_consent_revoke`).
    public func clearDurableWorkFaces() {
        guard let accountID else { return }
        durableCache.clearWorkSnapshots(accountID: accountID)
    }

    // MARK: - Synchronous Inspection (0 ms Frame-0 Hydration)

    /// The bound account session is still the current one (`MacPairingPresence`).
    var isBoundScopeCurrent: Bool { isScopeCurrent() }
    var isWorkReadsAllowed: Bool { allowsWorkReads() }

    private func syncPairingReadInFlight() {
        isPairingReadInFlight = inFlightAccountTask != nil || !inFlightConsolidatedAccountReads.isEmpty
    }

    private func beginConsolidatedAccountRead() -> UUID {
        let token = UUID()
        inFlightConsolidatedAccountReads.insert(token)
        syncPairingReadInFlight()
        return token
    }

    private func endConsolidatedAccountRead(_ token: UUID?) {
        guard let token else { return }
        inFlightConsolidatedAccountReads.remove(token)
        syncPairingReadInFlight()
    }

    public func entry(for agentPrincipal: NativeID) -> AgentEntry? {
        guard isScopeCurrent() else { return nil }
        return entries[agentPrincipal]
    }

    public func isAgentFresh(_ agentPrincipal: NativeID) -> Bool {
        guard isScopeCurrent(), let entry = entries[agentPrincipal] else { return false }
        return entry.isFresh(at: now(), ttl: ttl)
    }

    public func isAccountFresh() -> Bool {
        isAccountFresh(within: ttl)
    }

    /// Only positive machine facts are warm. Unavailable and failed plans
    /// must be recoverable on the next reconnect, even with a fresh account.
    public func isAccountWarmFresh() -> Bool {
        guard allowsWorkReads(), isAccountFresh(within: accountWarmTTL),
              degradedAccountPlans.isEmpty else { return false }
        let instant = now()
        return AccountPlan.allCases.allSatisfy { plan in
            guard accountPlanMachineStates[plan] == .ready, accountPlanMachines[plan] != nil,
                  let loadedAt = planMachinesLoadedAt[plan] else { return false }
            return loadedAt.duration(to: instant) < accountWarmTTL
        }
    }

    private func isAccountFresh(within window: Duration) -> Bool {
        guard isScopeCurrent(), let accountLoadedAt,
              let value = accountState.value,
              !value.hasAnyFailure, !accountState.hasDegradedSources else { return false }
        return accountLoadedAt.duration(to: now()) < window
    }

    public func isRetrying(_ agentPrincipal: NativeID) -> Bool {
        isScopeCurrent() && retryingAgents.contains(agentPrincipal)
    }

    /// Registers an active room/presentation owner for `agentPrincipal`'s
    /// background retries. Call `releaseRetryInterest(_:for:)` when the picker
    /// dismisses or the composer leaves/switches rooms.
    @discardableResult
    public func acquireRetryInterest(for agentPrincipal: NativeID) -> UUID {
        let token = UUID()
        trackedRetryAgents.insert(agentPrincipal)
        retryInterests[agentPrincipal, default: []].insert(token)
        return token
    }

    /// Releases a previously acquired presentation/room retry lease. When no
    /// active leases remain for `agentPrincipal`, cancels its pending retry
    /// immediately (and cancels account-level retry when no leases remain anywhere).
    public func releaseRetryInterest(_ token: UUID, for agentPrincipal: NativeID) {
        guard var tokens = retryInterests[agentPrincipal] else { return }
        tokens.remove(token)
        if tokens.isEmpty {
            retryInterests.removeValue(forKey: agentPrincipal)
            cancelAgentRetryTask(for: agentPrincipal)
            if retryInterests.isEmpty {
                cancelAccountRetryTask()
            }
        } else {
            retryInterests[agentPrincipal] = tokens
        }
    }

    /// Explicitly cancels any pending silent retry for `agentPrincipal`.
    public func cancelPendingRetry(for agentPrincipal: NativeID) {
        cancelAgentRetryTask(for: agentPrincipal)
        if retryingAgents.isEmpty && retryInterests.isEmpty {
            cancelAccountRetryTask()
        }
    }

    /// Awaits an already-scheduled silent retry loop for `agentPrincipal`, if any.
    public func waitForPendingRetry(for agentPrincipal: NativeID) async {
        guard isScopeCurrent(), let tracked = agentRetryTasks[agentPrincipal] else { return }
        await tracked.task.value
    }

    /// Awaits an already-scheduled silent account retry loop, if any.
    public func waitForPendingAccountRetry() async {
        guard isScopeCurrent(), let tracked = accountRetryTask else { return }
        await tracked.task.value
    }

    /// Silently heals stale, degraded, or failed account and active-agent entries
    /// on network/sync recovery or foreground return. Single-flight coalesced and
    /// non-destructive: healthy cached entries keep rendering cleanly with zero flicker.
    ///
    /// Runs target agent refreshes first (which bundle `includeAccount=1` when account
    /// state is stale/degraded), then rechecks account health afterward so a degraded
    /// account is still healed even when all active agents were already fresh.
    public func recoverOnReconnect(activeAgentPrincipals: [NativeID] = [],
                                   warmAccountIfCold: Bool = true,
                                   budget: PhoneModelPickerRead = .init()) async {
        guard isScopeCurrent(), transport != nil, !Task.isCancelled else { return }
        let generation = scopeGeneration
        var targets = Set(activeAgentPrincipals)
        let currentNow = now()
        for (principal, entry) in entries where !entry.isFresh(at: currentNow, ttl: ttl) {
            targets.insert(principal)
        }
        let hadAccountRetry = accountRetryTask != nil
        // Cancel delayed backoff timers for targets & account so recovery runs immediately.
        if allowsWorkReads(), accountNeedsRecovery(warmAccountIfCold: warmAccountIfCold, hadAccountRetry: hadAccountRetry) {
            cancelAccountRetryTask()
        }
        for principal in targets {
            cancelAgentRetryTask(for: principal)
        }
        let orderedTargets = Array(targets)
        await withTaskGroup(of: Void.self) { group in
            for principal in orderedTargets {
                group.addTask { [self] in
                    guard await self.scopeGeneration == generation, !Task.isCancelled else { return }
                    _ = await self.bootstrap(for: principal, force: false, budget: budget)
                }
            }
        }
        guard isScopeCurrent(), scopeGeneration == generation, !Task.isCancelled else { return }
        if allowsWorkReads(), accountNeedsRecovery(warmAccountIfCold: warmAccountIfCold, hadAccountRetry: hadAccountRetry) {
            await warmAccount(force: false, budget: budget)
        }
    }

    private func accountNeedsRecovery(warmAccountIfCold: Bool, hadAccountRetry: Bool) -> Bool {
        let accountDegraded = accountState.hasDegradedSources
            || accountState.value?.hasAnyFailure == true
            || !degradedAccountPlans.isEmpty
            || accountPlanMachineStates.values.contains { $0 == .failed || $0 == .unavailable }
            || accountRetryTask != nil
        return accountDegraded
            || (hadAccountRetry && !isAccountWarmFresh())
            || (warmAccountIfCold && !isAccountWarmFresh())
    }

    public func durableChipFace(for agentPrincipal: NativeID,
                                roomID: String? = nil) -> PhoneModelPickerProjection.ChipShown? {
        guard let accountID, isScopeCurrent() else { return nil }
        let legacyScope = roomID.map {
            ModelPickerPreferencesStore.AgentScope(accountID: accountID, roomID: $0, principal: agentPrincipal.rawValue)
        }
        guard let face = durableCache.chipFace(accountID: accountID, principal: agentPrincipal.rawValue,
                                               legacyScope: legacyScope) else { return nil }
        if case .work = face, !allowsWorkReads() { return nil }
        return face
    }

    /// Returns the ONE shared `PhoneModelPickerWorkSelection` for this agent in the current account,
    /// gated by the account-and-agent scope (never a caller's transient room/sheet closure).
    /// Individual writes pass their own fresh room-and-sheet lifetime gate into `save` / `changeEffort`.
    public func sharedWorkSelection(for agentPrincipal: NativeID) -> PhoneModelPickerWorkSelection? {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return nil }
        if let existing = workPickers[agentPrincipal], existing.value != nil {
            return existing
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let pickerCurrent = workGate(generation: generation, workGeneration: startWorkGeneration)
        let calls = WorkSelectionCalls(
            read: { [weak self] principal, gate in
                guard let self, pickerCurrent(), gate() else { throw NativeDomainClientFailure.cancelled }
                let record = try await self.fetchAgentRecord(
                    for: principal, transport: transport,
                    generation: generation, workGeneration: startWorkGeneration,
                    isCurrent: { pickerCurrent() && gate() }
                )
                guard record.workSelectionState == .ready, let selection = record.workSelection else {
                    throw NativeDomainClientFailure.invalidResponse
                }
                return selection
            },
            readEligibility: { [weak self] principal, gate in
                guard let self, pickerCurrent(), gate() else { throw NativeDomainClientFailure.cancelled }
                let record = try await self.fetchAgentRecord(
                    for: principal, transport: transport,
                    generation: generation, workGeneration: startWorkGeneration,
                    isCurrent: { pickerCurrent() && gate() }
                )
                guard record.planEligibilityState == .ready, let eligibility = record.planEligibility else {
                    throw NativeDomainClientFailure.invalidResponse
                }
                return eligibility
            },
            write: { principal, selection, revision, gate in
                guard pickerCurrent(), gate() else { throw NativeDomainClientFailure.cancelled }
                // Do NOT call `recordConfirmedSelection` here before `performSave` finishes:
                // `onSaveCompleted` below publishes the reconciled snapshot (with preserved `base.efforts`)
                // strictly after `performSave` settles.
                return try await transport.writeWorkSelection(principal, selection, revision, {
                    pickerCurrent() && gate()
                })
            }
        )
        let picker = PhoneModelPickerWorkSelection(
            agentPrincipal: agentPrincipal,
            calls: calls,
            isCurrent: pickerCurrent,
            onSaveCompleted: { [weak self] reconciled, writeCurrent in
                guard let self, pickerCurrent(), writeCurrent() else { return }
                let liveFence: NativeDispatchGate = { pickerCurrent() && writeCurrent() }
                self.recordWorkSelection(reconciled, for: agentPrincipal, syncPicker: false)
                self.onWorkSelectionSaved?(agentPrincipal, reconciled, liveFence)
            },
            onWriteInvalidated: { [weak self] in
                guard let self,
                      self.scopeGeneration == generation,
                      self.isScopeCurrent() else { return }
                self.invalidate(agentPrincipal: agentPrincipal)
            }
        )
        picker.reloadBootstrap = { [weak self] budget in
            guard let self, pickerCurrent() else { return }
            _ = await self.performBootstrap(for: agentPrincipal, force: false, budget: budget,
                                            fromSilentRetry: false, bypassTTL: true)
        }
        workPickers[agentPrincipal] = picker
        if let cached = entries[agentPrincipal] {
            syncWorkPicker(for: agentPrincipal, with: cached, fallbackToAccountMachines: true)
        }
        return picker
    }

    // MARK: - Account-Level Pre-Warm (Called from refreshDomainReads)

    /// Stop the unstructured account flight without invalidating already verified
    /// account data on a short background trip.
    public func cancelAccountWarm() {
        cancelAccountRetryTask()
        inFlightAccountTask?.task.cancel()
        inFlightAccountTask = nil
        syncPairingReadInFlight()
    }

    /// Pre-warms account subscriptions, connections, and all plans' Work machines via a single
    /// consolidated `model-bootstrap` read so opening any chat or switching agents hits warm memory.
    public func warmAccount(force: Bool = false, budget: PhoneModelPickerRead = .init()) async {
        await performWarmAccount(force: force, budget: budget, fromSilentRetry: false)
    }

    private func performWarmAccount(force: Bool,
                                    budget: PhoneModelPickerRead,
                                    fromSilentRetry: Bool,
                                    bypassTTL: Bool = false) async {
        guard !Task.isCancelled, isScopeCurrent(), allowsWorkReads(), let transport else { return }
        if !force, !bypassTTL, isAccountWarmFresh() {
            return
        }
        if !force, let existing = inFlightAccountTask {
            await existing.task.value
            return
        }
        if force {
            inFlightAccountTask?.task.cancel()
            inFlightAccountTask = nil
        }
        if !fromSilentRetry {
            cancelAccountRetryTask()
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let startAccountEpoch = accountEpoch
        let taskID = UUID()
        let current = workGate(generation: generation, workGeneration: startWorkGeneration)
        let task = Task<Void, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation, self.inFlightAccountTask?.id == taskID {
                    self.inFlightAccountTask = nil
                    self.syncPairingReadInFlight()
                }
            }
            let scopeKey = BootstrapScopeKey(principals: [], includeAccount: true)
            let canValidate = !force && !bypassTTL && self.accountLoadedAt != nil
                && self.degradedAccountPlans.isEmpty
                && AccountPlan.allCases.allSatisfy { self.accountPlanMachineStates[$0] == .ready }
            let validator = canValidate ? self.bootstrapValidators[scopeKey] : nil
            let outcome: ModelBootstrapFetchOutcome? = await budget.withinOverall {
                try? await transport.fetchBootstrap(
                    [], true,
                    validator?.snapshotRevision,
                    validator?.etag,
                    current
                )
            } ?? nil
            guard current(), !Task.isCancelled, self.accountEpoch == startAccountEpoch else { return }
            if let outcome {
                switch outcome {
                case let .batch(batch):
                    self.recordBootstrapValidator(batch, for: scopeKey)
                    self.applyBootstrap(batch, generation: generation, workGeneration: startWorkGeneration, force: force)
                    if batch.account == nil && batch.planMachines.isEmpty {
                        self.markAccountBootstrapFailed(force: force, workAllowed: true, startAccountEpoch: startAccountEpoch)
                    }
                    if !fromSilentRetry, (!self.isAccountFresh() || !self.degradedAccountPlans.isEmpty) {
                        self.scheduleAccountRetry()
                    }
                    return
                case .notModified:
                    if validator != nil, self.accountState.value != nil {
                        self.refreshAccountTimestamps(at: self.now(), clearDegraded: true)
                        return
                    }
                case .unsupported:
                    break
                }
            }
            self.markAccountBootstrapFailed(force: force, workAllowed: true, startAccountEpoch: startAccountEpoch)
            if !fromSilentRetry {
                self.scheduleAccountRetry()
            }
        }
        inFlightAccountTask = TrackedTask(id: taskID, task: task)
        syncPairingReadInFlight()
        await task.value
    }

    // MARK: - Per-Agent Consolidated Bootstrap (Coalesced across Chip, Picker, Card, Projections)

    /// Loads offer, destination, Work selection/eligibility/machines, and account state from
    /// the sole consolidated `model-bootstrap` reader with full overall budget, in-flight
    /// coalescing, TTL caching, and read-only SWR preservation on transient failure.
    @discardableResult
    public func bootstrap(for agentPrincipal: NativeID,
                          force: Bool = false,
                          budget: PhoneModelPickerRead = .init()) async -> AgentEntry {
        await performBootstrap(for: agentPrincipal, force: force, budget: budget, fromSilentRetry: false)
    }

    @discardableResult
    private func performBootstrap(for agentPrincipal: NativeID,
                                  force: Bool,
                                  budget: PhoneModelPickerRead,
                                  fromSilentRetry: Bool,
                                  bypassTTL: Bool = false) async -> AgentEntry {
        guard isScopeCurrent(), let transport else { return AgentEntry() }
        if !force, !bypassTTL, let cached = entries[agentPrincipal], cached.isFresh(at: now(), ttl: ttl) {
            return cached
        }
        let callerGeneration = scopeGeneration
        if !force, let existing = inFlightAgentTasks[agentPrincipal] {
            let result = await existing.task.value
            guard scopeGeneration == callerGeneration, isScopeCurrent(), !Task.isCancelled else {
                return AgentEntry()
            }
            return result
        }
        if force {
            inFlightAgentTasks.removeValue(forKey: agentPrincipal)?.task.cancel()
        }
        if !fromSilentRetry {
            cancelAgentRetryTask(for: agentPrincipal)
        }

        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let startAccountEpoch = accountEpoch
        let startEpoch = entries[agentPrincipal]?.epoch ?? 0
        let taskID = UUID()
        let current = scopeGate(generation: generation)
        let workCurrent = workGate(generation: generation, workGeneration: startWorkGeneration)
        let workAllowed = workCurrent()

        let task = Task<AgentEntry, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation,
                   self.inFlightAgentTasks[agentPrincipal]?.id == taskID {
                    self.inFlightAgentTasks[agentPrincipal] = nil
                }
            }
            guard current(), !Task.isCancelled else { return AgentEntry() }
            let hasDegradedPlanMachines = self.entries[agentPrincipal]?.degradedDomains.contains { domain in
                if case .planMachines = domain { return true }
                return false
            } ?? false
            let hasFreshAccountFacts = self.isAccountFresh()
                && self.degradedAccountPlans.isEmpty
                && !hasDegradedPlanMachines
                && (!workAllowed || AccountPlan.allCases.allSatisfy { self.freshPlanMachines(for: $0) != nil })
            let includeAccount = !hasFreshAccountFacts
            let scopeKey = BootstrapScopeKey(principals: [agentPrincipal], includeAccount: includeAccount)
            let validator = (!force && !bypassTTL && self.entries[agentPrincipal]?.loadedAt != nil)
                ? self.bootstrapValidators[scopeKey] : nil

            // A conditional read may return no body. Preserve settled absence
            // (including unsupported Work selections) along with verified values.
            if validator == nil {
                var initial = self.entries[agentPrincipal] ?? AgentEntry()
                if initial.offer == nil { initial.offerState = .loading }
                if initial.destination == nil { initial.destinationState = .loading }
                if workAllowed {
                    if initial.workSelection == nil { initial.workSelectionState = .loading }
                    if initial.planEligibility == nil { initial.planEligibilityState = .loading }
                }
                self.entries[agentPrincipal] = initial
            }

            let consolidatedToken = includeAccount ? self.beginConsolidatedAccountRead() : nil
            defer { self.endConsolidatedAccountRead(consolidatedToken) }
            let outcome: ModelBootstrapFetchOutcome? = await budget.withinOverall {
                try? await transport.fetchBootstrap(
                    [agentPrincipal],
                    includeAccount,
                    validator?.snapshotRevision,
                    validator?.etag,
                    current
                )
            } ?? nil
            guard current(), !Task.isCancelled else { return AgentEntry() }

            var appliedAccountInBatch = false
            if let outcome {
                switch outcome {
                case let .batch(response):
                    // A Connect landing supersedes the account portion of a
                    // combined request, without discarding the agent's reply.
                    let batch: ModelBootstrapBatchResponse
                    if self.accountEpoch == startAccountEpoch {
                        batch = response
                        self.recordBootstrapValidator(batch, for: scopeKey)
                    } else {
                        batch = .init(agents: response.agents)
                    }
                    self.applyBootstrap(batch, generation: generation, workGeneration: startWorkGeneration, force: force)
                    appliedAccountInBatch = batch.account != nil || !batch.planMachines.isEmpty
                    guard current(), !Task.isCancelled else { return AgentEntry() }
                    if let record = batch.agents.first(where: { $0.agentPrincipal == agentPrincipal }) {
                        if includeAccount, !appliedAccountInBatch, self.accountState.value != nil {
                            self.markAccountBootstrapFailed(force: force, workAllowed: workCurrent(),
                                                            startAccountEpoch: startAccountEpoch)
                        }
                        if !includeAccount, workCurrent() {
                            await self.resolveMissingRankedMachineFactsIfNeeded(
                                for: agentPrincipal,
                                record: record,
                                fetch: transport.fetchBootstrap,
                                generation: generation,
                                workGeneration: startWorkGeneration,
                                within: budget,
                                isCurrent: current,
                                workCurrent: workCurrent
                            )
                            guard current(), !Task.isCancelled else { return AgentEntry() }
                        }
                        let resolved = self.entries[agentPrincipal] ?? AgentEntry()
                        if !fromSilentRetry, resolved.needsRevalidation {
                            self.scheduleAgentRetry(for: agentPrincipal)
                        }
                        return self.entries[agentPrincipal] ?? resolved
                    }
                case .notModified:
                    if validator != nil, var updated = self.entries[agentPrincipal] {
                        if updated.epoch == startEpoch {
                            let refreshedAt = self.now()
                            updated.loadedAt = updated.needsRevalidation ? nil : refreshedAt
                            self.entries[agentPrincipal] = updated
                            if includeAccount, self.accountEpoch == startAccountEpoch {
                                self.refreshAccountTimestamps(at: refreshedAt, clearDegraded: false)
                            }
                        }
                        return updated
                    }
                case .unsupported:
                    break
                }
            }

            let workStillAllowed = workAllowed && workCurrent()
            let merged = self.markAgentBootstrapFailed(
                for: agentPrincipal,
                force: force,
                workAllowed: workStillAllowed,
                startEpoch: startEpoch
            )
            if includeAccount, !appliedAccountInBatch {
                self.markAccountBootstrapFailed(
                    force: force,
                    workAllowed: workStillAllowed,
                    startAccountEpoch: startAccountEpoch
                )
            }
            if !fromSilentRetry, merged.needsRevalidation {
                self.scheduleAgentRetry(for: agentPrincipal)
            }
            return self.entries[agentPrincipal] ?? merged
        }
        inFlightAgentTasks[agentPrincipal] = TrackedTask(id: taskID, task: task)
        return await task.value
    }

    /// Applies a consolidated bootstrap batch response atomically into
    /// memory, shared Work pickers, shared account state, and the durable SWR chip cache.
    public func applyBootstrap(_ batch: ModelBootstrapBatchResponse) {
        applyBootstrap(batch, generation: scopeGeneration, workGeneration: workGeneration)
    }

    private func applyBootstrap(_ batch: ModelBootstrapBatchResponse,
                                generation: UInt64,
                                workGeneration expectedWorkGeneration: UInt64,
                                force: Bool = false) {
        guard scopeGeneration == generation, isScopeCurrent() else { return }
        let canWriteWork = workGeneration == expectedWorkGeneration && allowsWorkReads()
        let timestamp = now()
        if let account = batch.account {
            accountState.applyBootstrap(account, isCurrent: isScopeCurrent)
            accountLoadedAt = timestamp
        }
        if canWriteWork {
            for (plan, machines) in batch.planMachines {
                accountPlanMachines[plan] = machines
                let nextState = batch.planMachineStates[plan] ?? .ready
                accountPlanMachineStates[plan] = nextState
                if nextState == .ready {
                    planMachinesLoadedAt[plan] = timestamp
                    degradedAccountPlans.remove(plan)
                }
            }
            for (plan, state) in batch.planMachineStates where batch.planMachines[plan] == nil {
                if state == .failed || state == .unavailable {
                    degradedAccountPlans.insert(plan)
                    planMachinesLoadedAt[plan] = nil
                    accountPlanMachineStates[plan] = !force && state == .failed && accountPlanMachines[plan] != nil
                        ? .ready : state
                } else {
                    accountPlanMachineStates[plan] = state
                    planMachinesLoadedAt[plan] = nil
                }
            }
        }
        for record in batch.agents {
            var merged = entries[record.agentPrincipal] ?? AgentEntry()
            if let offerResult = record.offer {
                merged.applyOfferResult(offerResult, force: force)
            }
            if let destinationResult = record.destination {
                merged.applyDestinationResult(destinationResult, force: force)
            }
            if let placement = record.homePlacementSummary {
                merged.homePlacementSummary = placement
            }
            if canWriteWork {
                if let workSelection = record.workSelection,
                   workSelection.revision >= merged.workSelection?.revision ?? .min {
                    merged.workSelection = workSelection
                    merged.workSelectionState = record.workSelectionState
                    if record.workSelectionState == .ready {
                        merged.degradedDomains.remove(.workSelection)
                    } else if record.workSelectionState == .failed {
                        merged.degradedDomains.insert(.workSelection)
                    }
                } else if record.workSelectionState == .failed {
                    merged.degradedDomains.insert(.workSelection)
                    merged.workSelectionState = (!force && merged.workSelection != nil) ? .ready : .failed
                } else if record.workSelection == nil, record.workSelectionState == .unavailable {
                    merged.workSelection = nil
                    merged.workSelectionState = .unavailable
                    merged.degradedDomains.remove(.workSelection)
                }
                if let eligibility = record.planEligibility {
                    merged.planEligibility = eligibility
                    merged.planEligibilityState = record.planEligibilityState
                    if record.planEligibilityState == .ready {
                        merged.degradedDomains.remove(.planEligibility)
                    } else if record.planEligibilityState == .failed {
                        merged.degradedDomains.insert(.planEligibility)
                    }
                    let selectableSet = Set(eligibility.plans.compactMap {
                        $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil
                    })
                    for plan in AccountPlan.allCases where !selectableSet.contains(plan) {
                        merged.degradedDomains.remove(.planMachines(plan))
                    }
                    merged.planMachines = merged.planMachines.filter { selectableSet.contains($0.key) }
                    merged.planMachineStates = merged.planMachineStates.filter { selectableSet.contains($0.key) }
                } else if record.planEligibilityState == .failed {
                    merged.degradedDomains.insert(.planEligibility)
                    let retainCached = !force && merged.planEligibility != nil
                    merged.planEligibilityState = retainCached ? .ready : .failed
                    for plan in merged.planMachines.keys {
                        merged.degradedDomains.insert(.planMachines(plan))
                        if !retainCached { merged.planMachineStates[plan] = .failed }
                    }
                }
                applyResolvedRecordMachines(record: record, batch: batch, force: force, into: &merged)
            }
            merged.loadedAt = merged.needsRevalidation ? nil : timestamp
            entries[record.agentPrincipal] = merged
            if canWriteWork {
                syncWorkPicker(for: record.agentPrincipal, with: merged)
            }
            persistDurableChip(for: record.agentPrincipal, entry: merged)
        }
    }

    /// Resolves per-agent ranked machine IDs against fresh cached account facts (from
    /// `accountSnapshot` or prior consolidated reads) and inline record machines,
    /// preserving live/online status and ranked order. When any ranked UUID still lacks
    /// facts, never synthesizes fake `.offline` machines or marks the plan `.ready`.
    private func applyResolvedRecordMachines(record: AgentModelBootstrapRecord,
                                             batch: ModelBootstrapBatchResponse,
                                             force: Bool,
                                             into merged: inout AgentEntry) {
        let handledRankedPlans = Set(record.rankedMachineIDs.keys)
        for (plan, rankedIDs) in record.rankedMachineIDs {
            var factByID: [NativeID: WorkPlanMachine] = [:]
            if let cached = freshPlanMachines(for: plan) {
                for machine in cached { factByID[machine.id] = machine }
            }
            if let batchMachines = batch.planMachines[plan] {
                for machine in batchMachines { factByID[machine.id] = machine }
            }
            if let inlineMachines = record.planMachines[plan] {
                for machine in inlineMachines { factByID[machine.id] = machine }
            }
            var resolved: [WorkPlanMachine] = []
            resolved.reserveCapacity(rankedIDs.count)
            var missingFact = false
            for id in rankedIDs {
                if let machine = factByID[id] {
                    resolved.append(machine)
                } else {
                    missingFact = true
                }
            }
            if missingFact {
                merged.planMachines[plan] = resolved
                merged.planMachineStates[plan] = .unavailable
                merged.degradedDomains.insert(.planMachines(plan))
            } else {
                merged.planMachines[plan] = resolved
                merged.planMachineStates[plan] = .ready
                merged.degradedDomains.remove(.planMachines(plan))
            }
        }
        let fallbackMachines = record.planMachines.isEmpty ? batch.planMachines : record.planMachines
        let fallbackStates = record.planMachineStates.isEmpty ? batch.planMachineStates : record.planMachineStates
        for (plan, list) in fallbackMachines where !handledRankedPlans.contains(plan) {
            merged.planMachines[plan] = list
            merged.degradedDomains.remove(.planMachines(plan))
        }
        for (plan, state) in fallbackStates where !handledRankedPlans.contains(plan) {
            if state == .failed {
                merged.degradedDomains.insert(.planMachines(plan))
                if merged.planMachines[plan] == nil, let cached = accountPlanMachines[plan] {
                    merged.planMachines[plan] = cached
                }
                merged.planMachineStates[plan] = (!force && merged.planMachines[plan] != nil) ? .ready : .failed
            } else {
                merged.planMachineStates[plan] = state
                merged.degradedDomains.remove(.planMachines(plan))
            }
        }
    }

    /// When an agent-only (`includeAccount=0`) bootstrap returns ranked machine UUIDs
    /// absent from cached account facts, performs one bounded `includeAccount=1` refresh
    /// within the remaining overall budget so reachable Macs resolve to true liveness
    /// instead of remaining unconfirmed or being fabricated as offline.
    private func resolveMissingRankedMachineFactsIfNeeded(
        for agentPrincipal: NativeID,
        record: AgentModelBootstrapRecord,
        fetch: @escaping ModelBootstrapTransport.FetchBootstrap,
        generation: UInt64,
        workGeneration expectedWorkGeneration: UInt64,
        within budget: PhoneModelPickerRead,
        isCurrent: @escaping NativeDispatchGate,
        workCurrent: @escaping NativeDispatchGate
    ) async {
        let missingPlans: [AccountPlan] = record.rankedMachineIDs.keys.filter { plan in
            entries[agentPrincipal]?.planMachineStates[plan] == .unavailable
        }
        guard !missingPlans.isEmpty, workCurrent(), !Task.isCancelled else { return }

        let accountScopeKey = BootstrapScopeKey(principals: [agentPrincipal], includeAccount: true)
        let startAccountEpoch = accountEpoch
        let consolidatedToken = beginConsolidatedAccountRead()
        defer { endConsolidatedAccountRead(consolidatedToken) }
        let refreshOutcome: ModelBootstrapFetchOutcome? = await budget.withinOverall {
            try? await fetch([agentPrincipal], true, nil, nil, isCurrent)
        } ?? nil
        guard isCurrent(), workCurrent(), !Task.isCancelled, accountEpoch == startAccountEpoch else { return }
        if case let .batch(accountBatch)? = refreshOutcome {
            recordBootstrapValidator(accountBatch, for: accountScopeKey)
            applyBootstrap(accountBatch, generation: generation, workGeneration: expectedWorkGeneration)
        }
    }

    // MARK: - Projection & Shared Component Coalesced Helpers

    /// Shared `work_selection_read` for `LiveAssistantProjections.loadPlace` — reuses
    /// cached or in-flight consolidated bootstrap instead of duplicating HTTP calls.
    public func workSelection(for agentPrincipal: NativeID,
                              force: Bool = false,
                              revalidate: Bool = false,
                              budget: PhoneModelPickerRead = .init()) async -> WorkModelSelectionSnapshot? {
        guard isScopeCurrent(), allowsWorkReads(), transport != nil else { return nil }
        // Foreground glyph refresh bypasses the TTL but still shares in-flight reads.
        if !force, !revalidate, let cached = entries[agentPrincipal],
           cached.isWorkSelectionAuthoritativeForWrite,
           let snapshot = cached.workSelection,
           cached.isFresh(at: now(), ttl: ttl) {
            return snapshot
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let entry = await performBootstrap(for: agentPrincipal, force: force, budget: budget,
                                           fromSilentRetry: false, bypassTTL: revalidate)
        guard scopeGeneration == generation,
              workGeneration == startWorkGeneration,
              isScopeCurrent(), allowsWorkReads(), !Task.isCancelled else { return nil }
        // The projection persists successful reads as verified. Keep stale
        // selections for picker display only, never as a new place readback.
        return entry.isWorkSelectionAuthoritativeForWrite ? entry.workSelection : nil
    }

    /// Shared Work plan machines for `LiveAssistantProjections` and pickers,
    /// hydrated from the consolidated `model-bootstrap` account snapshot.
    public func planMachines(for plan: AccountPlan,
                             force: Bool = false,
                             revalidate: Bool = false,
                             budget: PhoneModelPickerRead = .init()) async -> [WorkPlanMachine]? {
        guard isScopeCurrent(), allowsWorkReads(), transport != nil else { return nil }
        if !force, !revalidate, let cached = freshPlanMachines(for: plan) {
            return cached
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        // The plan TTL was checked above. A longer foreground warm window
        // must not suppress this on-demand read when the plan has expired.
        await performWarmAccount(force: force, budget: budget, fromSilentRetry: false, bypassTTL: true)
        guard scopeGeneration == generation,
              workGeneration == startWorkGeneration,
              isScopeCurrent(), allowsWorkReads(), !Task.isCancelled else { return nil }
        return freshPlanMachines(for: plan)
    }

    // MARK: - Immediate Write Recording & Invalidation

    public func recordOffer(_ snapshot: ManagedModelSnapshot, for agentPrincipal: NativeID) {
        commitAgentWrite(for: agentPrincipal) { entry in
            guard snapshot.revision >= entry.offer?.revision ?? .min else { return false }
            entry.offer = snapshot
            entry.offerState = .ready
            entry.degradedDomains.remove(.offer)
            return true
        }
    }

    public func recordDestination(_ snapshot: ManagedModelDestinationSnapshot, for agentPrincipal: NativeID) {
        commitAgentWrite(for: agentPrincipal, afterCommit: {
            workPickers[agentPrincipal]?.invalidateSelectionRead()
        }) { entry in
            guard snapshot.revision >= entry.destination?.revision ?? .min else { return false }
            entry.destination = snapshot
            entry.destinationState = .ready
            entry.degradedDomains.remove(.destination)
            return true
        }
    }

    public func recordWorkSelection(_ snapshot: WorkModelSelectionSnapshot, for agentPrincipal: NativeID) {
        recordWorkSelection(snapshot, for: agentPrincipal, syncPicker: true)
    }

    private func recordWorkSelection(_ snapshot: WorkModelSelectionSnapshot,
                                     for agentPrincipal: NativeID,
                                     syncPicker: Bool) {
        if snapshot.selection != nil, !allowsWorkReads() { return }
        var reconciledResult: WorkModelSelectionSnapshot?
        commitAgentWrite(for: agentPrincipal, afterCommit: {
            if syncPicker, let reconciled = reconciledResult {
                workPickers[agentPrincipal]?.recordConfirmedSelection(reconciled)
            }
        }) { entry in
            if let previous = entry.workSelection, snapshot.revision < previous.revision { return false }
            let preservedEfforts = (snapshot.efforts.isEmpty && snapshot.selection != nil)
                ? (entry.workSelection?.efforts ?? workPickers[agentPrincipal]?.value?.snapshot?.efforts ?? [])
                : snapshot.efforts
            let reconciled = WorkModelSelectionSnapshot(
                revision: snapshot.revision,
                selection: snapshot.selection,
                efforts: preservedEfforts
            )
            entry.workSelection = reconciled
            entry.workSelectionState = .ready
            entry.degradedDomains.remove(.workSelection)
            reconciledResult = reconciled
            return true
        }
    }

    private func commitAgentWrite(for agentPrincipal: NativeID,
                                  afterCommit: () -> Void = {},
                                  mutate: (inout AgentEntry) -> Bool) {
        guard isScopeCurrent() else { return }
        cancelInFlightAgentReads(for: agentPrincipal)
        var entry = entries[agentPrincipal] ?? AgentEntry()
        guard mutate(&entry) else { return }
        entry.loadedAt = nil
        entry.epoch &+= 1
        entries[agentPrincipal] = entry
        clearBootstrapValidators(for: agentPrincipal)
        afterCommit()
        persistDurableChip(for: agentPrincipal, entry: entry)
    }

    /// A successful Connect poll supersedes prior account reads, including
    /// responses bundled with a still-valid agent request. Discard their
    /// account validators and refresh plan facts on the next demand.
    public func recordAccountConnectionsLanded(_ registry: AccountConnections) {
        guard isScopeCurrent() else { return }
        accountState.landed(registry)
        planMachinesLoadedAt.removeAll()
        bootstrapValidators.removeAll()
        accountEpoch &+= 1
    }

    /// Immediately invalidates an agent's cached TTL and cancels any stale in-flight read
    /// without wiping the last verified display state.
    public func invalidate(agentPrincipal: NativeID) {
        guard isScopeCurrent() else { return }
        cancelInFlightAgentReads(for: agentPrincipal)
        var entry = entries[agentPrincipal] ?? AgentEntry()
        entry.loadedAt = nil
        entry.epoch &+= 1
        entries[agentPrincipal] = entry
        clearBootstrapValidators(for: agentPrincipal)
    }

    /// Immediately invalidates account-level subscription, consent, and plan-machine caches
    /// (called on consent change, revoke, or connection update).
    public func invalidateAccount() {
        guard isScopeCurrent() else { return }
        cancelAllActiveWorkReads()
        clearAccountCacheState(resetOffline: false)
        for key in entries.keys {
            entries[key]?.loadedAt = nil
            entries[key]?.epoch &+= 1
        }
    }

    // MARK: - Private Helpers

    private struct BootstrapScopeKey: Hashable, Sendable {
        let principals: [NativeID]
        let includeAccount: Bool
    }

    private struct BootstrapCacheValidator: Equatable, Sendable {
        let etag: String?
        let snapshotRevision: Int64?
    }

    private func clearBootstrapValidators(for agentPrincipal: NativeID) {
        bootstrapValidators = bootstrapValidators.filter { !$0.key.principals.contains(agentPrincipal) }
    }

    private func cancelInFlightAgentReads(for agentPrincipal: NativeID) {
        cancelAgentRetryTask(for: agentPrincipal)
        inFlightAgentTasks.removeValue(forKey: agentPrincipal)?.task.cancel()
    }

    private func unregisterRetryTask(_ id: UUID) {
        retryTaskBag.withLock { _ = $0.removeValue(forKey: id) }
    }

    private func setAgentRetrying(_ retrying: Bool, for agentPrincipal: NativeID) {
        if retrying {
            retryingAgents.insert(agentPrincipal)
        } else {
            retryingAgents.remove(agentPrincipal)
        }
        guard var entry = entries[agentPrincipal] else { return }
        if entry.isRetrying != retrying {
            entry.isRetrying = retrying
            entry.retryRevision &+= 1
            entries[agentPrincipal] = entry
        }
    }

    private func cancelAgentRetryTask(for agentPrincipal: NativeID) {
        if let tracked = agentRetryTasks.removeValue(forKey: agentPrincipal) {
            unregisterRetryTask(tracked.id)
            tracked.task.cancel()
        }
        setAgentRetrying(false, for: agentPrincipal)
    }

    private func cancelAccountRetryTask() {
        if let tracked = accountRetryTask {
            accountRetryTask = nil
            unregisterRetryTask(tracked.id)
            tracked.task.cancel()
        }
    }

    private func cancelAllRetryTasks() {
        for tracked in agentRetryTasks.values { tracked.task.cancel() }
        agentRetryTasks.removeAll()
        let previouslyRetrying = retryingAgents
        retryingAgents.removeAll()
        for principal in previouslyRetrying {
            if var entry = entries[principal], entry.isRetrying {
                entry.isRetrying = false
                entry.retryRevision &+= 1
                entries[principal] = entry
            }
        }
        accountRetryTask?.task.cancel()
        accountRetryTask = nil
        let orphaned = retryTaskBag.withLock { bag -> [Task<Void, Never>] in
            let all = Array(bag.values)
            bag.removeAll()
            return all
        }
        for task in orphaned { task.cancel() }
    }

    private func scopeGate(generation: UInt64) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation && self.isScopeCurrent()
        }
    }

    private func workGate(generation: UInt64, workGeneration expectedWorkGeneration: UInt64) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == expectedWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
    }

    private func recordBootstrapValidator(_ batch: ModelBootstrapBatchResponse, for scopeKey: BootstrapScopeKey) {
        if batch.etag != nil || batch.snapshotRevision != nil {
            bootstrapValidators[scopeKey] = BootstrapCacheValidator(
                etag: batch.etag, snapshotRevision: batch.snapshotRevision
            )
        }
    }

    private func refreshAccountTimestamps(at refreshedAt: ContinuousClock.Instant, clearDegraded: Bool) {
        accountLoadedAt = refreshedAt
        if clearDegraded { degradedAccountPlans.removeAll() }
        for plan in AccountPlan.allCases where accountPlanMachineStates[plan] == .ready {
            planMachinesLoadedAt[plan] = refreshedAt
        }
    }

    private func cancelAllActiveWorkReads() {
        cancelAllRetryTasks()
        for task in inFlightAgentTasks.values { task.task.cancel() }
        inFlightAgentTasks.removeAll()
        cancelAccountWarm()
        inFlightConsolidatedAccountReads.removeAll()
        syncPairingReadInFlight()
    }

    private func clearAccountCacheState(resetOffline: Bool) {
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
        degradedAccountPlans.removeAll()
        if resetOffline { isOffline = false }
        bootstrapValidators.removeAll()
        accountEpoch &+= 1
    }

    /// Schedules a single-flight bounded exponential-backoff retry for an agent
    /// whose bootstrap left degraded or failed domains. Cancels cleanly on scope
    /// change, consent revocation, explicit write, presentation teardown, or reconnect.
    private func scheduleAgentRetry(for agentPrincipal: NativeID) {
        guard retryPolicy.maxAttempts > 0, isScopeCurrent(), agentRetryTasks[agentPrincipal] == nil else { return }
        if trackedRetryAgents.contains(agentPrincipal), retryInterests[agentPrincipal]?.isEmpty ?? true { return }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        setAgentRetrying(true, for: agentPrincipal)
        let taskID = UUID()
        let task = makeRetryLoopTask(
            taskID: taskID, generation: generation, workGeneration: startWorkGeneration,
            requiresWorkReads: false,
            isTrackedTask: { $0.agentRetryTasks[agentPrincipal]?.id == taskID },
            isHealthy: { $0.entries[agentPrincipal]?.isFresh(at: $0.now(), ttl: $0.ttl) == true },
            attempt: { store in
                let refreshed = await store.performBootstrap(
                    for: agentPrincipal, force: false, budget: PhoneModelPickerRead(), fromSilentRetry: true
                )
                return !refreshed.needsRevalidation
            },
            onFinish: { store in
                if store.scopeGeneration == generation, store.agentRetryTasks[agentPrincipal]?.id == taskID {
                    store.agentRetryTasks[agentPrincipal] = nil
                    store.setAgentRetrying(false, for: agentPrincipal)
                }
            }
        )
        agentRetryTasks[agentPrincipal] = TrackedTask(id: taskID, task: task)
    }

    /// Schedules a single-flight bounded exponential-backoff retry for account-level
    /// subscription/machine reads after a transient failure.
    private func scheduleAccountRetry() {
        guard retryPolicy.maxAttempts > 0, isScopeCurrent(), accountRetryTask == nil else { return }
        if !trackedRetryAgents.isEmpty, retryInterests.isEmpty { return }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let taskID = UUID()
        let task = makeRetryLoopTask(
            taskID: taskID, generation: generation, workGeneration: startWorkGeneration,
            requiresWorkReads: true,
            isTrackedTask: { $0.accountRetryTask?.id == taskID },
            isHealthy: { $0.isAccountFresh() && $0.degradedAccountPlans.isEmpty },
            attempt: { store in
                await store.performWarmAccount(force: false, budget: PhoneModelPickerRead(), fromSilentRetry: true)
                return store.isAccountFresh() && store.degradedAccountPlans.isEmpty
            },
            onFinish: { store in
                if store.scopeGeneration == generation, store.accountRetryTask?.id == taskID {
                    store.accountRetryTask = nil
                }
            }
        )
        accountRetryTask = TrackedTask(id: taskID, task: task)
    }

    private func makeRetryLoopTask(
        taskID: UUID,
        generation: UInt64,
        workGeneration expectedWorkGeneration: UInt64,
        requiresWorkReads: Bool,
        isTrackedTask: @escaping @MainActor (LiveModelBootstrapStore) -> Bool,
        isHealthy: @escaping @MainActor (LiveModelBootstrapStore) -> Bool,
        attempt: @escaping @MainActor (LiveModelBootstrapStore) async -> Bool,
        onFinish: @escaping @MainActor (LiveModelBootstrapStore) -> Void
    ) -> Task<Void, Never> {
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer {
                if let self {
                    self.unregisterRetryTask(taskID)
                    onFinish(self)
                }
            }
            guard let self else { return }
            let stillValid: @MainActor () -> Bool = {
                self.scopeGeneration == generation
                    && self.workGeneration == expectedWorkGeneration
                    && self.isScopeCurrent()
                    && (!requiresWorkReads || self.allowsWorkReads())
                    && isTrackedTask(self)
                    && !Task.isCancelled
            }
            for step in 1...self.retryPolicy.maxAttempts {
                let delay = self.retryPolicy.delay(forAttempt: step, randomUnit: self.randomUnit())
                if delay > .zero {
                    do { try await self.sleep(delay) }
                    catch { return }
                }
                guard stillValid(), !isHealthy(self) else { return }
                if await attempt(self) || !stillValid() { return }
            }
        }
        retryTaskBag.withLock { $0[taskID] = task }
        return task
    }

    private func resetInMemory(resetStartupReads: Bool) {
        scopeGeneration &+= 1
        workGeneration &+= 1
        retryInterests.removeAll()
        trackedRetryAgents.removeAll()
        cancelAllActiveWorkReads()
        for picker in workPickers.values { picker.retire() }
        workPickers.removeAll()
        accountState.retire()
        entries.removeAll()
        accountPlanMachines.removeAll()
        accountPlanMachineStates.removeAll()
        clearAccountCacheState(resetOffline: true)
        if resetStartupReads {
            WorkStartupReads.shared.reset()
        }
    }

    private func freshPlanMachines(for plan: AccountPlan) -> [WorkPlanMachine]? {
        guard accountPlanMachineStates[plan] == .ready,
              !degradedAccountPlans.contains(plan),
              let loadedAt = planMachinesLoadedAt[plan],
              loadedAt.duration(to: now()) < ttl,
              let machines = accountPlanMachines[plan] else { return nil }
        return machines
    }

    /// Marks an agent entry degraded after a consolidated bootstrap failure while preserving
    /// last verified snapshots read-only for SWR display (never flashing error over a valid model).
    @discardableResult
    private func markAgentBootstrapFailed(for agentPrincipal: NativeID,
                                          force: Bool,
                                          workAllowed: Bool,
                                          startEpoch: UInt64) -> AgentEntry {
        var merged = entries[agentPrincipal] ?? AgentEntry()
        guard merged.epoch == startEpoch else { return merged }
        merged.degradedDomains.insert(.offer)
        merged.offerState = (!force && merged.offer != nil) ? .ready : .failed
        merged.degradedDomains.insert(.destination)
        merged.destinationState = (!force && merged.destination != nil) ? .ready : .failed
        if workAllowed {
            merged.degradedDomains.insert(.workSelection)
            merged.workSelectionState = (!force && merged.workSelection != nil) ? .ready : .failed
            merged.degradedDomains.insert(.planEligibility)
            let retainCached = !force && merged.planEligibility != nil
            merged.planEligibilityState = retainCached ? .ready : .failed
            for plan in merged.planMachines.keys {
                merged.degradedDomains.insert(.planMachines(plan))
                if !retainCached { merged.planMachineStates[plan] = .failed }
            }
        }
        merged.loadedAt = nil
        entries[agentPrincipal] = merged
        if workAllowed {
            syncWorkPicker(for: agentPrincipal, with: merged)
        }
        return merged
    }

    private func markAccountBootstrapFailed(force: Bool,
                                            workAllowed: Bool,
                                            startAccountEpoch: UInt64) {
        guard accountEpoch == startAccountEpoch else { return }
        accountState.markBootstrapFailed(isCurrent: isScopeCurrent, preserveVerifiedOnFailure: !force)
        accountLoadedAt = nil
        if workAllowed {
            for plan in AccountPlan.allCases {
                degradedAccountPlans.insert(plan)
                planMachinesLoadedAt[plan] = nil
                accountPlanMachineStates[plan] = (!force && accountPlanMachines[plan] != nil) ? .ready : .failed
            }
        }
    }

    private func fetchAgentRecord(for principal: NativeID,
                                  transport: ModelBootstrapTransport,
                                  generation: UInt64,
                                  workGeneration expectedWorkGeneration: UInt64,
                                  isCurrent: NativeDispatchGate) async throws
        -> AgentModelBootstrapRecord {
        let stillCurrent = workGate(generation: generation, workGeneration: expectedWorkGeneration)
        guard stillCurrent(), isCurrent(), !Task.isCancelled else { throw NativeDomainClientFailure.cancelled }
        let outcome = try await transport.fetchBootstrap([principal], false, nil, nil) {
            stillCurrent() && isCurrent()
        }
        guard stillCurrent(), isCurrent(), !Task.isCancelled else { throw NativeDomainClientFailure.cancelled }
        guard case let .batch(batch) = outcome,
              let record = batch.agents.first(where: { $0.agentPrincipal == principal }) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return record
    }

    private func syncWorkPicker(for agentPrincipal: NativeID,
                                with entry: AgentEntry,
                                fallbackToAccountMachines: Bool = false) {
        guard isScopeCurrent(), allowsWorkReads(), let picker = workPickers[agentPrincipal] else { return }
        let useAccountMachines = fallbackToAccountMachines && entry.planMachines.isEmpty
        picker.applyBootstrap(
            selection: entry.workSelection,
            selectionState: entry.workSelectionState,
            selectionDegraded: entry.degradedDomains.contains(.workSelection),
            eligibility: entry.planEligibility,
            eligibilityState: entry.planEligibilityState,
            eligibilityDegraded: entry.degradedDomains.contains(.planEligibility),
            machines: useAccountMachines ? accountPlanMachines : entry.planMachines,
            machineStates: useAccountMachines && entry.planMachineStates.isEmpty ? accountPlanMachineStates : entry.planMachineStates,
            degradedMachinePlans: useAccountMachines ? degradedAccountPlans : entry.degradedMachinePlans
        )
    }

    private func persistDurableChip(for agentPrincipal: NativeID, entry: AgentEntry) {
        guard let accountID, isScopeCurrent() else { return }
        let account = accountState.value
        if let workSelection = entry.workSelection?.selection {
            guard allowsWorkReads() else { return }
            let workState = workPickers[agentPrincipal]?.value
            let eligibleName = entry.planEligibility?.plans
                .first { $0.status == .selectable && $0.plan == workSelection.plan.rawValue }?
                .models.first { $0.id == workSelection.model }?.displayName
            let face: PhoneModelPickerProjection.WorkFace?
            if let eligibleName,
               let resolved = ModelDisplayName.resolved(model: workSelection.model, displayName: eligibleName) {
                face = .init(selection: workSelection, name: resolved)
            } else {
                face = PhoneModelPickerProjection.workFace(workSelection,
                                                           reported: account?.workPlanHandoffs ?? [],
                                                           state: workState)
            }
            if let face {
                let machines = entry.planMachines[workSelection.plan] ?? accountPlanMachines[workSelection.plan]
                durableCache.remember(.work(face), effort: workSelection.effort,
                                      machines: machines, selectionRevision: entry.workSelection?.revision,
                                      accountID: accountID, principal: agentPrincipal.rawValue)
            }
            return
        }
        guard entry.isWorkSelectionAuthoritativeForWrite, entry.workSelection?.selection == nil else { return }
        let offer = entry.offer
        let destination = entry.destination
        guard let cloud = PhoneModelPickerProjection.chip(pick: nil, destination: destination,
                                                          offer: offer, account: account) else { return }
        let effort = PhoneModelPickerProjection.chipEffort(.cloud(cloud), offer: offer)
        let revision = destination?.revision ?? offer?.revision
        durableCache.remember(.cloud(cloud), effort: effort, machines: nil,
                              selectionRevision: revision, accountID: accountID,
                              principal: agentPrincipal.rawValue)
    }
}
