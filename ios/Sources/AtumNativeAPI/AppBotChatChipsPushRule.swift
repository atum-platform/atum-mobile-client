import Foundation

/// The account-wide push rule that keeps the chips signal (`io.atum.chat_chips`)
/// silent. A room set to "All messages" has a per-room rule that notifies on
/// every event type, so without this the signal would buzz there. An
/// `override` rule outranks every room rule. Desktop installs the same rule;
/// it is account data, so whichever client is first wins and the other finds
/// it in place.
///
/// - kind: `override`
/// - rule_id: `atum.chat_chips` (no leading dot: `.`-prefixed IDs are the
///   server's own default rules)
/// - conditions: `[{"kind":"event_match","key":"type","pattern":"io.atum.chat_chips"}]`
/// - actions: `[]` (do not notify)
///
/// The app installs it through the SDK (`NotificationSettings.setCustomPushRule`)
/// after reading the current rules (`getRawPushRules`); this type holds the
/// rule's shape and the idempotency decision so both are testable here.
public enum AppBotChatChipsPushRule {
    public static let ruleID = "atum.chat_chips"
    public static let kind = "override"
    public static let conditionKind = "event_match"
    public static let conditionKey = "type"
    public static var pattern: String { AppBotChatChipsSignal.eventType }

    public enum Decision: String, Equatable, Sendable {
        /// Absent, or present with other content: write it (a PUT replaces).
        case install
        /// Present with this content and enabled: nothing to do.
        case upToDate
        /// Present with this content but disabled by someone: left as is
        /// (a PUT cannot re-enable it, and the person may have chosen it).
        case disabled
    }

    /// `PUT /_matrix/client/v3/pushrules/global/override/atum.chat_chips`'s
    /// body, as the SDK sends it for this rule.
    public static func requestBody() -> Data {
        let body: [String: Any] = [
            "conditions": [["kind": conditionKind, "key": conditionKey, "pattern": pattern]],
            "actions": [Any](),
        ]
        // Static, valid JSON values: serialization cannot fail.
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// What to do given the account's `m.push_rules` content
    /// (`{"global": {"override": [...], ...}}`, as `getRawPushRules` returns
    /// it; a bare rule set is accepted too). Unknown or unreadable rules mean
    /// `install`: the PUT is idempotent on the server.
    public static func decision(rawPushRules: String?) -> Decision {
        guard let rawPushRules,
              let object = try? JSONSerialization.jsonObject(with: Data(rawPushRules.utf8)) as? [String: Any]
        else { return .install }
        let ruleset = (object["global"] as? [String: Any]) ?? object
        guard let overrides = ruleset[kind] as? [[String: Any]],
              let rule = overrides.first(where: { $0["rule_id"] as? String == ruleID }) else { return .install }
        guard matches(rule) else { return .install }
        return rule["enabled"] as? Bool == false ? .disabled : .upToDate
    }

    /// The same conditions and a silent action list. `["dont_notify"]` is
    /// the spec's older spelling of `[]` and counts as the same.
    static func matches(_ rule: [String: Any]) -> Bool {
        guard let conditions = rule["conditions"] as? [[String: Any]], conditions.count == 1,
              conditions[0]["kind"] as? String == conditionKind,
              conditions[0]["key"] as? String == conditionKey,
              conditions[0]["pattern"] as? String == pattern,
              let actions = rule["actions"] as? [Any] else { return false }
        if actions.isEmpty { return true }
        return actions.count == 1 && actions[0] as? String == "dont_notify"
    }
}
