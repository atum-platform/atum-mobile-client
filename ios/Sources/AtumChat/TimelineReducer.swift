/// How a diff batch changed the buffer, derived from anchor items rather than display rows.
public enum SnapshotChange: Equatable, Sendable {
    case reset
    case appendedAtEnd(count: Int, localEcho: Bool)
    case prependedAtStart(count: Int)
    case inPlace
    case mixed(appendedAtEnd: Int, localEcho: Bool)
}

public enum TimelineReducerError: Error, Equatable, Sendable {
    case indexOutOfRange(diffIndex: Int)
}

/// Unfiltered index-aligned SDK timeline buffer.
public struct TimelineBuffer: Equatable, Sendable {
    public private(set) var items: [ChatItem]

    public init(items: [ChatItem] = []) {
        self.items = items
    }

    /// The projector has already checked visibility and uniqueness against its raw ID index.
    mutating func appendUniqueEvent(_ item: ChatItem) -> SnapshotChange {
        items.append(item)
        return .appendedAtEnd(count: item.countsAsNewMessage ? 1 : 0, localEcho: item.isLocalEcho)
    }

    @discardableResult
    public mutating func apply(_ diffs: [ChatDiff], hidesGroupThreadReplies: Bool = false) throws -> SnapshotChange {
        if diffs.count == 1 {
            switch diffs[0] {
            case let .set(index, item):
                guard items.indices.contains(index) else { throw TimelineReducerError.indexOutOfRange(diffIndex: 0) }
                items[index] = item
                return .inPlace
            case let .pushBack(item) where item.kind.isEventContent
                && !(hidesGroupThreadReplies && item.isGroupThreadReply)
                && !items.contains(where: { $0.id == item.id }):
                return appendUniqueEvent(item)
            default:
                break
            }
        }
        var working = items
        var inserted = [Bool](repeating: false, count: items.count)
        var sawReset = false
        var removedOldEvent = false

        func insert(_ item: ChatItem, at index: Int) {
            working.insert(item, at: index)
            inserted.insert(true, at: index)
        }

        func remove(at index: Int) {
            let item = working[index]
            if !inserted[index], item.kind.isEventContent, !(hidesGroupThreadReplies && item.isGroupThreadReply) {
                removedOldEvent = true
            }
            working.remove(at: index)
            inserted.remove(at: index)
        }

        for (offset, diff) in diffs.enumerated() {
            switch diff {
            case let .append(values):
                working.append(contentsOf: values)
                inserted.append(contentsOf: repeatElement(true, count: values.count))
            case .clear:
                working.removeAll()
                inserted.removeAll()
                sawReset = true
            case let .pushFront(value):
                insert(value, at: 0)
            case let .pushBack(value):
                insert(value, at: working.count)
            case .popFront:
                guard !working.isEmpty else { throw TimelineReducerError.indexOutOfRange(diffIndex: offset) }
                remove(at: 0)
            case .popBack:
                guard !working.isEmpty else { throw TimelineReducerError.indexOutOfRange(diffIndex: offset) }
                remove(at: working.count - 1)
            case let .insert(index, value):
                guard (0...working.count).contains(index) else { throw TimelineReducerError.indexOutOfRange(diffIndex: offset) }
                insert(value, at: index)
            case let .set(index, value):
                guard working.indices.contains(index) else { throw TimelineReducerError.indexOutOfRange(diffIndex: offset) }
                working[index] = value
            case let .remove(index):
                guard working.indices.contains(index) else { throw TimelineReducerError.indexOutOfRange(diffIndex: offset) }
                remove(at: index)
            case let .truncate(length):
                guard (0...working.count).contains(length) else { throw TimelineReducerError.indexOutOfRange(diffIndex: offset) }
                while working.count > length { remove(at: working.count - 1) }
            case let .reset(values):
                working = values
                inserted = [Bool](repeating: true, count: values.count)
                sawReset = true
            }
        }

        let previous = items
        items = working
        if sawReset { return .reset }
        return Self.classify(working, inserted: inserted, previous: previous, removedOldEvent: removedOldEvent,
                             hidesGroupThreadReplies: hidesGroupThreadReplies)
    }

    private static func classify(_ items: [ChatItem], inserted: [Bool], previous: [ChatItem],
                                 removedOldEvent: Bool, hidesGroupThreadReplies: Bool) -> SnapshotChange {
        guard inserted.contains(true) else {
            return removedOldEvent ? .mixed(appendedAtEnd: 0, localEcho: false) : .inPlace
        }
        var firstAnchor: Int?
        var lastAnchor: Int?
        for index in items.indices where !inserted[index] {
            let item = items[index]
            guard item.kind.isEventContent, !item.isLocalEcho else { continue }
            if hidesGroupThreadReplies, item.isGroupThreadReply { continue }
            if firstAnchor == nil { firstAnchor = index }
            lastAnchor = index
        }
        let previousIDs = Set(previous.lazy.map(\.id))

        enum Side { case start, middle, end }
        var structural = removedOldEvent
        var addedAtEnd = false
        var counted = 0
        var localEcho = false
        var prepended = 0
        for index in items.indices where inserted[index] {
            let item = items[index]
            if hidesGroupThreadReplies, item.isGroupThreadReply { continue }
            let side: Side = if let firstAnchor, let lastAnchor {
                index < firstAnchor ? .start : (index > lastAnchor ? .end : .middle)
            } else { .end }
            if item.kind.isVirtual {
                switch side {
                case .start: prepended += 1
                case .end: addedAtEnd = true
                case .middle: break
                }
                continue
            }
            if previousIDs.contains(item.id) {
                structural = true
                continue
            }
            switch side {
            case .start: prepended += 1
            case .middle: structural = true
            case .end:
                addedAtEnd = true
                if item.countsAsNewMessage { counted += 1 }
                if item.isLocalEcho { localEcho = true }
            }
        }
        switch (addedAtEnd, prepended > 0, structural) {
        case (false, false, false): return .inPlace
        case (true, false, false): return .appendedAtEnd(count: counted, localEcho: localEcho)
        case (false, true, false): return .prependedAtStart(count: prepended)
        default: return .mixed(appendedAtEnd: counted, localEcho: localEcho)
        }
    }
}
