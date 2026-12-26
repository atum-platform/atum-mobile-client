import Foundation
import Observation
import os

public struct PhoneModelPickerRefresh: Equatable, Sendable {
    private let isActive: Bool
    private let isVisible: Bool

    public init(isActive: Bool, isVisible: Bool) {
        self.isActive = isActive
        self.isVisible = isVisible
    }

    private var canRead: Bool { isActive && isVisible }

    public func shouldRead(after previous: Self) -> Bool { canRead && !previous.canRead }
}

public enum WorkModelEligibility: Equatable, Sendable {
    case unknown
    case known(Set<WorkModelSelection>)

    public func allows(_ selection: WorkModelSelection) -> Bool {
        guard case let .known(models) = self else { return false }
        return models.contains { $0.matchesModel(selection) }
    }
}

public struct PhoneModelPickerWorkSelectionState: Equatable, Sendable {
    public enum SaveFailure: Equatable, Sendable { case conflict, other }
    public enum SaveState: Equatable, Sendable {
        case idle
        case saving(WorkModelSelection)
        case failed(SaveFailure)
    }

    public fileprivate(set) var snapshot: WorkModelSelectionSnapshot?
    public fileprivate(set) var readState: PhoneModelPickerReadState = .unavailable
    /// True when `snapshot` is a preserved SWR cache entry whose most recent
    /// refresh failed (keeping display stable while strict write confirmation
    /// and `readySnapshot` fail closed until a fresh readback succeeds).
    public fileprivate(set) var isSelectionStale: Bool = false
    public fileprivate(set) var saveState: SaveState = .idle
    public fileprivate(set) var planEligibility: WorkPlanEligibilitySnapshot?
    /// Each selectable plan's Macs from the owner's Work subscription read
    /// (desktop `agentPlans.machines`). Retained on transient refresh failures
    /// with explicit failure state in `planMachineStates` rather than wiping to empty.
    public fileprivate(set) var planMachines: [AccountPlan: [WorkPlanMachine]] = [:]
    /// Per-plan machine read status so transient failures surface explicitly
    /// without erasing the last verified machine list.
    public fileprivate(set) var planMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]
    /// The plan-eligibility read's own state: the phone's counterpart of the
    /// desktop's `readAgentPlans` settling (pending, a value, or `null`).
    public fileprivate(set) var eligibilityState: PhoneModelPickerReadState = .unavailable
    /// True when `planEligibility` is a preserved SWR cache entry whose most
    /// recent refresh failed (keeping display/greyed stable while write
    /// eligibility fails closed).
    public fileprivate(set) var isEligibilityDegraded: Bool = false
    /// Plans whose most recent machine refresh failed transiently while
    /// preserving cached machine rows.
    public fileprivate(set) var degradedMachinePlans: Set<AccountPlan> = []

    /// True when showing a preserved eligibility snapshot after a failed refresh.
    public var isEligibilityStale: Bool {
        planEligibility != nil && (eligibilityState == .failed || isEligibilityDegraded)
    }

    /// Plans whose latest machine refresh failed (last verified machines preserved).
    public var failedMachinePlans: Set<AccountPlan> {
        Set(planMachineStates.compactMap { $0.value == .failed ? $0.key : nil }).union(degradedMachinePlans)
    }

    public var readySnapshot: WorkModelSelectionSnapshot? {
        readState == .ready && !isSelectionStale ? snapshot : nil
    }

    public var eligibility: WorkModelEligibility {
        guard eligibilityState == .ready, !isEligibilityDegraded, planEligibility != nil else { return .unknown }
        return .known(Set(selectableModels.map(\.choice)))
    }

    var selectableModels: [(choice: WorkModelSelection, name: String)] {
        (planEligibility?.plans ?? []).flatMap { row -> [(WorkModelSelection, String)] in
            guard row.status == .selectable, let plan = AccountPlan(rawValue: row.plan) else { return [] }
            return row.models.compactMap { model in
                WorkModelSelection(plan: plan, model: model.id).map { ($0, model.displayName) }
            }
        }
    }
}

/// Orders in-flight intents per assistant across picker and client lifetimes.
@MainActor private final class WorkSelectionWriteQueue {
    private static var active: [NativeID: WorkSelectionWriteQueue] = [:]
    private var latest: UUID
    private var pending: CheckedContinuation<Bool, Never>?

    private init(latest: UUID) { self.latest = latest }

