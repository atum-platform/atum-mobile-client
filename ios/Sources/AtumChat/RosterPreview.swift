import Foundation

/// The room-list preview policy. Only a joined room's current session owns this state.
public struct RosterPreview {
    public static let timelineLimit: UInt32 = 20

    public struct Entry: Equatable, Sendable {
        public let preview: RowPreview.LatestEvent
        public let backingEventIDs: Set<String>
        public var timestamp: UInt64? { preview.timestamp }

        public init(_ preview: RowPreview.LatestEvent, backingEventIDs: Set<String> = []) {
            self.preview = preview
            self.backingEventIDs = backingEventIDs
        }
    }

    /// One contiguous loaded timeline, in SDK order, with its oldest event first.
    public struct Window: Sendable {
        public let redactedIDs: Set<String>
        public var reachesStart: Bool
        fileprivate let select: @Sendable (Set<String>, Set<String>) -> Selection

        public init(candidates: [RowPreview.LatestEvent.Candidate] = [],
                    redactedIDs: Set<String> = [], reachesStart: Bool = false) {
            let observed = candidates.reduce(into: redactedIDs) { ids, candidate in
                if candidate.preview.content == .redacted { ids.formUnion(candidate.entry.backingEventIDs) }
            }
            self.init(events: candidates, redactedIDs: observed, reachesStart: reachesStart,
                      isLocalEcho: { $0.isLocalEcho }, candidate: { $0 })
        }

        /// Defer decoding candidate payloads until selection needs them. The
        /// caller supplies redaction metadata from the entire loaded window.
        public init<Event: Sendable>(events: [Event], redactedIDs: Set<String>, reachesStart: Bool,
                                     isLocalEcho: @escaping @Sendable (Event) -> Bool,
                                     candidate: @escaping @Sendable (Event) -> RowPreview.LatestEvent.Candidate?) {
            self.redactedIDs = redactedIDs
            self.reachesStart = reachesStart
            select = { ignored, redactions in
                var selection = Selection()
                for event in events.reversed() {
                    let local = isLocalEcho(event)
                    if local ? selection.localEcho != nil : selection.remote != nil { continue }
                    guard let item = candidate(event), !item.hiddenFromTranscript,
                          !(item.preview.senderID.map(ignored.contains) ?? false),
                          item.entry.backingEventIDs.isDisjoint(with: redactions) else { continue }
                    if item.preview.isDisplayable {
                        if local { selection.localEcho = item.entry }
                        else { selection.remote = item.entry }
                        if selection.localEcho != nil, selection.remote != nil { break }
                    } else if case let .text(body) = item.preview.content,
                              RowPreview.suppressesPreview(body: body, isOwn: item.preview.isOwn,
                                                           isNotice: item.preview.isNotice) {
                        selection.hasDeliveryNotice = true
                    }
                }
                return selection
            }
        }
    }

    fileprivate struct Selection {
        var remote: Entry?
        var localEcho: Entry?
        var hasDeliveryNotice = false
    }

    public struct Resolution: Equatable {
        public let entry: Entry?
        public let isRetained: Bool
        public let needsBackfill: Bool
        public var latestWasDeliveryNotice = false
        public var preview: RowPreview.LatestEvent { entry?.preview ?? .init() }
    }

    private var retained: [String: Entry] = [:]
    private var redactions: [String: Set<String>] = [:]
    private var ignored: Set<String> = []

    public init() {}

    public mutating func updateIgnored(_ ids: Set<String>) {
        ignored = ids
        retained = retained.filter { _, entry in !isIgnored(entry) }
    }

    public mutating func recordRedactions(_ ids: Set<String>, in roomID: String) {
        guard !ids.isEmpty else { return }
        redactions[roomID, default: []].formUnion(ids)
        if let entry = retained[roomID], !entry.backingEventIDs.isDisjoint(with: ids) {
            retained[roomID] = nil
        }
    }

    /// A preview already painted from the SDK cache during this session's startup.
    public func retainedEntry(for roomID: String) -> Entry? { retained[roomID] }

    public mutating func evictRetained(for roomID: String) { retained[roomID] = nil }

    public mutating func restoreStartupEntry(_ entry: Entry, for roomID: String) {
        guard retained[roomID] == nil, !entry.backingEventIDs.isEmpty, !isIgnored(entry),
              entry.backingEventIDs.isDisjoint(with: redactions[roomID] ?? []) else { return }
        retained[roomID] = entry
    }

    public mutating func removeRoom(_ roomID: String) {
        retained[roomID] = nil
        redactions[roomID] = nil
    }

    public mutating func deactivate() { self = Self() }

    public mutating func resolve(roomID: String, joined: Bool, window: Window,
                                 openWindow: Window? = nil) -> Resolution {
        guard joined else {
            removeRoom(roomID)
            return .init(entry: nil, isRetained: false, needsBackfill: false)
        }
        let observed = window.redactedIDs.union(openWindow?.redactedIDs ?? [])
        recordRedactions(observed, in: roomID)
        let redactedIDs = redactions[roomID] ?? []
        let roster = window.select(ignored, redactedIDs)
        let open = openWindow?.select(ignored, redactedIDs)
        func latest(_ roster: Entry?, _ open: Entry?) -> Entry? {
            if let opened = open,
               (opened.timestamp ?? 0) >= (roster?.timestamp ?? 0) {
                return opened
            }
            return roster
        }
        let live = latest(roster.remote, open?.remote)
        let reachesStart = window.reachesStart || openWindow?.reachesStart == true
        if let live, !live.backingEventIDs.isEmpty {
            retained[roomID] = live
        } else if reachesStart {
            retained[roomID] = nil
        }

        if let localEcho = latest(roster.localEcho, open?.localEcho), (localEcho.timestamp ?? 0) >= (live?.timestamp ?? 0) {
            return .init(entry: localEcho, isRetained: false, needsBackfill: false)
        }
        if let live { return .init(entry: live, isRetained: false, needsBackfill: false) }
        let remembered = retained[roomID]
        return .init(entry: remembered, isRetained: remembered != nil,
                     needsBackfill: remembered == nil && !reachesStart,
                     latestWasDeliveryNotice: remembered == nil
                        && (roster.hasDeliveryNotice || open?.hasDeliveryNotice == true))
    }

