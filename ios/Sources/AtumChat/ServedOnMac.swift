import Foundation

/// `io.atum.served` on a final assistant answer: which of the owner's Macs
/// answered (`atum.agent-turns/1.7`). Display correlation only; it grants
/// nothing. Everything here fails closed: any doubt means no line.
///
/// The value keeps only the Mac's ID, which is never drawn. The row shows a
/// name only while this account's own Mac list has one for the ID
/// (`ServedOnMac.name(in:)`).
public struct ServedOnMac: Equatable, Hashable, Sendable {
    public static let key = "io.atum.served"

    public let deviceServiceID: String

    public init(deviceServiceID: String) { self.deviceServiceID = deviceServiceID }

    /// What the Matrix SDK itself says about the timeline item, never the
    /// event's own words.
    public struct Provenance: Equatable, Sendable {
        public var sender: String
        public var eventID: String?
        public var isOwn: Bool
        public var isLocalEcho: Bool
        public var isRemote: Bool
        public var isEdited: Bool

        public init(sender: String, eventID: String?, isOwn: Bool, isLocalEcho: Bool, isRemote: Bool, isEdited: Bool) {
            self.sender = sender
            self.eventID = eventID
            self.isOwn = isOwn
            self.isLocalEcho = isLocalEcho
            self.isRemote = isRemote
            self.isEdited = isEdited
        }
    }

    /// The Atum markers a final answer from a Mac may carry. Any other one
    /// says it is something else: a working line, a partial, a routine result
    /// or warning, a notice, a forward or a company turn.
    private static let answerKeys: Set<String> = [key, "io.atum.turn", "io.atum.provenance", "io.atum.pet"]

    /// The marker of an original, unedited server event from this chat's own
    /// assistant in the owner's private chat with it, or nil.
    public static func admitted(json: String?, provenance: Provenance, context: RoomContext) -> Self? {
        guard !provenance.isOwn, !provenance.isLocalEcho, provenance.isRemote, !provenance.isEdited,
              context.admitsServedOnMac(from: provenance.sender),
              let eventID = provenance.eventID,
              // Cheap refusal for the ordinary row before parsing anything.
              let json, json.contains(key),
              let event = AtumTurnMarkers.object(json),
              event["type"] as? String == "m.room.message",
              event["sender"] as? String == provenance.sender,
              event["event_id"] as? String == eventID,
              let content = event["content"] as? [String: Any] else { return nil }
        return parse(content: content)
    }

    /// The strict marker of a final answer's content.
    static func parse(content: [String: Any]) -> Self? {
        guard content["msgtype"] as? String == "m.text",
              let body = content["body"] as? String,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              content["m.new_content"] == nil,
              content.keys.allSatisfy({ !$0.hasPrefix("io.atum.") || answerKeys.contains($0) }),
              isAnswerRelation(content["m.relates_to"]), isTurn(content["io.atum.turn"]),
              let marker = content[key] as? [String: Any],
              Set(marker.keys) == ["version", "place", "deviceServiceId"],
              jsonInteger(marker["version"], requireIntegerToken: true) == 1,
              marker["place"] as? String == "mac",
              let id = marker["deviceServiceId"] as? String, isCanonicalUUID(id) else { return nil }
        return Self(deviceServiceID: id)
    }

    /// A final answers the turn it replies to and relates to nothing else: no
    /// replacement, thread, annotation or reference.
    private static func isAnswerRelation(_ value: Any?) -> Bool {
        guard let relation = value as? [String: Any], Set(relation.keys) == ["m.in_reply_to"],
              let reply = relation["m.in_reply_to"] as? [String: Any], Set(reply.keys) == ["event_id"],
              let eventID = reply["event_id"] as? String else { return false }
        return ChatSubscriptionFallback.isEventID(eventID)
    }

    /// A confirmed relay final carries a turn UUID.
    private static func isTurn(_ value: Any?) -> Bool {
        guard let turn = value as? String, isCanonicalUUID(turn) else { return false }
        // Match the v4 turn minted by the relay and accepted by Desktop.
        let parts = turn.split(separator: "-")
        return parts[2].hasPrefix("4") && "89ab".contains(parts[3].first!)
    }

    static func isCanonicalUUID(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
                    options: .regularExpression) == value.startIndex..<value.endIndex
    }

    /// The Mac's readable name in this account's own Mac list, or nil: an
    /// unknown Mac, an unreadable name and another account's Mac show nothing.
    public func name(in macNames: [String: String]) -> String? {
        MacDisplayName.sanitized(macNames[deviceServiceID])
    }
}

public extension RoomContext {
    /// Only this chat's own assistant, in the owner's private chat with it.
    func admitsServedOnMac(from sender: String) -> Bool {
        admitsWorkConsent && sender != ownUserID && workingLineSenderID == sender
    }
}

public extension ChatItem {
    /// The served marker, when the row is still the plain answer it arrived
    /// with: not deleted, not edited, not a working line and not one a
    /// fallback answered.
    var visibleServedOnMac: ServedOnMac? {
        guard let servedOnMac, kind == .message, !isOwn, !isEdited, !isRedacted, !redactedAsEndedTurn,
              !isProgressLine, answeredByFallback == nil, subscriptionFallback == nil else { return nil }
        return servedOnMac
    }
}
