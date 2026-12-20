import Foundation

/// Account-scoped preview evidence, independent of a sync connection or list window.
public struct RosterPreview: Equatable, Sendable {
    public static let timelineLimit: UInt32 = 20
    public static let subscriptionLimit = 20
    public static let startupReadConcurrency = 4
    public static let startupTimelineFallbackLimit = 15

    public struct StartupFallbackCandidate: Equatable, Sendable {
        public let roomID: String
        public let needsTimelineFallback: Bool
        public let isFavourite: Bool
        public let latestTimestamp: UInt64?

        public init(roomID: String, needsTimelineFallback: Bool,
                    isFavourite: Bool = false, latestTimestamp: UInt64? = nil) {
            self.roomID = roomID
            self.needsTimelineFallback = needsTimelineFallback
            self.isFavourite = isFavourite
            self.latestTimestamp = latestTimestamp
        }
    }

    public static func subscriptionRoomIDs(top: [String], openRoomID: String?,
                                           limit: Int = subscriptionLimit) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        let prioritized = (openRoomID.map { [$0] } ?? []) + top
        var rooms = [String]()
        for id in prioritized where id.hasPrefix("!") && seen.insert(id).inserted {
            rooms.append(id)
            if rooms.count == limit { break }
        }
        return rooms
    }

    /// Computes the deterministic set of joined rooms allowed to hold a live
    /// roster `Timeline` watch: the top `limit` (20) rooms in roster sort order
    /// (with any push-tapped rooms prioritized), plus `openRoomID`.
    public static func previewWatchRoomIDs(ordered: [String], openRoomID: String?,
                                           pushedRoomIDs: [String] = [],
                                           limit: Int = subscriptionLimit) -> [String] {
        var seen = Set<String>()
        var rooms = [String]()
        if limit > 0 {
            for id in pushedRoomIDs + ordered where id.hasPrefix("!") && seen.insert(id).inserted {
                rooms.append(id)
                if rooms.count == limit { break }
            }
        }
        if let openRoomID, openRoomID.hasPrefix("!"), seen.insert(openRoomID).inserted {
            rooms.append(openRoomID)
        }
        return rooms
    }

    /// Restricts cold-start fallback `Timeline` opens strictly to the top
    /// `limit` (15) visible rooms that genuinely lack a valid native summary.
    public static func startupFallbackRoomIDs(
        candidates: [StartupFallbackCandidate],
        prioritizedRoomIDs: [String] = [],
        openRoomID: String? = nil,
        limit: Int = startupTimelineFallbackLimit
    ) -> [String] {
        guard limit > 0, !candidates.isEmpty else { return [] }
        var rank = [String: Int]()
        if let openRoomID, openRoomID.hasPrefix("!") { rank[openRoomID] = 0 }
        for id in prioritizedRoomIDs where id.hasPrefix("!") && rank[id] == nil {
            rank[id] = rank.count
        }
        var seen = Set<String>()
        let unique = candidates.filter { $0.roomID.hasPrefix("!") && seen.insert($0.roomID).inserted }
        let ordered = unique.sorted { lhs, rhs in
            let lhsRank = rank[lhs.roomID]
            let rhsRank = rank[rhs.roomID]
            if let lhsRank, let rhsRank { return lhsRank < rhsRank }
            if lhsRank != nil { return true }
            if rhsRank != nil { return false }
            if lhs.isFavourite != rhs.isFavourite { return lhs.isFavourite }
            let lhsTime = lhs.latestTimestamp ?? 0
            let rhsTime = rhs.latestTimestamp ?? 0
            if lhsTime != rhsTime { return lhsTime > rhsTime }
            return lhs.roomID < rhs.roomID
        }
        return ordered.prefix(limit).filter(\.needsTimelineFallback).map(\.roomID)
    }

    /// Determines whether a typed SDK `LatestEvent` summary must wait for raw
    /// timeline JSON validation before resolving a room preview.
    ///
    /// Clean unedited text and media events with a verified visible body,
    /// sender, and timestamp resolve directly from the native SDK summary so
    /// cold start and off-screen rooms avoid opening Rust `Timeline`s.
    /// Notices, redactions, edits, custom message types, invisible work
    /// receipts, and non-displayable events continue to require raw timeline
    /// validation so sidecars and protocol events never leak into previews.
    public static func requiresRawValidation(
        preview: RowPreview.LatestEvent,
        isEdited: Bool = false,
        isCustomMessageType: Bool = false
    ) -> Bool {
        guard preview.isDisplayable,
              let senderID = preview.senderID, !senderID.isEmpty,
              preview.timestamp != nil else { return true }
        if preview.isNotice || isEdited || isCustomMessageType { return true }
        if case let .text(body) = preview.content, body == "\u{2063}" { return true }
        return false
    }

    public enum State: String, Codable, Equatable, Sendable {
        case resolved, unresolved, confirmedEmpty, invalidated

        public var clearsCachedPreview: Bool { self == .confirmedEmpty || self == .invalidated }
    }

    public struct Identity: Codable, Equatable, Sendable {
        public let senderID: String?
        public let backingEventIDs: Set<String>
        public let timestamp: UInt64?

        public init(senderID: String?, backingEventIDs: Set<String>, timestamp: UInt64? = nil) {
            self.senderID = senderID
            self.backingEventIDs = backingEventIDs
            self.timestamp = timestamp
        }
    }

    public struct Entry: Equatable, Sendable {
        public let preview: RowPreview.LatestEvent
        public let backingEventIDs: Set<String>
        public let isLocalEcho: Bool
        public var timestamp: UInt64? { preview.timestamp }
        public var identity: Identity {
            .init(senderID: preview.senderID, backingEventIDs: backingEventIDs, timestamp: timestamp)
        }

        public init(_ preview: RowPreview.LatestEvent, backingEventIDs: Set<String> = [], isLocalEcho: Bool = false) {
            self.preview = preview
            self.backingEventIDs = backingEventIDs
            self.isLocalEcho = isLocalEcho
        }
    }

    /// The pinned SDK supplies typed content but omits raw JSON and event IDs.
    public enum NativeSummary: Sendable {
        /// The SDK's .none says nothing about the room's history.
        case awaitingEvent
        case event(RowPreview.LatestEvent.Candidate, requiresRawValidation: Bool)

        public init(candidate: RowPreview.LatestEvent.Candidate, requiresRawValidation: Bool) {
            self = .event(candidate, requiresRawValidation: requiresRawValidation)
        }

        public var timestamp: UInt64? {
            if case let .event(candidate, _) = self { return candidate.preview.timestamp }
            return nil
        }
    }

    /// One contiguous loaded timeline, in SDK order, with its oldest event first.
    public struct Window: Sendable {
        public let redactedIDs: Set<String>
        public var reachesStart: Bool
        fileprivate let select: @Sendable (Set<String>, Set<String>, RowPreview.LatestEvent.Candidate?) -> Selection
        /// Only the incoming unread suffix counts. Older loaded sidecars must
        /// never erase a badge earned by a more recent visible message.
        public let suppressedUnread: @Sendable (_ unread: UInt64) -> UInt64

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
            suppressedUnread = { unread in
                var remaining = unread
                var hidden: UInt64 = 0
                for event in events.reversed() {
                    guard remaining > 0 else { break }
                    guard !isLocalEcho(event), let item = candidate(event), !item.preview.isOwn,
                          item.preview.content != .redacted else { continue }
                    if item.voiceTranscriptHidden { hidden += 1 }
                    remaining -= 1
                }
                return hidden
            }
            select = { ignored, redactions, native in
                var selection = Selection()
                for event in events.reversed() {
                    let local = isLocalEcho(event)
                    if local ? selection.localEcho != nil : selection.remote != nil { continue }
                    guard let item = candidate(event) else { continue }
                    if item.hiddenFromTranscript {
                        if let native, Self.matchesNative(item, native) {
                            selection.suppressedNative = true
                        }
                        continue
                    }
                    guard !(item.preview.senderID.map(ignored.contains) ?? false),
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

        private static func matchesNative(_ item: RowPreview.LatestEvent.Candidate,
                                          _ native: RowPreview.LatestEvent.Candidate) -> Bool {
            item.isLocalEcho == native.isLocalEcho
                && item.preview.senderID == native.preview.senderID
                && item.preview.timestamp == native.preview.timestamp
                && item.preview.content == native.preview.content
                && item.preview.isNotice == native.preview.isNotice
        }
    }

    fileprivate struct Selection {
        var remote: Entry?
        var localEcho: Entry?
        var hasDeliveryNotice = false
        var suppressedNative = false
    }

    public struct Resolution: Equatable, Sendable {
        public let entry: Entry?
        public let state: State
        public let stateWithoutLocalEcho: State
        public let isRetained: Bool
        public let needsBackfill: Bool
        public var latestWasDeliveryNotice = false
        public var suppressedUnread: UInt64 = 0
        public var preview: RowPreview.LatestEvent { entry?.preview ?? .init() }
    }

    private var retained: [String: Entry] = [:]
    private var identities: [String: Identity] = [:]
    private var emptyStates: [String: State] = [:]
    private var redactions: [String: Set<String>] = [:]
    private var ignored: Set<String> = []

    public init() {}

    public mutating func updateIgnored(_ ids: Set<String>) {
        ignored = ids
        for id in identities.keys.filter({ identities[$0]?.senderID.map(ids.contains) == true }) {
            evictRetained(for: id)
        }
    }

    public mutating func restoreCachedIdentity(_ identity: Identity, for roomID: String) {
        guard identities[roomID] == nil, emptyStates[roomID] == nil else { return }
        identities[roomID] = identity
        if invalidates(identity, in: roomID) { evictRetained(for: roomID) }
    }

    public func invalidates(_ identity: Identity, in roomID: String) -> Bool {
        let roomRedactions = redactions[roomID] ?? []
        return identity.senderID.map(ignored.contains) == true
            || (!roomRedactions.isEmpty && identity.backingEventIDs.isEmpty)
            || !identity.backingEventIDs.isDisjoint(with: roomRedactions)
    }

    public mutating func recordRedactions(_ ids: Set<String>, in roomID: String) {
        guard !ids.isEmpty else { return }
        redactions[roomID, default: []].formUnion(ids)
        if let identity = identities[roomID], invalidates(identity, in: roomID) {
            evictRetained(for: roomID)
        }
    }

    /// A preview already painted from the SDK cache during this session's startup.
    public func retainedEntry(for roomID: String) -> Entry? { retained[roomID] }

    public mutating func evictRetained(for roomID: String) {
        retained[roomID] = nil
        identities[roomID] = nil
        emptyStates[roomID] = .invalidated
    }

    public mutating func restoreStartupEntry(_ entry: Entry, for roomID: String) {
        guard retained[roomID] == nil, emptyStates[roomID] == nil, !entry.isLocalEcho,
              entry.preview.isDisplayable, !isIgnored(entry),
              entry.backingEventIDs.isDisjoint(with: redactions[roomID] ?? []) else { return }
        retained[roomID] = entry
        // Prefer the persisted identity when the summary lacks event IDs.
        if identities[roomID] == nil || !entry.backingEventIDs.isEmpty { identities[roomID] = entry.identity }
    }

    public mutating func removeRoom(_ roomID: String) {
        retained[roomID] = nil
        identities[roomID] = nil
        emptyStates[roomID] = nil
        redactions[roomID] = nil
    }

    public mutating func deactivate() { self = Self() }

    public mutating func resolve(roomID: String, joined: Bool, window: Window,
                                 openWindow: Window? = nil, native: NativeSummary? = nil) -> Resolution {
        guard joined else {
            removeRoom(roomID)
            return .init(entry: nil, state: .invalidated, stateWithoutLocalEcho: .invalidated,
                         isRetained: false, needsBackfill: false)
        }
        let observed = window.redactedIDs.union(openWindow?.redactedIDs ?? [])
        recordRedactions(observed, in: roomID)
        let redactedIDs = redactions[roomID] ?? []
        let nativeCandidate: RowPreview.LatestEvent.Candidate?
        let requiresRawValidation: Bool
        if case let .event(candidate, requiresRaw)? = native {
            nativeCandidate = candidate
            requiresRawValidation = requiresRaw
        } else {
            nativeCandidate = nil
            requiresRawValidation = false
        }
        let roster = window.select(ignored, redactedIDs, nativeCandidate)
        let open = openWindow?.select(ignored, redactedIDs, nativeCandidate)
        let nativeSuppressedByTimeline = roster.suppressedNative || open?.suppressedNative == true
        if nativeSuppressedByTimeline, let candidate = nativeCandidate,
           let existing = retained[roomID], existing.backingEventIDs.isEmpty,
           existing.preview.senderID == candidate.preview.senderID,
           existing.timestamp == candidate.preview.timestamp,
           existing.preview.content == candidate.preview.content,
           existing.preview.isNotice == candidate.preview.isNotice {
            retained[roomID] = nil
            identities[roomID] = nil
        }
        func latest(_ roster: Entry?, _ open: Entry?) -> Entry? {
            if let opened = open,
               (opened.timestamp ?? 0) >= (roster?.timestamp ?? 0) {
                return opened
            }
            return roster
        }
        let reachesStart = window.reachesStart || openWindow?.reachesStart == true
        let rawRemote = latest(roster.remote, open?.remote)
        let rawLocal = latest(roster.localEcho, open?.localEcho)
        let nativeEntry = nativeCandidate.flatMap { candidate -> Entry? in
            let entry = candidate.entry
            guard !nativeSuppressedByTimeline, candidate.isDisplayable, !isIgnored(entry),
                  entry.backingEventIDs.isDisjoint(with: redactedIDs)
            else { return nil }
            if requiresRawValidation {
                // Pair a typed summary with the matching visible timeline
                // item so its raw markers and edit identity are accounted for.
                guard let raw = entry.isLocalEcho ? rawLocal : rawRemote,
                      raw.preview.senderID == entry.preview.senderID,
                      raw.timestamp == entry.timestamp, raw.preview.content == entry.preview.content,
                      raw.preview.isNotice == entry.preview.isNotice else { return nil }
                if entry.preview.senderName == nil || raw.preview.sendState != entry.preview.sendState { return raw }
                return Entry(entry.preview, backingEventIDs: raw.backingEventIDs, isLocalEcho: entry.isLocalEcho)
            }
            guard !entry.backingEventIDs.isEmpty
                    || (emptyStates[roomID]?.clearsCachedPreview != true && redactedIDs.isEmpty) else { return nil }
            if entry.backingEventIDs.isEmpty, !entry.isLocalEcho, let identity = identities[roomID],
               identity.senderID == entry.preview.senderID, identity.timestamp == entry.timestamp {
                guard !invalidates(identity, in: roomID) else { return nil }
                return Entry(entry.preview, backingEventIDs: identity.backingEventIDs)
            }
            return entry
        }
        let nativeRemote = nativeEntry.flatMap { $0.isLocalEcho ? nil : $0 }
        // A validated summary has the timeline identity. Otherwise prefer
        // the timeline on a tie because it may carry better redaction evidence.
        let remote = requiresRawValidation ? nativeRemote ?? rawRemote : latest(nativeRemote, rawRemote)
        // A reset can temporarily produce an empty window even
        // after pagination reached the start. Only invalidation clears the
        // last verified event; redaction/ignore above already evicted it.
        let live = remote ?? retained[roomID]
        if let live {
            if live != retained[roomID] {
                retained[roomID] = live
                identities[roomID] = live.identity
            }
            emptyStates[roomID] = nil
        } else if reachesStart, identities[roomID] == nil, emptyStates[roomID] != .invalidated {
            emptyStates[roomID] = .confirmedEmpty
        }

        let emptyState = emptyStates[roomID] ?? .unresolved
        let nativeLocal = nativeEntry.flatMap { $0.isLocalEcho ? $0 : nil }
        if let localEcho = requiresRawValidation ? nativeLocal ?? rawLocal : latest(nativeLocal, rawLocal),
           (localEcho.timestamp ?? 0) >= (live?.timestamp ?? 0) {
            return .init(entry: localEcho, state: .resolved, stateWithoutLocalEcho: live == nil ? emptyState : .resolved,
                         isRetained: false, needsBackfill: false)
        }
        if let live {
            return .init(entry: live, state: .resolved, stateWithoutLocalEcho: .resolved,
                         isRetained: live != remote, needsBackfill: false)
        }
        // A native .none delegates pagination to Rust through the viewport.
        // The app paginator fills the gap when Rust found an event Atum needs
        // to validate or skip. A fallback without an SDK summary can also page.
        let appOwnsBackfill = native == nil || nativeCandidate?.isLocalEcho == false
        return .init(entry: nil, state: emptyState, stateWithoutLocalEcho: emptyState, isRetained: false,
                     needsBackfill: !reachesStart && appOwnsBackfill,
                     latestWasDeliveryNotice: roster.hasDeliveryNotice || open?.hasDeliveryNotice == true
                        || nativeCandidate.map {
                            RowPreview.suppressesPreview(body: $0.preview.text ?? "",
                                                          isOwn: $0.preview.isOwn, isNotice: $0.preview.isNotice)
                        } == true)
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