    private func isIgnored(_ entry: Entry) -> Bool {
        entry.preview.senderID.map(ignored.contains) ?? false
    }

    /// SDK callbacks expose only content. Timeline JSON and resolved legacy redactions
    /// can also carry the target at the event's top level.
    public static func redactionTarget(json: String?, contentOnly: Bool = false) -> String? {
        guard let object = object(json) else { return nil }
        if contentOnly { return eventID(object["redacts"]) }
        guard object["type"] as? String == "m.room.redaction" else { return nil }
        return eventID(object["redacts"]) ?? eventID((object["content"] as? [String: Any])?["redacts"])
    }

    public static func backingEventIDs(originalID: String?, latestEditJSON: String?) -> Set<String> {
        var ids = Set([eventID(originalID)].compactMap { $0 })
        if let edit = object(latestEditJSON), let id = eventID(edit["event_id"]) {
            // The SDK returns the edit actually folded into this item.
            ids.insert(id)
        }
        return ids
    }

    private static func eventID(_ value: Any?) -> String? {
        guard let id = value as? String, id.hasPrefix("$"), id.count > 1 else { return nil }
        return id
    }

    private static func object(_ json: String?) -> [String: Any]? {
        guard let json else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }
}

/// Owned by the same serialized session boundary as the preview policy. Time is
/// monotonic milliseconds supplied by the caller so the debounce can be tested.
public struct RosterPreviewBackfill {
    public static let debounceMilliseconds: UInt64 = 150
    public static let concurrentRooms = 2
    public static let pagesPerTimeline = 3
    public static let pageSize: UInt16 = 20

    public struct Attempt: Hashable, Sendable {
        public let roomID: String
        fileprivate let id: UInt64
    }

    private var sequence: UInt64 = 0
    private var pending: [String: UInt64] = [:]
    private var attempted: Set<String> = []
    private var failed: Set<String> = []
    private var pages: [String: Int] = [:]
    private var current: [String: Attempt] = [:]
    private var running: Set<Attempt> = []

    public init() {}

    public mutating func update(roomID: String, needsBackfill: Bool, now: UInt64) {
        guard needsBackfill else {
            pending[roomID] = nil
            current[roomID] = nil
            if failed.remove(roomID) != nil { attempted.remove(roomID) }
            return
        }
        if pending[roomID] == nil, !attempted.contains(roomID) {
            pending[roomID] = now + Self.debounceMilliseconds
        }
    }

    public mutating func reset(roomID: String) {
        update(roomID: roomID, needsBackfill: false, now: 0)
        attempted.remove(roomID)
        pages[roomID] = nil
    }

    public mutating func deactivate() {
        pending.removeAll()
        attempted.removeAll()
        failed.removeAll()
        pages.removeAll()
        current.removeAll()
        // In-flight SDK calls still own their slots until they finish.
    }

    private var nextRoom: (key: String, value: UInt64)? {
        guard running.count < Self.concurrentRooms else { return nil }
        let busy = Set(running.map(\.roomID))
        return pending.filter { !busy.contains($0.key) }.min {
            ($0.value, $0.key) < ($1.value, $1.key)
        }
    }

    public var nextDeadline: UInt64? { nextRoom?.value }

    public mutating func start(now: UInt64) -> Attempt? {
        guard let (roomID, deadline) = nextRoom, deadline <= now else { return nil }
        sequence &+= 1
        let attempt = Attempt(roomID: roomID, id: sequence)
        pending[roomID] = nil
        attempted.insert(roomID)
        current[roomID] = attempt
        running.insert(attempt)
        return attempt
    }

    public func isCurrent(_ attempt: Attempt) -> Bool { current[attempt.roomID] == attempt }

    public mutating func beginPage(_ attempt: Attempt) -> Bool {
        let count = pages[attempt.roomID, default: 0]
        guard isCurrent(attempt), count < Self.pagesPerTimeline else { return false }
        pages[attempt.roomID] = count + 1
        return true
    }

    public mutating func finish(_ attempt: Attempt) {
        running.remove(attempt)
        if isCurrent(attempt) { current[attempt.roomID] = nil }
    }

    /// A thrown pagination call did not consume a successful page.
    public mutating func fail(_ attempt: Attempt) {
        if isCurrent(attempt) {
            let id = attempt.roomID
            pages[id] = max(0, pages[id, default: 0] - 1)
            failed.insert(id)
        }
        finish(attempt)
    }

    public mutating func retryFailed(now: UInt64) {
        for id in failed {
            attempted.remove(id)
            update(roomID: id, needsBackfill: true, now: now)
        }
        failed.removeAll()
    }
}
