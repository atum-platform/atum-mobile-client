import XCTest
import Foundation
import AtumNativeAPI

final class AgentTurnTests: XCTestCase {
    func testNoThreadOrMissingResultCanBecomeAnswer() throws {
        let source = try NativeTurnFixtures()
        for file in ["answer-in-thread.content.json", "answer-without-result.content.json", "status-notice.content.json"] {
            XCTAssertThrowsError(try AgentTurns.answer(source.data(file)))
        }
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: source.data("answer.content.json")) as? [String: Any])
        object["futureMetadata"] = ["unknown": 1.25]
        XCTAssertNoThrow(try AgentTurns.answer(JSONSerialization.data(withJSONObject: object)))
        object["futureMetadata"] = ["nested": ["leaseToken": "synthetic-forbidden-field"]]
        XCTAssertThrowsError(try AgentTurns.answer(JSONSerialization.data(withJSONObject: object)))
        object.removeValue(forKey: "futureMetadata")
        object["io.atum.turn"] = "00000000-0000-1000-8000-dac9aa69218f"
        XCTAssertThrowsError(try AgentTurns.answer(JSONSerialization.data(withJSONObject: object)))
        XCTAssertThrowsError(try source.data("../../contract.json"))
    }

    func testProposedStatusDecodesOnAnswer() throws {
        let source = try NativeTurnFixtures()
        XCTAssertNil(source.answer.result.status)
        let proposed = try AgentTurns.answer(source.data("answer-with-proposed-status.content.json"))
        XCTAssertEqual(proposed.result.status, .savedToDrive)
    }
}
