import AtumChat
import Foundation
import Observation

/// Each Mac's place in the saved order, joined by its full device ID. No
/// order (not read, or a failed read) ranks nothing and keeps the given order.
public struct WorkMacRanks: Equatable, Sendable {
    private let ranks: [String: Int]

    public init(_ order: [NativeID]?) {
        ranks = Dictionary((order ?? []).enumerated().map { ($1.rawValue, $0 + 1) }, uniquingKeysWith: { first, _ in first })
    }

    /// 1-based; nil for a Mac the saved order leaves out.
    public func rank(_ id: String) -> Int? { ranks[id] }

    /// Ranked Macs first, in rank order, then the others as they came.
    public func sorted<Host>(_ hosts: [Host], id: (Host) -> String) -> [Host] {
        hosts.enumerated().sorted { left, right in
            switch (ranks[id(left.element)], ranks[id(right.element)]) {
            case let (l?, r?): l < r
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): left.offset < right.offset
            }
        }.map(\.element)
    }
}

/// One Mac in the priority list. Its state and the company policy are kept
/// apart: neither is ever read from the other.
public struct WorkMacPriorityRow: Equatable, Sendable, Identifiable {
    public let id: NativeID
    /// Nil when this account's Mac list has no readable name for it.
    public let name: String?
    /// 1-based; nil for a Mac the saved order leaves out.
    public let rank: Int?
    /// Nil when the platform reported none.
    public let liveness: WorkMobileSyncLivenessState?
    /// Nil when it could not be read. Only `true` is company-only.
    public let companyRestricted: Bool?

    public init(id: NativeID, name: String?, rank: Int?, liveness: WorkMobileSyncLivenessState?,
                companyRestricted: Bool?) {
        self.id = id
        self.name = name
        self.rank = rank
        self.liveness = liveness
        self.companyRestricted = companyRestricted
    }

    /// The known facts, then one "Status unknown" when either is missing.
    public var badges: [MultiMacCopy.Key] {
        var badges: [MultiMacCopy.Key] = []
        switch liveness {
        case .online: badges.append(.priorityOnline)
        case .sleeping: badges.append(.priorityAsleep)
        case .offline: badges.append(.priorityOffline)
        case .unknown, nil: break
        }
        if companyRestricted == true { badges.append(.priorityCompanyOnly) }
        if liveness == nil || liveness == .unknown || companyRestricted == nil { badges.append(.priorityStatusUnknown) }
        return badges
    }

    /// A company-only Mac cannot join the list; one already on it can leave.
    public var canAdd: Bool { rank == nil && companyRestricted != true }
}

/// The owner's Mac priority: the verified order, this account's own Macs and
/// what the platform says about each. Memory only and bound to one account
/// and client; `reset` retires every answer still on its way.
///
/// The order on screen is always one the platform confirmed, or the one being
/// saved while `isSaving`. A failed read is `.readFailed`, never Automatic.
@available(macOS 14.0, *)
@MainActor @Observable
public final class WorkRelayPriorityStore {
    public enum Phase: Equatable, Sendable { case idle, loading, loaded, readFailed, denied }

    /// What came of the last save.
    public enum Notice: Equatable, Sendable {
        /// Saved. The Macs follow it from their next sync and turn.
        case savedPendingSync
        /// Another device saved first; the latest order is shown, nothing was resent.
        case conflict
        /// Not saved; the previous order still stands.
        case writeFailed
    }

    public struct Pin: Equatable, Sendable {
        public let deviceServiceID: NativeID
        public let macName: String?
    }

    public private(set) var phase = Phase.idle
    public private(set) var notice: Notice?
    public private(set) var isSaving = false
    /// This account's own Macs with a readable name, by device ID.
    public private(set) var macNames: [String: String] = [:]
    /// Bumped by every bind and reset.
    public private(set) var generation: UInt64 = 0

    private var priority: WorkRelayPriority?
    private var pendingOrder: [NativeID]?
    private var macs: [WorkMac]? {
        didSet {
            macNames = Dictionary((macs ?? []).compactMap { mac in mac.name.map { (mac.id.rawValue, $0) } },
                                  uniquingKeysWith: { first, _ in first })
        }
    }
    private var liveness: [NativeID: WorkMobileSyncLivenessState] = [:]
    private var companyRestricted: [NativeID: Bool] = [:]

    @ObservationIgnored private var api: (any WorkRelayPriorityAPI)?
    @ObservationIgnored private var loadSequence: UInt64 = 0
    @ObservationIgnored private var factsSequence: UInt64 = 0
    @ObservationIgnored private var failedOrder: [NativeID]?
    @ObservationIgnored private var namesInFlight = false
    /// Macs a fresh list did not know either, so a chat asks once for each.
    @ObservationIgnored private var unknownMacs: Set<String> = []

    public init() {}

    // MARK: Account scope

    public func bind(_ api: any WorkRelayPriorityAPI) {
        reset()
        self.api = api
    }

