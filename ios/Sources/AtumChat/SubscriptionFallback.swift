import Foundation

/// The standing fallback line of `atum.agent-turns/1.7` (desktop
/// `apps/desktop/shared/matrix-subscription-fallback.ts`): when a plan
/// (ChatGPT or Claude through the owner's Mac, or OpenCode Go) could not
/// answer a cloud turn, the agent posts one `m.notice` with an empty body that
/// replies to the answer and carries `io.atum.presentation`
/// `{ version: 1, code: "subscription_fallback", args: { plan, reason, servedBy } }`.
///
/// The descriptor carries no authored text and no price, and the phone never
/// shows one: the reader's own words say only that the answer came from a
/// fallback. Strict, read only from the agent's own notice; it confers no
/// authority. `servedBy` is display correlation only and is never drawn.
public struct ChatSubscriptionFallback: Equatable, Hashable, Sendable {
    public enum Plan: String, CaseIterable, Equatable, Hashable, Sendable {
        case chatGPT = "chatgpt", claude, antigravity, openCodeGo = "opencode_go"

        /// The plan's product name in the reason (desktop
        /// `WORK_RELAY_PLAN_NAMES` and `matrixSubscriptionProviderLabel`).
        public var productName: String {
            switch self {
            case .chatGPT: "ChatGPT"
            case .claude: "Claude"
            case .antigravity: "Antigravity"
            case .openCodeGo: "OpenCode Go"
            }
        }
    }

    public enum Reason: String, CaseIterable, Equatable, Hashable, Sendable {
        case consentOff = "consent_off", switchOff = "switch_off", offline, refused
        case rateLimited = "rate_limited", timeout, grantInvalid = "grant_invalid", unattended
    }

    /// The four short phrases the reader sees (desktop `MATRIX_FALLBACK_WHY`).
    public enum Why: String, Equatable, Sendable {
        case offline, limit, slow, other
    }

    public let plan: Plan
    public let reason: Reason
    /// The model alias that answered instead. Display correlation only.
    public let servedBy: String

    public init(plan: Plan, reason: Reason, servedBy: String) {
        self.plan = plan
        self.reason = reason
        self.servedBy = servedBy
    }

    public var why: Why {
        switch reason {
        case .offline: .offline
        case .rateLimited: .limit
        case .timeout: .slow
        case .consentOff, .switchOff, .refused, .grantInvalid, .unattended: .other
        }
    }

    public static let presentationKey = "io.atum.presentation"

    /// The descriptor of a fallback notice, or nil for anything else. Accepts
    /// a full event (`content` inside) or a bare content object.
    public static func parse(json: String?) -> Self? {
        guard let json, let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        else { return nil }
        if let content = object["content"] {
            guard let content = content as? [String: Any] else { return nil }
            return parse(content: content)
        }
        return parse(content: object)
    }

    /// Desktop `matrixSubscriptionFallback`, rule for rule.
    public static func parse(content: [String: Any]) -> Self? {
        guard content["msgtype"] as? String == "m.notice", content["body"] as? String == "",
              let relation = content["m.relates_to"] as? [String: Any],
              let reply = relation["m.in_reply_to"] as? [String: Any],
              let eventID = reply["event_id"] as? String, isEventID(eventID),
              let descriptor = content[presentationKey] as? [String: Any],
              Set(descriptor.keys) == ["version", "code", "args"],
              isOne(descriptor["version"]),
              descriptor["code"] as? String == "subscription_fallback",
              let args = descriptor["args"] as? [String: Any],
              Set(args.keys) == ["plan", "reason", "servedBy"],
              let plan = (args["plan"] as? String).flatMap(Plan.init(rawValue:)),
              let reason = (args["reason"] as? String).flatMap(Reason.init(rawValue:)),
              let servedBy = args["servedBy"] as? String, isServedBy(servedBy)
        else { return nil }
        return Self(plan: plan, reason: reason, servedBy: servedBy)
    }

    /// `^[A-Za-z0-9][A-Za-z0-9._/-]{0,199}$`
    static func isServedBy(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard (1...200).contains(scalars.count), let first = scalars.first, isAlnum(first) else { return false }
        return scalars.dropFirst().allSatisfy { isAlnum($0) || "._/-".unicodeScalars.contains($0) }
    }

    /// `^\$[^\s]{1,254}$` (code points, as the desktop's `u` flag counts them).
    static func isEventID(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.first == "$", (2...255).contains(scalars.count) else { return false }
        return !scalars.dropFirst().contains { $0.properties.isWhitespace }
    }

    private static func isAlnum(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
        default: false
        }
    }

    /// `version === 1`: a JSON number, never a boolean or a string.
    private static func isOne(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number.doubleValue == 1
    }

    /// Desktop `matrixLatestAnswerFallback` (`matrix-subscription-fallback.ts`
    /// :201), for the composer chip: the fallback that answered `agent`'s
    /// latest reply, or nil once a later reply came from the chosen plan.
    /// Reads the raw transcript (the notice follows its answer) or a folded
    /// one (the answer carries `answeredByFallback`). Working lines, deleted
    /// messages and rows that are not event content are not replies and are
    /// skipped; my own items and other senders are never read.
    public static func latestAnswer<Items: BidirectionalCollection>(_ items: Items, agent: String?) -> Self?
        where Items.Element == ChatItem {
        guard let agent else { return nil }
        // Scanning back from the end, a notice is seen before the answer it replies to.
        var notices: [String: ChatSubscriptionFallback] = [:]
        for item in items.reversed() {
            guard !item.isOwn, item.sender == agent else { continue }
            if let fallback = item.subscriptionFallback {
                if let replyTo = item.replyTo, notices[replyTo] == nil { notices[replyTo] = fallback }
                continue
            }
            guard item.kind.isEventContent, !item.isProgressLine, !item.isRedacted, !item.redactedAsEndedTurn
            else { continue }
            return item.answeredByFallback ?? item.eventID.flatMap { notices[$0] }
        }
        return nil
    }

    /// Desktop `workRelayFallbackReason` (`relay-view.ts`) for this notice's
    /// reason: how the composer chip says why a Mac plan fell back.
    public var relayReason: RelayTurnChrome.FallbackReason {
        switch reason {
        case .offline, .timeout: .macOff
        case .consentOff: .consentOff
        case .switchOff: .switchOff
        case .rateLimited: .limit
        case .refused, .grantInvalid, .unattended: .other
        }
    }

    /// Desktop `matrixFoldSubscriptionFallbacks`: a fallback notice is never a
    /// row of its own. Each one marks the answer it replies to (same sender,
    /// already in view), which draws the line; a notice whose answer is not in
    /// view shows nothing. Order is kept; my own items are never read as one.
    public static func fold(_ items: [ChatItem]) -> [ChatItem] {
        var notices: [String: ChatSubscriptionFallback] = [:]
        for item in items where !item.isOwn {
            if let fallback = item.subscriptionFallback, let replyTo = item.replyTo {
                notices[item.sender + "\n" + replyTo] = fallback
            }
        }
        guard items.contains(where: { !$0.isOwn && $0.subscriptionFallback != nil }) else { return items }
        return items.compactMap { item in
            if item.isOwn { return item }
            if item.subscriptionFallback != nil { return nil }
            guard let eventID = item.eventID, let fallback = notices[item.sender + "\n" + eventID] else { return item }
            var answered = item
            answered.answeredByFallback = fallback
            return answered
        }
    }
}
