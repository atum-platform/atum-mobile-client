import Foundation

/// Roster typing exists only while at least one other user is typing.
public struct RosterTypingState: Equatable, Sendable {
    public let names: [String]
    public let compactNames: String?

    public init?(kind: RoomKind, participants: [TypingParticipant]) {
        guard !participants.isEmpty else { return nil }
        names = participants.compactMap(\.name)
        compactNames = kind == .group && !names.isEmpty
            ? TypingNames.compactVisibleNames(names, maxVisible: 2)
            : nil
    }
}

public enum RosterTyping {
    public static let recentChatLimit = 32

    public struct Room: Equatable, Sendable {
        public let id: String
        public let kind: RoomKind
        public let latestEventAt: Date?
        public let isJoined: Bool

        public init(id: String, kind: RoomKind, latestEventAt: Date?, isJoined: Bool) {
            self.id = id
            self.kind = kind
            self.latestEventAt = latestEventAt
            self.isJoined = isJoined
        }
    }

    /// All joined assistants and a bounded recency window across other chats.
    /// A room without a message sorts after dated rooms.
    public static func watchedRooms(_ rooms: [Room]) -> [String: RoomKind] {
        let joined = rooms.filter(\.isJoined).sorted {
            let lhs = $0.latestEventAt ?? .distantPast
            let rhs = $1.latestEventAt ?? .distantPast
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
        var watched = [String: RoomKind]()
        var recentCount = 0
        for room in joined where watched[room.id] == nil {
            if room.kind != .assistant {
                guard recentCount < recentChatLimit else { continue }
                recentCount += 1
            }
            watched[room.id] = room.kind
        }
        return watched
    }
}