    static func run(for assistant: NativeID, onQueued: () -> Void,
                    _ work: (_ isLatest: @escaping NativeDispatchGate) async -> Void) async {
        let intent = UUID()
        let queue: WorkSelectionWriteQueue
        if let running = active[assistant] {
            queue = running
            queue.latest = intent
            onQueued()
            let promoted = await withCheckedContinuation { next in
                queue.pending?.resume(returning: false)
                queue.pending = next
            }
            guard promoted else { return }
        } else {
            queue = WorkSelectionWriteQueue(latest: intent)
            active[assistant] = queue
        }
        defer {
            if let next = queue.pending {
                queue.pending = nil
                next.resume(returning: true)
            } else {
                active[assistant] = nil
            }
        }
        guard queue.latest == intent, !Task.isCancelled else { return }
        await work { queue.latest == intent }
    }
}

/// Owner calls shared by the live client and the scripted picker.
public struct WorkSelectionCalls {
    public typealias Read = @MainActor (NativeID, NativeDispatchGate) async throws
        -> WorkModelSelectionSnapshot
    public typealias ReadEligibility = @MainActor (NativeID, NativeDispatchGate) async throws
        -> WorkPlanEligibilitySnapshot
    public typealias Write = @MainActor (NativeID, WorkModelSelection, Int64, NativeDispatchGate) async throws
        -> WorkModelSelectionWriteResult
    public typealias ReadMachines = @MainActor (AccountPlan, NativeDispatchGate) async throws -> [WorkPlanMachine]

    let read: Read
    let readEligibility: ReadEligibility
    let write: Write
    let readMachines: ReadMachines?

    public init(read: @escaping Read, readEligibility: @escaping ReadEligibility, write: @escaping Write,
                readMachines: ReadMachines? = nil) {
        self.read = read
        self.readEligibility = readEligibility
        self.write = write
        self.readMachines = readMachines
    }

    /// `readsMachines`: also read each selectable plan's Macs (the live app);
    /// off by default so a caller that only selects sends no extra request.
    @MainActor public init(client: NativeDomainClient, readsMachines: Bool = false,
                           didSave: @escaping @MainActor () -> Void = {}) {
        read = { agent, isCurrent in try await client.workSelection(agentPrincipal: agent, isCurrent: isCurrent) }
        readEligibility = { agent, isCurrent in
            try await client.workPlanEligibility(agentPrincipal: agent, isCurrent: isCurrent)
        }
        write = { agent, selection, revision, isCurrent in
            let result = try await client.setWorkSelection(agentPrincipal: agent, selection: selection,
                                                          expectedRevision: revision, isCurrent: isCurrent)
            if case .saved = result { didSave() }
            return result
        }
        if readsMachines {
            readMachines = { plan, isCurrent in try await client.workPlanMachines(plan: plan, isCurrent: isCurrent) }
        } else {
            readMachines = nil
        }
    }
}

/// One picker's Work state for a single assistant and live owner session.
@available(macOS 14.0, *)
@MainActor @Observable
public final class PhoneModelPickerWorkSelection {
    public typealias ReadSelection = @MainActor (NativeDispatchGate) async throws -> WorkModelSelectionSnapshot
    public typealias ReadEligibility = @MainActor (NativeDispatchGate) async throws -> WorkPlanEligibilitySnapshot
    public typealias WriteSelection = @MainActor (WorkModelSelection, Int64, NativeDispatchGate) async throws
        -> WorkModelSelectionWriteResult

    public let agentPrincipal: NativeID
    public var value: PhoneModelPickerWorkSelectionState? { scopeIsCurrent ? state : nil }
    public var rows: [PhoneModelPickerProjection.WorkRow] { PhoneModelPickerProjection.workRows(state: value) }

    private let readSelection: ReadSelection
    private let readEligibility: ReadEligibility
    private let writeSelection: WriteSelection
    private let readMachines: WorkSelectionCalls.ReadMachines?
    private let isCurrent: NativeDispatchGate
    private let onSaveCompleted: (@MainActor (WorkModelSelectionSnapshot, @escaping NativeDispatchGate) -> Void)?
    private let onWriteInvalidated: (@MainActor () -> Void)?
    private var state = PhoneModelPickerWorkSelectionState()
    private var retired = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var reloadTask: (generation: UInt64, task: Task<Void, Never>)?
    // A store-owned picker refreshes all domains together, including the
    // agent's ranked Macs. Standalone pickers use their individual reads.
    @ObservationIgnored var reloadBootstrap: (@MainActor (PhoneModelPickerRead) async -> Void)?

