import AtumChat
import XCTest

/// R16 lane C (`docs/ports/r16-l4c-first-paint.md`): opening a known chat
/// paints its header (face and name from the roster row) and its cached rows
/// on the first frame, with no loading takeover; the room info then replaces
/// the seed in place; a genuinely cold room shows only a small, late,
/// spoken loading mark. Scripted chats in Vietnamese, animations off.
///
/// `-AtumScriptedHoldRoomInfo` holds the room info back, so the chat opens on
/// the roster seed alone (as a live open does before the room list
/// publishes). `-AtumScriptedColdOpen <s>` holds the first rows back.
final class ChatFirstPaintUITests: TranscriptUITestCase {
    private static let loadingMark = "chat.transcript.loading"

    /// A known chat: the title capsule and the cached rows are there as soon
    /// as the transcript is, before the room info resolves, and no loading
    /// mark ever shows. When the info lands the capsule keeps its name and
    /// place in the bar.
    @MainActor
    func testKnownChatPaintsHeaderAndRowsOnFirstFrame() throws {
        let app = launchHoldingRoomInfo()
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 2), "no title capsule before the room info")
        XCTAssertTrue(latest(app).waitForExistence(timeout: 2), "no cached rows on open")
        XCTAssertFalse(element(app, "chat.more").exists, "the room info resolved early; the seed path was not tested")
        XCTAssertFalse(element(app, Self.loadingMark).exists, "a loading mark over a known chat")
        let seededLabel = title.label
        let seededFrame = title.frame
        XCTAssertFalse(seededLabel.isEmpty, "the seeded title has no name")
        assertNoMoniker(app)
        keepScreenshot("r16c-seeded-header", of: app)

        try releaseRoomInfo()
        XCTAssertTrue(element(app, "chat.more").waitForExistence(timeout: 10), "the room info never resolved")
        XCTAssertEqual(title.label, seededLabel, "the name changed when the room info replaced the seed")
        XCTAssertLessThanOrEqual(abs(title.frame.midX - seededFrame.midX), Self.framePoints,
                                 "the title capsule moved when the room info replaced the seed")
        XCTAssertLessThanOrEqual(abs(title.frame.height - seededFrame.height), 1,
                                 "the title capsule changed height when the room info replaced the seed")
        XCTAssertFalse(element(app, Self.loadingMark).exists, "a loading mark over a known chat")
        assertNoMoniker(app)
        keepScreenshot("r16c-resolved-header", of: app)
    }

    /// While I read, the room info and members landing (an in-place refresh
    /// of every row's faces) do not move the row I am reading.
    @MainActor
    func testRefreshInPlaceKeepsTheRowBeingRead() throws {
        let app = launchHoldingRoomInfo()
        XCTAssertTrue(latest(app).waitForExistence(timeout: 10), "no cached rows before scrolling")
        let screen = visibleBottom(app) - visibleTop(app)
        drag(app, by: screen * 0.6)
        wait(2) // a scripted page takes 0.4 s; let the hold settle
        XCTAssertFalse(element(app, "chat.more").exists, "the room info resolved before the reading position was taken")
        guard let reading = readingRow(app) else {
            XCTFail("no row being read")
            return
        }
        try releaseRoomInfo()
        XCTAssertTrue(element(app, "chat.more").waitForExistence(timeout: 10), "the room info never resolved")
        wait(1)
        let now = row(app, String(reading.id.dropFirst(4)))
        XCTAssertTrue(now.exists, "the row being read is gone")
        let moved = abs(now.frame.minY - reading.frame.minY)
        record("r16c.refreshMoved", moved)
        XCTAssertLessThanOrEqual(moved, Self.framePoints, "the row being read moved when the room info landed")
        XCTAssertNotEqual(followValue(app), "following", "the refresh re-attached the chat to the bottom")
    }

    @MainActor private func launchHoldingRoomInfo() -> XCUIApplication {
        launchChat(ScriptedScenario.chatPaginate.rawValue, extra: ["-AtumScriptedHoldRoomInfo"] + probeArguments)
    }

    @MainActor private func releaseRoomInfo() throws {
        try FileManager.default.createDirectory(at: probeFolder, withIntermediateDirectories: true)
        try Data().write(to: probeFolder.appendingPathComponent("release-room-info"), options: .atomic)
    }

    /// A room with nothing cached: no mark at first (a fast load never
    /// flashes one), then one small spoken mark, then the rows replace it.
    @MainActor
    func testColdRoomShowsADelayedSpokenMarkThenRows() {
        // XCTest can see the mark and then spend several seconds resolving
        // its label. The scripted hold gives both automation queries time to finish.
        let app = launchChat(ScriptedScenario.chatKeyboard.rawValue, extra: ["-AtumScriptedColdOpen", "20"])
        let mark = element(app, Self.loadingMark)
        XCTAssertTrue(element(app, "chat.title").exists, "the header waits for the rows")
        XCTAssertTrue(mark.waitForExistence(timeout: 3), "no loading mark in a cold room")
        XCTAssertFalse(mark.label.isEmpty, "the loading mark is not spoken")
        XCTAssertFalse(latest(app).exists, "rows before the cold room loaded")
        keepScreenshot("r16c-cold-mark", of: app)

        XCTAssertTrue(latest(app).waitForExistence(timeout: 30), "the cold room's rows never painted")
        XCTAssertTrue(waitFor(2) { !mark.exists }, "the loading mark stayed over the rows")
        assertVisible(latest(app), in: app, "cold room latest")
    }

    /// An empty room is the empty state, never the loading mark.
    @MainActor
    func testEmptyRoomShowsTheGreetingNotTheMark() {
        let app = launchChat(ScriptedScenario.chatEmpty.rawValue)
        XCTAssertTrue(element(app, "chat.greeting").waitForExistence(timeout: 3), "no greeting")
        wait(1)
        XCTAssertFalse(element(app, Self.loadingMark).exists, "a loading mark in an empty room")
    }

    /// The retired moniker never renders, not even for a frame we can see.
    @MainActor
    private func assertNoMoniker(_ app: XCUIApplication) {
        let moniker = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Nguyệt Thực"))
        XCTAssertEqual(moniker.count, 0, "the retired moniker rendered")
    }
}
