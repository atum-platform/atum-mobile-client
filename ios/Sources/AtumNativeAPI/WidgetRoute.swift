import Foundation

public enum WidgetRoute: Equatable, Sendable {
    case home, chat(roomKey: String)

    public static let scheme = "atum-widget"
    private static let homeURL = URL(string: "\(scheme)://home")!
    private static let chatPrefix = "\(scheme)://chat?room="

    public init?(url: URL) {
        let raw = url.absoluteString
        if raw == Self.homeURL.absoluteString {
            self = .home
            return
        }
        // Decode only the value after the literal prefix. Delimiters, fragments and
        // extra query items then fail the same alphabet check as an invalid key.
        guard raw.hasPrefix(Self.chatPrefix),
              let key = String(raw.dropFirst(Self.chatPrefix.count)).removingPercentEncoding,
              Self.isRoomKey(key) else { return nil }
        self = .chat(roomKey: key)
    }

    public var url: URL {
        switch self {
        case .home: return Self.homeURL
        case .chat(let key):
            var components = URLComponents()
            components.scheme = Self.scheme
            components.host = "chat"
            components.queryItems = [URLQueryItem(name: "room", value: key)]
            return components.url!
        }
    }

    static func isRoomKey(_ key: String) -> Bool {
        key.utf8.count == 43 && key.utf8.allSatisfy { byte in
            switch byte {
            case 45, 48...57, 65...90, 95, 97...122: return true
            default: return false
            }
        }
    }
}

/// One activation received while the app restores its installation. Keep this
/// value in the app process and bind it once the restored generation is known.
public struct WidgetActivationStore: Sendable {
    public enum Destination: Equatable, Sendable {
        case route(WidgetRoute)
        case askAtum
    }

    public struct Activation: Equatable, Sendable {
        public let id: UUID
        public let generation: String
        public let destination: Destination
        public let createdAt: Date
    }

    public static let lifetime: TimeInterval = 30
    private var pending: (id: UUID, destination: Destination, createdAt: Date)?

    public init() {}

    /// A newer activation supersedes the prior one even while booting.
    public mutating func hold(_ destination: Destination, at date: Date = Date()) {
        pending = (UUID(), destination, date)
    }

    /// A missing generation means restoration is still unresolved. The caller
    /// discards separately when restoration confirms that the app is signed out.
    public mutating func bind(to generation: String?, now: Date = Date()) -> Activation? {
        guard let pending else { return nil }
        if now.timeIntervalSince(pending.createdAt) > Self.lifetime {
            discard()
            return nil
        }
        guard let generation, WidgetSnapshot.isGeneration(generation) else { return nil }
        discard()
        return Activation(id: pending.id, generation: generation, destination: pending.destination, createdAt: pending.createdAt)
    }

    public mutating func discard() { pending = nil }
}
