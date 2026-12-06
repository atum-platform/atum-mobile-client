import Foundation
import XCTest
@testable import AtumChat

/// agent-turns/1.7 `subscription_fallback` (desktop
/// `shared/matrix-subscription-fallback.ts` and its tests): the strict notice
/// parser, the fold that hides the notice and marks its answer, and the words.
/// Synthetic values only.
final class SubscriptionFallbackTests: XCTestCase {
    private func content(body: Any = "", msgtype: Any = "m.notice", replyTo: Any? = "$answer",
                         descriptor: Any? = nil,
                         args: [String: Any] = ["plan": "chatgpt", "reason": "offline",
                                                "servedBy": "atum-everyday"]) -> [String: Any] {
        var content: [String: Any] = ["msgtype": msgtype, "body": body]
        if let replyTo { content["m.relates_to"] = ["m.in_reply_to": ["event_id": replyTo]] }
        content["io.atum.presentation"] = descriptor ?? ["version": 1, "code": "subscription_fallback", "args": args]
        return content
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func testAValidNoticeParsesFromContentOrAFullEvent() {
        let expected = ChatSubscriptionFallback(plan: .chatGPT, reason: .offline, servedBy: "atum-everyday")
        XCTAssertEqual(ChatSubscriptionFallback.parse(content: content()), expected)
        XCTAssertEqual(ChatSubscriptionFallback.parse(json: json(["sender": F.agent, "content": content()])), expected)
        XCTAssertEqual(ChatSubscriptionFallback.parse(content: content(args: [
            "plan": "opencode_go", "reason": "rate_limited", "servedBy": "atum/hard-1.5"])),
                       ChatSubscriptionFallback(plan: .openCodeGo, reason: .rateLimited, servedBy: "atum/hard-1.5"))
        XCTAssertEqual(ChatSubscriptionFallback.parse(content: content(args: [
            "plan": "claude", "reason": "timeout", "servedBy": "a"]))?.plan, .claude)
    }

    func testAnythingElseIsNotOne() {
        let base: [String: Any] = ["plan": "chatgpt", "reason": "offline", "servedBy": "atum-everyday"]
        func with(_ key: String, _ value: Any) -> [String: Any] { var args = base; args[key] = value; return args }
        let rejected: [[String: Any]] = [
            content(body: "Answered with a fallback"),          // authored text
            content(body: NSNull()),
            content(msgtype: "m.text"),
            content(replyTo: nil),                               // replies to nothing
            content(replyTo: "answer"),                          // not an event ID
            content(replyTo: "$ with space"),
            content(replyTo: 7),
            content(descriptor: ["version": 2, "code": "subscription_fallback", "args": base]),
            content(descriptor: ["version": "1", "code": "subscription_fallback", "args": base]),
            content(descriptor: ["version": true, "code": "subscription_fallback", "args": base]),
            content(descriptor: ["version": 1, "code": "google_route_switched", "args": base]),
            content(descriptor: ["version": 1, "code": "subscription_fallback", "args": base, "extra": 1]),
            content(descriptor: ["version": 1, "code": "subscription_fallback", "args": "x"]),
            content(args: with("plan", "gemini")),
            content(args: with("reason", "quota")),              // an unknown reason is not one
            content(args: with("reason", 3)),
            content(args: with("servedBy", "")),
            content(args: with("servedBy", "-leading")),
            content(args: with("servedBy", "has space")),
            content(args: with("servedBy", String(repeating: "a", count: 201))),
            content(args: with("price", "1 VND")),               // an extra key, even a price
        ]
        for (index, value) in rejected.enumerated() {
            XCTAssertNil(ChatSubscriptionFallback.parse(content: value), "case \(index)")
        }
        XCTAssertNil(ChatSubscriptionFallback.parse(json: nil))
        XCTAssertNil(ChatSubscriptionFallback.parse(json: "not json"))
        XCTAssertNil(ChatSubscriptionFallback.parse(json: json(["content": "x"])))
        XCTAssertNotNil(ChatSubscriptionFallback.parse(content: content(args: with("servedBy",
                                                                                   String(repeating: "a", count: 200)))))
    }

    /// Desktop's `^\$[^\s]{1,254}$`: ECMAScript whitespace, not Unicode's.
    func testTheReplyIDFollowsECMAScriptWhitespace() {
        for space in ["\u{09}", "\u{0B}", "\u{0C}", "\u{0A}", "\u{0D}", "\u{20}", "\u{A0}", "\u{1680}",
                      "\u{2003}", "\u{202F}", "\u{3000}", "\u{FEFF}", "\u{2028}", "\u{2029}"] {
            XCTAssertFalse(ChatSubscriptionFallback.isEventID("$a" + space + "b"), "U+\(space.unicodeScalars.first!.value)")
        }
        // Unicode White_Space but not ECMAScript `\s`: desktop accepts it.
        XCTAssertTrue(ChatSubscriptionFallback.isEventID("$a\u{85}b"))
        XCTAssertTrue(ChatSubscriptionFallback.isEventID("$abc:server"))
        XCTAssertNotNil(ChatSubscriptionFallback.parse(content: content(replyTo: "$a\u{85}b")))
        XCTAssertNil(ChatSubscriptionFallback.parse(content: content(replyTo: "$a\u{FEFF}b")))
    }

    func testConsentOffStaysDistinctFromOtherFallbackReasons() {
        let why = Dictionary(uniqueKeysWithValues: ChatSubscriptionFallback.Reason.allCases.map {
            ($0, ChatSubscriptionFallback(plan: .chatGPT, reason: $0, servedBy: "m").why)
        })
        XCTAssertEqual(why, [.offline: .offline, .rateLimited: .limit, .timeout: .slow,
                             .consentOff: .consentOff, .switchOff: .other, .refused: .other,
                             .grantInvalid: .other, .unattended: .other])
        let fallback = ChatSubscriptionFallback(plan: .claude, reason: .consentOff, servedBy: "m")
        XCTAssertEqual(RelayTurnLine.answeredByFallback(fallback).why.key,
                       "src.matrix.model-picker-copy.COPY.fallbackWhy.other")
    }

    func testTheWordsAreTheDesktopsAndNeverNameTheModel() {
        let fallback = ChatSubscriptionFallback(plan: .openCodeGo, reason: .timeout, servedBy: "secret-alias")
        let words = RelayTurnLine.answeredByFallback(fallback)
        XCTAssertEqual(words.line.key, "src.matrix.model-picker-copy.COPY.fallbackAnswer")
        XCTAssertEqual(words.line.arguments, [])
        XCTAssertEqual(words.why.key, "src.matrix.model-picker-copy.COPY.fallbackWhy.slow")
        XCTAssertEqual(words.why.arguments, [.text("OpenCode Go")])
        XCTAssertEqual(ChatSubscriptionFallback.Plan.allCases.map(\.productName),
                       ["ChatGPT", "Claude", "Antigravity", "OpenCode Go"])
    }

    // MARK: The fold

    private func fallbackNotice(_ id: String, from sender: String, replyTo: String?,
                                reason: ChatSubscriptionFallback.Reason = .offline) -> ChatItem {
        var item = F.notice(id, from: sender, "", replyTo: replyTo)
        item.subscriptionFallback = ChatSubscriptionFallback(plan: .chatGPT, reason: reason, servedBy: "m")
        return item
    }

    func testTheNoticeIsNeverARowAndMarksTheAnswerItRepliesTo() {
        let question = F.mine("q")
        let answer = F.text("a", from: F.agent, replyTo: "$q")
        let notice = fallbackNotice("n", from: F.agent, replyTo: "$a")
        let folded = ChatSubscriptionFallback.fold([question, answer, notice])
        XCTAssertEqual(folded.map(\.id), ["q", "a"])
        XCTAssertEqual(folded[1].answeredByFallback?.reason, .offline)
        XCTAssertNil(folded[0].answeredByFallback)

        let rows = Projection.rows([question, answer, notice], context: F.assistantRoom(), options: .s1)
        XCTAssertFalse(rows.contains { $0.item.id == "n" }, "the empty notice drew a row")
        XCTAssertEqual(rows.first { $0.item.id == "a" }?.item.answeredByFallback?.plan, .chatGPT)
    }

    func testTheFoldedNoticeStaysTheReadReceiptTarget() {
        let question = F.mine("q")
        let answer = F.text("a", from: F.agent, replyTo: "$q")
        let notice = fallbackNotice("n", from: F.agent, replyTo: "$a")
        // Answer read, then the notice arrives: the newest settled event is the notice.
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: ChatSubscriptionFallback.fold([question, answer])), "$a")
        let folded = ChatSubscriptionFallback.fold([question, answer, notice])
        XCTAssertEqual(folded.map(\.id), ["q", "a"], "still no row")
        XCTAssertEqual(folded[1].foldedNoticeEventID, "$n")
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: folded), "$n")
        let rows = Projection.rows([question, answer, notice], context: F.assistantRoom(), options: .s1)
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: rows.map(\.item)), "$n")
        // A newer settled row is the target again; an echo on its way is not.
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: ChatSubscriptionFallback.fold(
            [question, answer, notice, F.text("b", from: F.agent)])), "$b")
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: ChatSubscriptionFallback.fold(
            [question, answer, F.echo("e"), notice])), "$n")
    }

    func testANoticeFromAnotherSenderOrForAnAnswerOutOfViewMarksNothing() {
        let answer = F.text("a", from: F.agent)
        // Someone else's notice naming the agent's answer is hidden but marks nothing.
        let stranger = fallbackNotice("s", from: F.other, replyTo: "$a")
        var folded = ChatSubscriptionFallback.fold([answer, stranger])
        XCTAssertEqual(folded.map(\.id), ["a"])
        XCTAssertNil(folded[0].answeredByFallback)
        // An answer not in view: the notice shows nothing at all.
        folded = ChatSubscriptionFallback.fold([F.mine("q"), fallbackNotice("n", from: F.agent, replyTo: "$gone")])
        XCTAssertEqual(folded.map(\.id), ["q"])
        XCTAssertNil(folded[0].answeredByFallback)
    }

    func testMyOwnItemsAreNeverReadAsOrMarkedByANotice() {
        let mine = F.mine("q")
        var ownNotice = fallbackNotice("own", from: F.me, replyTo: "$q")
        ownNotice.isOwn = true
        let folded = ChatSubscriptionFallback.fold([mine, ownNotice])
        XCTAssertEqual(folded.map(\.id), ["q", "own"], "an own item is never folded")
        XCTAssertNil(folded[0].answeredByFallback)
    }

    func testWithoutANoticeTheItemsAreUnchanged() {
        let items = [F.mine("q"), F.text("a", from: F.agent, replyTo: "$q"), F.notice("x", from: F.agent)]
        XCTAssertEqual(ChatSubscriptionFallback.fold(items), items)
    }

    // MARK: Desktop `matrixLatestAnswerFallback` (the composer chip)

    func testTheLatestAnswerFallbackReadsRawOrFoldedTranscripts() {
        let items = [F.mine("q"), F.text("a", from: F.agent, replyTo: "$q"),
                     fallbackNotice("n", from: F.agent, replyTo: "$a")]
        XCTAssertEqual(ChatSubscriptionFallback.latestAnswer(items, agent: F.agent)?.reason, .offline)
        let folded = Projection.rows(items, context: F.assistantRoom(), options: .s1).map(\.item)
        XCTAssertEqual(ChatSubscriptionFallback.latestAnswer(folded, agent: F.agent)?.plan, .chatGPT)
        XCTAssertNil(ChatSubscriptionFallback.latestAnswer(items, agent: nil))
    }

    func testALaterAnswerFromThePlanClearsIt() {
        let items = [F.text("a", from: F.agent), fallbackNotice("n", from: F.agent, replyTo: "$a"),
                     F.mine("q2"), F.text("b", from: F.agent, replyTo: "$q2")]
        XCTAssertNil(ChatSubscriptionFallback.latestAnswer(items, agent: F.agent))
    }

    func testWorkingLinesDeletionsOwnItemsAndOtherSendersAreNotReplies() {
        var working = F.notice("w", from: F.agent)
        working.progress = ChatProgress(phase: .working)
        var deleted = F.text("d", from: F.agent)
        deleted.kind = .placeholder(.redacted)
        var ended = F.text("e", from: F.agent)
        ended.redactedAsEndedTurn = true
        let items = [F.text("a", from: F.agent), fallbackNotice("n", from: F.agent, replyTo: "$a"),
                     working, deleted, ended, F.mine("q"), F.text("o", from: F.other), F.divider("day")]
        XCTAssertEqual(ChatSubscriptionFallback.latestAnswer(items, agent: F.agent)?.reason, .offline)
    }

    func testANoticeForAnOlderAnswerDoesNotWarnAboutTheLatest() {
        let items = [F.text("a", from: F.agent), F.text("b", from: F.agent),
                     fallbackNotice("n", from: F.agent, replyTo: "$a")]
        XCTAssertNil(ChatSubscriptionFallback.latestAnswer(items, agent: F.agent))
    }

    func testTheRelayReasonIsDesktopsWorkRelayFallbackReason() {
        let expected: [ChatSubscriptionFallback.Reason: RelayTurnChrome.FallbackReason] = [
            .offline: .macOff, .timeout: .macSlow, .consentOff: .consentOff, .switchOff: .switchOff,
            .rateLimited: .limit, .refused: .other, .grantInvalid: .other, .unattended: .other,
        ]
        for reason in ChatSubscriptionFallback.Reason.allCases {
            XCTAssertEqual(ChatSubscriptionFallback(plan: .claude, reason: reason, servedBy: "m").relayReason,
                           expected[reason], "\(reason)")
        }
    }
}
