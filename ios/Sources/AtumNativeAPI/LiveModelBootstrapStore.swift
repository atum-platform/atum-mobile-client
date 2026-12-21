import AtumChat
import Foundation
import Observation
import os

// MARK: - Slice 3B Consolidated Bootstrap Seam

/// Single-agent slice of a consolidated bootstrap payload (Slice 3B
/// `GET /api/matrix/v1/agents/model-bootstrap` or Slice 3A parallel live fan-out).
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

/// Consolidated batch payload returned by Slice 3B's `GET /api/matrix/v1/agents/model-bootstrap`.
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

/// Outcome of the optional single-call bootstrap transport seam.
/// Returning `.unsupported` (e.g. HTTP 404/501 before Platform deploys `0606`) falls back
/// transparently to the parallelized live production endpoints.
public enum ModelBootstrapFetchOutcome: Equatable, Sendable {
    case batch(ModelBootstrapBatchResponse)
    case notModified
    case unsupported
}

/// Transport seam behind `LiveModelBootstrapStore`.
///
/// Slice 3B wires `GET /api/matrix/v1/agents/model-bootstrap` into `fetchBootstrap`
/// while preserving Slice 3A's parallelized live production endpoints as a seamless fallback.
public struct ModelBootstrapTransport: Sendable {
    public typealias ReadOffer = @MainActor @Sendable (NativeID) async
        -> PhoneModelPickerReadResult<ManagedModelSnapshot>
    public typealias ReadDestination = @MainActor @Sendable (NativeID) async
        -> PhoneModelPickerReadResult<ManagedModelDestinationSnapshot>
    public typealias ReadWorkSelection = @MainActor @Sendable (NativeID, NativeDispatchGate) async throws
        -> WorkModelSelectionSnapshot
    public typealias ReadWorkEligibility = @MainActor @Sendable (NativeID, NativeDispatchGate) async throws
        -> WorkPlanEligibilitySnapshot
    public typealias ReadWorkMachines = @MainActor @Sendable (AccountPlan, NativeDispatchGate) async throws
        -> [WorkPlanMachine]
    public typealias WriteWorkSelection = @MainActor @Sendable (NativeID, WorkModelSelection, Int64,
                                                                 NativeDispatchGate) async throws
        -> WorkModelSelectionWriteResult
    public typealias ReadAccount = @MainActor @Sendable () -> PhoneSubscriptionAccountReads
    public typealias FetchBootstrap = @MainActor @Sendable (_ principals: [NativeID],
                                                            _ includeAccount: Bool,
                                                            _ sinceRevision: Int64?,
                                                            _ etag: String?,
                                                            _ isCurrent: @escaping NativeDispatchGate) async throws
        -> ModelBootstrapFetchOutcome

    public let readOffer: ReadOffer
    public let readDestination: ReadDestination
    public let readWorkSelection: ReadWorkSelection
    public let readWorkEligibility: ReadWorkEligibility
    public let readWorkMachines: ReadWorkMachines
    public let writeWorkSelection: WriteWorkSelection
    public let readAccount: ReadAccount
    public let fetchBootstrap: FetchBootstrap?

    public init(readOffer: @escaping ReadOffer,
                readDestination: @escaping ReadDestination,
                readWorkSelection: @escaping ReadWorkSelection,
                readWorkEligibility: @escaping ReadWorkEligibility,
                readWorkMachines: @escaping ReadWorkMachines,
                writeWorkSelection: @escaping WriteWorkSelection,
                readAccount: @escaping ReadAccount,
                fetchBootstrap: FetchBootstrap? = nil) {
        self.readOffer = readOffer
        self.readDestination = readDestination
        self.readWorkSelection = readWorkSelection
        self.readWorkEligibility = readWorkEligibility
        self.readWorkMachines = readWorkMachines
        self.writeWorkSelection = writeWorkSelection
        self.readAccount = readAccount
        self.fetchBootstrap = fetchBootstrap
    }
}

// MARK: - Shared Account-Scoped LiveModelBootstrapStore

