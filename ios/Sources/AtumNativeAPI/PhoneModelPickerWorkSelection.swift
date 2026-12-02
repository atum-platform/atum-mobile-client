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
    public fileprivate(set) var saveState: SaveState = .idle
    public fileprivate(set) var planEligibility: WorkPlanEligibilitySnapshot?
    /// Each selectable plan's Macs from the owner's Work subscription read
    /// (desktop `agentPlans.machines`). A plan whose read failed has none,
    /// so its rows stay choosable, as before.
    public fileprivate(set) var planMachines: [AccountPlan: [WorkPlanMachine]] = [:]
    /// The plan-eligibility read's own state: the phone's counterpart of the
    /// desktop's `readAgentPlans` settling (pending, a value, or `null`).
    public fileprivate(set) var eligibilityState: PhoneModelPickerReadState = .unavailable

    public var readySnapshot: WorkModelSelectionSnapshot? {
        readState == .ready ? snapshot : nil
    }

    public var eligibility: WorkModelEligibility {
        guard planEligibility != nil else { return .unknown }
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
    /// work-route/1.5: the same write naming the Mac (`.automatic` clears it).
    public typealias WriteMac = @MainActor (NativeID, WorkModelSelection, WorkMacChoice, Int64, NativeDispatchGate)
        async throws -> WorkModelSelectionWriteResult
    public typealias ReadMachines = @MainActor (AccountPlan, NativeDispatchGate) async throws -> [WorkPlanMachine]

    let read: Read
    let readEligibility: ReadEligibility
    let write: Write
    let writeMac: WriteMac?
    let readMachines: ReadMachines?

    public init(read: @escaping Read, readEligibility: @escaping ReadEligibility, write: @escaping Write,
                writeMac: WriteMac? = nil, readMachines: ReadMachines? = nil) {
        self.read = read
        self.readEligibility = readEligibility
        self.write = write
        self.writeMac = writeMac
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
        writeMac = { agent, selection, mac, revision, isCurrent in
            let result = try await client.setWorkSelection(agentPrincipal: agent, selection: selection, mac: mac,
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
    public typealias WriteMac = @MainActor (WorkModelSelection, WorkMacChoice, Int64, NativeDispatchGate)
        async throws -> WorkModelSelectionWriteResult

    public let agentPrincipal: NativeID
    public var value: PhoneModelPickerWorkSelectionState? { scopeIsCurrent ? state : nil }
    public var rows: [PhoneModelPickerProjection.WorkRow] { PhoneModelPickerProjection.workRows(state: value) }
    /// The "Runs on" section, or nil when it is hidden.
    public var runsOn: PhoneModelPickerProjection.WorkRunsOn? {
        writeMac == nil ? nil : PhoneModelPickerProjection.workRunsOn(state: value)
    }

    private let readSelection: ReadSelection
    private let readEligibility: ReadEligibility
    private let writeSelection: WriteSelection
    private let writeMac: WriteMac?
    private let readMachines: WorkSelectionCalls.ReadMachines?
    private let isCurrent: NativeDispatchGate
    private var state = PhoneModelPickerWorkSelectionState()
    private var retired = false
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var reloadTask: (generation: UInt64, task: Task<Void, Never>)?

    private var scopeIsCurrent: Bool { !retired && isCurrent() }

    public convenience init(agentPrincipal: NativeID, client: NativeDomainClient,
                            isCurrent: @escaping NativeDispatchGate) {
        self.init(agentPrincipal: agentPrincipal, calls: WorkSelectionCalls(client: client), isCurrent: isCurrent)
    }

    public convenience init(agentPrincipal: NativeID, calls: WorkSelectionCalls,
                            isCurrent: @escaping NativeDispatchGate) {
        self.init(agentPrincipal: agentPrincipal,
                  readSelection: { try await calls.read(agentPrincipal, $0) },
                  readEligibility: { try await calls.readEligibility(agentPrincipal, $0) },
                  writeSelection: { selection, revision, current in
                      try await calls.write(agentPrincipal, selection, revision, current)
                  },
                  writeMac: calls.writeMac.map { write in
                      { selection, mac, revision, current in
                          try await write(agentPrincipal, selection, mac, revision, current)
                      }
                  },
                  readMachines: calls.readMachines,
                  isCurrent: isCurrent)
    }

    public init(agentPrincipal: NativeID, readSelection: @escaping ReadSelection,
                readEligibility: @escaping ReadEligibility, writeSelection: @escaping WriteSelection,
                writeMac: WriteMac? = nil, readMachines: WorkSelectionCalls.ReadMachines? = nil,
                isCurrent: @escaping NativeDispatchGate) {
        self.agentPrincipal = agentPrincipal
        self.readSelection = readSelection
        self.readEligibility = readEligibility
        self.writeSelection = writeSelection
        self.writeMac = writeMac
        self.readMachines = readMachines
        self.isCurrent = isCurrent
    }

    public func reload(within budget: PhoneModelPickerRead = .init()) async {
        while scopeIsCurrent, !Task.isCancelled {
            if case .saving = state.saveState { return }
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
                state.planEligibility = nil
                async let selection = refreshSelection(within: budget, isCurrent: current)
                async let eligibility: Void = refreshEligibility(within: budget, isCurrent: current)
                _ = await (selection, eligibility)
            }
            reloadTask = (mine, task)
            await task.value
            return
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
        generation &+= 1
        state.snapshot = snapshot
        state.readState = confirmed ? .ready : .unavailable
        state.saveState = .idle
    }

    /// A destination write has its own revision. Read the Work row again
    /// before confirming which route answers.
    public func invalidateSelectionRead() {
        guard scopeIsCurrent else { return }
        if case .saving = state.saveState { return }
        generation &+= 1
        state.readState = .unavailable
    }

    public func save(_ choice: WorkModelSelection) async {
        await save(choice, replacing: nil)
    }

    public func changeEffort(to effort: ManagedModelEffort) async {
        guard let saved = state.readySnapshot?.selection,
              PhoneModelPickerProjection.workThinking(value)?.canChange(to: effort) == true,
              let choice = WorkModelSelection(plan: saved.plan, model: saved.model, effort: effort) else { return }
        await save(choice, replacing: saved)
    }

    /// work-route/1.5: names the Mac that serves the saved plan, or returns
    /// it to Automatic. The model and its level stay as saved; a Mac the
    /// ranked list does not carry is never written (an asleep Mac is listed).
    public func chooseMac(_ mac: WorkMacChoice) async {
        guard let runsOn, runsOn.chosen != mac, let saved = state.readySnapshot?.selection else { return }
        if case let .mac(id) = mac, !runsOn.macs.contains(where: { $0.id == id }) { return }
        await save(saved, replacing: saved, mac: mac)
    }

    private func save(_ choice: WorkModelSelection, replacing previous: WorkModelSelection?,
                      mac: WorkMacChoice? = nil) async {
        guard scopeIsCurrent, !Task.isCancelled, state.eligibility.allows(choice) else { return }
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
            let current: NativeDispatchGate = { self.owns(mine) && isLatest() }
            defer {
                if self.owns(mine), !isLatest() { self.state.readState = .unavailable }
            }
            await self.performSave(choice, replacing: previous, mac: mac, while: current)
        }
    }

    private func performSave(_ choice: WorkModelSelection, replacing previous: WorkModelSelection?,
                             mac: WorkMacChoice? = nil, while current: @escaping NativeDispatchGate) async {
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
        if current(), state.planEligibility == nil, !Task.isCancelled {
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
                        let gate: NativeDispatchGate = { canWrite() && !cancelled.withLock { $0 } }
                        if let mac, let writeMac = self.writeMac {
                            return try await writeMac(choice, mac, revision, gate)
                        }
                        return try await self.writeSelection(choice, revision, gate)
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
            guard current() else { return }
            guard !Task.isCancelled else {
                state.readState = .failed
                return
            }
            if case let .saved(saved) = result {
                state.snapshot = .init(revision: saved.revision, selection: saved.selection, efforts: base.efforts,
                                       deviceServiceID: saved.deviceServiceID)
                state.readState = .ready
                return
            }

            guard attempt == 0 else {
                state.readState = .failed
                state.saveState = .failed(.conflict)
                return
            }
            let latest = await refreshSelection(within: .init(), isCurrent: current)
            guard current(), !Task.isCancelled else { return }
            if latest?.selection == choice, mac.map({ latest?.mac == $0 }) ?? true { return }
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
        state.readState = .loading
        let answer = await budget.withinSource {
            try? await self.readSelection(isCurrent)
        } ?? nil
        guard isCurrent() else { return nil }
        guard !Task.isCancelled else {
            state.readState = .unavailable
            return nil
        }
        guard let snapshot = answer else {
            state.readState = .failed
            return nil
        }
        guard accepts(snapshot) else {
            state.readState = previousReadState == .ready ? .ready : .failed
            return nil
        }
        state.snapshot = snapshot
        state.readState = .ready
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
            return
        }
        state.planEligibility = answer
        state.eligibilityState = answer == nil ? .failed : .ready
        if machines { await refreshMachines(for: answer, within: budget, isCurrent: isCurrent) }
    }

    /// Desktop `agentPlans.machines`: each selectable plan's Macs, so a model
    /// whose Macs are all off waits and every plan row can name its Macs.
    private func refreshMachines(for eligibility: WorkPlanEligibilitySnapshot?, within budget: PhoneModelPickerRead,
                                 isCurrent: @escaping NativeDispatchGate) async {
        guard let readMachines, let eligibility else {
            state.planMachines = [:]
            return
        }
        let plans = eligibility.plans.compactMap { $0.status == .selectable ? AccountPlan(rawValue: $0.plan) : nil }
        var machines: [AccountPlan: [WorkPlanMachine]] = [:]
        for plan in plans {
            let answer = await budget.withinSource {
                try? await readMachines(plan, isCurrent)
            } ?? nil
            guard isCurrent(), !Task.isCancelled else { return }
            if let answer { machines[plan] = answer }
        }
        state.planMachines = machines
    }

    /// Reads the saved plan's Mac facts (names, awake) once that plan ranks
    /// two or more Macs: the only case the "Runs on" section is drawn.
    private func refreshMachines(within budget: PhoneModelPickerRead, isCurrent: @escaping NativeDispatchGate) async {
        guard let readMachines, isCurrent(), !Task.isCancelled else { return }
        guard let plan = state.readySnapshot?.selection?.plan,
              (state.planEligibility?.plans.first { $0.plan == plan.rawValue }?.machines?.count ?? 0) >= 2 else {
            state.planMachines = nil
            return
        }
        let answer = await budget.withinSource { try? await readMachines(plan, isCurrent) } ?? nil
        guard isCurrent(), !Task.isCancelled else { return }
        state.planMachines = answer
    }
}
