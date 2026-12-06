import AtumChat
import CryptoKit
import Foundation

public enum WidgetSnapshot {
    public static let schemaVersion = 2
    public static let maximumChats = 24
    public static let oldAfter: TimeInterval = 6 * 60 * 60

    public typealias Read = (counts: Counts, identity: Identity?)

    public enum State: String, Codable, Sendable { case signedIn, signedOut }
    public enum Kind: String, Codable, Sendable { case atum, assistant, app, person, group }

    public enum Mark: Codable, Equatable, Hashable, Sendable {
        case mention(Int), count(Int), dot, quietDot, none

        public init(_ badge: Badge) {
            switch badge {
            case .mention(let value): self = .mention(value)
            case .count(let value): self = .count(value)
            case .dot: self = .dot
            case .quietDot: self = .quietDot
            case .none: self = .none
            }
        }

        public var badge: Badge {
            switch self {
            case .mention(let value): return .mention(value)
            case .count(let value): return .count(value)
            case .dot: return .dot
            case .quietDot: return .quietDot
            case .none: return .none
            }
        }
    }

    /// Available after the first unlock. Room keys are opaque and scoped to the account generation.
    public struct Counts: Codable, Equatable, Sendable {
        public var schemaVersion: Int
        public var state: State
        public var generation: String?
        public var observedAt: Date?
        public var writtenAt: Date
        /// The authoritative app-icon total includes rooms outside the published roster.
        public var appIconCount: Int
        public var marks: [String: Mark]
        public var atumRoomKey: String?

        public init(schemaVersion: Int = WidgetSnapshot.schemaVersion, state: State,
                    generation: String?, observedAt: Date?, writtenAt: Date, appIconCount: Int,
                    marks: [String: Mark], atumRoomKey: String? = nil) {
            self.schemaVersion = schemaVersion
            self.state = state
            self.generation = generation
            self.observedAt = observedAt
            self.writtenAt = writtenAt
            self.appIconCount = appIconCount
            self.marks = marks
            self.atumRoomKey = atumRoomKey
        }

        public func isOld(now: Date) -> Bool {
            guard let observedAt else { return true }
            return now >= observedAt.addingTimeInterval(WidgetSnapshot.oldAfter)
        }

        public static func signedOut(at date: Date) -> Counts {
            Counts(state: .signedOut, generation: nil, observedAt: nil, writtenAt: date,
                   appIconCount: 0, marks: [:])
        }
    }

    /// Available only while unlocked. Chats are in Home order.
    public struct Identity: Codable, Equatable, Sendable {
        public var schemaVersion: Int
        public var generation: String
        public var chats: [Chat]

        public init(schemaVersion: Int = WidgetSnapshot.schemaVersion, generation: String, chats: [Chat]) {
            self.schemaVersion = schemaVersion
            self.generation = generation
            self.chats = chats
        }

        public struct Chat: Codable, Equatable, Hashable, Identifiable, Sendable {
            public var id: String
            public var roomID: String
            public var kind: Kind
            public var name: String
            public var faceFile: String?
            public var latestEventAt: Date?
            public var isAtum: Bool

            public init(id: String, roomID: String, kind: Kind, name: String, faceFile: String? = nil,
                        latestEventAt: Date? = nil, isAtum: Bool) {
                self.id = id
                self.roomID = roomID
                self.kind = kind
                self.name = name
                self.faceFile = faceFile
                self.latestEventAt = latestEventAt
                self.isAtum = isAtum
            }
        }
    }

    /// Pass the same installation UUID used as `ShareAccount.generation`.
    public static func generation(for accountGeneration: UUID) -> String {
        SHA256.hash(data: Data(("widget-gen-v1" + accountGeneration.uuidString).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    public static func roomKey(generation: String, roomID: String) -> String {
        let digest = SHA256.hash(data: Data(("widget-room-v1" + generation + roomID).utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func isGeneration(_ generation: String) -> Bool {
        generation.utf8.count == 64 && generation.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func boundedName(_ name: String) -> String {
        let whitespace = CharacterSet.whitespacesAndNewlines
        return String(name.trimmingCharacters(in: whitespace).prefix(64)).trimmingCharacters(in: whitespace)
    }
}