/// Single shared, account-scoped model bootstrap store shared across
/// `ComposerModelChip`, `PhoneConversationModelPicker`, `PhoneModelDestinationsPicker`,
/// `AssistantCard`, and `LiveAssistantProjections`.
///
/// Guarantees:
/// - Single-call Slice 3B `GET /api/matrix/v1/agents/model-bootstrap` with seamless fallback to
///   parallel fan-out (`models`, `model-destinations`, `work`, `accountState`, and immediate
///   post-eligibility per-plan `readMachines` with independent per-source timeouts).
/// - Short TTL caching (default 30 s) + in-flight request coalescing per agent, account, and plan.
/// - Immediate invalidation and cancellation of pre-write in-flight reads on writes & consent changes.
/// - Preserves last verified snapshots on transient refresh failures with explicit error/stale state
///   (never error-as-empty).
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
    public private(set) var degradedAccountPlans: Set<AccountPlan> = []
    public var isOffline: Bool = false
    public private(set) var isPairingReadInFlight: Bool = false
    @ObservationIgnored private var bootstrapValidators: [BootstrapScopeKey: BootstrapCacheValidator] = [:]
    @ObservationIgnored private var bootstrapEndpointUnsupported = false
    @ObservationIgnored private var accountEpoch: UInt64 = 0
    private struct TrackedTask<Output: Sendable> {
        let id: UUID
        let task: Task<Output, Never>
    }

    @ObservationIgnored private var workPickers: [NativeID: PhoneModelPickerWorkSelection] = [:]
    @ObservationIgnored private var inFlightAgentTasks: [NativeID: TrackedTask<AgentEntry>] = [:]
    @ObservationIgnored private var inFlightWorkSelectionTasks: [NativeID: TrackedTask<WorkModelSelectionSnapshot?>] = [:]
    @ObservationIgnored private var inFlightAccountTask: TrackedTask<Void>?
    @ObservationIgnored private var inFlightAccountOnlyTask: TrackedTask<Void>?
    @ObservationIgnored private var inFlightPlanMachineTasks: [AccountPlan: TrackedTask<[WorkPlanMachine]?>] = [:]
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
        cancelAllRetryTasks()
        for task in inFlightAgentTasks.values { task.task.cancel() }
        inFlightAgentTasks.removeAll()
        for task in inFlightWorkSelectionTasks.values { task.task.cancel() }
        inFlightWorkSelectionTasks.removeAll()
        inFlightAccountTask?.task.cancel()
        inFlightAccountTask = nil
        inFlightAccountOnlyTask?.task.cancel()
        inFlightAccountOnlyTask = nil
        for task in inFlightPlanMachineTasks.values { task.task.cancel() }
        inFlightPlanMachineTasks.removeAll()
        inFlightConsolidatedAccountReads.removeAll()
        syncPairingReadInFlight()
        for picker in workPickers.values { picker.retire() }
        workPickers.removeAll()
        accountState.retire()
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
        degradedAccountPlans.removeAll()
        isOffline = false
        accountPlanMachines.removeAll()
        accountPlanMachineStates.removeAll()
        bootstrapValidators.removeAll()
        accountEpoch &+= 1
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
        isPairingReadInFlight = inFlightAccountTask != nil
            || inFlightAccountOnlyTask != nil
            || !inFlightPlanMachineTasks.isEmpty
            || !inFlightConsolidatedAccountReads.isEmpty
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

    /// True when the account-level warm state (`accountState` + every plan's
    /// settled `.ready` or `.unavailable` machine status) is still within
    /// `accountWarmTTL` with zero degraded plans.
    public func isAccountWarmFresh() -> Bool {
        guard isAccountFresh(within: accountWarmTTL),
              degradedAccountPlans.isEmpty else { return false }
        let currentNow = now()
        return AccountPlan.allCases.allSatisfy { plan in
            guard let state = accountPlanMachineStates[plan],
                  state == .ready || state == .unavailable,
                  let loadedAt = planMachinesLoadedAt[plan] else { return false }
            if state == .ready, accountPlanMachines[plan] == nil { return false }
            return loadedAt.duration(to: currentNow) < accountWarmTTL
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
        let accountDegraded = accountState.hasDegradedSources
            || accountState.value?.hasAnyFailure == true
            || !degradedAccountPlans.isEmpty
            || accountRetryTask != nil
        let shouldWarmAccount = allowsWorkReads() && (
            accountDegraded || (warmAccountIfCold && !isAccountWarmFresh())
        )
        // Cancel delayed backoff timers for targets & account so recovery runs immediately.
        if shouldWarmAccount {
            cancelAccountRetryTask()
        }
        for principal in targets {
            cancelAgentRetryTask(for: principal)
        }
        let orderedTargets = Array(targets)
        await withTaskGroup(of: Void.self) { group in
            if shouldWarmAccount {
                group.addTask { [self] in
                    await self.warmAccount(force: false, budget: budget)
                }
            }
            for principal in orderedTargets {
                group.addTask { [self] in
                    guard await self.scopeGeneration == generation, !Task.isCancelled else { return }
                    _ = await self.bootstrap(for: principal, force: false, budget: budget)
                }
            }
        }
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
        let pickerCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == startWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
        let calls = WorkSelectionCalls(
            read: { [weak self] principal, gate in
                guard let self, pickerCurrent() else { throw NativeDomainClientFailure.cancelled }
                return try await self.coalescedReadWorkSelection(principal: principal,
                                                                 transport: transport,
                                                                 generation: generation,
                                                                 workGeneration: startWorkGeneration,
                                                                 isCurrent: { pickerCurrent() && gate() })
            },
            readEligibility: { [weak self] principal, gate in
                guard self != nil, pickerCurrent() else { throw NativeDomainClientFailure.cancelled }
                return try await transport.readWorkEligibility(principal, { pickerCurrent() && gate() })
            },
            write: { principal, selection, revision, gate in
                guard pickerCurrent(), gate() else { throw NativeDomainClientFailure.cancelled }
                // Do NOT call `recordConfirmedSelection` here before `performSave` finishes:
                // `onSaveCompleted` below publishes the reconciled snapshot (with preserved `base.efforts`)
                // strictly after `performSave` settles.
                return try await transport.writeWorkSelection(principal, selection, revision, {
                    pickerCurrent() && gate()
                })
            },
            readMachines: { [weak self] plan, gate in
                guard let self, pickerCurrent(), gate() else { throw NativeDomainClientFailure.cancelled }
                if let cached = self.freshPlanMachines(for: plan) {
                    return cached
                }
                guard let loaded = await self.planMachines(for: plan, force: false) else {
                    throw NativeDomainClientFailure.invalidResponse
                }
                guard pickerCurrent(), gate() else { throw NativeDomainClientFailure.cancelled }
                return loaded
            }
        )
        let picker = PhoneModelPickerWorkSelection(
            agentPrincipal: agentPrincipal,
            calls: calls,
            isCurrent: pickerCurrent,
            onSaveCompleted: { [weak self] reconciled, writeCurrent in
                guard let self,
                      self.scopeGeneration == generation,
                      self.workGeneration == startWorkGeneration,
                      self.isScopeCurrent(),
                      self.allowsWorkReads(),
                      writeCurrent() else { return }
                let liveFence: NativeDispatchGate = { [weak self] in
                    guard let self else { return false }
                    return self.scopeGeneration == generation
                        && self.workGeneration == startWorkGeneration
                        && self.isScopeCurrent()
                        && self.allowsWorkReads()
                        && writeCurrent()
                }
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
        if let cached = entries[agentPrincipal] {
            let degradedPlans: Set<AccountPlan> = cached.planMachines.isEmpty
                ? degradedAccountPlans
                : Set(cached.degradedDomains.compactMap { domain -> AccountPlan? in
                    if case let .planMachines(plan) = domain { return plan }
                    return nil
                })
            picker.applyBootstrap(
                selection: cached.workSelection,
                selectionState: cached.workSelectionState,
                selectionDegraded: cached.degradedDomains.contains(.workSelection),
                eligibility: cached.planEligibility,
                eligibilityState: cached.planEligibilityState,
                eligibilityDegraded: cached.degradedDomains.contains(.planEligibility),
                machines: cached.planMachines.isEmpty ? accountPlanMachines : cached.planMachines,
                machineStates: cached.planMachineStates.isEmpty ? accountPlanMachineStates : cached.planMachineStates,
                degradedMachinePlans: degradedPlans
            )
        }
        workPickers[agentPrincipal] = picker
        return picker
    }

    // MARK: - Account-Level Pre-Warm (Called from refreshDomainReads)

    /// Pre-warms account subscriptions (`chatgpt-relay`, `provider-connections`, `account_connections_read`)
    /// and all plans' Work machines in parallel so opening any chat or switching agents hits warm memory.
    public func warmAccount(force: Bool = false, budget: PhoneModelPickerRead = .init()) async {
        await performWarmAccount(force: force, budget: budget, fromSilentRetry: false)
    }

    private func performWarmAccount(force: Bool,
                                    budget: PhoneModelPickerRead,
                                    fromSilentRetry: Bool) async {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return }
        if !force, isAccountWarmFresh() {
            return
        }
        if !force, let existing = inFlightAccountTask {
            await existing.task.value
            return
        }
        if !fromSilentRetry {
            cancelAccountRetryTask()
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let startAccountEpoch = accountEpoch
        let taskID = UUID()
        let current: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == startWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
        let task = Task<Void, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation, self.inFlightAccountTask?.id == taskID {
                    self.inFlightAccountTask = nil
                    self.syncPairingReadInFlight()
                }
            }
            if let fetch = transport.fetchBootstrap, !self.bootstrapEndpointUnsupported || force {
                let scopeKey = BootstrapScopeKey(principals: [], includeAccount: true)
                let validator = (!force && self.accountLoadedAt != nil) ? self.bootstrapValidators[scopeKey] : nil
                let outcome: ModelBootstrapFetchOutcome? = await budget.withinConsolidated {
                    try? await fetch(
                        [], true,
                        validator?.snapshotRevision,
                        validator?.etag,
                        current
                    )
                } ?? nil
                guard current(), !Task.isCancelled else { return }
                if let outcome {
                    switch outcome {
                    case let .batch(batch):
                        self.bootstrapEndpointUnsupported = false
                        if batch.etag != nil || batch.snapshotRevision != nil {
                            self.bootstrapValidators[scopeKey] = BootstrapCacheValidator(
                                etag: batch.etag,
                                snapshotRevision: batch.snapshotRevision
                            )
                        }
                        self.applyBootstrap(batch, generation: generation, workGeneration: startWorkGeneration, force: force)
                        return
                    case .notModified:
                        self.bootstrapEndpointUnsupported = false
                        if self.accountEpoch == startAccountEpoch {
                            let refreshedAt = self.now()
                            self.accountLoadedAt = refreshedAt
                            self.degradedAccountPlans.removeAll()
                            for plan in AccountPlan.allCases where self.accountPlanMachineStates[plan] == .ready
                                || self.accountPlanMachineStates[plan] == .unavailable {
                                self.planMachinesLoadedAt[plan] = refreshedAt
                            }
                        }
                        return
                    case .unsupported:
                        self.bootstrapEndpointUnsupported = true
                    }
                }
            }
            async let accountReload: Void = self.warmAccountStateOnly(force: force, within: budget)
            async let machinesReload: Void = self.warmAllPlanMachines(force: force, within: budget)
            _ = await (accountReload, machinesReload)
            guard current(), !Task.isCancelled, self.accountEpoch == startAccountEpoch else { return }
            let accountHealthy = !self.accountState.hasDegradedSources
                && self.accountState.value?.hasAnyFailure != true
            if accountHealthy {
                self.accountLoadedAt = self.now()
            } else {
                self.accountLoadedAt = nil
            }
            if !fromSilentRetry, (!accountHealthy || !self.degradedAccountPlans.isEmpty) {
                self.scheduleAccountRetry()
            }
        }
        inFlightAccountTask = TrackedTask(id: taskID, task: task)
        syncPairingReadInFlight()
        await task.value
    }

    // MARK: - Per-Agent Parallel Bootstrap (Coalesced across Chip, Picker, Card, Projections)

    /// Loads `models`, `model-destinations`, `work` (`selection` + `eligibility` + immediate
    /// parallel `machines`), and `accountState` concurrently with in-flight coalescing and TTL caching.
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
                                  fromSilentRetry: Bool) async -> AgentEntry {
        guard isScopeCurrent(), let transport else { return AgentEntry() }
        if !force, let cached = entries[agentPrincipal], cached.isFresh(at: now(), ttl: ttl) {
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
        let startEpoch = entries[agentPrincipal]?.epoch ?? 0
        let taskID = UUID()
        let current: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation && self.isScopeCurrent()
        }
        let workCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == startWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
        let workAllowed = workCurrent()

        let task = Task<AgentEntry, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation,
                   self.inFlightAgentTasks[agentPrincipal]?.id == taskID {
                    self.inFlightAgentTasks[agentPrincipal] = nil
                }
            }
            // Slice 3B single-call seam: try consolidated `GET /api/matrix/v1/agents/model-bootstrap` first,
            // strictly bounded within `budget.withinConsolidated` so a slow/failing consolidated call
            // never starves the parallel Slice 3A legacy fallback reads.
            if let fetch = transport.fetchBootstrap, !self.bootstrapEndpointUnsupported || force {
                let hasFreshAccountFacts = self.isAccountFresh()
                    && (!workAllowed || AccountPlan.allCases.allSatisfy { self.freshPlanMachines(for: $0) != nil })
                let includeAccount = !hasFreshAccountFacts
                let scopeKey = BootstrapScopeKey(principals: [agentPrincipal], includeAccount: includeAccount)
                let validator = (!force && self.entries[agentPrincipal]?.loadedAt != nil)
                    ? self.bootstrapValidators[scopeKey] : nil
                let consolidatedToken = includeAccount ? self.beginConsolidatedAccountRead() : nil
                let outcome: ModelBootstrapFetchOutcome? = await {
                    defer { self.endConsolidatedAccountRead(consolidatedToken) }
                    return await budget.withinConsolidated {
                        try? await fetch(
                            [agentPrincipal],
                            includeAccount,
                            validator?.snapshotRevision,
                            validator?.etag,
                            current
                        )
                    } ?? nil
                }()
                guard current(), !Task.isCancelled else { return AgentEntry() }
                if let outcome {
                    switch outcome {
                    case let .batch(batch):
                        self.bootstrapEndpointUnsupported = false
                        if batch.etag != nil || batch.snapshotRevision != nil {
                            self.bootstrapValidators[scopeKey] = BootstrapCacheValidator(
                                etag: batch.etag,
                                snapshotRevision: batch.snapshotRevision
                            )
                        }
                        self.applyBootstrap(batch, generation: generation, workGeneration: startWorkGeneration, force: force)
                        guard current(), !Task.isCancelled else { return AgentEntry() }
                        if !includeAccount, workCurrent(),
                           let record = batch.agents.first(where: { $0.agentPrincipal == agentPrincipal }) {
                            await self.resolveMissingRankedMachineFactsIfNeeded(
                                for: agentPrincipal,
                                record: record,
                                fetch: fetch,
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
                    case .notModified:
                        self.bootstrapEndpointUnsupported = false
                        guard let existingEntry = self.entries[agentPrincipal] else { break }
                        var updated = existingEntry
                        if updated.epoch == startEpoch {
                            let refreshedAt = self.now()
                            updated.loadedAt = refreshedAt
                            self.entries[agentPrincipal] = updated
                            if includeAccount {
                                self.accountLoadedAt = refreshedAt
                                for plan in AccountPlan.allCases where self.accountPlanMachineStates[plan] == .ready
                                    || self.accountPlanMachineStates[plan] == .unavailable {
                                    self.planMachinesLoadedAt[plan] = refreshedAt
                                }
                            }
                        }
                        return updated
                    case .unsupported:
                        self.bootstrapEndpointUnsupported = true
                    }
                }
            }

            // Slice 3A live production path: run all independent domains CONCURRENTLY,
            // with independent per-source bounded timeouts on offer & destination and
            // immediate parallel machine fan-out as soon as eligibility resolves (zero starvation).
            var initial = self.entries[agentPrincipal] ?? AgentEntry()
            if initial.offer == nil { initial.offerState = .loading }
            if initial.destination == nil { initial.destinationState = .loading }
            if workAllowed {
                if initial.workSelection == nil { initial.workSelectionState = .loading }
                if initial.planEligibility == nil { initial.planEligibilityState = .loading }
            }
            self.entries[agentPrincipal] = initial

            async let offerTask = budget.scopedWithinSource(isCurrent: current) {
                await transport.readOffer(agentPrincipal)
            }
            async let destinationTask = budget.scopedWithinSource(isCurrent: current) {
                await transport.readDestination(agentPrincipal)
            }
            async let workSelectionTask: WorkModelSelectionSnapshot? = workAllowed
                ? self.readWorkSelectionBounded(for: agentPrincipal, transport: transport,
                                                generation: generation, workGeneration: startWorkGeneration,
                                                within: budget, isCurrent: workCurrent)
                : nil
            async let eligibilityAndMachinesTask: EligibilityAndMachinesResult = workAllowed
                ? self.readEligibilityAndMachinesBounded(for: agentPrincipal, transport: transport,
                                                         force: force, within: budget, isCurrent: workCurrent)
                : .empty
            async let accountTask: Void = self.warmAccountStateOnly(force: force, within: budget)

            let (offerResult, destinationResult, workSelection, eligAndMachines, _) = await (
                offerTask, destinationTask, workSelectionTask, eligibilityAndMachinesTask, accountTask
            )
            // On scope loss / retirement / cancellation, NEVER return another account's entry.
            guard current(), !Task.isCancelled else { return AgentEntry() }

            let eligibility = eligAndMachines.eligibility
            let fetchedMachines = eligAndMachines.machines
            let fetchedMachineStates = eligAndMachines.machineStates
            let workStillAllowed = workAllowed && workCurrent()

            var merged = self.entries[agentPrincipal] ?? AgentEntry()
            // If a write bumped epoch mid-flight, do not overwrite newer written snapshots!
            let wroteDuringRead = merged.epoch != startEpoch

            switch offerResult {
            case let .value(offer):
                if !wroteDuringRead || offer.revision >= merged.offer?.revision ?? .min {
                    merged.offer = offer
                    merged.offerState = .ready
                    merged.degradedDomains.remove(.offer)
                }
            case .unavailable:
                // Never clear offer degradation while retaining a cached offer:
                // stale offers stay read-only until a fresh `.value` replaces them.
                if merged.offer == nil {
                    merged.degradedDomains.remove(.offer)
                    merged.offerState = .unavailable
                } else {
                    merged.degradedDomains.insert(.offer)
                }
            case .failed:
                // SWR reliability: preserve verified offer for display while tracking
                // degradation; explicit Retry (`force: true`) and cold failure surface `.failed`
                // so stale cached data is never write-authoritative.
                merged.degradedDomains.insert(.offer)
                merged.offerState = (!force && merged.offer != nil) ? .ready : .failed
            }

            switch destinationResult {
            case let .value(destination):
                if !wroteDuringRead || destination.revision >= merged.destination?.revision ?? .min {
                    merged.destination = destination
                    merged.destinationState = .ready
                    merged.degradedDomains.remove(.destination)
                }
            case .unavailable:
                // Never clear destination degradation while retaining a cached
                // destination: keep it read-only until a fresh `.value` lands.
                if merged.destination == nil {
                    merged.degradedDomains.remove(.destination)
                    merged.destinationState = .unavailable
                } else {
                    merged.degradedDomains.insert(.destination)
                }
            case .failed:
                // SWR reliability: keep cached destination visible while marking it
                // degraded so write gates fail closed; explicit Retry (`force: true`)
                // and cold failure surface `.failed`.
                merged.degradedDomains.insert(.destination)
                merged.destinationState = (!force && merged.destination != nil) ? .ready : .failed
            }

            if workStillAllowed {
                if let workSelection {
                    if !wroteDuringRead || workSelection.revision >= merged.workSelection?.revision ?? .min {
                        merged.workSelection = workSelection
                        merged.workSelectionState = .ready
                        merged.degradedDomains.remove(.workSelection)
                    }
                } else {
                    // SWR reliability: preserve verified Work selection for display while
                    // marking it degraded so `cloudSelectionConfirmed` / `readySnapshot`
                    // never accept a stale cached snapshot (especially cached `nil`) as
                    // write-authoritative. Explicit Retry (`force: true`) surfaces `.failed`.
                    merged.degradedDomains.insert(.workSelection)
                    merged.workSelectionState = (!force && merged.workSelection != nil) ? .ready : .failed
                }

                if let eligibility {
                    merged.planEligibility = eligibility
                    merged.planEligibilityState = .ready
                    merged.degradedDomains.remove(.planEligibility)
                    let selectableSet = Set(eligibility.plans.compactMap {
                        $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil
                    })
                    for plan in AccountPlan.allCases where !selectableSet.contains(plan) {
                        merged.degradedDomains.remove(.planMachines(plan))
                    }
                    var nextMachines = merged.planMachines.filter { selectableSet.contains($0.key) }
                    var nextStates = merged.planMachineStates.filter { selectableSet.contains($0.key) }
                    for (plan, list) in fetchedMachines {
                        nextMachines[plan] = list
                        merged.degradedDomains.remove(.planMachines(plan))
                    }
                    for (plan, state) in fetchedMachineStates {
                        if state == .failed {
                            merged.degradedDomains.insert(.planMachines(plan))
                            if nextMachines[plan] == nil, let cached = self.accountPlanMachines[plan] {
                                nextMachines[plan] = cached
                            }
                            nextStates[plan] = (!force && nextMachines[plan] != nil) ? .ready : .failed
                        } else {
                            nextStates[plan] = state
                            merged.degradedDomains.remove(.planMachines(plan))
                        }
                    }
                    merged.planMachines = nextMachines
                    merged.planMachineStates = nextStates
                } else {
                    // SWR reliability: preserve last verified eligibility & machines for
                    // display while marking degraded so write eligibility fails closed;
                    // explicit Retry (`force: true`) and cold failure surface `.failed`.
                    merged.degradedDomains.insert(.planEligibility)
                    if !force, merged.planEligibility != nil {
                        merged.planEligibilityState = .ready
                        for plan in merged.planMachines.keys {
                            merged.degradedDomains.insert(.planMachines(plan))
                        }
                    } else {
                        merged.planEligibilityState = .failed
                        for plan in merged.planMachines.keys {
                            merged.degradedDomains.insert(.planMachines(plan))
                            merged.planMachineStates[plan] = .failed
                        }
                    }
                }
            }

            merged.loadedAt = (!wroteDuringRead && !merged.needsRevalidation) ? self.now() : nil
            self.entries[agentPrincipal] = merged
            if workStillAllowed {
                self.syncWorkPicker(for: agentPrincipal, with: merged)
            }
            self.persistDurableChip(for: agentPrincipal, entry: merged)
            if !fromSilentRetry {
                if merged.needsRevalidation {
                    self.scheduleAgentRetry(for: agentPrincipal)
                }
                if self.accountState.hasDegradedSources || self.accountState.value?.hasAnyFailure == true {
                    self.scheduleAccountRetry()
                }
            }
            return self.entries[agentPrincipal] ?? merged
        }
        inFlightAgentTasks[agentPrincipal] = TrackedTask(id: taskID, task: task)
        return await task.value
    }

    /// Applies a consolidated bootstrap batch response (Slice 3B) atomically into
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
                if state == .failed, accountPlanMachines[plan] != nil {
                    degradedAccountPlans.insert(plan)
                    planMachinesLoadedAt[plan] = nil
                } else {
                    accountPlanMachineStates[plan] = state
                    if state == .unavailable {
                        planMachinesLoadedAt[plan] = timestamp
                        degradedAccountPlans.remove(plan)
                    } else if state == .failed {
                        planMachinesLoadedAt[plan] = nil
                    }
                }
            }
        }
        for record in batch.agents {
            var merged = entries[record.agentPrincipal] ?? AgentEntry()
            if let offerResult = record.offer {
                switch offerResult {
                case let .value(value):
                    if value.revision >= merged.offer?.revision ?? .min {
                        merged.offer = value
                        merged.offerState = .ready
                        merged.degradedDomains.remove(.offer)
                    }
                case .unavailable:
                    merged.degradedDomains.remove(.offer)
                    if merged.offer == nil { merged.offerState = .unavailable }
                case .failed:
                    merged.degradedDomains.insert(.offer)
                    merged.offerState = (!force && merged.offer != nil) ? .ready : .failed
                }
            }
            if let destinationResult = record.destination {
                switch destinationResult {
                case let .value(value):
                    if value.revision >= merged.destination?.revision ?? .min {
                        merged.destination = value
                        merged.destinationState = .ready
                        merged.degradedDomains.remove(.destination)
                    }
                case .unavailable:
                    merged.degradedDomains.remove(.destination)
                    if merged.destination == nil { merged.destinationState = .unavailable }
                case .failed:
                    merged.degradedDomains.insert(.destination)
                    merged.destinationState = (!force && merged.destination != nil) ? .ready : .failed
                }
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
                    merged.planMachines = merged.planMachines.filter { selectableSet.contains($0.key) }
                    merged.planMachineStates = merged.planMachineStates.filter { selectableSet.contains($0.key) }
                } else if record.planEligibilityState == .failed {
                    merged.degradedDomains.insert(.planEligibility)
                    merged.planEligibilityState = (!force && merged.planEligibility != nil) ? .ready : .failed
                }
                applyResolvedRecordMachines(record: record, batch: batch, into: &merged)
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
    /// `accountSnapshot` or prior `planMachines` reads) and inline record machines,
    /// preserving live/online status and ranked order. When any ranked UUID still lacks
    /// facts, never synthesizes fake `.offline` machines or marks the plan `.ready`.
    private func applyResolvedRecordMachines(record: AgentModelBootstrapRecord,
                                             batch: ModelBootstrapBatchResponse,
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
            } else {
                merged.planMachines[plan] = resolved
                merged.planMachineStates[plan] = .ready
            }
        }
        let fallbackMachines = record.planMachines.isEmpty ? batch.planMachines : record.planMachines
        let fallbackStates = record.planMachineStates.isEmpty ? batch.planMachineStates : record.planMachineStates
        for (plan, list) in fallbackMachines where !handledRankedPlans.contains(plan) {
            merged.planMachines[plan] = list
        }
        for (plan, state) in fallbackStates where !handledRankedPlans.contains(plan) {
            merged.planMachineStates[plan] = state
        }
    }

    /// When an agent-only (`includeAccount=0`) bootstrap returns ranked machine UUIDs
    /// absent from cached account facts, performs one bounded `includeAccount=1` refresh
    /// (with targeted `planMachines` fallback) so reachable Macs resolve to true liveness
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
        let consolidatedToken = beginConsolidatedAccountRead()
        let refreshOutcome: ModelBootstrapFetchOutcome? = await {
            defer { self.endConsolidatedAccountRead(consolidatedToken) }
            return await budget.withinSource {
                try? await fetch([agentPrincipal], true, nil, nil, isCurrent)
            } ?? nil
        }()
        guard isCurrent(), workCurrent(), !Task.isCancelled else { return }
        if case let .batch(accountBatch)? = refreshOutcome {
            if accountBatch.etag != nil || accountBatch.snapshotRevision != nil {
                bootstrapValidators[accountScopeKey] = BootstrapCacheValidator(
                    etag: accountBatch.etag,
                    snapshotRevision: accountBatch.snapshotRevision
                )
            }
            applyBootstrap(accountBatch, generation: generation, workGeneration: expectedWorkGeneration)
            return
        }

        // If `includeAccount=1` was unavailable or timed out, try targeted per-plan reads.
        for plan in missingPlans {
            guard workCurrent(), !Task.isCancelled else { return }
            _ = await planMachines(for: plan, force: true, budget: budget)
        }
        guard isCurrent(), workCurrent(), !Task.isCancelled, var updated = entries[agentPrincipal] else { return }
        let emptyBatch = ModelBootstrapBatchResponse(agents: [])
        applyResolvedRecordMachines(record: record, batch: emptyBatch, into: &updated)
        entries[agentPrincipal] = updated
        syncWorkPicker(for: agentPrincipal, with: updated)
    }

    // MARK: - Projection & Shared Component Coalesced Helpers

    /// Shared `work_selection_read` for `LiveAssistantProjections.loadPlace` — reuses
    /// cached or in-flight bootstrap work selection instead of duplicating HTTP calls.
    public func workSelection(for agentPrincipal: NativeID,
                              force: Bool = false,
                              revalidate: Bool = false,
                              budget: PhoneModelPickerRead = .init()) async -> WorkModelSelectionSnapshot? {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return nil }
        // Foreground glyph refresh bypasses the TTL but still shares in-flight reads.
        if !force, !revalidate, let cached = entries[agentPrincipal],
           cached.workSelectionState == .ready,
           let snapshot = cached.workSelection,
           cached.isFresh(at: now(), ttl: ttl) {
            return snapshot
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let current: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == startWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
        if !force, let agentTask = inFlightAgentTasks[agentPrincipal] {
            let entry = await agentTask.task.value
            guard current(), !Task.isCancelled else { return nil }
            return entry.workSelection
        }
        if !force, let existing = inFlightWorkSelectionTasks[agentPrincipal] {
            let value = await existing.task.value
            guard current(), !Task.isCancelled else { return nil }
            return value
        }
        let startEpoch = entries[agentPrincipal]?.epoch ?? 0
        let taskID = UUID()
        let task = Task<WorkModelSelectionSnapshot?, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation,
                   self.inFlightWorkSelectionTasks[agentPrincipal]?.id == taskID {
                    self.inFlightWorkSelectionTasks[agentPrincipal] = nil
                }
            }
            let answer = await budget.withinSource {
                try? await transport.readWorkSelection(agentPrincipal, current)
            } ?? nil
            guard current(), !Task.isCancelled else { return nil }
            var entry = self.entries[agentPrincipal] ?? AgentEntry()
            let wroteDuringRead = entry.epoch != startEpoch
            if let answer {
                if !wroteDuringRead || answer.revision >= entry.workSelection?.revision ?? .min {
                    entry.workSelection = answer
                    entry.workSelectionState = .ready
                    entry.degradedDomains.remove(.workSelection)
                }
            } else if !wroteDuringRead {
                entry.degradedDomains.insert(.workSelection)
                entry.workSelectionState = (!force && entry.workSelection != nil) ? .ready : .failed
            }
            self.entries[agentPrincipal] = entry
            self.syncWorkPicker(for: agentPrincipal, with: entry)
            if answer == nil {
                self.scheduleAgentRetry(for: agentPrincipal)
            }
            return entry.workSelection
        }
        inFlightWorkSelectionTasks[agentPrincipal] = TrackedTask(id: taskID, task: task)
        return await task.value
    }

    /// Shared `work_subscription_read` for one plan, coalesced across all agents, pickers,
    /// and `LiveAssistantProjections`, with its own independent per-source timeout.
    public func planMachines(for plan: AccountPlan,
                             force: Bool = false,
                             revalidate: Bool = false,
                             budget: PhoneModelPickerRead = .init()) async -> [WorkPlanMachine]? {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return nil }
        if !force, !revalidate, let cached = freshPlanMachines(for: plan) {
            return cached
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let current: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == startWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
        if !force, let existing = inFlightPlanMachineTasks[plan] {
            let value = await existing.task.value
            guard current(), !Task.isCancelled else { return nil }
            return value
        }
        let startAccountEpoch = accountEpoch
        let taskID = UUID()
        let task = Task<[WorkPlanMachine]?, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation,
                   self.inFlightPlanMachineTasks[plan]?.id == taskID {
                    self.inFlightPlanMachineTasks[plan] = nil
                    self.syncPairingReadInFlight()
                }
            }
            let answer = await budget.withinSource {
                try? await transport.readWorkMachines(plan, current)
            } ?? nil
            guard current(), !Task.isCancelled else { return nil }
            if let answer {
                self.accountPlanMachines[plan] = answer
                self.accountPlanMachineStates[plan] = .ready
                self.degradedAccountPlans.remove(plan)
                if self.accountEpoch == startAccountEpoch {
                    self.planMachinesLoadedAt[plan] = self.now()
                }
            } else {
                // SWR reliability: preserve verified machines on transient failure while
                // marking this plan stale for silent recovery; explicit Retry (`force: true`)
                // and cold failure surface `.failed`.
                self.degradedAccountPlans.insert(plan)
                self.planMachinesLoadedAt[plan] = nil
                self.accountPlanMachineStates[plan] = (!force && self.accountPlanMachines[plan] != nil) ? .ready : .failed
            }
            return answer
        }
        inFlightPlanMachineTasks[plan] = TrackedTask(id: taskID, task: task)
        syncPairingReadInFlight()
        return await task.value
    }

    // MARK: - Immediate Write Recording & Invalidation

    public func recordOffer(_ snapshot: ManagedModelSnapshot, for agentPrincipal: NativeID) {
        guard isScopeCurrent() else { return }
        cancelInFlightAgentReads(for: agentPrincipal)
        var entry = entries[agentPrincipal] ?? AgentEntry()
        guard snapshot.revision >= entry.offer?.revision ?? .min else { return }
        entry.offer = snapshot
        entry.offerState = .ready
        entry.degradedDomains.remove(.offer)
        entry.loadedAt = nil
        entry.epoch &+= 1
        entries[agentPrincipal] = entry
        clearBootstrapValidators(for: agentPrincipal)
        persistDurableChip(for: agentPrincipal, entry: entry)
    }

    public func recordDestination(_ snapshot: ManagedModelDestinationSnapshot, for agentPrincipal: NativeID) {
        guard isScopeCurrent() else { return }
        cancelInFlightAgentReads(for: agentPrincipal)
        var entry = entries[agentPrincipal] ?? AgentEntry()
        guard snapshot.revision >= entry.destination?.revision ?? .min else { return }
        entry.destination = snapshot
        entry.destinationState = .ready
        entry.degradedDomains.remove(.destination)
        entry.loadedAt = nil
        entry.epoch &+= 1
        entries[agentPrincipal] = entry
        clearBootstrapValidators(for: agentPrincipal)
        workPickers[agentPrincipal]?.invalidateSelectionRead()
        persistDurableChip(for: agentPrincipal, entry: entry)
    }

    public func recordWorkSelection(_ snapshot: WorkModelSelectionSnapshot, for agentPrincipal: NativeID) {
        recordWorkSelection(snapshot, for: agentPrincipal, syncPicker: true)
    }

    private func recordWorkSelection(_ snapshot: WorkModelSelectionSnapshot,
                                     for agentPrincipal: NativeID,
                                     syncPicker: Bool) {
        guard isScopeCurrent() else { return }
        if snapshot.selection != nil, !allowsWorkReads() { return }
        cancelInFlightAgentReads(for: agentPrincipal)
        var entry = entries[agentPrincipal] ?? AgentEntry()
        if let previous = entry.workSelection, snapshot.revision < previous.revision { return }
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
        entry.loadedAt = nil
        entry.epoch &+= 1
        entries[agentPrincipal] = entry
        clearBootstrapValidators(for: agentPrincipal)
        if syncPicker {
            workPickers[agentPrincipal]?.recordConfirmedSelection(reconciled)
        }
        persistDurableChip(for: agentPrincipal, entry: entry)
    }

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
        cancelAllRetryTasks()
        inFlightAccountTask?.task.cancel()
        inFlightAccountTask = nil
        inFlightAccountOnlyTask?.task.cancel()
        inFlightAccountOnlyTask = nil
        for task in inFlightPlanMachineTasks.values { task.task.cancel() }
        inFlightPlanMachineTasks.removeAll()
        inFlightConsolidatedAccountReads.removeAll()
        syncPairingReadInFlight()
        for task in inFlightAgentTasks.values { task.task.cancel() }
        inFlightAgentTasks.removeAll()
        for task in inFlightWorkSelectionTasks.values { task.task.cancel() }
        inFlightWorkSelectionTasks.removeAll()
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
        degradedAccountPlans.removeAll()
        accountEpoch &+= 1
        bootstrapValidators.removeAll()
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

    private struct EligibilityAndMachinesResult: Sendable {
        let eligibility: WorkPlanEligibilitySnapshot?
        let machines: [AccountPlan: [WorkPlanMachine]]
        let machineStates: [AccountPlan: PhoneModelPickerReadState]

        static let empty = Self(eligibility: nil, machines: [:], machineStates: [:])
    }

    private func cancelInFlightAgentReads(for agentPrincipal: NativeID) {
        cancelAgentRetryTask(for: agentPrincipal)
        inFlightAgentTasks.removeValue(forKey: agentPrincipal)?.task.cancel()
        inFlightWorkSelectionTasks.removeValue(forKey: agentPrincipal)?.task.cancel()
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

    /// Schedules a single-flight bounded exponential-backoff retry for an agent
    /// whose bootstrap left degraded or failed domains. Cancels cleanly on scope
    /// change, consent revocation, explicit write, presentation teardown, or reconnect.
    private func scheduleAgentRetry(for agentPrincipal: NativeID) {
        guard retryPolicy.maxAttempts > 0, isScopeCurrent(), agentRetryTasks[agentPrincipal] == nil else { return }
        if trackedRetryAgents.contains(agentPrincipal), retryInterests[agentPrincipal]?.isEmpty ?? true {
            return
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        setAgentRetrying(true, for: agentPrincipal)
        let taskID = UUID()
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer {
                if let self {
                    self.unregisterRetryTask(taskID)
                    if self.scopeGeneration == generation,
                       self.agentRetryTasks[agentPrincipal]?.id == taskID {
                        self.agentRetryTasks[agentPrincipal] = nil
                        self.setAgentRetrying(false, for: agentPrincipal)
                    }
                }
            }
            guard let self else { return }
            for attempt in 1...self.retryPolicy.maxAttempts {
                let delay = self.retryPolicy.delay(forAttempt: attempt, randomUnit: self.randomUnit())
                if delay > .zero {
                    do { try await self.sleep(delay) }
                    catch { return }
                }
                guard self.scopeGeneration == generation,
                      self.workGeneration == startWorkGeneration,
                      self.isScopeCurrent(),
                      self.agentRetryTasks[agentPrincipal]?.id == taskID,
                      !Task.isCancelled else { return }
                if let current = self.entries[agentPrincipal], current.isFresh(at: self.now(), ttl: self.ttl) {
                    return
                }
                let refreshed = await self.performBootstrap(
                    for: agentPrincipal, force: false, budget: PhoneModelPickerRead(), fromSilentRetry: true
                )
                guard self.scopeGeneration == generation,
                      self.workGeneration == startWorkGeneration,
                      self.isScopeCurrent(),
                      self.agentRetryTasks[agentPrincipal]?.id == taskID,
                      !Task.isCancelled else { return }
                if !refreshed.needsRevalidation {
                    return
                }
            }
        }
        retryTaskBag.withLock { $0[taskID] = task }
        agentRetryTasks[agentPrincipal] = TrackedTask(id: taskID, task: task)
    }

    /// Schedules a single-flight bounded exponential-backoff retry for account-level
    /// subscription/machine reads after a transient failure.
    private func scheduleAccountRetry() {
        guard retryPolicy.maxAttempts > 0, isScopeCurrent(), accountRetryTask == nil else { return }
        if !trackedRetryAgents.isEmpty, retryInterests.isEmpty {
            return
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let taskID = UUID()
        let task = Task<Void, Never> { @MainActor [weak self] in
            defer {
                if let self {
                    self.unregisterRetryTask(taskID)
                    if self.scopeGeneration == generation,
                       self.accountRetryTask?.id == taskID {
                        self.accountRetryTask = nil
                    }
                }
            }
            guard let self else { return }
            for attempt in 1...self.retryPolicy.maxAttempts {
                let delay = self.retryPolicy.delay(forAttempt: attempt, randomUnit: self.randomUnit())
                if delay > .zero {
                    do { try await self.sleep(delay) }
                    catch { return }
                }
                guard self.scopeGeneration == generation,
                      self.workGeneration == startWorkGeneration,
                      self.isScopeCurrent(),
                      self.allowsWorkReads(),
                      self.accountRetryTask?.id == taskID,
                      !Task.isCancelled else { return }
                if self.isAccountFresh(), self.degradedAccountPlans.isEmpty {
                    return
                }
                await self.performWarmAccount(force: false, budget: PhoneModelPickerRead(), fromSilentRetry: true)
                guard self.scopeGeneration == generation,
                      self.workGeneration == startWorkGeneration,
                      self.isScopeCurrent(),
                      self.accountRetryTask?.id == taskID,
                      !Task.isCancelled else { return }
                if self.isAccountFresh(), self.degradedAccountPlans.isEmpty {
                    return
                }
            }
        }
        retryTaskBag.withLock { $0[taskID] = task }
        accountRetryTask = TrackedTask(id: taskID, task: task)
    }

    private func resetInMemory(resetStartupReads: Bool) {
        scopeGeneration &+= 1
        workGeneration &+= 1
        retryInterests.removeAll()
        trackedRetryAgents.removeAll()
        cancelAllRetryTasks()
        for task in inFlightAgentTasks.values { task.task.cancel() }
        inFlightAgentTasks.removeAll()
        for task in inFlightWorkSelectionTasks.values { task.task.cancel() }
        inFlightWorkSelectionTasks.removeAll()
        inFlightAccountTask?.task.cancel()
        inFlightAccountTask = nil
        inFlightAccountOnlyTask?.task.cancel()
        inFlightAccountOnlyTask = nil
        for task in inFlightPlanMachineTasks.values { task.task.cancel() }
        inFlightPlanMachineTasks.removeAll()
        inFlightConsolidatedAccountReads.removeAll()
        syncPairingReadInFlight()
        for picker in workPickers.values { picker.retire() }
        workPickers.removeAll()
        accountState.retire()
        entries.removeAll()
        accountPlanMachines.removeAll()
        accountPlanMachineStates.removeAll()
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
        degradedAccountPlans.removeAll()
        isOffline = false
        bootstrapValidators.removeAll()
        bootstrapEndpointUnsupported = false
        accountEpoch &+= 1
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

    private func warmAccountStateOnly(force: Bool, within budget: PhoneModelPickerRead) async {
        guard isScopeCurrent(), let transport else { return }
        if !force, isAccountFresh() { return }
        if !force, let existing = inFlightAccountOnlyTask {
            await existing.task.value
            return
        }
        let generation = scopeGeneration
        let startEpoch = accountEpoch
        let taskID = UUID()
        let task = Task<Void, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation, self.inFlightAccountOnlyTask?.id == taskID {
                    self.inFlightAccountOnlyTask = nil
                    self.syncPairingReadInFlight()
                }
            }
            let reads = transport.readAccount()
            await self.accountState.reload(reads, within: budget,
                                           preserveVerifiedOnFailure: !force,
                                           retainDataOnFailure: true)
            guard self.scopeGeneration == generation, self.isScopeCurrent(),
                  self.accountEpoch == startEpoch, !Task.isCancelled else { return }
            if !self.accountState.hasDegradedSources && self.accountState.value?.hasAnyFailure != true {
                self.accountLoadedAt = self.now()
            } else {
                self.accountLoadedAt = nil
            }
        }
        inFlightAccountOnlyTask = TrackedTask(id: taskID, task: task)
        syncPairingReadInFlight()
        await task.value
    }

    private func warmAllPlanMachines(force: Bool, within budget: PhoneModelPickerRead) async {
        guard isScopeCurrent(), allowsWorkReads() else { return }
        await withTaskGroup(of: Void.self) { group in
            for plan in AccountPlan.allCases {
                group.addTask { [self] in
                    _ = await self.planMachines(for: plan, force: force, budget: budget)
                }
            }
        }
    }

    private func coalescedReadWorkSelection(principal: NativeID,
                                            transport: ModelBootstrapTransport,
                                            generation: UInt64,
                                            workGeneration expectedWorkGeneration: UInt64,
                                            isCurrent: NativeDispatchGate) async throws
        -> WorkModelSelectionSnapshot {
        if let existing = inFlightWorkSelectionTasks[principal],
           let value = await existing.task.value {
            guard scopeGeneration == generation,
                  workGeneration == expectedWorkGeneration,
                  isScopeCurrent(),
                  allowsWorkReads(),
                  isCurrent() else { throw NativeDomainClientFailure.cancelled }
            return value
        }
        let result = try await transport.readWorkSelection(principal, isCurrent)
        guard scopeGeneration == generation,
              workGeneration == expectedWorkGeneration,
              isScopeCurrent(),
              allowsWorkReads(),
              isCurrent() else { throw NativeDomainClientFailure.cancelled }
        return result
    }

    private func readWorkSelectionBounded(for agentPrincipal: NativeID,
                                          transport: ModelBootstrapTransport,
                                          generation: UInt64,
                                          workGeneration expectedWorkGeneration: UInt64,
                                          within budget: PhoneModelPickerRead,
                                          isCurrent: @escaping NativeDispatchGate) async
        -> WorkModelSelectionSnapshot? {
        if let existing = inFlightWorkSelectionTasks[agentPrincipal] {
            let value = await existing.task.value
            guard scopeGeneration == generation,
                  workGeneration == expectedWorkGeneration,
                  isCurrent(), !Task.isCancelled else { return nil }
            return value
        }
        let taskID = UUID()
        let task = Task<WorkModelSelectionSnapshot?, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation,
                   self.inFlightWorkSelectionTasks[agentPrincipal]?.id == taskID {
                    self.inFlightWorkSelectionTasks[agentPrincipal] = nil
                }
            }
            let answer = await budget.withinSource {
                try? await transport.readWorkSelection(agentPrincipal, isCurrent)
            } ?? nil
            guard self.scopeGeneration == generation,
                  self.workGeneration == expectedWorkGeneration,
                  isCurrent(), !Task.isCancelled else { return nil }
            return answer
        }
        inFlightWorkSelectionTasks[agentPrincipal] = TrackedTask(id: taskID, task: task)
        return await task.value
    }

    /// Reads eligibility and immediately fans out parallel per-plan machine reads
    /// the moment eligibility settles — never waiting on `offer`, `destination`, or `account`.
    private func readEligibilityAndMachinesBounded(for agentPrincipal: NativeID,
                                                   transport: ModelBootstrapTransport,
                                                   force: Bool,
                                                   within budget: PhoneModelPickerRead,
                                                   isCurrent: @escaping NativeDispatchGate) async
        -> EligibilityAndMachinesResult {
        guard isCurrent(), !Task.isCancelled else { return .empty }
        let eligibility = await budget.withinSource {
            try? await transport.readWorkEligibility(agentPrincipal, isCurrent)
        } ?? nil
        guard isCurrent(), !Task.isCancelled, let eligibility else {
            return EligibilityAndMachinesResult(eligibility: nil, machines: [:], machineStates: [:])
        }
        let selectablePlans = eligibility.plans.compactMap {
            $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil
        }
        guard !selectablePlans.isEmpty else {
            return EligibilityAndMachinesResult(eligibility: eligibility, machines: [:], machineStates: [:])
        }
        let planResults: [(AccountPlan, [WorkPlanMachine]?)] = await withTaskGroup(
            of: (AccountPlan, [WorkPlanMachine]?).self
        ) { group in
            for plan in selectablePlans {
                group.addTask { [self] in
                    let machines = await self.planMachines(for: plan, force: force, budget: budget)
                    return (plan, machines)
                }
            }
            var collected: [(AccountPlan, [WorkPlanMachine]?)] = []
            collected.reserveCapacity(selectablePlans.count)
            for await item in group { collected.append(item) }
            return collected
        }
        guard isCurrent(), !Task.isCancelled else { return .empty }
        var fetchedMachines: [AccountPlan: [WorkPlanMachine]] = [:]
        var fetchedMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]
        for (plan, machines) in planResults {
            if let machines {
                fetchedMachines[plan] = machines
                fetchedMachineStates[plan] = .ready
            } else {
                fetchedMachineStates[plan] = .failed
            }
        }
        return EligibilityAndMachinesResult(
            eligibility: eligibility,
            machines: fetchedMachines,
            machineStates: fetchedMachineStates
        )
    }

    private func syncWorkPicker(for agentPrincipal: NativeID, with entry: AgentEntry) {
        guard isScopeCurrent(), allowsWorkReads(), let picker = workPickers[agentPrincipal] else { return }
        let degradedPlans = Set(entry.degradedDomains.compactMap { domain -> AccountPlan? in
            if case let .planMachines(plan) = domain { return plan }
            return nil
        })
        picker.applyBootstrap(
            selection: entry.workSelection,
            selectionState: entry.workSelectionState,
            selectionDegraded: entry.degradedDomains.contains(.workSelection),
            eligibility: entry.planEligibility,
            eligibilityState: entry.planEligibilityState,
            eligibilityDegraded: entry.degradedDomains.contains(.planEligibility),
            machines: entry.planMachines,
            machineStates: entry.planMachineStates,
            degradedMachinePlans: degradedPlans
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