    /// Sign-out, account switch or a new client: nothing of the old account
    /// stays, and its late answers are dropped.
    public func reset() {
        generation &+= 1
        loadSequence &+= 1
        api = nil
        phase = .idle
        notice = nil
        isSaving = false
        priority = nil
        pendingOrder = nil
        failedOrder = nil
        macs = nil
        liveness = [:]
        companyRestricted = [:]
        namesInFlight = false
        unknownMacs = []
    }

    private func gate(_ expected: UInt64) -> NativeDispatchGate {
        { [weak self] in self?.generation == expected }
    }

    // MARK: Projection

    /// The order the platform last confirmed; nil while none is known. `[]`
    /// is Automatic.
    public var savedOrder: [NativeID]? { priority?.deviceOrder }

    /// The order to draw: the one being saved, else the confirmed one.
    public var order: [NativeID] { pendingOrder ?? priority?.deviceOrder ?? [] }

    /// Only after a verified read, never on a failure.
    public var isAutomatic: Bool { phase == .loaded && priority != nil && order.isEmpty }

    /// Only when a successful read found no Mac and no saved order.
    public var hasNoMacs: Bool { phase == .loaded && macs?.isEmpty == true && order.isEmpty }

    public var listedRows: [WorkMacPriorityRow] {
        order.enumerated().map { row($1, rank: $0 + 1) }
    }

    /// The owner's other Macs, which the platform tries last.
    public var unlistedRows: [WorkMacPriorityRow] {
        let listed = Set(order)
        return (macs ?? []).filter { !listed.contains($0.id) }.map { row($0.id, rank: nil) }
    }

    /// A custom order that leaves out a Mac which could answer.
    public var showsPartialNote: Bool {
        phase == .loaded && !order.isEmpty && unlistedRows.contains(where: \.canAdd)
    }

    private func row(_ id: NativeID, rank: Int?) -> WorkMacPriorityRow {
        WorkMacPriorityRow(id: id, name: macNames[id.rawValue], rank: rank, liveness: liveness[id],
                           companyRestricted: companyRestricted[id])
    }

    // MARK: Reads

    /// Reads the order and this account's Macs, then each Mac's state. The
    /// order counts only with a Mac list to name it by.
    public func load() async {
        guard let api, !isSaving else { return }
        let scope = generation, gate = gate(scope)
        loadSequence &+= 1
        let sequence = loadSequence
        factsSequence = sequence
        notice = nil
        failedOrder = nil
        if phase != .loaded { phase = .loading }

        async let orderRead = Self.answer { try await api.workRelayPriority(isCurrent: gate) }
        async let macsRead = Self.answer { try await api.workMacs(isCurrent: gate) }
        let (order, directory) = await (orderRead, macsRead)
        guard scope == generation, sequence == loadSequence else { return }
        if Task.isCancelled {
            if phase == .loading { phase = .idle }
            return
        }
        if case let .success(found) = directory { macs = found }
        switch order {
        case let .success(value) where macs != nil:
            priority = value
            phase = .loaded
        case .failure(WorkRelayPriorityFailure.denied):
            priority = nil
            phase = .denied
            return
        case .success, .failure:
            priority = nil
            phase = .readFailed
            return
        }
        await loadFacts(api, scope: scope, sequence: sequence)
    }

    /// State and policy, each from its own read. A failed one leaves its fact
    /// unknown; it is never filled in from the other.
    private func loadFacts(_ api: any WorkRelayPriorityAPI, scope: UInt64, sequence: UInt64) async {
        let gate = gate(scope), ids = (macs ?? []).map(\.id)
        async let states = Self.answer { try await api.workMacLiveness(isCurrent: gate) }
        async let policies = BoundedConcurrency.map(ids, limit: 4) { id in
            await Self.answer { try await api.workMacIsCompanyOnly(id, isCurrent: gate) }
        }
        let (liveness, restricted) = await (states, policies)
        // A save may have started meanwhile; these facts still hold beside it.
        guard scope == generation, sequence == factsSequence, !Task.isCancelled else { return }
        self.liveness = (try? liveness.get()) ?? [:]
        companyRestricted = zip(ids, restricted).reduce(into: [:]) { facts, entry in
            if case let .success(value) = entry.1 { facts[entry.0] = value }
        }
    }

    /// The Mac names a chat needs for its "Answered on" lines: read once, and
    /// once more for a Mac the list did not hold yet.
    public func loadMacNames(including id: String?) async {
        guard let api, !namesInFlight else { return }
        if let macs {
            guard let id, !macs.contains(where: { $0.id.rawValue == id }), !unknownMacs.contains(id) else { return }
        }
        let scope = generation
        namesInFlight = true
        let found = await Self.answer { try await api.workMacs(isCurrent: gate(scope)) }
        guard scope == generation else { return }
        namesInFlight = false
        guard case let .success(value) = found else { return }
        macs = value
        if let id, !value.contains(where: { $0.id.rawValue == id }) { unknownMacs.insert(id) }
    }

