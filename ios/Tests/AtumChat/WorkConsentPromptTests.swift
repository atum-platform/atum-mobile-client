import Foundation
import XCTest
@testable import AtumChat

final class WorkConsentPromptTests: XCTestCase {
    private func notice(plan: String = "chatgpt", scope: String = "all", trigger: String = "chat",
                        relation: String = "", version: String = "1") -> String {
        """
        {"msgtype":"m.notice","body":""\(relation),
         "io.atum.presentation":{"version":\(version),"code":"work_consent_required",
         "args":{"plan":"\(plan)","scope":"\(scope)","trigger":"\(trigger)"}}}
        """
    }

    func testParsesAllPlansAndScopesWithAndWithoutAReply() throws {
        for plan in ChatSubscriptionFallback.Plan.allCases {
            let content = notice(plan: plan.rawValue, scope: "scheduled", trigger: "routine")
            let routine = try XCTUnwrap(WorkConsentPrompt.parse(json: content))
            XCTAssertEqual(routine.plan, plan)
            XCTAssertEqual(routine.scope, .scheduled)
            XCTAssertEqual(routine.trigger, .routine)
            XCTAssertNil(routine.replyToEventID)
            XCTAssertEqual(AtumTurnMarkers.parse(json: content).workConsentPrompt, routine)
        }

        let content = notice(plan: "opencode_go", scope: "plan_paused",
                             relation: #","m.relates_to":{"m.in_reply_to":{"event_id":"$turn"}}"#)
        let bare = try XCTUnwrap(WorkConsentPrompt.parse(json: content))
        let event = #"{"sender":"@agent:example.test","content":\#(content)}"#
        XCTAssertEqual(WorkConsentPrompt.parse(json: event), bare)
        XCTAssertEqual(AtumTurnMarkers.parse(json: event).workConsentPrompt, bare)
        XCTAssertEqual(bare.plan, .openCodeGo)
        XCTAssertEqual(bare.scope, .planPaused)
        XCTAssertEqual(bare.trigger, .chat)
        XCTAssertEqual(bare.replyToEventID, "$turn")
        XCTAssertEqual(WorkConsentPrompt.parse(json: notice())?.scope, .all)
    }

    func testRejectsWrongVersionTypesAndMalformedRelations() {
        for version in ["true", #""1""#, "1.0", "1e0", "1.5", "2", "null"] {
            XCTAssertNil(WorkConsentPrompt.parse(json: notice(version: version)), version)
        }
        for relation in [
            #"null"#, #"{}"#, #""$turn""#, #"{"m.in_reply_to":{}}"#,
            #"{"m.in_reply_to":{"event_id":"not-an-event"}}"#,
            #"{"m.in_reply_to":{"event_id":"$with space"}}"#,
            #"{"m.in_reply_to":{"event_id":"$turn","extra":true}}"#,
            #"{"m.in_reply_to":{"event_id":"$turn"},"rel_type":"m.thread"}"#,
        ] {
            XCTAssertNil(WorkConsentPrompt.parse(json: notice(relation: #","m.relates_to":\#(relation)"#)), relation)
        }
    }

    func testRejectsOtherFieldsAndUnknownArgumentValues() {
        let base = notice()
        for (old, new) in [
            (#""body":"""#, #""body":"notice""#),
            (#""m.notice""#, #""m.text""#),
            (#""body":"""#, #""body":"","extra":true"#),
            (#""version":1"#, #""version":1,"extra":true"#),
            (#""trigger":"chat""#, #""trigger":"chat","extra":true"#),
            (#","trigger":"chat""#, ""),
            ("work_consent_required", "subscription_fallback"),
        ] {
            XCTAssertNil(WorkConsentPrompt.parse(json: base.replacingOccurrences(of: old, with: new)), new)
        }
        XCTAssertNil(WorkConsentPrompt.parse(json: notice(plan: "codex")))
        XCTAssertNil(WorkConsentPrompt.parse(json: notice(scope: "device")))
        XCTAssertNil(WorkConsentPrompt.parse(json: notice(trigger: "cron")))
        XCTAssertNil(WorkConsentPrompt.parse(json: #"{"content":null}"#))
    }

    func testTurnMarkersDoNotReadAPromptFromReplacementContent() {
        let replacement = #"{"msgtype":"m.notice","body":"* ","m.new_content":\#(notice())}"#
        XCTAssertNil(AtumTurnMarkers.parse(json: replacement).workConsentPrompt)
        let original = notice(plan: "antigravity")
        XCTAssertEqual(AtumTurnMarkers.parse(json: replacement, originalJSON: original).workConsentPrompt?.plan,
                       .antigravity)
    }
}
