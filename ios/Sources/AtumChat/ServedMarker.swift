import Foundation

/// `atum.agent-turns/1.7` `io.atum.served` (atum-platform `spec/agent-turns/v1.7`,
/// protocol `readAgentServed`): which place served a personal turn. A
/// top-level sibling on the agent's final answer, its fallback notice and the
/// progress notice of a running turn, in the owner's private chat only.
///
/// Closed and strict: `{version: 1, place: "mac", deviceServiceId}` or
/// `{version: 1, place: "cloud"}`; anything else is absent (fail closed to
/// the prediction). Correlation metadata, never authority: the phone maps the
/// id to a name with the Mac facts it already reads.
public enum ChatServedMarker: Equatable, Hashable, Sendable {
    case mac(deviceServiceID: String)
    case cloud

    public static let key = "io.atum.served"

    /// The marker of a full event (`content` inside) or a bare content object.
    public static func parse(json: String?) -> Self? {
        guard let json, let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        else { return nil }
        if let content = object["content"] {
            guard let content = content as? [String: Any] else { return nil }
            return parse(content: content)
        }
        return parse(content: object)
    }

    public static func parse(content: [String: Any]) -> Self? {
        guard let marker = content[key] as? [String: Any],
              jsonInteger(marker["version"]) == 1 else { return nil }
        switch marker["place"] as? String {
        case "mac":
            guard Set(marker.keys) == ["version", "place", "deviceServiceId"],
                  let id = marker["deviceServiceId"] as? String, isLowercaseUUID(id) else { return nil }
            return .mac(deviceServiceID: id)
        case "cloud":
            guard Set(marker.keys) == ["version", "place"] else { return nil }
            return .cloud
        default:
            return nil
        }
    }

    /// The newest marker `agent` sent in `items`, scanning from the end. My own
    /// items and other senders are never read.
    public static func latest<Items: BidirectionalCollection>(_ items: Items, agent: String?) -> Self?
        where Items.Element == ChatItem {
        guard let agent else { return nil }
        for item in items.reversed() where !item.isOwn && item.sender == agent {
            if let served = item.served { return served }
        }
        return nil
    }

    /// The protocol's `resultUuidSchema`: a lowercase hyphenated UUID.
    static func isLowercaseUUID(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == 36 else { return false }
        for (index, scalar) in scalars.enumerated() {
            if [8, 13, 18, 23].contains(index) {
                guard scalar == "-" else { return false }
            } else {
                switch scalar.value {
                case 0x30...0x39, 0x61...0x66: continue
                default: return false
                }
            }
        }
        return true
    }
}