    private var scopeIsCurrent: Bool { !retired && isCurrent() }

    public convenience init(agentPrincipal: NativeID, client: NativeDomainClient,
                            isCurrent: @escaping NativeDispatchGate) {
        self.init(agentPrincipal: agentPrincipal, calls: WorkSelectionCalls(client: client), isCurrent: isCurrent)
    }

    public convenience init(agentPrincipal: NativeID, calls: WorkSelectionCalls,
                            isCurrent: @escaping NativeDispatchGate,
                            onSaveCompleted: (@MainActor (WorkModelSelectionSnapshot, @escaping NativeDispatchGate) -> Void)? = nil,
                            onWriteInvalidated: (@MainActor () -> Void)? = nil) {
        self.init(agentPrincipal: agentPrincipal,
                  readSelection: { try await calls.read(agentPrincipal, $0) },
                  readEligibility: { try await calls.readEligibility(agentPrincipal, $0) },
                  writeSelection: { selection, revision, current in
                      try await calls.write(agentPrincipal, selection, revision, current)
                  },
                  readMachines: calls.readMachines,
                  isCurrent: isCurrent,
                  onSaveCompleted: onSaveCompleted,
                  onWriteInvalidated: onWriteInvalidated)
    }

    public init(agentPrincipal: NativeID, readSelection: @escaping ReadSelection,
                readEligibility: @escaping ReadEligibility, writeSelection: @escaping WriteSelection,
                readMachines: WorkSelectionCalls.ReadMachines? = nil,
                isCurrent: @escaping NativeDispatchGate,
                onSaveCompleted: (@MainActor (WorkModelSelectionSnapshot, @escaping NativeDispatchGate) -> Void)? = nil,
                onWriteInvalidated: (@MainActor () -> Void)? = nil) {
        self.agentPrincipal = agentPrincipal
        self.readSelection = readSelection
        self.readEligibility = readEligibility
        self.writeSelection = writeSelection
        self.readMachines = readMachines
        self.isCurrent = isCurrent
        self.onSaveCompleted = onSaveCompleted
        self.onWriteInvalidated = onWriteInvalidated
    }

    public func reload(within budget: PhoneModelPickerRead = .init()) async {
        while scopeIsCurrent, !Task.isCancelled {
            if case .saving = state.saveState { return }
            if let reloadBootstrap {
                await reloadBootstrap(budget)
                return
            }
            if let running = reloadTask {
                await running.task.value
                if generation == running.generation { return }
                // A pick superseded this read. A post-write reload needs a fresh read.
                continue
            }
            generation &+= 1
            let mine = generation
            let current: NativeDispatchGate = { self.owns(mine) }
            let task = Task {
                defer { reloadTask = nil }
                guard current() else { return }
                // Retain last verified eligibility & machines while refreshing
                // so transient failures never wipe verified state to nil.
                async let selection = refreshSelection(within: budget, isCurrent: current)
                async let eligibility: Void = refreshEligibility(within: budget, isCurrent: current)
                _ = await (selection, eligibility)
            }
            reloadTask = (mine, task)
            await task.value
            return
        }
    }

