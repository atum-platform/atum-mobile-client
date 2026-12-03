import XCTest
@testable import AtumChat

final class ClearedWorkingLineTests: XCTestCase {
    func testPersistedSelfRedactionsOnly() throws {
        for sender in ["agent", "cloud"] {
            for (redacter, reason, expected) in [(sender, "Turn ended", true), (sender, "Other", false),
                                                (sender, "", false), ("moderator", "Turn ended", false)] {
                var content: [String: String] = [:]
                if !reason.isEmpty { content["reason"] = reason }
                let data = try JSONSerialization.data(withJSONObject: ["unsigned": ["redacted_because":
                    ["sender": redacter, "content": content]]])
                let fact = ClearedWorkingLine.matches(json: String(decoding: data, as: UTF8.self), originalSender: sender)
                XCTAssertEqual(fact, expected)
                let item = ChatItem(id: "r", kind: .placeholder(.redacted), sender: sender, redactedAsEndedTurn: fact)
                // A listed agent's redaction is always hidden; another sender's only on a
                // self-redaction with the exact reason.
                XCTAssertEqual(TransientLines.visibleItems([item], agents: ["agent"]).isEmpty,
                               sender == "agent" || expected)
                var own = item
                own.isOwn = true
                XCTAssertEqual(TransientLines.visibleItems([own], agents: ["agent"]), [own])
            }
        }
    }

    func testMissingOrMalformedJSONKeepsPlaceholder() {
        for json in [nil, "{}", "invalid"] as [String?] {
            XCTAssertFalse(ClearedWorkingLine.matches(json: json, originalSender: "cloud"))
        }
    }

    func testRosterPreviewSkipsOnlyConfirmedClearedWorkingLines() {
        let agent = "@assistant:atum.test"
        let answer = RowPreview.LatestEvent(text: "Here is the plan", content: .text("Here is the plan"),
                                            senderID: agent, senderName: "Atum", timestamp: 1)
        let empty = RowPreview.LatestEvent(content: .text(" \n"), senderID: agent, timestamp: 2)
        let first = RowPreview.LatestEvent(content: .redacted, senderID: agent, timestamp: 3)
        let latest = RowPreview.LatestEvent(content: .redacted, senderID: agent, timestamp: 4)
        let turnEnded = #"{"unsigned":{"redacted_because":{"sender":"@assistant:atum.test","content":{"reason":"Turn ended"}}}}"#
        let anotherSender = turnEnded.replacingOccurrences(of: agent, with: "@other:atum.test")
        let manual = turnEnded.replacingOccurrences(of: "Turn ended", with: "Mistake")
        let previousAnswer = RowPreview.LatestEvent.Candidate(preview: answer, redactedJSON: nil)
        let emptyMessage = RowPreview.LatestEvent.Candidate(preview: empty, redactedJSON: nil)
        let firstClear = RowPreview.LatestEvent.Candidate(preview: first, redactedJSON: turnEnded)
        let lastClear = RowPreview.LatestEvent.Candidate(preview: latest, redactedJSON: turnEnded)

        let restored = latest.replacingClearedWorkingLine(in: [previousAnswer, emptyMessage, firstClear, lastClear])
        XCTAssertEqual(restored, answer)
        XCTAssertEqual(latest.replacingClearedWorkingLine(in: [lastClear]).content, .none)

        for json in [manual, anotherSender, nil] {
            let deleted = RowPreview.LatestEvent.Candidate(preview: latest, redactedJSON: json)
            XCTAssertEqual(latest.replacingClearedWorkingLine(in: [previousAnswer, deleted]).content, .redacted)
        }
        XCTAssertEqual(latest.replacingClearedWorkingLine(in: [previousAnswer, firstClear]).content, .redacted)
        let previousDeletion = RowPreview.LatestEvent.Candidate(preview: first, redactedJSON: manual)
        XCTAssertEqual(latest.replacingClearedWorkingLine(in: [previousAnswer, previousDeletion, lastClear]).content,
                       .redacted)
    }

    /// agent-turns/1.7: the fallback notice is never a row, so the roster
    /// keeps the answer before it; any other empty notice is left alone.
    func testRosterPreviewStepsBackPastATrustedFallbackNotice() {
        let agent = "@assistant:atum.test"
        let answer = RowPreview.LatestEvent(text: "Here is the plan", content: .text("Here is the plan"),
                                            senderID: agent, senderName: "Atum", timestamp: 1)
        let notice = RowPreview.LatestEvent(text: " \n", content: .text(" \n"), senderID: agent, isNotice: true,
                                            timestamp: 2)
        XCTAssertTrue(notice.mayBeFallbackNotice)
        let previousAnswer = RowPreview.LatestEvent.Candidate(preview: answer, redactedJSON: nil)
        let fallback = RowPreview.LatestEvent.Candidate(preview: notice, redactedJSON: nil, fallbackNotice: true)
        let plain = RowPreview.LatestEvent.Candidate(preview: notice, redactedJSON: nil)

        let restored = notice.replacingClearedWorkingLine(in: [previousAnswer, fallback])
        XCTAssertEqual(restored.content, answer.content)
        XCTAssertEqual(restored.timestamp, answer.timestamp)
        XCTAssertEqual(notice.replacingClearedWorkingLine(in: [previousAnswer, plain]).content, .text(" \n"),
                       "a blank notice without the descriptor is not hidden")
        XCTAssertEqual(notice.replacingClearedWorkingLine(in: [fallback]).content, .none)
        let own = RowPreview.LatestEvent(text: "", content: .text(""), senderID: agent, isOwn: true,
                                         isNotice: true, timestamp: 2)
        XCTAssertFalse(own.mayBeFallbackNotice)
        XCTAssertEqual(own.replacingClearedWorkingLine(in: [previousAnswer, fallback]).content, .text(""))
    }
}
