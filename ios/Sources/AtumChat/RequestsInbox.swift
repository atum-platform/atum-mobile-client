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
        guard let raw, raw.hasPrefix("@"),
              let colon = raw.firstIndex(of: ":") else { return nil }
        let localpart = raw[raw.index(after: raw.startIndex)..<colon]
        let server = raw[raw.index(after: colon)...]
        guard isValidLocalpart(localpart), isValidServerName(server) else { return nil }
        return (String(localpart), String(server))
    }

    private static func isValidLocalpart(_ localpart: Substring) -> Bool {
        !localpart.isEmpty && localpart.unicodeScalars.allSatisfy { s in
            s.isASCII && (
                (0x30...0x39).contains(s.value) // 0-9
                || (0x41...0x5A).contains(s.value) // A-Z
                || (0x61...0x7A).contains(s.value) // a-z
                || s.value == 0x2E || s.value == 0x5F || s.value == 0x3D // . _ =
                || s.value == 0x2D || s.value == 0x2F || s.value == 0x2B // - / +
            )
        }
    }

    /// Matrix server-name grammar: DNS hostname, IPv4, or bracketed IPv6
    /// literal, with an optional `:1..65535` port.
    private static func isValidServerName(_ server: Substring) -> Bool {
        guard !server.isEmpty else { return false }
        let host: Substring
        let port: Substring?
        if server.hasPrefix("[") {
            guard let close = server.firstIndex(of: "]") else { return false }
            host = server[server.index(after: server.startIndex)..<close]
            let rest = server[server.index(after: close)...]
            if rest.isEmpty {
                port = nil
            } else if rest.hasPrefix(":") {
                port = rest.dropFirst()
            } else {
                return false
            }
            guard isValidIPv6(host) else { return false }
        } else {
            let parts = server.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            switch parts.count {
            case 1:
                host = parts[0]
                port = nil
            case 2:
                host = parts[0]
                port = parts[1]
            default:
                return false
            }
            guard isValidIPv4OrHostname(host) else { return false }
        }
        if let port {
            guard !port.isEmpty, !port.hasPrefix("0"),
                  port.unicodeScalars.allSatisfy({ $0.isASCII && (0x30...0x39).contains($0.value) }),
                  let number = Int(port), (1...65535).contains(number) else { return false }
        }
        return true
    }

    private static func isValidIPv6(_ host: Substring) -> Bool {
        guard !host.isEmpty,
              host.unicodeScalars.allSatisfy({
                  $0.isASCII && (
                      (0x30...0x39).contains($0.value)
                      || (0x41...0x46).contains($0.value)
                      || (0x61...0x66).contains($0.value)
                      || $0.value == 0x3A || $0.value == 0x2E
                  )
              }) else { return false }
        var addr = in6_addr()
        return String(host).withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    private static func isValidIPv4OrHostname(_ host: Substring) -> Bool {
        guard !host.isEmpty, host.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else { return false }
        let allDigits: (Substring) -> Bool = {
            $0.unicodeScalars.allSatisfy { $0.isASCII && (0x30...0x39).contains($0.value) }
        }
        if labels.allSatisfy(allDigits) {
            return labels.count == 4 && labels.allSatisfy {
                ($0.count == 1 || !$0.hasPrefix("0")) && UInt8($0) != nil
            }
        }
        guard !(labels.count > 1 && allDigits(labels[labels.index(before: labels.endIndex)])) else {
            return false
        }
        return labels.allSatisfy { label in
            guard let first = label.unicodeScalars.first, let last = label.unicodeScalars.last,
                  first.value != 0x2D, last.value != 0x2D else { return false }
            return label.unicodeScalars.allSatisfy { s in
                s.isASCII && (
                    (0x30...0x39).contains(s.value)
                    || (0x41...0x5A).contains(s.value)
                    || (0x61...0x7A).contains(s.value)
                    || s.value == 0x2D
                )
            }
        }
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