    /// Hydrates this picker from a shared bootstrap snapshot (e.g. `LiveModelBootstrapStore`
    /// or Slice 3B's single-call `model-bootstrap` response) without wiping newer local state.
    public func applyBootstrap(selection: WorkModelSelectionSnapshot?,
                               selectionState: PhoneModelPickerReadState,
                               selectionDegraded: Bool = false,
                               eligibility: WorkPlanEligibilitySnapshot?,
                               eligibilityState: PhoneModelPickerReadState,
                               eligibilityDegraded: Bool = false,
                               machines: [AccountPlan: [WorkPlanMachine]],
                               machineStates: [AccountPlan: PhoneModelPickerReadState],
                               degradedMachinePlans: Set<AccountPlan> = []) {
        guard scopeIsCurrent else { return }
        if case .saving = state.saveState { return }
        if let selection, accepts(selection) {
            state.snapshot = selection
            state.readState = selectionState
            state.isSelectionStale = selectionDegraded || selectionState == .failed
        } else if selection == nil, selectionState == .unavailable {
            state.snapshot = nil
            state.readState = .unavailable
            state.isSelectionStale = false
        } else if selection == nil, state.snapshot == nil {
            state.readState = selectionState
            state.isSelectionStale = false
        } else if selectionState == .failed || selectionDegraded {
            if selectionState == .failed {
                state.readState = .failed
            }
            state.isSelectionStale = state.snapshot != nil
        }
        if let eligibility {
            state.planEligibility = eligibility
            state.eligibilityState = eligibilityState
            state.isEligibilityDegraded = eligibilityDegraded || eligibilityState == .failed
        } else if eligibilityState == .failed || eligibilityDegraded {
            if eligibilityState == .failed {
                state.eligibilityState = .failed
            }
            state.isEligibilityDegraded = state.planEligibility != nil
        } else if state.planEligibility == nil {
            state.eligibilityState = eligibilityState
            state.isEligibilityDegraded = false
        }
        if !machines.isEmpty || eligibility != nil {
            for (plan, list) in machines {
                state.planMachines[plan] = list
            }
            for (plan, status) in machineStates {
                state.planMachineStates[plan] = status
            }
            state.degradedMachinePlans = degradedMachinePlans
            if let eligibility {
                let selectable = Set(eligibility.plans.compactMap {
                    $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil
                })
                state.planMachines = state.planMachines.filter { selectable.contains($0.key) }
                state.planMachineStates = state.planMachineStates.filter { selectable.contains($0.key) }
                state.degradedMachinePlans = state.degradedMachinePlans.filter { selectable.contains($0) }
            }
        } else {
            for (plan, status) in machineStates {
                state.planMachineStates[plan] = status
            }
            state.degradedMachinePlans = degradedMachinePlans
        }
    }

    /// A choice acknowledged by the server in another picker, or a cloud
    /// write that cleared Work at the same managed choice revision.
    public func recordSavedSelection(_ snapshot: WorkModelSelectionSnapshot) {
        record(snapshot, confirmed: snapshot.selection != nil)
    }

    public func recordConfirmedSelection(_ snapshot: WorkModelSelectionSnapshot) {
        record(snapshot, confirmed: true)
    }

    private func record(_ snapshot: WorkModelSelectionSnapshot, confirmed: Bool) {
        guard scopeIsCurrent, accepts(snapshot) else { return }
        let preservedEfforts = (snapshot.efforts.isEmpty && snapshot.selection != nil)
            ? (state.snapshot?.efforts ?? [])
            : snapshot.efforts
        let reconciled = WorkModelSelectionSnapshot(
            revision: snapshot.revision,
            selection: snapshot.selection,
            efforts: preservedEfforts
        )
        let targetReadState: PhoneModelPickerReadState = confirmed ? .ready : .unavailable
        if state.saveState == .idle, state.readState == targetReadState, !state.isSelectionStale,
           state.snapshot == reconciled {
            return
        }
        generation &+= 1
        state.snapshot = reconciled
        state.readState = targetReadState
        state.isSelectionStale = false
        state.saveState = .idle
    }

    /// A destination write has its own revision. Read the Work row again
    /// before confirming which route answers.
    public func invalidateSelectionRead() {
        guard scopeIsCurrent else { return }
        if case .saving = state.saveState { return }
        generation &+= 1
        state.readState = .unavailable
        state.isSelectionStale = false
    }

    public func save(_ choice: WorkModelSelection,
                     isWriteCurrent: @escaping NativeDispatchGate = { true }) async {
        await save(choice, replacing: nil, isWriteCurrent: isWriteCurrent)
    }

    public func changeEffort(to effort: ManagedModelEffort,
                             isWriteCurrent: @escaping NativeDispatchGate = { true }) async {
        guard let saved = state.readySnapshot?.selection,
              PhoneModelPickerProjection.workThinking(value)?.canChange(to: effort) == true,
              let choice = WorkModelSelection(plan: saved.plan, model: saved.model, effort: effort) else { return }
        await save(choice, replacing: saved, isWriteCurrent: isWriteCurrent)
    }

