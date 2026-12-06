/// A structured Work consent notice. Admission by sender and room belongs to the caller.
public struct WorkConsentPrompt: Equatable, Hashable, Sendable {
    public enum Scope: String, Hashable, Sendable {
        case all, scheduled
        case planPaused = "plan_paused"
    }

    public enum Trigger: String, Hashable, Sendable {
        case chat, routine
    }

    public let plan: ChatSubscriptionFallback.Plan
    public let scope: Scope
    public let trigger: Trigger
    public let replyToEventID: String?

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
                in: content, code: "work_consent_required", requireIntegerToken: true
              ),
              Set(args.keys) == ["plan", "scope", "trigger"],
              let plan = (args["plan"] as? String).flatMap(ChatSubscriptionFallback.Plan.init(rawValue:)),
              let scope = (args["scope"] as? String).flatMap(Scope.init(rawValue:)),
              let trigger = (args["trigger"] as? String).flatMap(Trigger.init(rawValue:)) else { return nil }

        var replyToEventID: String?
        if let value = content[relationKey] {
            guard let relation = value as? [String: Any], Set(relation.keys) == ["m.in_reply_to"],
                  let reply = relation["m.in_reply_to"] as? [String: Any], Set(reply.keys) == ["event_id"],
                  let eventID = reply["event_id"] as? String, ChatSubscriptionFallback.isEventID(eventID)
            else { return nil }
            replyToEventID = eventID
        }

        return Self(plan: plan, scope: scope, trigger: trigger, replyToEventID: replyToEventID)
    }
}
