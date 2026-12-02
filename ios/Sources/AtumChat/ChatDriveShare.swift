import Foundation

/// The room event of `atum.identity-forward/1` (§5): a person shared live,
/// revocable access to one of their Drive files. The event carries only the
/// grant's ID and the item kind:
///
/// ```json
/// {"msgtype": "m.text", "body": "Shared a Drive item with you in Atum.",
///  "io.atum.drive_share": {"v": 1, "grant_id": "<uuid>", "kind": "file"}}
/// ```
///
/// The marker is not a capability: the file's name, its state and every byte
/// come from the authenticated platform read for the signed-in person. This
/// reader is strict on purpose (the contract's `room_event` direction): any
/// other top-level key, any other marker key, a different body or a different
/// version is not a share card, so a hand-made event can never put a name,
/// a URL or a key in the transcript under the card's look.
public struct ChatDriveShare: Equatable, Hashable, Sendable {
    public static let contentKey = "io.atum.drive_share"
    /// The one fallback line every share carries (§5); never shown by a client
    /// that renders the card.
    public static let fallbackBody = "Shared a Drive item with you in Atum."

    public enum Kind: String, Equatable, Hashable, Sendable { case file }

    /// Lowercase UUID, exactly as the contract's `uuid` type.
    public let grantID: String
    public let kind: Kind

    public init?(grantID: String, kind: Kind = .file) {
        guard Self.isGrantID(grantID) else { return nil }
        self.grantID = grantID
        self.kind = kind
    }

    /// Accepts a full event (`content` inside) or a bare content object.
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
        guard Set(content.keys) == ["msgtype", "body", contentKey],
              content["msgtype"] as? String == "m.text",
              content["body"] as? String == fallbackBody,
              let marker = content[contentKey] as? [String: Any],
              Set(marker.keys) == ["v", "grant_id", "kind"],
              jsonInteger(marker["v"]) == 1,
              let kind = (marker["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let grantID = marker["grant_id"] as? String
        else { return nil }
        return Self(grantID: grantID, kind: kind)
    }

    /// True when content names the share key at all, valid or not. Forwarding
    /// refuses such an event: the marker never travels onward (§2, §5).
    public static func names(content: [String: Any]) -> Bool {
        content[contentKey] != nil
    }

    /// `[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}`, 36 characters.
    public static func isGrantID(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == 36 else { return false }
        for (index, scalar) in scalars.enumerated() {
            if [8, 13, 18, 23].contains(index) {
                guard scalar == "-" else { return false }
            } else {
                guard (0x30...0x39).contains(scalar.value) || (0x61...0x66).contains(scalar.value) else { return false }
            }
        }
        return true
    }
}