    private func save(_ choice: WorkModelSelection, replacing previous: WorkModelSelection?,
                      isWriteCurrent: @escaping NativeDispatchGate) async {
        guard scopeIsCurrent, isWriteCurrent(), !Task.isCancelled, state.eligibility.allows(choice) else { return }
        generation &+= 1
        let mine = generation
        state.saveState = .saving(choice)
        defer {
            if owns(mine), case .saving = state.saveState { state.saveState = .idle }
        }

        await WorkSelectionWriteQueue.run(for: agentPrincipal, onQueued: {
            // The prior write can change the revision before this pick runs.
            state.readState = .unavailable
        }) { isLatest in
            let current: NativeDispatchGate = { self.owns(mine) && isLatest() && isWriteCurrent() }
            defer {
                if self.owns(mine), !isLatest() { self.state.readState = .unavailable }
            }
            await self.performSave(choice, replacing: previous, while: current)
        }
    }

    private func performSave(_ choice: WorkModelSelection, replacing previous: WorkModelSelection?,
                             while current: @escaping NativeDispatchGate) async {
        var base: WorkModelSelectionSnapshot
        if let ready = state.readySnapshot {
            base = ready
        } else {
            guard let first = await refreshSelection(within: .init(), isCurrent: current) else {
                if current(), !Task.isCancelled { state.saveState = .failed(.other) }
                return
            }
            base = first
        }

        // A publication can expire while the picker is open.
        await refreshEligibility(within: .init(), machines: false, isCurrent: current)
        let canWrite: NativeDispatchGate = {
            current() && self.state.eligibility.allows(choice)
                && (choice.effort.map { self.state.readySnapshot?.efforts.contains($0) == true } ?? true)
        }
        if current(), state.eligibilityState != .ready, !Task.isCancelled {
            state.saveState = .failed(.other)
        }
        for attempt in 0...1 {
            guard canWrite(), !Task.isCancelled else { return }
            guard previous == nil || base.selection == previous else {
                state.saveState = .failed(.conflict)
                return
            }
            let result: WorkModelSelectionWriteResult
            do {
                let revision = base.revision
                // Keep the queue occupied until the transport settles, even
                // when a caller cancels or a newer pick withdraws retries.
                let cancelled = OSAllocatedUnfairLock(initialState: false)
                result = try await withTaskCancellationHandler {
                    try await Task { @MainActor in
                        try await self.writeSelection(choice, revision) {
                            canWrite() && !cancelled.withLock { $0 }
                        }
                    }.value
                } onCancel: {
                    cancelled.withLock { $0 = true }
                }
            } catch {
                guard current() else { return }
                if !Task.isCancelled { state.saveState = .failed(.other) }
                state.readState = .failed
                return
            }
            if case let .saved(saved) = result {
                let reconciled = WorkModelSelectionSnapshot(
                    revision: saved.revision,
                    selection: saved.selection,
                    efforts: saved.efforts.isEmpty ? base.efforts : saved.efforts
                )
                guard current(), !Task.isCancelled else {
                    if scopeIsCurrent {
                        state.readState = .unavailable
                        onWriteInvalidated?()
                    }
                    return
                }
                state.snapshot = reconciled
                state.readState = .ready
                state.isSelectionStale = false
                onSaveCompleted?(reconciled, current)
                return
            }
            guard current() else { return }
            guard !Task.isCancelled else {
                state.readState = .failed
                return
            }

            guard attempt == 0 else {
                state.readState = .failed
                state.saveState = .failed(.conflict)
                return
            }
            let latest = await refreshSelection(within: .init(), isCurrent: current)
            guard current(), !Task.isCancelled else { return }
            if latest?.selection == choice { return }
            guard let latest, latest.revision > base.revision, canWrite() else {
                state.saveState = .failed(.conflict)
                return
            }
            base = latest
        }
    }

    public func retire() {
        retired = true
        reloadTask?.task.cancel()
    }

    private func owns(_ operation: UInt64) -> Bool {
        generation == operation && scopeIsCurrent
    }

    private func accepts(_ snapshot: WorkModelSelectionSnapshot) -> Bool {
        guard let previous = state.snapshot else { return true }
        return snapshot.revision > previous.revision
            || (snapshot.revision == previous.revision && snapshot.selection == previous.selection)
    }

