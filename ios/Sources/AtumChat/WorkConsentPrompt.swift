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

    public init(plan: ChatSubscriptionFallback.Plan, scope: Scope, trigger: Trigger, replyToEventID: String? = nil) {
        self.plan = plan
        self.scope = scope
        self.trigger = trigger
        self.replyToEventID = replyToEventID
    }

    /// The plan the one-tap Allow resumes: only a prompt about an
    /// individually paused plan names one.
    public var resumePlan: ChatSubscriptionFallback.Plan? { scope == .planPaused ? plan : nil }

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

/// The admitted Work consent notice the chat shows its card for: the latest
/// one from the room's own assistant, with its event ID so an answer or a
/// Not now can retire exactly that notice.
public struct WorkConsentNotice: Equatable, Hashable, Sendable {
    public let eventID: String
    public let prompt: WorkConsentPrompt

    public init(eventID: String, prompt: WorkConsentPrompt) {
        self.eventID = eventID
        self.prompt = prompt
    }

    /// The latest admitted notice in a raw (unfolded) transcript. My own
    /// items, other senders and rooms that do not admit the notice never count.
    public static func latest<Items: BidirectionalCollection>(_ items: Items, context: RoomContext) -> Self?
        where Items.Element == ChatItem {
        for item in items.reversed() {
            guard let prompt = item.workConsentPrompt else { continue }
            guard !item.isOwn, context.admitsWorkConsentPrompt(from: item.sender),
                  let eventID = item.eventID else { continue }
            return Self(eventID: eventID, prompt: prompt)
        }
        return nil
    }
}

public extension RoomContext {
    /// The owner's private chat with an assistant: never a company room or
    /// the Chief of Staff room. Only here may the chat carry Work consent
    /// actions (the card and the fallback line's Allow).
    var admitsWorkConsent: Bool {
        kind == .assistant && companyTurnScope == nil && !isCompanyPrivateCos
    }

    /// A Work consent notice is admitted only in the owner's private chat
    /// with an assistant, from that chat's own assistant: never from another
    /// sender, my own account, a company room or the Chief of Staff room.
    func admitsWorkConsentPrompt(from sender: String) -> Bool {
        admitsWorkConsent && sender != ownUserID && workingLineSenderID == sender
    }

    /// How the timeline maps an empty `m.notice` that parsed as a Work
    /// consent notice (`prompt`): an admitted one carries its prompt (the
    /// projection folds it away and the chat shows the card); any other,
    /// my own echo included, maps to a hidden room-state item, never an
    /// empty bubble.
    func workConsentMapping(_ prompt: WorkConsentPrompt?, sender: String,
                            isOwn: Bool) -> (prompt: WorkConsentPrompt?, hidden: Bool) {
        guard let prompt else { return (nil, false) }
        return !isOwn && admitsWorkConsentPrompt(from: sender) ? (prompt, false) : (nil, true)
    }
}
