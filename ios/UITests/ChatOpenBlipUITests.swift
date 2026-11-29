import AtumChat
import XCTest

final class ChatOpenBlipUITests: TranscriptUITestCase {
    @MainActor
    func testUnreadAssistantKeepsEventRowsThroughLateReceipt() throws {
        let scenario = ScriptedScenario.chatOpenBlip.rawValue
        let file = "chat-blip.txt"
        let app = launchChat(scenario, extra: probeArguments + ["-AtumChatBlipProbe"])
        XCTAssertTrue(latest(app).waitForExistence(timeout: 10))
        let start = try XCTUnwrap(probeLines("clock.txt").first?.time)
        wait(until: start.addingTimeInterval(40))
        let trace = probeLines(file).filter { $0.time <= start.addingTimeInterval(40) }
        let lines = trace.map(\.text)
        let attachment = XCTAttachment(string: trace.map {
            String(format: "%+.3fs ", $0.time.timeIntervalSince(start)) + $0.text
        }.joined(separator: "\n"))
        attachment.name = "Chat opening and receipt trace"
        attachment.lifetime = .keepAlways
        add(attachment)

        for event in ["question", "answer", "older"] {
            let id = "\(scenario).\(event)"
            XCTAssertEqual(lines.filter { $0.hasPrefix("appear id=\(id) ") }.count, 1, id)
            XCTAssertFalse(lines.contains { $0.hasPrefix("disappear id=\(id) ") }, id)
        }
        let snapshots = trace.filter { $0.text.hasPrefix("snapshot ") }
        let cached = try XCTUnwrap(snapshots.first { $0.text.contains("marker=true loading=false") },
                                   "Expected cached content before automatic history loading")
        let loading = try XCTUnwrap(snapshots.first { $0.text.contains("loading=true") }, "Missing history load")
        XCTAssertLessThan(cached.time, loading.time)
        let late = snapshots.filter { $0.time.timeIntervalSince(start) >= 29 }
        XCTAssertEqual(late.count, 1, "Expected one UI-observed change at the receipt and none for duplicate typing")
        XCTAssertTrue(late.first?.text.contains("idsChanged=false") == true)
        XCTAssertTrue(late.first?.text.hasSuffix("seen=1") == true)
        XCTAssertFalse(trace.contains {
            $0.time.timeIntervalSince(start) >= 31.5 && $0.text.hasPrefix("scroll ")
        }, "Duplicate empty typing must not request a scroll")
        XCTAssertTrue(latest(app).exists)
    }
}
