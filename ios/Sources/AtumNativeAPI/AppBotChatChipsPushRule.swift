import Foundation

/// Account-wide override push rule keeping `io.atum.chat_chips` silent.
public enum AppBotChatChipsPushRule {
    public static let ruleID = "atum.chat_chips"
    public static let kind = "override"
    public static let conditionKind = "event_match"
    public static let conditionKey = "type"
    public static var pattern: String { AppBotChatChipsSignal.eventType }

    public enum Decision: String, Equatable, Sendable {
        case install, upToDate, disabled
    }

    public static func requestBody() -> Data {
        let body: [String: Any] = [
            "conditions": [["kind": conditionKind, "key": conditionKey, "pattern": pattern]],
            "actions": [Any](),
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    public static func decision(rawPushRules: String?) -> Decision {
        guard let rawPushRules,
              let object = try? JSONSerialization.jsonObject(with: Data(rawPushRules.utf8)) as? [String: Any]
        else { return .install }
        let ruleset = (object["global"] as? [String: Any]) ?? object
        guard let overrides = ruleset[kind] as? [[String: Any]],
              let rule = overrides.first(where: { $0["rule_id"] as? String == ruleID }),
              matches(rule) else { return .install }
        return rule["enabled"] as? Bool == false ? .disabled : .upToDate
    }

    static func matches(_ rule: [String: Any]) -> Bool {
        guard let conditions = rule["conditions"] as? [[String: Any]], conditions.count == 1,
              conditions[0]["kind"] as? String == conditionKind,
              conditions[0]["key"] as? String == conditionKey,
              conditions[0]["pattern"] as? String == pattern,
              let actions = rule["actions"] as? [Any] else { return false }
        return actions.isEmpty || (actions.count == 1 && actions[0] as? String == "dont_notify")
    }
}
