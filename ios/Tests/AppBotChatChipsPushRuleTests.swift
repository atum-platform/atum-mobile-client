import Foundation
import XCTest
@testable import AtumNativeAPI

/// The account-wide `override` rule that keeps `io.atum.chat_chips` silent
/// (Platform request, 2026-12-11): its exact shape, and the read-first
/// decision that makes installing it idempotent.
final class AppBotChatChipsPushRuleTests: XCTestCase {
    typealias Rule = AppBotChatChipsPushRule

    static func rules(override: String) -> String {
        #"{"global":{"content":[],"override":[\#(override)],"room":[],"sender":[],"underride":[]}}"#
    }

    static let serverDefault = #"{"rule_id":".m.rule.master","default":true,"enabled":false,"conditions":[],"actions":[]}"#

    static func chipsRule(conditions: String = #"[{"kind":"event_match","key":"type","pattern":"io.atum.chat_chips"}]"#,
                          actions: String = "[]", enabled: Bool = true) -> String {
        #"{"rule_id":"atum.chat_chips","default":false,"enabled":\#(enabled),"conditions":\#(conditions),"actions":\#(actions)}"#
    }

    func testRuleShapeIsTheAgreedOne() throws {
        XCTAssertEqual(Rule.ruleID, "atum.chat_chips")
        XCTAssertFalse(Rule.ruleID.hasPrefix("."), "dot-prefixed IDs are the server's default rules")
        XCTAssertEqual(Rule.kind, "override")
        XCTAssertEqual(Rule.pattern, AppBotChatChipsSignal.eventType)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Rule.requestBody()) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["conditions", "actions"])
        XCTAssertEqual((body["actions"] as? [Any])?.count, 0)
        let conditions = try XCTUnwrap(body["conditions"] as? [[String: String]])
        XCTAssertEqual(conditions, [["kind": "event_match", "key": "type", "pattern": "io.atum.chat_chips"]])
        XCTAssertEqual(String(decoding: Rule.requestBody(), as: UTF8.self),
                       #"{"actions":[],"conditions":[{"key":"type","kind":"event_match","pattern":"io.atum.chat_chips"}]}"#)
    }

    func testMissingOrUnreadableRulesInstall() {
        XCTAssertEqual(Rule.decision(rawPushRules: nil), .install)
        XCTAssertEqual(Rule.decision(rawPushRules: "not json"), .install)
        XCTAssertEqual(Rule.decision(rawPushRules: "[]"), .install)
        XCTAssertEqual(Rule.decision(rawPushRules: #"{"global":{}}"#), .install)
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.serverDefault)), .install)
    }

    func testTheSameRuleIsLeftAlone() {
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.serverDefault + "," + Self.chipsRule())),
                       .upToDate)
        // Installed by desktop with the older `dont_notify` spelling: same meaning.
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.chipsRule(actions: #"["dont_notify"]"#))),
                       .upToDate)
        // A bare rule set (no `global` wrapper) reads the same.
        XCTAssertEqual(Rule.decision(rawPushRules: #"{"override":[\#(Self.chipsRule())]}"#), .upToDate)
        // Disabled by someone: not rewritten (a PUT cannot re-enable it).
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.chipsRule(enabled: false))), .disabled)
    }

    func testADifferentRuleUnderTheSameIDIsRewritten() {
        let other = #"[{"kind":"event_match","key":"type","pattern":"io.atum.other"}]"#
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.chipsRule(conditions: other))), .install)
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.chipsRule(actions: #"["notify"]"#))),
                       .install)
        let two = #"[{"kind":"event_match","key":"type","pattern":"io.atum.chat_chips"},{"kind":"contains_display_name"}]"#
        XCTAssertEqual(Rule.decision(rawPushRules: Self.rules(override: Self.chipsRule(conditions: two))), .install)
        // The same ID under another kind is not this rule.
        XCTAssertEqual(Rule.decision(rawPushRules: #"{"global":{"underride":[\#(Self.chipsRule())]}}"#), .install)
    }
}
