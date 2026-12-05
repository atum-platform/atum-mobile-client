import XCTest
@testable import AtumChat

final class WorkProtocolFilterTests: XCTestCase {
    func testHidesLearningMessageTypeAndDedicatedEventType() {
        XCTAssertTrue(WorkProtocolFilter.isHiddenLearningEvent(json: eventJSON(
            #"{"msgtype":"io.atum.work_learning","body":"Human-readable fallback"}"#)))
        XCTAssertTrue(WorkProtocolFilter.isHiddenLearningEvent(json: eventJSON(
            #"{"body":"Human-readable fallback"}"#, type: "io.atum.work_learning")))
    }

    func testHidesLearningRequestsAndAnswersWithVisibleBodies() {
        let learningContent = [
            #"{"msgtype":"m.text","body":"Learn this","io.atum.work_request":{"intent":"learning"}}"#,
            #"{"msgtype":"m.text","body":"Learned it","io.atum.work_answer":{"learning":{"saved":true}}}"#,
            #"{"msgtype":"m.text","body":"","io.atum.work_answer":{"learning":false}}"#,
        ]
        for content in learningContent {
            XCTAssertTrue(WorkProtocolFilter.isHiddenLearningEvent(json: eventJSON(content)), content)
        }
    }

    func testHidesInvisibleAnswerReceiptEvenWithoutLearningField() {
        let content = #"{"msgtype":"m.text","body":"\u2063","io.atum.work_answer":{}}"#
        XCTAssertTrue(WorkProtocolFilter.isHiddenLearningEvent(json: eventJSON(content)))
    }

    func testBundledEditDoesNotOverrideTheOriginalWorkIntent() {
        let original = #"""
        {"type":"m.room.message","content":{"msgtype":"m.text","body":"Learn this","io.atum.work_request":{"intent":"learning"}},
         "unsigned":{"m.relations":{"m.replace":{"content":{"msgtype":"m.text","body":"Edited text"}}}}}
        """#
        XCTAssertTrue(WorkProtocolFilter.isHiddenLearningEvent(json: original))
        XCTAssertFalse(WorkProtocolFilter.isHiddenLearningEvent(json: eventJSON(
            #"{"msgtype":"m.text","body":"Edited text"}"#)))
    }

    func testKeepsQuestionsOrdinaryAnswersAndPlainText() {
        let visibleContent = [
            #"{"msgtype":"m.text","body":"What is my next meeting?","io.atum.work_request":{"intent":"question"}}"#,
            #"{"msgtype":"m.text","body":"Start this work","io.atum.work_request":{"intent":"execution"}}"#,
            #"{"msgtype":"m.text","body":"In ten minutes","io.atum.work_answer":{}}"#,
            #"{"msgtype":"m.text","body":"In ten minutes","io.atum.work_answer":{"learning":null}}"#,
            #"{"msgtype":"m.text","body":"","io.atum.work_answer":{}}"#,
            #"{"msgtype":"m.text","body":"\u2063 with readable text","io.atum.work_answer":{}}"#,
            #"{"msgtype":"m.text","body":"Ordinary message"}"#,
            #"{"msgtype":"m.text","body":"\u2063"}"#,
            #"{"msgtype":"m.text","body":"\u2063","io.atum.work_answer":true}"#,
            #"{"msgtype":"m.text","body":"Ordinary message","type":"io.atum.work_learning"}"#,
        ]
        for content in visibleContent {
            XCTAssertFalse(WorkProtocolFilter.isHiddenLearningEvent(json: eventJSON(content)), content)
        }
    }

    func testIgnoresAbsentMalformedAndUnwrappedJSON() {
        for json in [nil, "{", "[]", "{}", #"{"type":"m.room.message","content":null}"#,
                     #"{"msgtype":"io.atum.work_learning","content":{"msgtype":"m.text"}}"#] as [String?] {
            XCTAssertFalse(WorkProtocolFilter.isHiddenLearningEvent(json: json), json ?? "nil")
        }
    }

    func testRosterWalkbackSkipsHiddenLearningTextAndReceipts() {
        let answer = RowPreview.LatestEvent(content: .text("An answer"), senderID: "@agent:example.test", timestamp: 1)
        let learning = RowPreview.LatestEvent(content: .text("Learned it"), senderID: answer.senderID, timestamp: 2)
        let receipt = RowPreview.LatestEvent(content: .text("\u{2063}"), senderID: answer.senderID, timestamp: 3)
        let visible = RowPreview.LatestEvent.Candidate(preview: answer, redactedJSON: nil)
        let hidden = RowPreview.LatestEvent.Candidate(preview: learning, redactedJSON: nil, workProtocolHidden: true)
        let hiddenReceipt = RowPreview.LatestEvent.Candidate(preview: receipt, redactedJSON: nil,
                                                           workProtocolHidden: true)
        let visibleReceipt = RowPreview.LatestEvent.Candidate(preview: receipt, redactedJSON: nil)

        XCTAssertEqual(learning.replacingClearedWorkingLine(in: [visible, hidden]), answer)
        XCTAssertEqual(receipt.replacingClearedWorkingLine(in: [visible, hidden, hiddenReceipt]), answer)
        XCTAssertEqual(receipt.replacingClearedWorkingLine(in: [hidden, hiddenReceipt]), .init())
        XCTAssertEqual(receipt.replacingClearedWorkingLine(in: [visible, hidden]), receipt)
        XCTAssertEqual(receipt.replacingClearedWorkingLine(in: [visible, hidden, visibleReceipt]), receipt)
        XCTAssertEqual(answer.replacingClearedWorkingLine(in: [visible, hidden, hiddenReceipt]), answer)
    }

    private func eventJSON(_ content: String, type: String = "m.room.message") -> String {
        #"{"type":"\#(type)","content":\#(content)}"#
    }
}
