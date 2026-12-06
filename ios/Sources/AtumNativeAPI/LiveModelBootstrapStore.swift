import AtumChat
import Foundation
import Observation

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
    public struct AgentEntry: Equatable, Sendable {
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
        public fileprivate(set) var loadedAt: ContinuousClock.Instant?
        public fileprivate(set) var epoch: UInt64 = 0

        public init() {}

        public var isStale: Bool {
            (offer != nil && offerState == .failed)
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

        public var isSettled: Bool {
            destinationState != .loading && workSelectionState != .loading && planEligibilityState != .loading
                && (destinationState != .unavailable || workSelectionState != .unavailable || offerState != .unavailable)
        }

        public func isFresh(at now: ContinuousClock.Instant, ttl: Duration) -> Bool {
            guard let loadedAt, !hasAnyFailure else { return false }
            return loadedAt.duration(to: now) < ttl
        }
    }

    public private(set) var accountID: String?
    public let accountState = PhoneModelPickerAccount()
    public private(set) var entries: [NativeID: AgentEntry] = [:]
    public private(set) var accountPlanMachines: [AccountPlan: [WorkPlanMachine]] = [:]
    public private(set) var accountPlanMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]

    @ObservationIgnored public let ttl: Duration
    @ObservationIgnored public let durableCache: AgentModelBootstrapCache
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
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
    @ObservationIgnored private var bootstrapEndpointUnsupported = false
    @ObservationIgnored private var accountEpoch: UInt64 = 0
    @ObservationIgnored private var workPickers: [NativeID: PhoneModelPickerWorkSelection] = [:]
    @ObservationIgnored private var inFlightAgentTasks: [NativeID: Task<AgentEntry, Never>] = [:]
    @ObservationIgnored private var inFlightWorkSelectionTasks: [NativeID: Task<WorkModelSelectionSnapshot?, Never>] = [:]
    @ObservationIgnored private var inFlightAccountTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightAccountOnlyTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightPlanMachineTasks: [AccountPlan: Task<[WorkPlanMachine]?, Never>] = [:]

    public init(ttl: Duration = .seconds(30),
                durableCache: AgentModelBootstrapCache = .shared,
                now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        self.ttl = ttl
        self.durableCache = durableCache
        self.now = now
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
    /// bumps `workGeneration`, retires all shared Work pickers, cancels active reads,
    /// and clears in-memory Work state so no late acknowledgement can land.
    public func revokeWorkAccess() {
        workGeneration &+= 1
        for task in inFlightAgentTasks.values { task.cancel() }
        inFlightAgentTasks.removeAll()
        for task in inFlightWorkSelectionTasks.values { task.cancel() }
        inFlightWorkSelectionTasks.removeAll()
        inFlightAccountTask?.cancel()
        inFlightAccountTask = nil
        inFlightAccountOnlyTask?.cancel()
        inFlightAccountOnlyTask = nil
        for task in inFlightPlanMachineTasks.values { task.cancel() }
        inFlightPlanMachineTasks.removeAll()
        for picker in workPickers.values { picker.retire() }
        workPickers.removeAll()
        accountState.retire()
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
        accountPlanMachines.removeAll()
        accountPlanMachineStates.removeAll()
        bootstrapValidators.removeAll()
        accountEpoch &+= 1
        for key in entries.keys {
            entries[key]?.workSelection = nil
            entries[key]?.workSelectionState = .unavailable
            entries[key]?.planEligibility = nil
            entries[key]?.planEligibilityState = .unavailable
            entries[key]?.planMachines = [:]
            entries[key]?.planMachineStates = [:]
            entries[key]?.loadedAt = nil
            entries[key]?.epoch &+= 1
        }
    }

    /// Purges rich durable `.work` chip faces for the active account (e.g. when Work
    /// account consent is revoked via `work_account_consent_revoke`).
    public func clearDurableWorkFaces() {
        guard let accountID else { return }
        durableCache.clearWorkSnapshots(accountID: accountID)
    }

    // MARK: - Synchronous Inspection (0 ms Frame-0 Hydration)

    public func entry(for agentPrincipal: NativeID) -> AgentEntry? {
        guard isScopeCurrent() else { return nil }
        return entries[agentPrincipal]
    }

    public func isAgentFresh(_ agentPrincipal: NativeID) -> Bool {
        guard isScopeCurrent(), let entry = entries[agentPrincipal] else { return false }
        return entry.isFresh(at: now(), ttl: ttl)
    }

    public func isAccountFresh() -> Bool {
        guard isScopeCurrent(), let accountLoadedAt, accountState.value != nil else { return false }
        return accountLoadedAt.duration(to: now()) < ttl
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
            picker.applyBootstrap(
                selection: cached.workSelection,
                selectionState: cached.workSelectionState,
                eligibility: cached.planEligibility,
                eligibilityState: cached.planEligibilityState,
                machines: cached.planMachines.isEmpty ? accountPlanMachines : cached.planMachines,
                machineStates: cached.planMachineStates.isEmpty ? accountPlanMachineStates : cached.planMachineStates
            )
        }
        workPickers[agentPrincipal] = picker
        return picker
    }

    // MARK: - Account-Level Pre-Warm (Called from refreshDomainReads)

    /// Pre-warms account subscriptions (`chatgpt-relay`, `provider-connections`, `account_connections_read`)
    /// and all plans' Work machines in parallel so opening any chat or switching agents hits warm memory.
    public func warmAccount(force: Bool = false, budget: PhoneModelPickerRead = .init()) async {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return }
        if !force, isAccountFresh(),
           AccountPlan.allCases.allSatisfy({ freshPlanMachines(for: $0) != nil }) {
            return
        }
        if !force, let existing = inFlightAccountTask {
            await existing.value
            return
        }
        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let startAccountEpoch = accountEpoch
        let current: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.scopeGeneration == generation
                && self.workGeneration == startWorkGeneration
                && self.isScopeCurrent()
                && self.allowsWorkReads()
        }
        let task = Task<Void, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation {
                    self.inFlightAccountTask = nil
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
                        self.applyBootstrap(batch, generation: generation, workGeneration: startWorkGeneration)
                        return
                    case .notModified:
                        self.bootstrapEndpointUnsupported = false
                        if self.accountEpoch == startAccountEpoch {
                            let refreshedAt = self.now()
                            self.accountLoadedAt = refreshedAt
                            for plan in AccountPlan.allCases where self.accountPlanMachineStates[plan] == .ready {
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
            self.accountLoadedAt = self.now()
        }
        inFlightAccountTask = task
        await task.value
    }

    // MARK: - Per-Agent Parallel Bootstrap (Coalesced across Chip, Picker, Card, Projections)

    /// Loads `models`, `model-destinations`, `work` (`selection` + `eligibility` + immediate
    /// parallel `machines`), and `accountState` concurrently with in-flight coalescing and TTL caching.
    @discardableResult
    public func bootstrap(for agentPrincipal: NativeID,
                          force: Bool = false,
                          budget: PhoneModelPickerRead = .init()) async -> AgentEntry {
        guard isScopeCurrent(), let transport else { return AgentEntry() }
        if !force, let cached = entries[agentPrincipal], cached.isFresh(at: now(), ttl: ttl) {
            return cached
        }
        let callerGeneration = scopeGeneration
        if !force, let existing = inFlightAgentTasks[agentPrincipal] {
            let result = await existing.value
            guard scopeGeneration == callerGeneration, isScopeCurrent(), !Task.isCancelled else {
                return AgentEntry()
            }
            return result
        }
        if force {
            inFlightAgentTasks[agentPrincipal]?.cancel()
            inFlightAgentTasks[agentPrincipal] = nil
        }

        let generation = scopeGeneration
        let startWorkGeneration = workGeneration
        let startEpoch = entries[agentPrincipal]?.epoch ?? 0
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
                if self.scopeGeneration == generation {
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
                let outcome: ModelBootstrapFetchOutcome? = await budget.withinConsolidated {
                    try? await fetch(
                        [agentPrincipal],
                        includeAccount,
                        validator?.snapshotRevision,
                        validator?.etag,
                        current
                    )
                } ?? nil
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
                        self.applyBootstrap(batch, generation: generation, workGeneration: startWorkGeneration)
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
                        return self.entries[agentPrincipal] ?? AgentEntry()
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
                                for plan in AccountPlan.allCases where self.accountPlanMachineStates[plan] == .ready {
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
                }
            case .unavailable:
                if merged.offer == nil { merged.offerState = .unavailable }
            case .failed:
                // Never wipe verified offer on transient refresh failure.
                merged.offerState = .failed
            }

            switch destinationResult {
            case let .value(destination):
                if !wroteDuringRead || destination.revision >= merged.destination?.revision ?? .min {
                    merged.destination = destination
                    merged.destinationState = .ready
                }
            case .unavailable:
                if merged.destination == nil { merged.destinationState = .unavailable }
            case .failed:
                // Never wipe verified destination on transient refresh failure.
                merged.destinationState = .failed
            }

            if workStillAllowed {
                if let workSelection {
                    if !wroteDuringRead || workSelection.revision >= merged.workSelection?.revision ?? .min {
                        merged.workSelection = workSelection
                        merged.workSelectionState = .ready
                    }
                } else {
                    // Never wipe verified Work selection on transient refresh failure.
                    merged.workSelectionState = .failed
                }

                if let eligibility {
                    merged.planEligibility = eligibility
                    merged.planEligibilityState = .ready
                    let selectableSet = Set(eligibility.plans.compactMap {
                        $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil
                    })
                    var nextMachines = merged.planMachines.filter { selectableSet.contains($0.key) }
                    var nextStates = merged.planMachineStates.filter { selectableSet.contains($0.key) }
                    for (plan, list) in fetchedMachines {
                        nextMachines[plan] = list
                    }
                    for (plan, state) in fetchedMachineStates {
                        nextStates[plan] = state
                        if state == .failed, nextMachines[plan] == nil, let cached = self.accountPlanMachines[plan] {
                            nextMachines[plan] = cached
                        }
                    }
                    merged.planMachines = nextMachines
                    merged.planMachineStates = nextStates
                } else {
                    // Preserve last verified eligibility & machines, marking explicit failure.
                    merged.planEligibilityState = .failed
                    for plan in merged.planMachines.keys {
                        merged.planMachineStates[plan] = .failed
                    }
                }
            }

            merged.loadedAt = wroteDuringRead ? nil : self.now()
            self.entries[agentPrincipal] = merged
            if workStillAllowed {
                self.syncWorkPicker(for: agentPrincipal, with: merged)
            }
            self.persistDurableChip(for: agentPrincipal, entry: merged)
            return merged
        }
        inFlightAgentTasks[agentPrincipal] = task
        return await task.value
    }

    /// Applies a consolidated bootstrap batch response (Slice 3B) atomically into
    /// memory, shared Work pickers, shared account state, and the durable SWR chip cache.
    public func applyBootstrap(_ batch: ModelBootstrapBatchResponse) {
        applyBootstrap(batch, generation: scopeGeneration, workGeneration: workGeneration)
    }

    private func applyBootstrap(_ batch: ModelBootstrapBatchResponse,
                                generation: UInt64,
                                workGeneration expectedWorkGeneration: UInt64) {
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
                accountPlanMachineStates[plan] = batch.planMachineStates[plan] ?? .ready
                if accountPlanMachineStates[plan] == .ready {
                    planMachinesLoadedAt[plan] = timestamp
                }
            }
            for (plan, state) in batch.planMachineStates where batch.planMachines[plan] == nil {
                accountPlanMachineStates[plan] = state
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
                    }
                case .unavailable:
                    if merged.offer == nil { merged.offerState = .unavailable }
                case .failed:
                    merged.offerState = .failed
                }
            }
            if let destinationResult = record.destination {
                switch destinationResult {
                case let .value(value):
                    if value.revision >= merged.destination?.revision ?? .min {
                        merged.destination = value
                        merged.destinationState = .ready
                    }
                case .unavailable:
                    if merged.destination == nil { merged.destinationState = .unavailable }
                case .failed:
                    merged.destinationState = .failed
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
                } else if record.workSelectionState == .failed {
                    merged.workSelectionState = .failed
                } else if record.workSelection == nil, record.workSelectionState == .unavailable {
                    merged.workSelection = nil
                    merged.workSelectionState = .unavailable
                }
                if let eligibility = record.planEligibility {
                    merged.planEligibility = eligibility
                    merged.planEligibilityState = record.planEligibilityState
                    let selectableSet = Set(eligibility.plans.compactMap {
                        $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil
                    })
                    merged.planMachines = merged.planMachines.filter { selectableSet.contains($0.key) }
                    merged.planMachineStates = merged.planMachineStates.filter { selectableSet.contains($0.key) }
                } else if record.planEligibilityState == .failed {
                    merged.planEligibilityState = .failed
                }
                applyResolvedRecordMachines(record: record, batch: batch, into: &merged)
            }
            merged.loadedAt = timestamp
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
            if accountPlanMachineStates[plan] == .ready, let cached = accountPlanMachines[plan] {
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
        let refreshOutcome: ModelBootstrapFetchOutcome? = await budget.withinSource {
            try? await fetch([agentPrincipal], true, nil, nil, isCurrent)
        } ?? nil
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
                              budget: PhoneModelPickerRead = .init()) async -> WorkModelSelectionSnapshot? {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return nil }
        if !force, let cached = entries[agentPrincipal],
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
            let entry = await agentTask.value
            guard current(), !Task.isCancelled else { return nil }
            return entry.workSelection
        }
        if !force, let existing = inFlightWorkSelectionTasks[agentPrincipal] {
            let value = await existing.value
            guard current(), !Task.isCancelled else { return nil }
            return value
        }
        let startEpoch = entries[agentPrincipal]?.epoch ?? 0
        let task = Task<WorkModelSelectionSnapshot?, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation {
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
                }
            } else if !wroteDuringRead {
                entry.workSelectionState = .failed
            }
            self.entries[agentPrincipal] = entry
            self.syncWorkPicker(for: agentPrincipal, with: entry)
            return entry.workSelection
        }
        inFlightWorkSelectionTasks[agentPrincipal] = task
        return await task.value
    }

    /// Shared `work_subscription_read` for one plan, coalesced across all agents, pickers,
    /// and `LiveAssistantProjections`, with its own independent per-source timeout.
    public func planMachines(for plan: AccountPlan,
                             force: Bool = false,
                             budget: PhoneModelPickerRead = .init()) async -> [WorkPlanMachine]? {
        guard isScopeCurrent(), allowsWorkReads(), let transport else { return nil }
        if !force, let cached = freshPlanMachines(for: plan) {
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
            let value = await existing.value
            guard current(), !Task.isCancelled else { return nil }
            return value
        }
        let startAccountEpoch = accountEpoch
        let task = Task<[WorkPlanMachine]?, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation {
                    self.inFlightPlanMachineTasks[plan] = nil
                }
            }
            let answer = await budget.withinSource {
                try? await transport.readWorkMachines(plan, current)
            } ?? nil
            guard current(), !Task.isCancelled else { return nil }
            if let answer {
                self.accountPlanMachines[plan] = answer
                self.accountPlanMachineStates[plan] = .ready
                if self.accountEpoch == startAccountEpoch {
                    self.planMachinesLoadedAt[plan] = self.now()
                }
            } else {
                // Preserve last verified machines on transient failure; surface explicit `.failed`.
                self.accountPlanMachineStates[plan] = .failed
            }
            return answer
        }
        inFlightPlanMachineTasks[plan] = task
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
        inFlightAccountTask?.cancel()
        inFlightAccountTask = nil
        inFlightAccountOnlyTask?.cancel()
        inFlightAccountOnlyTask = nil
        for task in inFlightPlanMachineTasks.values { task.cancel() }
        inFlightPlanMachineTasks.removeAll()
        for task in inFlightAgentTasks.values { task.cancel() }
        inFlightAgentTasks.removeAll()
        for task in inFlightWorkSelectionTasks.values { task.cancel() }
        inFlightWorkSelectionTasks.removeAll()
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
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
        inFlightAgentTasks[agentPrincipal]?.cancel()
        inFlightAgentTasks[agentPrincipal] = nil
        inFlightWorkSelectionTasks[agentPrincipal]?.cancel()
        inFlightWorkSelectionTasks[agentPrincipal] = nil
    }

    private func resetInMemory(resetStartupReads: Bool) {
        scopeGeneration &+= 1
        workGeneration &+= 1
        for task in inFlightAgentTasks.values { task.cancel() }
        inFlightAgentTasks.removeAll()
        for task in inFlightWorkSelectionTasks.values { task.cancel() }
        inFlightWorkSelectionTasks.removeAll()
        inFlightAccountTask?.cancel()
        inFlightAccountTask = nil
        inFlightAccountOnlyTask?.cancel()
        inFlightAccountOnlyTask = nil
        for task in inFlightPlanMachineTasks.values { task.cancel() }
        inFlightPlanMachineTasks.removeAll()
        for picker in workPickers.values { picker.retire() }
        workPickers.removeAll()
        accountState.retire()
        entries.removeAll()
        accountPlanMachines.removeAll()
        accountPlanMachineStates.removeAll()
        accountLoadedAt = nil
        planMachinesLoadedAt.removeAll()
        bootstrapValidators.removeAll()
        bootstrapEndpointUnsupported = false
        accountEpoch &+= 1
        if resetStartupReads {
            WorkStartupReads.shared.reset()
        }
    }

    private func freshPlanMachines(for plan: AccountPlan) -> [WorkPlanMachine]? {
        guard accountPlanMachineStates[plan] == .ready,
              let loadedAt = planMachinesLoadedAt[plan],
              loadedAt.duration(to: now()) < ttl,
              let machines = accountPlanMachines[plan] else { return nil }
        return machines
    }

    private func warmAccountStateOnly(force: Bool, within budget: PhoneModelPickerRead) async {
        guard isScopeCurrent(), let transport else { return }
        if !force, isAccountFresh() { return }
        if !force, let existing = inFlightAccountOnlyTask {
            await existing.value
            return
        }
        let generation = scopeGeneration
        let startEpoch = accountEpoch
        let task = Task<Void, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation {
                    self.inFlightAccountOnlyTask = nil
                }
            }
            let reads = transport.readAccount()
            await self.accountState.reload(reads, within: budget)
            guard self.scopeGeneration == generation, self.isScopeCurrent(),
                  self.accountEpoch == startEpoch, !Task.isCancelled else { return }
            self.accountLoadedAt = self.now()
        }
        inFlightAccountOnlyTask = task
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
           let value = await existing.value {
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
            let value = await existing.value
            guard scopeGeneration == generation,
                  workGeneration == expectedWorkGeneration,
                  isCurrent(), !Task.isCancelled else { return nil }
            return value
        }
        let task = Task<WorkModelSelectionSnapshot?, Never> { @MainActor in
            defer {
                if self.scopeGeneration == generation {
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
        inFlightWorkSelectionTasks[agentPrincipal] = task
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
        picker.applyBootstrap(
            selection: entry.workSelection,
            selectionState: entry.workSelectionState,
            eligibility: entry.planEligibility,
            eligibilityState: entry.planEligibilityState,
            machines: entry.planMachines,
            machineStates: entry.planMachineStates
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
        guard entry.workSelectionState == .ready, entry.workSelection?.selection == nil else { return }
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
