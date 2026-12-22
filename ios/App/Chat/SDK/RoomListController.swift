import AtumChat
import Foundation

enum LiveRoomRosterCoverage {
    static func isComplete(maximum: UInt32, activeCount: Int,
                           activeNonSpaceIDs: Set<String>, publishedIDs: Set<String>) -> Bool {
        activeCount == Int(maximum) && publishedIDs == activeNonSpaceIDs
    }
}

enum JoinedRoomRoster {
    static func merging<Row>(current: [Row], previous: [Row], id: (Row) -> String,
                             removed: (String) -> Bool) -> [Row] {
        var seen = Set<String>()
        return (current + previous).filter {
            let roomID = id($0)
            return seen.insert(roomID).inserted && !removed(roomID)
        }
    }
}

enum RoomListDiff: Equatable, Sendable {
    case append([String]), clear, pushFront(String), pushBack(String), popFront, popBack
    case insert(index: Int, roomID: String), set(index: Int, roomID: String)
    case remove(index: Int), truncate(length: Int), reset([String])
}

enum RoomListControllerError: Error, Equatable, Sendable { case invalidDiff }

struct RoomListEntry<Value: Sendable>: Sendable {
    let roomID: String
    let value: Value
}

struct RoomListPublication<Value: Sendable>: Sendable {
    let generation: UInt64
    let entries: [RoomListEntry<Value>]
}

actor RoomListController<Value: Sendable> {
    typealias RoomReader = @Sendable (String) async -> Value?
    static var readConcurrency: Int { 12 }

    private let readRoom: RoomReader
    private var roomIDs = [String]()
    private var valuesByID = [String: Value]()
    private var generation: UInt64 = 0

    init(readRoom: @escaping RoomReader) { self.readRoom = readRoom }

    func apply(_ updates: [RoomListDiff]) async throws -> RoomListPublication<Value>? {
        var proposed = roomIDs
        let touchedIDs = try Self.apply(updates, to: &proposed)
        let liveIDs = Set(proposed)
        var rereadIDs = touchedIDs.filter { liveIDs.contains($0) }
        var scheduled = Set(rereadIDs)
        for roomID in proposed where valuesByID[roomID] == nil && scheduled.insert(roomID).inserted {
            rereadIDs.append(roomID)
        }
        generation &+= 1
        let expectedGeneration = generation
        roomIDs = proposed
        guard !rereadIDs.isEmpty else {
            valuesByID = valuesByID.filter { liveIDs.contains($0.key) }
            return publication(generation: expectedGeneration)
        }
        let readRoom = readRoom
        let values = await BoundedConcurrency.map(rereadIDs, limit: Self.readConcurrency) { await readRoom($0) }
        guard generation == expectedGeneration else { return nil }
        for (roomID, value) in zip(rereadIDs, values) { valuesByID[roomID] = value }
        valuesByID = valuesByID.filter { liveIDs.contains($0.key) }
        return publication(generation: expectedGeneration)
    }

    private func publication(generation: UInt64) -> RoomListPublication<Value> {
        RoomListPublication(
            generation: generation,
            entries: roomIDs.compactMap { id in valuesByID[id].map { RoomListEntry(roomID: id, value: $0) } }
        )
    }

    static func apply(_ updates: [RoomListDiff], to roomIDs: inout [String]) throws -> [String] {
        var reread = [String]()
        var seen = Set<String>()
        func touch(_ ids: [String]) {
            for id in ids where !id.isEmpty && seen.insert(id).inserted { reread.append(id) }
        }
        for update in updates {
            switch update {
            case let .append(ids): roomIDs.append(contentsOf: ids); touch(ids)
            case .clear: roomIDs.removeAll()
            case let .pushFront(id): roomIDs.insert(id, at: 0); touch([id])
            case let .pushBack(id): roomIDs.append(id); touch([id])
            case .popFront:
                guard !roomIDs.isEmpty else { throw RoomListControllerError.invalidDiff }
                roomIDs.removeFirst()
            case .popBack:
                guard !roomIDs.isEmpty else { throw RoomListControllerError.invalidDiff }
                roomIDs.removeLast()
            case let .insert(index, id):
                guard roomIDs.indices.contains(index) || index == roomIDs.endIndex else {
                    throw RoomListControllerError.invalidDiff
                }
                roomIDs.insert(id, at: index); touch([id])
            case let .set(index, id):
                guard roomIDs.indices.contains(index) else { throw RoomListControllerError.invalidDiff }
                roomIDs[index] = id; touch([id])
            case let .remove(index):
                guard roomIDs.indices.contains(index) else { throw RoomListControllerError.invalidDiff }
                roomIDs.remove(at: index)
            case let .truncate(length):
                guard (0...roomIDs.count).contains(length) else { throw RoomListControllerError.invalidDiff }
                roomIDs.removeLast(roomIDs.count - length)
            case let .reset(ids):
                roomIDs = ids; touch(ids)
            }
        }
        guard !roomIDs.contains(where: \.isEmpty), Set(roomIDs).count == roomIDs.count else {
            throw RoomListControllerError.invalidDiff
        }
        return reread
    }
}

struct RoomListReadFence<Value> {
    private var sequence: UInt64 = 0
    private var pending = [String: UInt64]()
    private(set) var values = [String: Value]()
    var hasPendingReads: Bool { !pending.isEmpty }
    func isReading(_ roomID: String) -> Bool { pending[roomID] != nil }

    mutating func retain(_ roomIDs: Set<String>) {
        pending = pending.filter { roomIDs.contains($0.key) }
        values = values.filter { roomIDs.contains($0.key) }
    }

    mutating func begin(_ roomID: String, invalidateValue: Bool = false) -> UInt64 {
        sequence &+= 1
        pending[roomID] = sequence
        if invalidateValue { values[roomID] = nil }
        return sequence
    }

    func isCurrent(_ roomID: String, token: UInt64) -> Bool { pending[roomID] == token }

    @discardableResult
    mutating func finish(_ roomID: String, token: UInt64, value: Value?) -> Bool {
        guard isCurrent(roomID, token: token) else { return false }
        pending[roomID] = nil
        if let value { values[roomID] = value }
        return true
    }
}
