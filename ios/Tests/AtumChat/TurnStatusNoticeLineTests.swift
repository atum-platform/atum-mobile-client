import XCTest
@testable import AtumChat

/// W4-UI-B: a coded status notice reads as desktop's chat draws it
/// (`app.tsx`): `failed` in Atum's neutral words, every other code in the
/// publisher's body; only a body-less coded notice reads the code's
/// exported sentence (`matrixAgentStatusText` without details).
final class TurnStatusNoticeLineTests: XCTestCase {
    private func exported(_ key: String, _ argument: String?) -> String? {
        "<" + key.replacingOccurrences(of: "shared.matrix-agent-status-copy.matrixAgentStatusCopy.", with: "")
            + (argument.map { "(" + $0 + ")" } ?? "") + ">"
    }

    func testFailedReadsAtumsWordsEvenOverABody() {
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .failed, body: "Hermes crashed", exported: exported),
                       "<failed>")
    }

    func testOtherCodesKeepThePublishersBody() {
        for status in ChatTurnStatus.allCases where status != .failed {
            XCTAssertNil(ChatTurnStatus.noticeLine(status: status, body: "Mac mini is back online.",
                                                   exported: exported), "\(status)")
        }
        XCTAssertNil(ChatTurnStatus.noticeLine(status: nil, body: "", exported: exported))
    }

    func testABodylessNoticeReadsTheCodesSentence() {
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .turnLimit, body: " \n", exported: exported), "<turnLimit>")
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .reminderMissed, body: "", exported: exported),
                       "<reminderMissed>")
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .stuck, body: "", exported: exported), "<stuck>")
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .dailyCap, body: "", exported: exported), "<dailyCap>")
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .dailyCapWarning, body: "", exported: exported),
                       "<dailyCapWarning>")
        // Access reasons end with the one remedy, as desktop appends it.
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .accessFinal, body: "", exported: exported),
                       "<accessFinal> <accessRemedy>")
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .unfunded, body: "", exported: exported),
                       "<unfunded> <accessRemedy>")
        // Desktop's defaults when the code carries no details.
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .attachmentUnsupported, body: "", exported: exported),
                       "<attachmentUnreadable>")
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .resumingOnDevice, body: "", exported: exported),
                       "<resumingOnDevice(Mac)>")
    }

    func testAMissingKeyLeavesTheBodyPath() {
        XCTAssertNil(ChatTurnStatus.noticeLine(status: .accessFinal, body: "") { key, _ in
            key == ChatTurnStatus.accessRemedyKey ? nil : "x"
        })
        XCTAssertNil(ChatTurnStatus.noticeLine(status: .failed, body: "body") { _, _ in nil })
    }
}