    /// The one Mac this assistant is pinned to. Nil when it follows the order
    /// or when that could not be read.
    public func pin(agentPrincipal: NativeID) async -> Pin? {
        guard let api else { return nil }
        let scope = generation
        guard let id = try? await api.workSelectionPin(agentPrincipal: agentPrincipal, isCurrent: gate(scope)),
              scope == generation else { return nil }
        return Pin(deviceServiceID: id, macName: macNames[id.rawValue])
    }

    // MARK: Edits (each saves the whole order at the revision it was read with)
    //
    // The new order is on screen as each call returns, so a dropped row stays
    // where it was put; the task ends once the save is settled.

    public func canAdd(_ row: WorkMacPriorityRow) -> Bool {
        row.canAdd && order.count < WorkRelayPriority.maximumDevices
    }

    public func canMove(_ id: NativeID, by offset: Int) -> Bool {
        guard let index = order.firstIndex(of: id) else { return false }
        return order.indices.contains(index + offset)
    }

    @discardableResult
    public func move(_ id: NativeID, by offset: Int) -> Task<Void, Never>? {
        guard canMove(id, by: offset), let index = order.firstIndex(of: id) else { return nil }
        var next = order
        next.remove(at: index)
        next.insert(id, at: index + offset)
        return save(next)
    }

    /// A drag in the list, in SwiftUI's `onMove` terms: `destination` counts
    /// positions before the dragged rows leave.
    @discardableResult
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) -> Task<Void, Never>? {
        let current = order
        guard source.allSatisfy(current.indices.contains), (0...current.count).contains(destination) else { return nil }
        var next = current.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        next.insert(contentsOf: source.map { current[$0] }, at: destination - source.count(in: 0..<destination))
        return save(next)
    }

    /// Puts one of the owner's other Macs at the end of the order.
    @discardableResult
    public func add(_ id: NativeID) -> Task<Void, Never>? {
        guard let row = unlistedRows.first(where: { $0.id == id }), canAdd(row) else { return nil }
        return save(order + [id])
    }

    @discardableResult
    public func remove(_ id: NativeID) -> Task<Void, Never>? {
        guard order.contains(id) else { return nil }
        return save(order.filter { $0 != id })
    }

    @discardableResult
    public func resetToAutomatic() -> Task<Void, Never>? { save([]) }

    /// Sends the order that did not save again, on what is known now.
    @discardableResult
    public func retrySave() -> Task<Void, Never>? {
        guard notice == .writeFailed, let failedOrder else { return nil }
        return save(failedOrder)
    }

    private func save(_ next: [NativeID]) -> Task<Void, Never>? {
        guard let api, phase == .loaded, let base = priority, !isSaving,
              next != base.deviceOrder, WorkRelayPriority.isValid(next) else { return nil }
        let scope = generation
        // A read already on its way answers for the order before this save.
        loadSequence &+= 1
        isSaving = true
        pendingOrder = next
        notice = nil
        failedOrder = nil
        // Owned here, so leaving the page never cuts off a save half way.
        return Task { await self.write(next, over: base, api: api, scope: scope) }
    }

    private func write(_ next: [NativeID], over base: WorkRelayPriority, api: any WorkRelayPriorityAPI,
                       scope: UInt64) async {
        let gate = gate(scope)
        let result = await Self.answer {
            try await api.setWorkRelayPriority(next, expectedRevision: base.revision, isCurrent: gate)
        }
        guard scope == generation else { return }
        switch result {
        case let .success(.saved(value)):
            return settle(value, notice: .savedPendingSync)
        case .failure(WorkRelayPriorityFailure.denied):
            return settle(nil, phase: .denied)
        case .failure(WorkRelayPriorityFailure.invalid), .failure(WorkRelayPriorityFailure.unauthenticated):
            failedOrder = next
            return settle(base, notice: .writeFailed)
        case .success(.conflict), .failure:
            break
        }
        // Another device was first, or the answer was lost and the save may
        // have landed. Only a fresh read can say what the order is now.
        let latest = await Self.answer { try await api.workRelayPriority(isCurrent: gate) }
        guard scope == generation else { return }
        switch latest {
        case let .success(value):
            if case .success = result { return settle(value, notice: .conflict) }
            if value.revision == base.revision {
                failedOrder = next
                return settle(value, notice: .writeFailed)
            }
            settle(value, notice: value.deviceOrder == next ? .savedPendingSync : .conflict)
        case .failure(WorkRelayPriorityFailure.denied):
            settle(nil, phase: .denied)
        case .failure:
            settle(nil, phase: .readFailed)
        }
    }

    private func settle(_ value: WorkRelayPriority?, phase: Phase = .loaded, notice: Notice? = nil) {
        priority = value
        pendingOrder = nil
        isSaving = false
        self.phase = phase
        self.notice = notice
    }

    private nonisolated static func answer<Value: Sendable>(
        _ call: @MainActor @Sendable () async throws -> Value
    ) async -> Result<Value, any Error> {
        do { return .success(try await call()) } catch { return .failure(error) }
    }
}
