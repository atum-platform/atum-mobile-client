import Foundation

/// Where a bubble sits in its sender run (B16): picks corner shape and spacing.
public enum RunPosition: Equatable, Hashable, Sendable {
    case single
    case first
    case middle
    case last

    public var startsRun: Bool { self == .single || self == .first }
    public var endsRun: Bool { self == .single || self == .last }
}

/// Grouping layout decided for one display row (B16).
public struct RowGrouping: Equatable, Hashable, Sendable {
    public var position: RunPosition?
    public var showsSender: Bool
    public var showsFace: Bool
    public var showsTime: Bool
    public var showsEdited: Bool

    public init(position: RunPosition? = nil, showsSender: Bool = false, showsFace: Bool = false,
                showsTime: Bool = false, showsEdited: Bool = false) {
        self.position = position
        self.showsSender = showsSender
        self.showsFace = showsFace
        self.showsTime = showsTime
        self.showsEdited = showsEdited
    }

    public static let none = RowGrouping()
}

/// Sender runs, sender lines, sender faces, run times and edit marks (B16, TL-4, TL-5).
public enum Grouping {
    /// Desktop `MESSAGE_RUN_MS`: max gap between consecutive bubbles in a run.
    public static let runGap: TimeInterval = 5 * 60

    /// One `RowGrouping` per row, aligned with `rows`.
    public static func layout(_ rows: [ChatRow], context: RoomContext,
                              calendar: Calendar = .current) -> [RowGrouping] {
        var result = [RowGrouping](repeating: .none, count: rows.count)
        var previousBubble: Int?
        var day: DateInterval?
        for (index, row) in rows.enumerated() {
            let item = row.item
            guard isBubble(item.kind) else {
                if item.kind != .notice { previousBubble = nil }
                continue
            }
            if let previous = previousBubble,
               continuesRun(rows[previous].item, item, calendar: calendar, day: &day) {
                result[previous].position = result[previous].position == .single ? .first : .middle
                result[index].position = .last
            } else {
                result[index].position = .single
            }
            previousBubble = index
        }
        for index in rows.indices {
            guard let position = result[index].position else { continue }
            result[index] = grouping(for: rows[index].item, position: position, context: context)
        }
        return result
    }

    public static func apply(to rows: [ChatRow], context: RoomContext, groupsRuns: Bool,
                             calendar: Calendar = .current) -> [ChatRow] {
        let layout = layout(rows, context: context, calendar: calendar)
        var rows = rows
        for index in rows.indices {
            rows[index].grouping = layout[index]
            if groupsRuns { rows[index].showsSender = layout[index].showsSender }
        }
        return rows
    }

    /// O(1) incremental neighbor-only grouping update for one modified or appended row.
    /// Returns the row IDs whose `grouping` or `showsSender` changed (including `rows[index]`).
    @discardableResult
    public static func updateNeighbors(in rows: inout [ChatRow], around index: Int,
                                       context: RoomContext, groupsRuns: Bool,
                                       calendar: Calendar = .current) -> [Int] {
        guard rows.indices.contains(index) else { return [] }
        var targets = [Int]()
        if let prev = adjacentBubble(from: index, step: -1, in: rows) { targets.append(prev) }
        targets.append(index)
        if let next = adjacentBubble(from: index, step: 1, in: rows) { targets.append(next) }

        var touched = [Int]()
        for target in targets {
            let oldGrouping = rows[target].grouping
            let oldShowsSender = rows[target].showsSender
            let item = rows[target].item
            if isBubble(item.kind) {
                let prev = adjacentBubble(from: target, step: -1, in: rows)
                let next = adjacentBubble(from: target, step: 1, in: rows)
                let contPrev = prev.map { continuesRun(rows[$0].item, item, calendar: calendar) } ?? false
                let contNext = next.map { continuesRun(item, rows[$0].item, calendar: calendar) } ?? false
                let position: RunPosition = switch (contPrev, contNext) {
                case (false, false): .single
                case (false, true): .first
                case (true, true): .middle
                case (true, false): .last
                }
                let updated = grouping(for: item, position: position, context: context)
                rows[target].grouping = updated
                if groupsRuns { rows[target].showsSender = updated.showsSender }
            } else {
                rows[target].grouping = .none
                if groupsRuns { rows[target].showsSender = false }
            }
            if target == index || rows[target].grouping != oldGrouping || rows[target].showsSender != oldShowsSender {
                touched.append(target)
            }
        }
        return touched
    }

    public static func continuesRun(_ previous: ChatItem, _ next: ChatItem,
                                    calendar: Calendar = .current) -> Bool {
        var day: DateInterval?
        return continuesRun(previous, next, calendar: calendar, day: &day)
    }

    private static func adjacentBubble(from index: Int, step: Int, in rows: [ChatRow]) -> Int? {
        var cursor = index + step
        while rows.indices.contains(cursor) {
            let kind = rows[cursor].item.kind
            if isBubble(kind) { return cursor }
            if kind != .notice { return nil }
            cursor += step
        }
        return nil
    }

    private static func grouping(for item: ChatItem, position: RunPosition, context: RoomContext) -> RowGrouping {
        RowGrouping(
            position: position,
            showsSender: context.kind.showsSenderLine && !item.isOwn && position.startsRun,
            showsFace: context.kind.showsSenderFace && !item.isOwn && position.endsRun,
            showsTime: showsTime(item),
            showsEdited: showsEdited(item, context: context)
        )
    }

    private static func continuesRun(_ previous: ChatItem, _ next: ChatItem,
                                     calendar: Calendar, day: inout DateInterval?) -> Bool {
        guard previous.sender == next.sender, !next.sender.isEmpty,
              next.timestamp.timeIntervalSince(previous.timestamp) <= runGap else { return false }
        if let day, previous.timestamp >= day.start, previous.timestamp < day.end {
            return next.timestamp >= day.start && next.timestamp < day.end
        }
        day = calendar.dateInterval(of: .day, for: previous.timestamp)
        return calendar.isDate(previous.timestamp, inSameDayAs: next.timestamp)
    }

    static func showsTime(_ item: ChatItem) -> Bool {
        switch item.kind {
        case .placeholder(.undecryptable), .placeholder(.undecryptableOldHistory): return false
        default: break
        }
        switch item.delivery {
        case .sending, .failed: return false
        case .remote, .sent: return true
        }
    }

    public static func showsEdited(_ item: ChatItem, context: RoomContext) -> Bool {
        guard item.isEdited, item.kind != .placeholder(.redacted) else { return false }
        if item.isOwn { return true }
        return context.kind != .appBot && !context.agentUserIDs.contains(item.sender)
            && !context.transientAgentUserIDs.contains(item.sender)
    }

    public static func isBubble(_ kind: ChatItem.Kind) -> Bool {
        switch kind {
        case .message, .image, .file, .placeholder: true
        default: false
        }
    }
}
