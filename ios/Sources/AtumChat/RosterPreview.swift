import Foundation

/// Account-scoped evidence for native room-list updates. Remote previews need
/// raw extension and, in protected rooms, shield evidence before display.
public struct RosterPreview: Equatable, Sendable {
    public static let timelineLimit: UInt32 = 20
    public static let subscriptionLimit = 20
    public static let startupReadConcurrency = 4
    public static let fallbackLimit = 15

    public static func subscriptionRoomIDs(top: [String], openRoomID: String?,
                                           limit: Int = subscriptionLimit) -> [String] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var rooms = [String]()
        for id in (openRoomID.map { [$0] } ?? []) + top where id.hasPrefix("!") && seen.insert(id).inserted {
            rooms.append(id)
            if rooms.count == limit { break }
        }
        return rooms
    }

    /// Bounded set of visible rooms eligible for one-shot local timeline fallback
    /// when `Room.latestEvent()` is suppressed, hidden, or missing.
    public static func fallbackRoomIDs(ordered: [String], openRoomID: String?,
                                       pushedRoomIDs: [String] = [],
                                       limit: Int = fallbackLimit) -> [String] {
        subscriptionRoomIDs(top: pushedRoomIDs + ordered, openRoomID: openRoomID,
                            limit: min(limit, fallbackLimit))
    }

    public enum State: String, Codable, Equatable, Sendable {
        case resolved, unresolved, confirmedEmpty, invalidated

        public var clearsCachedPreview: Bool { self == .confirmedEmpty || self == .invalidated }
    }

    public struct Identity: Codable, Equatable, Sendable {
        public let senderID: String?
        public let backingEventIDs: Set<String>
        public let timestamp: UInt64?
        public let shieldChecked: Bool?

        public init(senderID: String?, backingEventIDs: Set<String>, timestamp: UInt64? = nil,
                    shieldChecked: Bool? = nil) {
            self.senderID = senderID
            self.backingEventIDs = backingEventIDs
            self.timestamp = timestamp
            self.shieldChecked = shieldChecked
        }
    }

    public struct Entry: Equatable, Sendable {
        public let preview: RowPreview.LatestEvent
        public let backingEventIDs: Set<String>
        public let isLocalEcho: Bool
        let shieldChecked: Bool
        public var timestamp: UInt64? { preview.timestamp }
        public var identity: Identity {
            .init(senderID: preview.senderID, backingEventIDs: backingEventIDs, timestamp: timestamp,
                  shieldChecked: shieldChecked ? true : nil)
        }

        public init(_ preview: RowPreview.LatestEvent, backingEventIDs: Set<String> = [],
                    isLocalEcho: Bool = false, shieldChecked: Bool = false) {
            self.preview = preview
            self.backingEventIDs = backingEventIDs
            self.isLocalEcho = isLocalEcho
            self.shieldChecked = shieldChecked
        }
    }

    /// LatestEventValue lacks event IDs, shields and extension keys. Even a
    /// normal-looking remote message can carry a hidden voice or learning key.
    public enum NativeSummary: Sendable {
        case awaitingEvent
        case event(RowPreview.LatestEvent.Candidate, needsFallback: Bool)

        public init(candidate: RowPreview.LatestEvent.Candidate, needsFallback: Bool = false) {
            self = .event(candidate, needsFallback: needsFallback)
        }

        public init(native preview: RowPreview.LatestEvent, local: Bool) {
            self = .event(
                .init(preview: preview, originalJSON: nil, backingEventIDs: [], isLocalEcho: local),
                needsFallback: preview.needsRawInspection || (!local && preview.content != .undecryptable)
            )
        }

        public var preview: RowPreview.LatestEvent? {
            if case let .event(candidate, _) = self { return candidate.preview }
            return nil
        }

        public var needsFallback: Bool {
            switch self {
            case .awaitingEvent: true
            case let .event(_, needsFallback): needsFallback
            }
        }
    }

    /// Validates both original and latest representations from a local fallback
    /// timeline so an edit cannot turn a hidden event into a visible preview.
    public static func timelineCandidate(
        preview: RowPreview.LatestEvent, original: String?, latest: String?,
        backingEventIDs: Set<String>, local: Bool, shieldChecked: Bool = false
    ) -> RowPreview.LatestEvent.Candidate? {
        if preview.isInvisibleReceipt { return nil }
        guard local || original != nil || latest != nil || preview.content == .undecryptable else { return nil }
        func candidate(_ json: String?) -> RowPreview.LatestEvent.Candidate {
            .init(preview: preview, originalJSON: json, backingEventIDs: backingEventIDs,
                  isLocalEcho: local, shieldChecked: shieldChecked)
        }
        let first = candidate(original ?? latest)
        guard let original, let latest, original != latest, !first.voiceTranscriptHidden else { return first }
        let last = candidate(latest)
        return last.hiddenFromTranscript ? last : first
    }

    /// One contiguous local timeline snapshot, oldest event first.
    public struct Window: Sendable {
        public let redactedIDs: Set<String>
        public var reachesStart: Bool
        fileprivate let select: @Sendable (Set<String>, Set<String>) -> Selection
        public let suppressedUnread: @Sendable (_ unread: UInt64) -> UInt64

        public init(candidates: [RowPreview.LatestEvent.Candidate] = [],
                    redactedIDs: Set<String> = [], reachesStart: Bool = false) {
            let observed = candidates.reduce(into: redactedIDs) { ids, candidate in
                if candidate.preview.content == .redacted { ids.formUnion(candidate.entry.backingEventIDs) }
            }
            self.init(events: candidates, redactedIDs: observed, reachesStart: reachesStart,
                      isLocalEcho: { $0.isLocalEcho }, candidate: { $0 })
        }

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
            select = { ignored, redactions in
                var selection = Selection()
                for event in events.reversed() {
                    let local = isLocalEcho(event)
                    if local ? selection.localEcho != nil : selection.remote != nil { continue }
                    guard let item = candidate(event) else { continue }
                    if item.hiddenFromTranscript {
                        selection.hiddenIDs.formUnion(item.entry.backingEventIDs)
                        continue
                    }
                    guard !(item.preview.senderID.map(ignored.contains) ?? false),
                          item.entry.backingEventIDs.isDisjoint(with: redactions) else { continue }
                    if item.preview.isDisplayable {
                        if local { selection.localEcho = item.entry } else { selection.remote = item.entry }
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
        var hiddenIDs = Set<String>()
    }

    public struct Resolution: Equatable, Sendable {
        public let entry: Entry?
        public let state: State
        public let stateWithoutLocalEcho: State
        public let isRetained: Bool
        public let needsFallback: Bool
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

    @discardableResult
    public mutating func updateIgnored(_ ids: Set<String>) -> Bool {
        guard ignored != ids else { return false }
        ignored = ids
        for id in identities.keys where identities[id]?.senderID.map(ids.contains) == true {
            evictRetained(for: id)
        }
        return true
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
        if identities[roomID] == nil || !entry.backingEventIDs.isEmpty { identities[roomID] = entry.identity }
    }

    public mutating func removeRoom(_ roomID: String) {
        retained[roomID] = nil
        identities[roomID] = nil
        emptyStates[roomID] = nil
        redactions[roomID] = nil
    }

    public mutating func deactivate() { self = Self() }

    public mutating func clearDisplayEvidence() {
        let ids = ignored
        self = Self()
        ignored = ids
    }

    public mutating func resolve(roomID: String, joined: Bool, window: Window = .init(),
                                 openWindow: Window? = nil, native: NativeSummary? = nil,
                                 requiresShield: Bool = false) -> Resolution {
        guard joined else {
            removeRoom(roomID)
            return .init(entry: nil, state: .invalidated, stateWithoutLocalEcho: .invalidated,
                         isRetained: false, needsFallback: false)
        }
        // A plain -> encrypted/unknown transition must also invalidate disk
        // previews. An unresolved row alone allows Home to borrow cached text.
        if requiresShield && identities[roomID]?.shieldChecked != true {
            evictRetained(for: roomID)
        }
        if native?.preview?.content == .redacted, let identity = identities[roomID],
           identity.timestamp == nil || identity.timestamp == native?.preview?.timestamp {
            evictRetained(for: roomID)
        }
        recordRedactions(window.redactedIDs.union(openWindow?.redactedIDs ?? []), in: roomID)
        let redactedIDs = redactions[roomID] ?? []
        let roster = window.select(ignored, redactedIDs)
        let open = openWindow?.select(ignored, redactedIDs)
        let hidden = roster.hiddenIDs.union(open?.hiddenIDs ?? [])
        if let identity = identities[roomID], !hidden.isDisjoint(with: identity.backingEventIDs) {
            evictRetained(for: roomID)
        }
        let reachesStart = window.reachesStart || openWindow?.reachesStart == true
        func latest(_ a: Entry?, _ b: Entry?) -> Entry? {
            if let b, (b.timestamp ?? 0) >= (a?.timestamp ?? 0) { return b }
            return a
        }
        func visible(_ entry: Entry?) -> Entry? {
            guard let entry, hidden.isDisjoint(with: entry.backingEventIDs),
                  !requiresShield || entry.shieldChecked else { return nil }
            return entry
        }
        let rawRemote = latest(visible(roster.remote), visible(open?.remote))
        let rawLocal = latest(visible(roster.localEcho), visible(open?.localEcho))

        let nativeCandidate: RowPreview.LatestEvent.Candidate?
        let needsFallback: Bool
        if case let .event(candidate, fallback)? = native {
            nativeCandidate = candidate
            needsFallback = fallback
        } else {
            nativeCandidate = nil
            needsFallback = native == nil || (native != nil && rawRemote == nil && rawLocal == nil)
        }

        let nativeEntry = nativeCandidate.flatMap { candidate -> Entry? in
            let entry = candidate.entry
            guard !needsFallback, candidate.isDisplayable, !isIgnored(entry),
                  !requiresShield || entry.shieldChecked || entry.isLocalEcho || entry.preview.content == .undecryptable,
                  entry.backingEventIDs.isDisjoint(with: redactedIDs) else { return nil }
            if entry.backingEventIDs.isEmpty, !entry.isLocalEcho, let identity = identities[roomID],
               identity.senderID == entry.preview.senderID, identity.timestamp == entry.timestamp {
                guard !invalidates(identity, in: roomID) else { return nil }
                return Entry(entry.preview, backingEventIDs: identity.backingEventIDs)
            }
            return entry
        }
        let nativeRemote = nativeEntry.flatMap { $0.isLocalEcho ? nil : $0 }
        let remote = latest(nativeRemote, rawRemote)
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
        if let localEcho = latest(nativeLocal, rawLocal), (localEcho.timestamp ?? 0) >= (live?.timestamp ?? 0) {
            return .init(entry: localEcho, state: .resolved,
                         stateWithoutLocalEcho: live == nil ? emptyState : .resolved,
                         isRetained: false, needsFallback: false)
        }
        if let live {
            // Keep retained preview while a suppressed/notice native event still needs
            // one-shot fallback verification (e.g. voice transcript or cleared working line).
            let verifiedMatch = !live.backingEventIDs.isEmpty && nativeCandidate?.preview == live.preview
            let stillNeedsFallback = needsFallback && rawRemote == nil && !reachesStart && !verifiedMatch
            return .init(entry: live, state: .resolved, stateWithoutLocalEcho: .resolved,
                         isRetained: live != remote, needsFallback: stillNeedsFallback)
        }
        let isDeliveryNotice = roster.hasDeliveryNotice || open?.hasDeliveryNotice == true
            || nativeCandidate.map {
                RowPreview.suppressesPreview(body: $0.preview.text ?? "",
                                             isOwn: $0.preview.isOwn, isNotice: $0.preview.isNotice)
            } == true
        return .init(entry: nil, state: emptyState, stateWithoutLocalEcho: emptyState,
                     isRetained: false, needsFallback: !reachesStart && needsFallback,
                     latestWasDeliveryNotice: isDeliveryNotice)
    }

    private func isIgnored(_ entry: Entry) -> Bool {
        entry.preview.senderID.map(ignored.contains) ?? false
    }

    public static func redactionTarget(json: String?, contentOnly: Bool = false) -> String? {
        guard let object = object(json) else { return nil }
        if contentOnly { return eventID(object["redacts"]) }
        guard object["type"] as? String == "m.room.redaction" else { return nil }
        return eventID(object["redacts"]) ?? eventID((object["content"] as? [String: Any])?["redacts"])
    }

    public static func backingEventIDs(originalID: String?, latestEditJSON: String?) -> Set<String> {
        var ids = Set([eventID(originalID)].compactMap { $0 })
        if let edit = object(latestEditJSON), let id = eventID(edit["event_id"]) { ids.insert(id) }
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
