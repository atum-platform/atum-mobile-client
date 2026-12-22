import Foundation

/// How earlier history loads beyond the initial cache page.
public enum HistoryLoading: Equatable, Sendable {
    case onScroll
    case whileFollowing(pages: Int)
}

/// Long-press message action rules (B20), enforced by both the menu and store.
public enum ChatItemRules {
    private static func isActionable(_ item: ChatItem) -> Bool {
        guard item.kind.isEventContent else { return false }
        switch item.kind {
        case .roomState, .placeholder(.redacted): return false
        default: return item.eventOrTransactionId != nil
        }
    }

    public static func canReply(_ item: ChatItem) -> Bool { isActionable(item) && item.eventID != nil }
    public static func canReact(_ item: ChatItem) -> Bool { isActionable(item) }
    public static func canDelete(_ item: ChatItem) -> Bool { isActionable(item) && item.isOwn }

    public static func canEdit(_ item: ChatItem, in kind: RoomKind) -> Bool {
        guard kind == .person || kind == .group, isActionable(item), item.isOwn, item.kind == .message else {
            return false
        }
        if case .failed = item.delivery { return false }
        return true
    }
}

/// Shared constants for held-send rows and background pagination.
public enum ConversationCore {
    public static let pageSize: UInt16 = PaginationPolicy.pageSize
    public static let pageRetryDelay: TimeInterval = 5
    public static let handingGrace: TimeInterval = 5
    public static let heldRowPrefix = "atum.held."
}

/// Pure, unit-testable composer draft, edit/reply target, and held-send state.
public struct DraftState: Equatable, Sendable {
    public struct PendingSend: Equatable, Sendable {
        public var id: String
        public var text: String
        public var replyToEventID: String?
        public var timestamp: Date
        public var isBotReply: Bool

        public init(id: String, text: String, replyToEventID: String? = nil,
                    timestamp: Date, isBotReply: Bool = false) {
            self.id = id
            self.text = text
            self.replyToEventID = replyToEventID
            self.timestamp = timestamp
            self.isBotReply = isBotReply
        }
    }

    public enum SendDisposition: Equatable, Sendable {
        case none
        case edit(ChatEventRef, text: String)
        case send(text: String, replyToEventID: String?)
        case held
    }

    public var draft: String
    public private(set) var replyTarget: String?
    public private(set) var editTarget: String?
    private var draftBeforeEdit: String?
    public private(set) var pendingSends = [PendingSend]()
    public private(set) var handing = [PendingSend]()
    private var handingSince: Date?
    private var knownEchoIDs = Set<String>()
    private var requeueIndex = 0
    private var heldSequence: UInt64 = 0

    public init(draft: String = "") {
        self.draft = draft
    }

    public mutating func setReplyTarget(_ eventID: String?) {
        if eventID != nil { endEdit() }
        replyTarget = eventID
    }

    public mutating func cancelReply() { replyTarget = nil }

    @discardableResult
    public mutating func beginEdit(_ item: ChatItem, in kind: RoomKind) -> Bool {
        guard ChatItemRules.canEdit(item, in: kind) else { return false }
        replyTarget = nil
        if editTarget == nil { draftBeforeEdit = draft }
        editTarget = item.id
        draft = item.body
        return true
    }

    public mutating func cancelEdit() { endEdit() }

    public mutating func endEdit() {
        guard editTarget != nil else { return }
        editTarget = nil
        draft = draftBeforeEdit ?? ""
        draftBeforeEdit = nil
    }

    public mutating func takeMediaCaption() -> (caption: String?, replyToEventID: String?)? {
        guard editTarget == nil else { return nil }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        let reply = replyTarget
        replyTarget = nil
        return (text.isEmpty ? nil : text, reply)
    }