    private func refreshSelection(within budget: PhoneModelPickerRead, isCurrent: @escaping NativeDispatchGate) async
        -> WorkModelSelectionSnapshot? {
        guard isCurrent(), !Task.isCancelled else { return nil }
        let previousReadState = state.readState
        let previousSelectionStale = state.isSelectionStale
        state.readState = .loading
        let answer = await budget.withinSource {
            try? await self.readSelection(isCurrent)
        } ?? nil
        guard isCurrent() else { return nil }
        guard !Task.isCancelled else {
            state.readState = .unavailable
            state.isSelectionStale = false
            return nil
        }
        guard let snapshot = answer else {
            state.readState = .failed
            state.isSelectionStale = state.snapshot != nil
            return nil
        }
        guard accepts(snapshot) else {
            state.readState = previousReadState == .ready && !previousSelectionStale ? .ready : .failed
            state.isSelectionStale = state.readState != .ready && state.snapshot != nil
            return nil
        }
        state.snapshot = snapshot
        state.readState = .ready
        state.isSelectionStale = false
        return snapshot
    }

    /// `machines`: also re-read each selectable plan's Macs (a picker read;
    /// the save path's eligibility check skips it and keeps the last Macs).
    private func refreshEligibility(within budget: PhoneModelPickerRead, machines: Bool = true,
                                    isCurrent: @escaping NativeDispatchGate) async {
        guard isCurrent(), !Task.isCancelled else { return }
        state.eligibilityState = .loading
        let answer = await budget.withinSource {
            try? await self.readEligibility(isCurrent)
        } ?? nil
        guard isCurrent() else { return }
        guard !Task.isCancelled else {
            state.eligibilityState = .unavailable
            state.isEligibilityDegraded = false
            return
        }
        if let answer {
            state.planEligibility = answer
            state.eligibilityState = .ready
            state.isEligibilityDegraded = false
        } else {
            // Preserve the last verified eligibility snapshot on transient refresh failure
            // while surfacing explicit `.failed` status (never error-as-empty).
            state.eligibilityState = .failed
            state.isEligibilityDegraded = state.planEligibility != nil
        }
        if machines { await refreshMachines(for: answer, within: budget, isCurrent: isCurrent) }
    }

    /// Desktop `agentPlans.machines`: each selectable plan's Macs, so a model
    /// whose Macs are all off waits and every plan row can name its Macs.
    /// Runs every selectable plan's read in parallel with its own independent
    /// per-source timeout so plans #3-#4 are never starved by earlier reads.
    private func refreshMachines(for eligibility: WorkPlanEligibilitySnapshot?, within budget: PhoneModelPickerRead,
                                 isCurrent: @escaping NativeDispatchGate) async {
        guard readMachines != nil else { return }
        guard let eligibility else {
            for plan in state.planMachines.keys {
                state.planMachineStates[plan] = .failed
                state.degradedMachinePlans.insert(plan)
            }
            return
        }
        let plans = eligibility.plans.compactMap { $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil }
        for plan in plans {
            state.planMachineStates[plan] = .loading
        }
        let results: [(AccountPlan, [WorkPlanMachine]?)] = await withTaskGroup(
            of: (AccountPlan, [WorkPlanMachine]?).self
        ) { group in
            for plan in plans {
                group.addTask { [self] in
                    await self.readMachinesForPlan(plan, within: budget, isCurrent: isCurrent)
                }
            }
            var collected: [(AccountPlan, [WorkPlanMachine]?)] = []
            collected.reserveCapacity(plans.count)
            for await item in group {
                collected.append(item)
            }
            return collected
        }
        guard isCurrent(), !Task.isCancelled else { return }
        let selectableSet = Set(plans)
        var nextMachines = state.planMachines.filter { selectableSet.contains($0.key) }
        var nextStates = state.planMachineStates.filter { selectableSet.contains($0.key) }
        var nextDegraded = state.degradedMachinePlans.filter { selectableSet.contains($0) }
        for (plan, answer) in results {
            if let answer {
                nextMachines[plan] = answer
                nextStates[plan] = .ready
                nextDegraded.remove(plan)
            } else {
                // Keep the last verified machine snapshot on transient failure,
                // and mark this plan's read state explicitly as failed.
                nextStates[plan] = .failed
                nextDegraded.insert(plan)
            }
        }
        state.planMachines = nextMachines
        state.planMachineStates = nextStates
        state.degradedMachinePlans = nextDegraded
    }

    private func readMachinesForPlan(_ plan: AccountPlan, within budget: PhoneModelPickerRead,
                                     isCurrent: @escaping NativeDispatchGate) async -> (AccountPlan, [WorkPlanMachine]?) {
        guard let readMachines else { return (plan, nil) }
        let answer = await budget.withinSource {
            try? await readMachines(plan, isCurrent)
        } ?? nil
        return (plan, answer)
    }
}
