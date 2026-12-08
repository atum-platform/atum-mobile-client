import CryptoKit
import Foundation

/// A structured "this needs Atum on your Mac" notice (`REQ-NF4B-COMPANION-BRIDGES-01`
/// Surface 3): an empty `m.notice` whose `io.atum.presentation` is
/// `{"version": 1, "code": "mac_companion_required", "args": {}}`, optionally
/// replying to the turn that asked. Read exactly as strictly as the Work
/// consent notice (`WorkConsentPrompt`); admission by sender and room belongs
/// to the caller (`RoomContext.macCompanionMapping`).
public struct MacCompanionBridgePrompt: Equatable, Hashable, Sendable {
    public static let code = "mac_companion_required"

    public let replyToEventID: String?

    public init(replyToEventID: String? = nil) {
        self.replyToEventID = replyToEventID
    }

    /// Reads either a full Matrix event or the notice content.
    public static func parse(json: String?) -> Self? {
        AtumTurnMarkers.object(json).flatMap(AtumTurnMarkers.content).flatMap(parse(content:))
    }

    public static func parse(content: [String: Any]) -> Self? {
        guard content["msgtype"] as? String == "m.notice", content["body"] as? String == "" else { return nil }
        let relationKey = "m.relates_to"
        let required: Set<String> = ["msgtype", "body", ChatSubscriptionFallback.presentationKey]
        let keys = Set(content.keys)
        guard keys == required || keys == required.union([relationKey]),
              let args = ChatSubscriptionFallback.presentationArguments(
                in: content, code: code, requireIntegerToken: true
              ),
              args.isEmpty else { return nil }

        var replyToEventID: String?
        if let value = content[relationKey] {
            guard let relation = value as? [String: Any], Set(relation.keys) == ["m.in_reply_to"],
                  let reply = relation["m.in_reply_to"] as? [String: Any], Set(reply.keys) == ["event_id"],
                  let eventID = reply["event_id"] as? String, ChatSubscriptionFallback.isEventID(eventID)
            else { return nil }
            replyToEventID = eventID
        }
        return Self(replyToEventID: replyToEventID)
    }
}

/// The admitted Mac companion notice the chat shows its card for: the latest
/// one from the room's own assistant, with its event ID so Not now retires
/// exactly that notice.
public struct MacCompanionBridgeNotice: Equatable, Hashable, Sendable {
    public let eventID: String
    public let prompt: MacCompanionBridgePrompt

    public init(eventID: String, prompt: MacCompanionBridgePrompt) {
        self.eventID = eventID
        self.prompt = prompt
    }

    /// The latest admitted notice in a raw (unfolded) transcript. My own
    /// items, other senders and rooms that do not admit it never count.
    public static func latest<Items: BidirectionalCollection>(_ items: Items, context: RoomContext) -> Self?
        where Items.Element == ChatItem {
        for item in items.reversed() {
            guard let prompt = item.macCompanionPrompt else { continue }
            guard !item.isOwn, context.admitsWorkConsentPrompt(from: item.sender),
                  let eventID = item.eventID else { continue }
            return Self(eventID: eventID, prompt: prompt)
        }
        return nil
    }
}

public extension RoomContext {
    /// How the timeline maps an empty `m.notice` that parsed as a Mac
    /// companion notice: admitted only in the owner's private assistant chat,
    /// from that chat's own assistant (the Work consent fence). An admitted
    /// one carries its prompt (folded away; the chat shows the card); any
    /// other, my own echo included, maps to a hidden item, never an empty bubble.
    func macCompanionMapping(_ prompt: MacCompanionBridgePrompt?, sender: String,
                             isOwn: Bool) -> (prompt: MacCompanionBridgePrompt?, hidden: Bool) {
        guard let prompt else { return (nil, false) }
        return !isOwn && admitsWorkConsentPrompt(from: sender) ? (prompt, false) : (nil, true)
    }
}

/// Surface 4: the calm "Use Atum on your Mac too" card shows at most once per
/// account, only after the person's first completed exchange with their
/// assistant on iPhone (never on an empty chat or mid-turn: zero Minute-0 wall).
public enum FirstWinCompanionBridgePolicy {
    /// At least one settled own message followed by a finished reply from
    /// `agent` (not a greeting before the person spoke, not a working line,
    /// interim text, outcome notice, folded notice or deleted message), with
    /// the assistant no longer working. When the reply carries an explicit
    /// `replyTo`, it must link to a settled own message (or an older paginated
    /// message not known to be from someone else).
    public static func hasCompletedFirstReply<Items: Sequence>(_ items: Items, agent: String?) -> Bool
        where Items.Element == ChatItem {
        guard let agent else { return false }
        var sawSettledUserMessage = false
        var ownSettledEventIDs: Set<String> = []
        var nonOwnEventIDs: Set<String> = []
        var answered = false
        for item in items {
            if case .typing = item.kind { return false }
            guard item.kind.isEventContent, !item.isRedacted, !item.redactedAsEndedTurn else { continue }
            if item.isOwn {
                let settled: Bool
                switch item.delivery {
                case .remote, .sent: settled = true
                case .sending, .failed: settled = false
                }
                if settled, item.kind == .message || item.kind == .notice {
                    sawSettledUserMessage = true
                    if let eventID = item.eventID { ownSettledEventIDs.insert(eventID) }
                }
                continue
            }
            if let eventID = item.eventID { nonOwnEventIDs.insert(eventID) }
            if item.sender == agent, item.kind == .message, !item.interim, !item.isProgressLine,
               item.turnStatus == nil, !item.isFoldedNotice, item.macCompanionPrompt == nil {
                if let replyTo = item.replyTo {
                    if ownSettledEventIDs.contains(replyTo)
                        || (sawSettledUserMessage && !nonOwnEventIDs.contains(replyTo)) {
                        answered = true
                    }
                } else if sawSettledUserMessage {
                    answered = true
                }
            }
        }
        return answered
    }

    /// The card shows only on a verified zero-Mac account (`allowed`), after
    /// the first win, until dismissed, shared or a Mac pairs (`retired`).
    public static func shows(allowed: Bool, completedFirstReply: Bool, retired: Bool) -> Bool {
        allowed && completedFirstReply && !retired
    }
}

/// The per-account latches for the dismissible bridges: Surface 4 (the
/// post-first-win card, once per account) and Surface 3 (one Mac-action
/// notice, by event ID). Keys are a SHA-256 of the scope, never the raw
/// Matrix user ID (as `RoutineRequestLedger`), so nothing readable about the
/// account sits in `UserDefaults` and two accounts never share a latch.
public struct MacCompanionBridgeLatch {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public static func firstWinKey(accountID: String) -> String {
        key("atum.companion-bridge.first-win.v1\u{0}\(accountID)")
    }

    public static func workActionKey(accountID: String, eventID: String) -> String {
        key("atum.companion-bridge.work-action.v1\u{0}\(accountID)\u{0}\(eventID)")
    }

    private static func key(_ scope: String) -> String {
        "atum.companion-bridge." + SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func isRetired(_ key: String) -> Bool { defaults.bool(forKey: key) }
    public func retire(_ key: String) { defaults.set(true, forKey: key) }
}
