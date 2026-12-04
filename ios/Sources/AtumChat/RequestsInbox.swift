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

    /// Both `inviterID` and `ownerUserID` must be valid non-empty Matrix IDs
    /// with a server; missing or malformed IDs always fail closed to `.person`.
    /// `knownAssistantUserIDs` are exact IDs the app already knows to be
    /// assistants or bots (its own, a company's, the catalog's) and are the
    /// only IDs that may bypass homeserver matching. Any other ID must share
    /// the owner's non-empty homeserver and match Atum's opaque allocated
    /// assistant/app localpart format (`@agent-<16+ hex>:server`,
    /// `@app-<16+ hex>:server`).
    public static func classify(inviterID: String?, ownerUserID: String?,
                                knownAssistantUserIDs: Set<String> = []) -> Self {
        guard let inviter = parseMatrixID(inviterID),
              let owner = parseMatrixID(ownerUserID) else { return .person }
        if let inviterID, knownAssistantUserIDs.contains(inviterID) { return .assistant }
        guard inviter.server.lowercased() == owner.server.lowercased() else { return .person }
        let isOpaqueAssistant = inviter.localpart.range(
            of: #"^(agent|app)-[0-9a-f]{16,}$"#, options: .regularExpression
        ) != nil
        return isOpaqueAssistant ? .assistant : .person
    }

    private static func parseMatrixID(_ raw: String?) -> (localpart: String, server: String)? {
        guard let raw, raw.hasPrefix("@"), !raw.contains(where: \.isWhitespace),
              let colon = raw.firstIndex(of: ":") else { return nil }
        let localpart = raw[raw.index(after: raw.startIndex)..<colon]
        let server = raw[raw.index(after: colon)...]
        guard !localpart.isEmpty, !server.isEmpty else { return nil }
        return (String(localpart), String(server))
    }
}

/// Pure domain types and block-eligibility rules for the safe invite preview
/// (Element X's invite screen): tapping a request opens this, never `join()`.
public enum InvitePreview {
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
        /// True only when the app verified the inviter is non-protected and all
        /// protected rosters are loaded (fail-closed default: false).
        public var canBlockInviter: Bool

        public init(roomID: String, roomName: String? = nil, isDirect: Bool = true,
                    inviterID: String? = nil, inviterName: String? = nil,
                    inviterAvatarURL: String? = nil, roomAvatarURL: String? = nil,
                    attribution: InviterAttribution = .person,
                    canBlockInviter: Bool = false) {
            self.roomID = roomID
            self.roomName = roomName
            self.isDirect = isDirect
            self.inviterID = inviterID
            self.inviterName = inviterName
            self.inviterAvatarURL = inviterAvatarURL
            self.roomAvatarURL = roomAvatarURL
            self.attribution = attribution
            self.canBlockInviter = canBlockInviter
        }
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

    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        case failedToLoad(LoadFailure)
        case acting(Action)
        case actionFailed(Action)
        case finished
    }

    /// Whether `userID` may be added to `m.ignored_user_list`.
    /// Fails closed when the owner identity or any protected roster (own
    /// assistants, catalog app bots, official accounts) has not loaded yet,
    /// and refuses self, own assistants, catalog app bots, and official
    /// accounts (including Founder).
    public static func canBlock(
        userID: String?,
        ownUserID: String?,
        ownAssistantUserIDs: Set<String>?,
        catalogBotUserIDs: Set<String>?,
        officialAccountUserIDs: Set<String>?
    ) -> Bool {
        guard let userID, !userID.isEmpty,
              let ownUserID, !ownUserID.isEmpty,
              let ownAssistantUserIDs,
              let catalogBotUserIDs,
              let officialAccountUserIDs else { return false }
        return userID != ownUserID
            && !ownAssistantUserIDs.contains(userID)
            && !catalogBotUserIDs.contains(userID)
            && !officialAccountUserIDs.contains(userID)
    }
}
