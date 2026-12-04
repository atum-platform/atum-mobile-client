import Foundation

/// Who sent an invitation, as the Requests inbox and the invite preview
/// present it. Pure: SDK and app adapters pass plain Matrix IDs in.
///
/// An invitation from one of the owner's own assistants or a catalog app bot
/// never reaches here (the session accepts it before projection,
/// `MobileInvitePolicy`). What remains and looks like an assistant is someone
/// else's: typically a friend's assistant introducing itself for them. It
/// gets a warm "Assistant" badge, never the person's own-assistant styling.
public enum InviterAttribution: Equatable, Sendable {
    case person
    case assistant

    /// Atum platform accounts for assistants and app bots use these
    /// localpart prefixes (`@agent-…:server`, `@app-…:server`).
    static let assistantLocalpartPrefixes = ["agent-", "app-"]

    /// `knownAssistantUserIDs` are exact IDs the app already knows to be
    /// assistants or bots (its own, a company's, the catalog's). Anything else
    /// is judged only by the Atum localpart convention; a display name never
    /// promotes a person to an assistant (a person can name themselves "Bot").
    public static func classify(inviterID: String?, knownAssistantUserIDs: Set<String> = []) -> Self {
        guard let inviterID, inviterID.hasPrefix("@"), let colon = inviterID.firstIndex(of: ":") else { return .person }
        if knownAssistantUserIDs.contains(inviterID) { return .assistant }
        let localpart = inviterID[inviterID.index(after: inviterID.startIndex)..<colon].lowercased()
        let isAssistant = assistantLocalpartPrefixes.contains { prefix in
            localpart.hasPrefix(prefix) && localpart.count > prefix.count
        }
        return isAssistant ? .assistant : .person
    }
}

/// The collapsible Requests (N) banner above Chats.
public struct RequestsInboxBanner: Equatable, Sendable {
    public let count: Int
    public let isExpanded: Bool

    public init(count: Int, isExpanded: Bool) {
        self.count = max(0, count)
        self.isExpanded = isExpanded
    }

    /// No banner at all without a pending request.
    public var isVisible: Bool { count > 0 }
    /// Rows are listed only while the banner is open.
    public var showsRows: Bool { isVisible && isExpanded }
    /// What the count pill reads; large inboxes cap like the app badge.
    public var countText: String { count > 99 ? "99+" : String(count) }

    /// Splits a roster into active chats and requests, keeping each side's
    /// order. Requests are never active chats.
    public static func partition<Row>(_ rows: [Row], isRequest: (Row) -> Bool) -> (chats: [Row], requests: [Row]) {
        var chats = [Row](), requests = [Row]()
        for row in rows {
            if isRequest(row) { requests.append(row) } else { chats.append(row) }
        }
        return (chats, requests)
    }
}

/// The safe invite preview (Element X's invite screen): tapping a request
/// opens this, never `join()`. A join, decline or block runs only after an
/// explicit choice; the reducer emits the side effect and the adapter reports
/// back. Loading and failure are distinct states: a failed read is shown as
/// a failure with Retry, never as an empty preview.
public struct InvitePreview: Equatable, Sendable {
    public struct Details: Equatable, Sendable {
        public var roomID: String
        /// A readable room or DM title, else nil (the sheet uses the row's).
        public var roomName: String?
        public var isDirect: Bool
        public var inviterID: String?
        public var inviterName: String?
        public var inviterAvatarURL: String?
        public var roomAvatarURL: String?
        public var attribution: InviterAttribution

        public init(roomID: String, roomName: String? = nil, isDirect: Bool = true,
                    inviterID: String? = nil, inviterName: String? = nil,
                    inviterAvatarURL: String? = nil, roomAvatarURL: String? = nil,
                    attribution: InviterAttribution = .person) {
            self.roomID = roomID
            self.roomName = roomName
            self.isDirect = isDirect
            self.inviterID = inviterID
            self.inviterName = inviterName
            self.inviterAvatarURL = inviterAvatarURL
            self.roomAvatarURL = roomAvatarURL
            self.attribution = attribution
        }

