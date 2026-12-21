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

    package static func isRoomKey(_ key: String) -> Bool {
        key.utf8.count == 43 && key.utf8.allSatisfy { byte in
            switch byte {
            case 45, 48...57, 65...90, 95, 97...122: return true
            default: return false
            }
        }
    }
}