    public mutating func prepareSend(isAttached: Bool, editItem: ChatItem?,
                                     kind: RoomKind, now: Date) -> SendDisposition {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .none }
        if editTarget != nil {
            guard isAttached else { return .none }
            guard let editItem, ChatItemRules.canEdit(editItem, in: kind),
                  let ref = editItem.eventOrTransactionId else {
                editTarget = nil
                draft = Self.joined([draftBeforeEdit ?? "", draft])
                draftBeforeEdit = nil
                return .none
            }
            editTarget = nil
            draft = draftBeforeEdit ?? ""
            draftBeforeEdit = nil
            return .edit(ref, text: text)
        }
        draft = ""
        let reply = replyTarget
        replyTarget = nil
        guard isAttached else {
            pendingSends.append(newHeld(text: text, replyToEventID: reply, isBotReply: false, now: now))
            return .held
        }
        return .send(text: text, replyToEventID: reply)
    }

    public mutating func prepareBotReply(_ raw: String, isAppBot: Bool,
                                         isAttached: Bool, now: Date) -> SendDisposition {
        guard isAppBot else { return .none }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .none }
        guard isAttached else {
            pendingSends.append(newHeld(text: text, replyToEventID: nil, isBotReply: true, now: now))
            return .held
        }
        return .send(text: text, replyToEventID: nil)
    }

    public mutating func dropBotReplies() {
        pendingSends.removeAll(where: \.isBotReply)
        handing.removeAll(where: \.isBotReply)
    }

    public mutating func resetRequeueIndex() { requeueIndex = 0 }

    /// Holds a send (or requeues one that lost its timeline before later taps).
    public mutating func holdSend(text: String, replyToEventID: String?, isBotReply: Bool = false,
                                  requeueFront: Bool = false, isAppBot: Bool, now: Date) {
        if isBotReply && !isAppBot {
            handing.removeAll { $0.text == text && $0.isBotReply }
            return
        }
        var held = newHeld(text: text, replyToEventID: replyToEventID, isBotReply: isBotReply, now: now)
        if let index = handing.firstIndex(where: { $0.text == text && $0.isBotReply == isBotReply }) {
            held = handing.remove(at: index)
        }
        if requeueFront {
            pendingSends.insert(held, at: min(requeueIndex, pendingSends.count))
            requeueIndex += 1
        } else {
            pendingSends.append(held)
        }
    }

    /// Flushes pending sends in tap order when attached, retaining them in `handing` until echoes arrive.
    public mutating func flushPending(isAppBot: Bool, displayRows: [ChatRow], now: Date) -> [PendingSend] {
        guard !pendingSends.isEmpty else { return [] }
        let flushed = pendingSends.filter { !$0.isBotReply || isAppBot }
        pendingSends.removeAll()
        guard !flushed.isEmpty else { return [] }
        if handing.isEmpty { knownEchoIDs = Set(displayRows.lazy.filter(\.item.isLocalEcho).map(\.id)) }
        handing += flushed
        handingSince = now
        return flushed
    }

    public mutating func removeHeld(_ itemID: String) -> Bool {
        guard let index = pendingSends.firstIndex(where: { $0.id == itemID }) else { return false }
        pendingSends.remove(at: index)
        return true
    }

    public mutating func sendRefused(text: String) -> Bool {
        guard let index = handing.firstIndex(where: { $0.text == text }) else { return false }
        handing.remove(at: index)
        return true
    }

    public mutating func settleHanding(_ rows: [ChatRow], now: Date) {
        guard !handing.isEmpty else { return }
        let fresh = Set(rows.lazy.filter { $0.item.isOwn && $0.item.isLocalEcho }.map(\.id)).subtracting(knownEchoIDs)
        knownEchoIDs.formUnion(fresh)
        handing.removeFirst(min(fresh.count, handing.count))
        expireHanding(now: now)
    }

    public mutating func expireHanding(now: Date) {
        if let handingSince, now >= handingSince.addingTimeInterval(ConversationCore.handingGrace) {
            handing.removeAll()
        }
        if handing.isEmpty { handingSince = nil }
    }

    /// Returns held sends to the composer draft (leaving chat or failed attach).
    @discardableResult
    public mutating func returnHeldSends(isAppBot: Bool) -> Bool {
        guard !pendingSends.isEmpty else { return false }
        let restorable = isAppBot ? pendingSends : pendingSends.filter { !$0.isBotReply }
        let texts = restorable.map(\.text)
        if editTarget == nil, replyTarget == nil,
           let reply = restorable.lazy.compactMap(\.replyToEventID).first {
            replyTarget = reply
        }
        pendingSends.removeAll()
        guard !texts.isEmpty else { return true }
        if editTarget != nil {
            draftBeforeEdit = Self.joined(texts + [draftBeforeEdit ?? ""])
        } else {
            draft = Self.joined(texts + [draft])
        }
        return true
    }

    public func heldRows(ownUserID: String) -> [ChatRow] {
        (handing + pendingSends).map { held in
            ChatRow(item: ChatItem(id: held.id, kind: .message, sender: ownUserID, isOwn: true,
                                   isLocalEcho: true, timestamp: held.timestamp, delivery: .sending(),
                                   body: held.text, replyTo: held.replyToEventID),
                    delivery: .sending)
        }
    }

    private mutating func newHeld(text: String, replyToEventID: String?,
                                  isBotReply: Bool, now: Date) -> PendingSend {
        heldSequence &+= 1
        return PendingSend(id: ConversationCore.heldRowPrefix + String(heldSequence), text: text,
                           replyToEventID: replyToEventID, timestamp: now, isBotReply: isBotReply)
    }

    public static func joined(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension FollowPolicy {
    /// Only republish when visible follow state or jump pill changes (not raw scroll distances).
    public func needsPublishing(over published: FollowPolicy) -> Bool {
        state != published.state || pill != published.pill
    }
}

/// Preserves older displayed rows above a renewed timeline until back-pagination catches up.
public enum SessionHandover {
    public static func rows(displayed: [ChatRow], incoming: [ChatRow], following: Bool = false) -> [ChatRow]? {
        let displayed = displayed.filter { !$0.item.kind.isSynthetic }
        guard let firstEvent = incoming.firstIndex(where: { $0.item.kind.isEventContent }) else {
            return displayed.contains(where: { $0.item.kind.isEventContent }) ? displayed : nil
        }
        guard !following else { return nil }
        guard let overlap = displayed.firstIndex(where: { $0.id == incoming[firstEvent].id }) else { return nil }
        let tail = incoming[firstEvent...]
        let tailIDs = Set(tail.map(\.id))
        let older = displayed[..<overlap].filter { !tailIDs.contains($0.id) }
        guard older.contains(where: { $0.item.kind.isEventContent }) else { return nil }
        return older + tail
    }

    public static func withoutCompanyTurnPresentation(_ rows: [ChatRow], removeGreeting: Bool = false) -> [ChatRow] {
        rows.compactMap { row in
            var row = row
            if row.item.companyTurn != nil {
                guard row.id != Projection.typingRowID else { return nil }
                row.item.companyTurn = nil
                row.item.interim = false
                row.item.progress = nil
            }
            if removeGreeting { row.item.privateCosGreeting = nil }
            return row
        }
    }

    public static func withoutBotMetadata(_ rows: [ChatRow]) -> [ChatRow] {
        var result = rows
        for index in rows.indices where rows[index].item.appBotMeta != nil || rows[index].item.botAPI != nil {
            result[index].item.appBotMeta = nil
            result[index].item.botAPI = nil
        }
        return result
    }
}
