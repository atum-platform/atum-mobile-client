/// Who is typing, as the chat shows it (plan B10, B11, §2.7).
///
/// Real signals only: these names come from the SDK's typing listener
/// (`Room.subscribeToTypingNotifications`), never from a guess that an agent
/// is working. Nothing here invents a typer.
public enum TypingNames {
    /// The others typing, in the SDK's order. My own user is dropped (the
    /// bindings do not say whether the SDK already drops it), and so are
    /// empty and repeated IDs.
    public static func others(_ typingUserIDs: [String], ownUserID: String,
                              ignoredUserIDs: Set<String> = [], isJoined: Bool = true) -> [String] {
        guard isJoined else { return [] }
        var seen = Set<String>()
        return typingUserIDs.filter { userID in
            !userID.isEmpty && userID != ownUserID && !ignoredUserIDs.contains(userID)
                && seen.insert(userID).inserted
        }
    }

    /// Display names for the typing footer, in the SDK's
    /// order. `name` returns the name the chat already shows for that sender
    /// (the app applies `MobileSenderLabelPolicy`, which never shows a raw
    /// Matrix ID), or nil while it has none.
    ///
    public static func displayNames(_ typingUserIDs: [String], ownUserID: String, kind: RoomKind,
                                    roomTitle: String?, name: (String) -> String?) -> [String] {
        participants(others(typingUserIDs, ownUserID: ownUserID), kind: kind,
                     roomTitle: roomTitle, name: name).compactMap(\.name)
    }

    /// Keeps unnamed typers in the activity signal while their profiles load.
    public static func participants(_ userIDs: [String], kind: RoomKind, roomTitle: String?,
                                    name: (String) -> String?, avatarURI: (String) -> String? = { _ in nil },
                                    isAgent: (String) -> Bool = { _ in false }) -> [TypingParticipant] {
        let fallback = unnamedTyperName(kind: kind, roomTitle: roomTitle)
        var usedFallback = false
        return userIDs.map { userID in
            let displayName: String?
            if let value = name(userID), !value.isEmpty {
                displayName = value
            } else if let fallback, !usedFallback {
                usedFallback = true
                displayName = fallback
            } else {
                displayName = nil
            }
            return TypingParticipant(id: userID, name: displayName, avatarURI: avatarURI(userID),
                                     isAgent: isAgent(userID))
        }
    }

    /// What an unnamed typer shows as: the room's title in agent and bot
    /// rooms (the title is the agent's or bot's name); nothing in people and
    /// group rooms.
    public static func unnamedTyperName(kind: RoomKind, roomTitle: String?) -> String? {
        switch kind {
        case .assistant, .appBot:
            guard let roomTitle, !roomTitle.isEmpty else { return nil }
            return roomTitle
        case .person, .group:
            return nil
        }
    }

    /// B11: one to three names are named; more is "many".
    public static func line(_ names: [String]) -> TypingLine {
        switch names.count {
        case 0: return .nobody
        case 1...TypingLine.maximumNamed: return .names(names)
        default: return .many
        }
    }

    /// Desktop reserves the last visible slot for the overflow count.
    public static func compactVisibleNames(_ names: [String], maxVisible: Int = 3) -> String {
        let maxVisible = max(1, maxVisible)
        guard names.count > maxVisible else { return names.joined(separator: ", ") }
        let shown = max(1, maxVisible - 1)
        return "\(names.prefix(shown).joined(separator: ", ")) +\(names.count - shown)"
    }

    /// Every room puts its typing indicator in the transcript footer.
    public static func presentation(kind _: RoomKind, names: [String]) -> TypingPresentation {
        TypingPresentation(rowNames: names, line: .nobody)
    }
}

public struct TypingParticipant: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    /// A display-safe label, or nil while unavailable. The ID is for identity only.
    public let name: String?
    public let avatarURI: String?
    public let isAgent: Bool

    public init(id: String, name: String?, avatarURI: String? = nil, isAgent: Bool = false) {
        self.id = id
        self.name = name
        self.avatarURI = avatarURI
        self.isAgent = isAgent
    }
}

/// Ephemeral room activity shared by the transcript and roster observers.
public struct RoomTypingActivity: Equatable, Sendable {
    public private(set) var userIDs: [String] = []

    public init() {}

    public mutating func replace(_ userIDs: [String], ownUserID: String, ignoredUserIDs: Set<String> = [],
                                 isJoined: Bool) {
        self.userIDs = TypingNames.others(userIDs, ownUserID: ownUserID, ignoredUserIDs: ignoredUserIDs,
                                        isJoined: isJoined)
    }

    public mutating func messageReceived(from sender: String) {
        userIDs.removeAll { $0 == sender }
    }

    public func visibleUserIDs(ignoredUserIDs: Set<String>?, isJoined: Bool) -> [String] {
        guard isJoined, let ignoredUserIDs else { return [] }
        return userIDs.filter { !ignoredUserIDs.contains($0) }
    }
}

/// Localized typing copy continues to use the existing one/some/many cases.
public enum TypingLine: Equatable, Hashable, Sendable {
    case nobody
    /// One to three names, in the SDK's order.
    case names([String])
    /// More than three people.
    case many

    public static let maximumNamed = 3
}

/// Typing for one room, split by where it shows (§2.7).
public struct TypingPresentation: Equatable, Hashable, Sendable {
    /// Names for the projection's typing row (`Projection.rows(typingNames:)`).
    public var rowNames: [String]
    /// The line above the composer.
    public var line: TypingLine

    public init(rowNames: [String], line: TypingLine) {
        self.rowNames = rowNames
        self.line = line
    }
}
