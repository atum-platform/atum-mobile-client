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

    /// The reason a reader can act on or see as a short fallback phrase.
    public enum Why: String, Equatable, Sendable {
        case offline, limit, slow, other
        case consentOff = "consent_off"

        /// The pinned fallback copy groups consent with the generic reason.
        var legacyCopyKey: String { self == .consentOff ? Self.other.rawValue : rawValue }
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
        case .consentOff: .consentOff
        case .switchOff, .refused, .grantInvalid, .unattended: .other
        }
    }

    public static let presentationKey = "io.atum.presentation"

    /// The descriptor of a fallback notice, or nil for anything else. Accepts
    /// a full event (`content` inside) or a bare content object.
    public static func parse(json: String?) -> Self? {
        AtumTurnMarkers.object(json).flatMap(AtumTurnMarkers.content).flatMap(parse(content:))
    }

    /// Desktop `matrixSubscriptionFallback`, rule for rule.
    public static func parse(content: [String: Any]) -> Self? {
        guard content["msgtype"] as? String == "m.notice", content["body"] as? String == "",
              let relation = content["m.relates_to"] as? [String: Any],
              let reply = relation["m.in_reply_to"] as? [String: Any],
              let eventID = reply["event_id"] as? String, isEventID(eventID),
              let args = presentationArguments(in: content, code: "subscription_fallback"),
              Set(args.keys) == ["plan", "reason", "servedBy"],
              let plan = (args["plan"] as? String).flatMap(Plan.init(rawValue:)),
              let reason = (args["reason"] as? String).flatMap(Reason.init(rawValue:)),
              let servedBy = args["servedBy"] as? String, isServedBy(servedBy)
        else { return nil }
        return Self(plan: plan, reason: reason, servedBy: servedBy)
    }

    static func presentationArguments(in content: [String: Any], code: String,
                                      requireIntegerToken: Bool = false) -> [String: Any]? {
        guard let descriptor = content[presentationKey] as? [String: Any],
              Set(descriptor.keys) == ["version", "code", "args"],
              jsonInteger(descriptor["version"], requireIntegerToken: requireIntegerToken) == 1,
              descriptor["code"] as? String == code else { return nil }
        return descriptor["args"] as? [String: Any]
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
        return !scalars.dropFirst().contains(where: isECMAScriptWhitespace)
    }

    /// ECMAScript `\s` (WhiteSpace and LineTerminator): Unicode `Zs`, tab,
    /// vertical tab, form feed, NBSP, ZWNBSP (U+FEFF), LF, CR, U+2028, U+2029.
    /// Unlike Unicode `White_Space`, U+0085 is not one and U+FEFF is.
    static func isECMAScriptWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0xFEFF, 0x2028, 0x2029: true
        default: scalar.properties.generalCategory == .spaceSeparator
        }
    }

    private static func isAlnum(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
        default: false
        }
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
            // A Work consent notice or suppressed voice transcript notice is not a reply either.
            if item.workConsentPrompt != nil || item.macCompanionPrompt != nil
                || item.isSuppressedVoiceTranscript || item.voiceTranscriptNotice != nil { continue }
            guard item.kind.isEventContent, !item.isProgressLine, !item.isRedacted, !item.redactedAsEndedTurn
            else { continue }
            return item.answeredByFallback ?? item.eventID.flatMap { notices[$0] }
        }
        return nil
    }

    /// Desktop `workRelayFallbackReason` (`relay-view.ts`) for this notice's
    /// reason: how the composer chip says why a Mac plan fell back. `macOff`
    /// is only a Mac known to be off; `timeout` is a Mac that was on but did
    /// not answer in time, never "off" (desktop #223, owner 1 Dec).
    public var relayReason: RelayTurnChrome.FallbackReason {
        switch reason {
        case .offline: .macOff
        case .timeout: .macSlow
        case .consentOff: .consentOff
        case .switchOff: .switchOff
        case .rateLimited: .limit
        case .refused, .grantInvalid, .unattended: .other
        }
    }

    /// Desktop `matrixFoldSubscriptionFallbacks`: a fallback notice is never a
    /// row of its own, and neither is an admitted Work consent notice (its card
    /// sits above the composer; it marks no answer). Each one marks the answer it replies to (same sender,
    /// already in view), which draws the line; a notice whose answer is not in
    /// view shows nothing. Order is kept; my own items are never read as one.
    ///
    /// The notice is still a timeline event the Matrix SDK counts as unread
    /// (matrix-rust-sdk `read_receipts.rs`, the pinned revision), so its event
    /// ID stays on the nearest event row before it
    /// (`ChatItem.foldedNoticeEventID`) for `ReadPolicy` to aim the receipt
    /// at, though it never draws a row.
    public static func fold(_ items: [ChatItem]) -> [ChatItem] {
        guard items.contains(where: { !$0.isOwn && $0.isFoldedNotice }) else { return items }
        var notices: [String: ChatSubscriptionFallback] = [:]
        for item in items where !item.isOwn {
            if let fallback = item.subscriptionFallback, let replyTo = item.replyTo {
                notices[item.sender + "\n" + replyTo] = fallback
            }
        }
        var folded: [ChatItem] = []
        folded.reserveCapacity(items.count)
        for item in items {
            if item.isOwn { folded.append(item); continue }
            if item.isFoldedNotice {
                if let eventID = item.foldedNoticeEventID ?? item.eventID,
                   let host = folded.lastIndex(where: { $0.kind.isEventContent }) {
                    folded[host].foldedNoticeEventID = eventID
                }
                continue
            }
            guard let eventID = item.eventID, let fallback = notices[item.sender + "\n" + eventID] else {
                folded.append(item)
                continue
            }
            var answered = item
            answered.answeredByFallback = fallback
            folded.append(answered)
        }
        return folded
    }
}

extension ChatItem {
    /// A notice the transcript never draws as a row: the fallback descriptor
    /// or an admitted Work consent or Mac companion prompt.
    var isFoldedNotice: Bool {
        subscriptionFallback != nil || workConsentPrompt != nil || macCompanionPrompt != nil
    }
}