        /// Decline & Block needs someone to block.
        public var canBlockInviter: Bool { !(inviterID ?? "").isEmpty }
    }

    public enum LoadFailure: Error, Equatable, Sendable {
        /// The session could not read the room (offline, replaced session).
        case unavailable
        /// The invitation was accepted, declined or withdrawn elsewhere.
        case noLongerInvited
    }

    public typealias LoadResult = Result<Details, LoadFailure>

    public enum Action: Equatable, Sendable {
        case accept, decline, declineAndBlock
    }

    public enum Outcome: Equatable, Sendable {
        case accepted, declined, declinedAndBlocked
    }

    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        case failedToLoad(LoadFailure)
        case acting(Action)
        case actionFailed(Action)
        case finished(Outcome)
    }

    /// The adapter's side effects. `perform` is the only path to a join.
    public enum Effect: Equatable, Sendable {
        case load(roomID: String)
        case accept(roomID: String)
        case decline(roomID: String)
        case declineAndBlock(roomID: String, inviterID: String)
    }

    public enum Event: Equatable, Sendable {
        case loaded(LoadResult)
        case retry
        case request(Action)
        case succeeded(Action)
        case failed(Action)
    }

    public let roomID: String
    public private(set) var phase: Phase = .loading
    public private(set) var details: Details?

    public init(roomID: String) {
        self.roomID = roomID
    }

    /// The first effect: read the invitation. Never a join.
    public var initialEffect: Effect { .load(roomID: roomID) }

    public var isBusy: Bool {
        if case .acting = phase { return true }
        return phase == .loading
    }

    public var isFinished: Bool {
        if case .finished = phase { return true }
        return false
    }

    /// Accept needs a read preview: the person sees who invited them first.
    public var canAccept: Bool { isActionable && details != nil }
    /// Decline is always safe once nothing else runs, even after a failed read.
    public var canDecline: Bool {
        if case .failedToLoad(.unavailable) = phase { return true }
        return isActionable
    }
    public var canDeclineAndBlock: Bool { isActionable && details?.canBlockInviter == true }

    private var isActionable: Bool {
        switch phase {
        case .ready, .actionFailed: return true
        case .loading, .failedToLoad, .acting, .finished: return false
        }
    }

    /// Applies one event and returns the effect to run, if any. Events that
    /// do not fit the current phase (a second tap while acting, a late load
    /// after finishing) change nothing.
    @discardableResult
    public mutating func send(_ event: Event) -> Effect? {
        switch event {
        case let .loaded(result):
            guard phase == .loading else { return nil }
            switch result {
            case let .success(value) where value.roomID == roomID:
                details = value
                phase = .ready
            case .success:
                phase = .failedToLoad(.unavailable)
            case let .failure(failure):
                phase = .failedToLoad(failure)
            }
            return nil
        case .retry:
            guard case .failedToLoad(.unavailable) = phase else { return nil }
            phase = .loading
            return .load(roomID: roomID)
        case let .request(action):
            switch action {
            case .accept:
                guard canAccept else { return nil }
                phase = .acting(.accept)
                return .accept(roomID: roomID)
            case .decline:
                guard canDecline else { return nil }
                phase = .acting(.decline)
                return .decline(roomID: roomID)
            case .declineAndBlock:
                guard canDeclineAndBlock, let inviterID = details?.inviterID else { return nil }
                phase = .acting(.declineAndBlock)
                return .declineAndBlock(roomID: roomID, inviterID: inviterID)
            }
        case let .succeeded(action):
            guard phase == .acting(action) else { return nil }
            phase = .finished(Self.outcome(action))
            return nil
        case let .failed(action):
            guard phase == .acting(action) else { return nil }
            phase = .actionFailed(action)
            return nil
        }
    }

    private static func outcome(_ action: Action) -> Outcome {
        switch action {
        case .accept: .accepted
        case .decline: .declined
        case .declineAndBlock: .declinedAndBlocked
        }
    }
}
