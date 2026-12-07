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

    func testMatchesOnlyExactFirstRunGreetingSeeds() {
        let validSeeds = [
            "io.atum.first-run.greeting/1 en",
            "io.atum.first-run.greeting/1 vi",
            "io.atum.first-run.greeting/1 en Minh",
            "io.atum.first-run.greeting/1 vi Nguyễn Minh",
            "io.atum.first-run.greeting/1 en " + String(repeating: "a", count: 80),
            // 41 emoji = 41 Unicode scalars (82 UTF-16 code units): valid under scalar limit.
            "io.atum.first-run.greeting/1 en " + String(repeating: "😀", count: 41),
            "io.atum.first-run.greeting/1 en " + String(repeating: "😀", count: 80),
        ]
        for body in validSeeds {
            XCTAssertTrue(WorkProtocolFilter.isFirstRunGreetingSeed(body), body)
            XCTAssertTrue(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(body: body, isOwn: true), body)
            XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(body: body, isOwn: false), body)
        }

        let nonSeeds = [
            "io.atum.first-run.greeting/1",
            "io.atum.first-run.greeting/1 ",
            "io.atum.first-run.greeting/1 en ",
            "io.atum.first-run.greeting/1 fr",
            "io.atum.first-run.greeting/1 fr Minh",
            "io.atum.first-run.greeting/1 enMinh",
            "io.atum.first-run.greeting/1 en\n",
            "io.atum.first-run.greeting/1 en\r",
            "io.atum.first-run.greeting/1 en Minh\n",
            "io.atum.first-run.greeting/1 en Minh\r\nExtra",
            "io.atum.first-run.greeting/1 en " + String(repeating: "a", count: 81),
            "io.atum.first-run.greeting/1 en " + String(repeating: "😀", count: 81),
            "Hello io.atum.first-run.greeting/1 en",
            "Ordinary message",
        ]
        for body in nonSeeds {
            XCTAssertFalse(WorkProtocolFilter.isFirstRunGreetingSeed(body), body)
            XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(body: body, isOwn: true), body)
        }
    }

    func testFirstRunGreetingSeedJSONRequiresOwnTextMessageAndSurvivesEdit() {
        let originalSeed = #"""
        {"type":"m.room.message","content":{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 vi Nguyễn Minh"},
         "unsigned":{"m.relations":{"m.replace":{"content":{"msgtype":"m.text","body":"Edited"}}}}}
        """#
        XCTAssertTrue(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: originalSeed, isOwn: true))
        XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: originalSeed, isOwn: false))
        XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(
            json: eventJSON(#"{"msgtype":"m.notice","body":"io.atum.first-run.greeting/1 en"}"#), isOwn: true))
        XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(
            json: eventJSON(#"{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 en"}"#,
                            type: "m.room.topic"), isOwn: true))
        XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: nil, isOwn: true))
        XCTAssertFalse(WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: "not json", isOwn: true))
    }

    func testRowPreviewHidesOwnFirstRunGreetingSeedAndWalksBack() {
        let answer = RowPreview.LatestEvent(text: "Welcome!", content: .text("Welcome!"),
                                            senderID: "@agent:example.test", timestamp: 1)
        let ownSeed = RowPreview.LatestEvent(text: "io.atum.first-run.greeting/1 en Minh",
                                             content: .text("io.atum.first-run.greeting/1 en Minh"),
                                             senderID: "@me:example.test", isOwn: true, timestamp: 2)
        let otherSeed = RowPreview.LatestEvent(text: "io.atum.first-run.greeting/1 en Minh",
                                               content: .text("io.atum.first-run.greeting/1 en Minh"),
                                               senderID: "@other:example.test", isOwn: false, timestamp: 2)
        let visible = RowPreview.LatestEvent.Candidate(preview: answer, redactedJSON: nil)
        let hiddenSeed = RowPreview.LatestEvent.Candidate(preview: ownSeed, redactedJSON: nil)
        let peerSeed = RowPreview.LatestEvent.Candidate(preview: otherSeed, redactedJSON: nil)

        XCTAssertFalse(ownSeed.isDisplayable)
        XCTAssertTrue(hiddenSeed.hiddenFromTranscript)
        XCTAssertTrue(otherSeed.isDisplayable)
        XCTAssertFalse(peerSeed.hiddenFromTranscript)
        XCTAssertEqual(ownSeed.replacingClearedWorkingLine(in: [visible, hiddenSeed]), answer)
        XCTAssertEqual(ownSeed.replacingClearedWorkingLine(in: [hiddenSeed]), .init())
        XCTAssertEqual(ownSeed.replacingClearedWorkingLine(in: []), .init())
        XCTAssertEqual(otherSeed.replacingClearedWorkingLine(in: [visible, peerSeed]), otherSeed)

        XCTAssertEqual(
            RowPreview.display(for: .init(content: ownSeed.content, isOwn: true, roomKind: .assistant),
                               locale: Locale(identifier: "en")).value,
            .empty
        )
        XCTAssertEqual(
            RowPreview.display(for: .init(content: otherSeed.content, isOwn: false, roomKind: .group),
                               locale: Locale(identifier: "en")).value,
            .text("io.atum.first-run.greeting/1 en Minh")
        )
    }

    private func eventJSON(_ content: String, type: String = "m.room.message") -> String {
        #"{"type":"\#(type)","content":\#(content)}"#
    }
}
