import AtumChat
import XCTest

final class ChatOpenBlipUITests: TranscriptUITestCase {
    private typealias ProbeLine = (time: Date, text: String)

    @MainActor
    func testUnreadAssistantKeepsEventRowsThroughLateReceipt() throws {
        let scenario = ScriptedScenario.chatOpenBlip.rawValue
        let file = "chat-blip.txt"
        let app = launchChat(scenario, extra: probeArguments + ["-AtumChatBlipProbe"])
        XCTAssertTrue(latest(app).waitForExistence(timeout: 10))
        let start = try XCTUnwrap(probeLines("clock.txt").first?.time)
        // The script's steps run on the source's own clock, which a loaded
        // runner can leave seconds behind `source-start`: run 46586548709
        // (r18, ff57d0b8) saw the +30 s receipt at +32.1 s. Watch until the
        // duplicate typing (2 s after the receipt) has had time to land.
        var end = start.addingTimeInterval(40)
        wait(until: end)
        if let receipt = probeLines(file).first(where: { $0.text.hasPrefix("snapshot ") && $0.text.hasSuffix("seen=1") }),
           receipt.time.addingTimeInterval(6) > end {
            end = receipt.time.addingTimeInterval(6)
            wait(until: end)
        }
        let trace = probeLines(file).filter { $0.time <= end }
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
        // The receipt's own follow request comes with its snapshot (then is
        // skipped, pinned); the duplicate empty typing 2 s after it must
        // request none. Anchored to the receipt as seen, not to a fixed
        // offset from the open, which a late receipt crossed.
        let receipt = try XCTUnwrap(late.first, "Missing the receipt")
        XCTAssertFalse(trace.contains {
            $0.time > receipt.time.addingTimeInterval(0.5) && $0.text.hasPrefix("scroll ")
        }, "Duplicate empty typing must not request a scroll")
        assertNoLoadingHeightJump(trace)
        assertReceiptKeepsGeometry(trace, start: start, scenario: scenario)
        assertNoRedundantBottomScrolls(trace, start: start)
        XCTAssertTrue(latest(app).exists)
    }

    /// R16 L4-C: the older-history atom draws in the transcript's fixed top
    /// overlay. The content height changes only with the rows laid out
    /// (the page's prepended rows, the typing footer), never for the atom.
    private func assertNoLoadingHeightJump(_ trace: [ProbeLine]) {
        XCTAssertTrue(trace.contains { $0.text.hasPrefix("loading-indicator shown=true slot=overlay") },
                      "The history atom must draw in the top overlay")
        let contents = trace.compactMap { line -> (h: Int, rows: Int)? in
            guard line.text.hasPrefix("content ") else { return nil }
            return (Self.field("h", in: line.text) ?? 0, Self.field("rows", in: line.text) ?? 0)
        }
        for (old, new) in zip(contents, contents.dropFirst()) where old.rows == new.rows {
            XCTFail("Content height changed \(old.h) → \(new.h) with the same \(new.rows) rows (loading atom?)")
        }
    }

    /// R16 L4-C: the agent's Seen face at +30 s lands in the slot my newest
    /// message keeps, so neither the transcript nor the question's row
    /// changes size, and the latest row does not move.
    private func assertReceiptKeepsGeometry(_ trace: [ProbeLine], start: Date, scenario: String) {
        let late = trace.filter { $0.time.timeIntervalSince(start) >= 29 }
        XCTAssertFalse(late.contains { $0.text.hasPrefix("content ") }, "The +30 s receipt changed transcript height")
        for event in ["question", "answer", "older"] {
            XCTAssertFalse(late.contains { $0.text.hasPrefix("layout id=\(scenario).\(event) ") },
                           "The +30 s receipt moved or resized \(event)")
        }
    }

    /// R16 L4-C: once the chat has settled pinned to the bottom, automatic
    /// follow commands (the receipt's in-place projection, typing) are left
    /// to the bottom anchor; only the open (and a jump or send) scrolls.
    private func assertNoRedundantBottomScrolls(_ trace: [ProbeLine], start: Date) {
        let applied = trace.filter { $0.text.hasPrefix("scroll-applied ") }
        XCTAssertTrue(applied.contains { $0.text.contains("reason=open") }, "The open must scroll to the bottom")
        let settled = applied.filter { $0.time.timeIntervalSince(start) >= 2 }
        XCTAssertTrue(settled.isEmpty, "Redundant bottom scrolls while pinned: \(settled.map(\.text))")
    }

    private static func field(_ name: String, in line: String) -> Int? {
        line.split(separator: " ").first { $0.hasPrefix(name + "=") }
            .flatMap { Int($0.dropFirst(name.count + 1)) }
    }
}
