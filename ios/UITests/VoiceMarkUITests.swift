import AtumChat
import XCTest

/// RD-3 placement and tap (plan `docs/plans/2026-12-12-ios-redesign-plan.md`,
/// A4): with the floating mark on, the voice capture hero is the bar's
/// prominent tab, a detached circle alone on the trailing edge, through the
/// real shell (`RootTabs` in the scripted Home host). The gate is off in this
/// build; `-AtumScriptedFloatingMark` is the host's synthetic opt-in.
///
/// The prominent role exists from iOS 27, where spike S1b confirmed it
/// (`docs/session-log/2026-12-12-s1-voice-mark-spike.md`). On an older OS the
/// trailing tests skip and `testOlderOSAndGateOffKeepTodaysBar` proves the
/// bar is today's. The hold's destination list, the VoiceOver action and the
/// waiting count are later slices and are not tested here.
///
/// Locale vi: the capture title is "Ghi âm nhanh", the system search title
/// "Tìm kiếm".
final class VoiceMarkUITests: TranscriptUITestCase {
    private static let captureTitle = "Ghi âm nhanh"
    private static let searchWords = ["Tìm kiếm", "Search"]
    private static let destinations = ["chats", "drive", "store", "team_space"]
    /// The circle spike S1b measured on iOS 27.0 is 62 pt; a plain tab is
    /// narrower and not square.
    private static let minimumCircle: CGFloat = 56

    private static var drawsProminentRole: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private func requireProminentRole() throws {
        try XCTSkipUnless(Self.drawsProminentRole,
                          "The trailing mark needs iOS 27's prominent tab; older systems keep today's hero"
                          + " (testOlderOSAndGateOffKeepTodaysBar).")
    }

    /// The mark is the detached circle after every destination, on the bar's
    /// row, read as the capture (a button, never "Search", never selected),
    /// with its identifier pinned. The destinations keep their order, 44 pt
    /// targets and the Team space mention mark.
    @MainActor
    func testMarkIsTheDetachedTrailingCircleAfterEveryDestination() throws {
        try requireProminentRole()
        let app = launchShell()
        let mark = phoneTab(app, "voiceCapture")
        keepScreenshot("voice-mark-trailing", of: app)
        print("MEASURE rd3.mark frame=\(mark.frame) label=\(mark.label) value=\(mark.value ?? "")"
              + " type=\(mark.elementType.rawValue) tabs=\(destinationFrames(app))")

        XCTAssertEqual(mark.label, Self.captureTitle)
        for word in Self.searchWords {
            XCTAssertFalse(mark.label.contains(word), "the mark is read as \(word)")
            XCTAssertFalse((mark.value as? String ?? "").contains(word), "the mark's value says \(word)")
        }
        XCTAssertEqual(mark.elementType, .button)
        XCTAssertFalse(mark.isSelected, "the mark reads as the selected tab")

        XCTAssertGreaterThanOrEqual(mark.frame.width, Self.minimumCircle, "not the detached circle: \(mark.frame)")
        XCTAssertEqual(mark.frame.width, mark.frame.height, accuracy: Self.framePoints, "not a circle: \(mark.frame)")
        assertDestinations(app)
        let frames = destinationFrames(app)
        let capsuleEnd = frames.map(\.maxX).max() ?? 0
        XCTAssertGreaterThan(mark.frame.minX - capsuleEnd, Self.framePoints,
                             "the mark is inside the capsule, not after it")
        XCTAssertEqual(mark.frame.midY, phoneTab(app, "chats").frame.midY, accuracy: 24, "the mark left the bar's row")
        XCTAssertTrue((phoneTab(app, "team_space").value as? String ?? "").contains("7"),
                      "the Team space mention mark went away")
    }

    /// A tap from each root records exactly once, through the existing
    /// action: the root stays selected, nothing morphs into search, the mark
    /// is never selected and no stack moves.
    @MainActor
    func testTapRecordsOnceFromEachRootWithoutSelecting() throws {
        try requireProminentRole()
        let app = launchShell()
        let mark = phoneTab(app, "voiceCapture")
        let tabs = destinationFrames(app)
        let markFrame = mark.frame
        let roots: [(slot: String, tab: String)] = [("chats", "home"), ("drive", "drive"),
                                                    ("store", "store"), ("team_space", "teamSpace")]
        for (index, root) in roots.enumerated() {
            let tab = phoneTab(app, root.slot)
            if !tab.isSelected { tab.tap() }
            XCTAssertTrue(waitFor(3) { tab.isSelected }, "\(root.slot) not selected")
            let method = tapMark(mark, in: app)
            XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == index + 1 },
                          "\(root.slot): no capture (\(method)): \(voiceCaptures())")
            Thread.sleep(forTimeInterval: 1.0)
            let captures = voiceCaptures()
            XCTAssertEqual(captures.count, index + 1, "\(root.slot): one tap, one capture: \(captures)")
            if let last = captures.last {
                XCTAssertTrue(last.hasPrefix("voiceCapture tab=\(root.tab) home=0 drive=0 store=0 team=0 "), last)
            }
            XCTAssertTrue(tab.isSelected, "\(root.slot) lost the selection")
            XCTAssertFalse(mark.isSelected, "the mark was selected")
            XCTAssertEqual(app.searchFields.count, 0, "the bar morphed into a search field")
            XCTAssertFalse(app.keyboards.firstMatch.exists, "a keyboard came up")
        }
        keepScreenshot("voice-mark-after-taps", of: app)
        assertFramesEqual([mark.frame], [markFrame], "the circle moved")
        assertFramesEqual(destinationFrames(app), tabs, "the capsule changed")
    }

    /// Right-to-left: the capsule mirrors and the mark is still after it, on
    /// the trailing (left) edge, with the same name; a tap records once.
    @MainActor
    func testRightToLeftMirrorsTheMarkToTheLeftEdge() throws {
        try requireProminentRole()
        let app = launchShell(extra: ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
        let mark = phoneTab(app, "voiceCapture")
        let frames = destinationFrames(app)
        keepScreenshot("voice-mark-rtl", of: app)
        print("MEASURE rd3.rtl mark=\(mark.frame) tabs=\(frames)")
        XCTAssertEqual(frames.count, Self.destinations.count, boundedHierarchy(app))
        let capsuleStart = frames.map(\.minX).min() ?? 0
        XCTAssertGreaterThan(capsuleStart - mark.frame.maxX, Self.framePoints, "the mark is not left of the capsule")
        XCTAssertGreaterThan(phoneTab(app, "chats").frame.midX, phoneTab(app, "drive").frame.midX,
                             "the capsule is not mirrored")
        XCTAssertEqual(mark.label, Self.captureTitle)
        _ = tapMark(mark, in: app)
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 1 }, "\(voiceCaptures())")
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertEqual(voiceCaptures().count, 1)
        XCTAssertEqual(app.searchFields.count, 0)
    }

    /// A chat push takes the mark away with the bar; a swipe-back let go
    /// early keeps the chat and keeps both away; the pop brings the mark back
    /// to the same place. Navigation records nothing; the next tap records
    /// once from Home's root.
    @MainActor
    func testLeavesOnChatPushStaysAwayAfterCancelledSwipeBackAndReturnsOnPop() throws {
        try requireProminentRole()
        let app = launchShell()
        let mark = phoneTab(app, "voiceCapture")
        let chats = phoneTab(app, "chats")
        let markBefore = mark.frame
        let tabsBefore = destinationFrames(app)
        let chat = element(app, "home.scripted.destination")
        let openChat = { app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.tap() }
        openChat()
        XCTAssertTrue(chat.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !mark.exists || !mark.isHittable }, "the mark stayed over the chat")
        keepScreenshot("voice-mark-pushed", of: app)

        // Spike S1b: a slow 15 % drag held for a second is a cancelled
        // interactive pop on iOS 27.0; longer ones may complete.
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        var attempts: [String] = []
        var cancelled = false
        for distance in [0.15, 0.25] {
            if !chat.exists {
                openChat()
                XCTAssertTrue(chat.waitForExistence(timeout: 5), boundedHierarchy(app))
            }
            let partway = window.coordinate(withNormalizedOffset: CGVector(dx: distance, dy: 0.5))
            edge.press(forDuration: 0.1, thenDragTo: partway, withVelocity: .slow, thenHoldForDuration: 1.0)
            Thread.sleep(forTimeInterval: 1.5)
            attempts.append("d=\(distance) kept=\(chat.exists)")
            guard chat.exists else { continue }
            cancelled = true
            keepScreenshot("voice-mark-cancelled-swipe", of: app)
            XCTAssertFalse(mark.exists && mark.isHittable, "the mark came back after a cancelled swipe-back")
            XCTAssertFalse(chats.exists && chats.isHittable, "the bar came back after a cancelled swipe-back")
            break
        }
        print("MEASURE rd3.swipe cancelled=\(cancelled) attempts=\(attempts)")
        XCTAssertTrue(cancelled, "HARNESS: no drag left the chat in place: \(attempts)")

        if chat.exists {
            let far = window.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
            edge.press(forDuration: 0.05, thenDragTo: far, withVelocity: .fast, thenHoldForDuration: 0)
            if !waitFor(3, { !chat.exists }) { app.navigationBars.buttons.firstMatch.tap() }
        }
        XCTAssertTrue(waitFor(3) { !chat.exists }, "did not pop")
        XCTAssertTrue(waitFor(3) { mark.exists && mark.isHittable }, "the mark did not return on pop")
        assertFramesEqual([mark.frame], [markBefore], "the mark moved after pop")
        assertFramesEqual(destinationFrames(app), tabsBefore, "the bar moved after pop")
        XCTAssertEqual(voiceCaptures().count, 0, "navigation recorded: \(voiceCaptures())")
        _ = tapMark(mark, in: app)
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 1 }, "\(voiceCaptures())")
        if let first = voiceCaptures().first {
            XCTAssertTrue(first.hasPrefix("voiceCapture tab=home home=0 "), first)
        }
    }

    /// Entry as after a notification (`-AtumScriptedRetainedChannel`): the
    /// Team space tab return still opens the retained room, and the mark
    /// leaves with the bar over it.
    @MainActor
    func testNotificationEntryRetainedRoomHidesTheMark() throws {
        try requireProminentRole()
        let app = launchShell(extra: ["-AtumScriptedRetainedChannel"])
        let mark = phoneTab(app, "voiceCapture")
        XCTAssertTrue(mark.isHittable, boundedHierarchy(app))
        let teamSpace = phoneTab(app, "team_space")
        teamSpace.tap()
        XCTAssertTrue(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 5),
                      boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !mark.exists || !mark.isHittable }, "the mark stayed over the room")
        XCTAssertTrue(voiceCaptures().isEmpty, "routing recorded: \(voiceCaptures())")
    }

    /// 320 pt (iPhone SE, Display Zoom): every destination keeps a 44 pt
    /// target inside the bar's width beside the circle.
    @MainActor
    func testCompactWidthKeepsTargetsBesideTheMark() throws {
        try requireProminentRole()
        let app = launchShell(extra: ["-AtumScriptedBarWidth", "320"])
        keepScreenshot("voice-mark-compact", of: app)
        assertDestinations(app)
        let window = app.windows.firstMatch.frame
        let left = window.midX - 160 - Self.framePoints
        let right = window.midX + 160 + Self.framePoints
        for slot in Self.destinations + ["voiceCapture"] {
            let frame = phoneTab(app, slot).frame
            XCTAssertTrue(frame.minX >= left && frame.maxX <= right, "\(slot) \(frame) left the 320 pt bar")
        }
        let mark = phoneTab(app, "voiceCapture")
        XCTAssertGreaterThan(mark.frame.minX - (destinationFrames(app).map(\.maxX).max() ?? 0), 0,
                             "the mark overlaps the capsule")
    }

    /// Today's bar stays wherever the mark is not on: an account without
    /// beta features (gate off, three tabs and the end-cap hero) and, below
    /// iOS 27, a beta account too (centre hero). Each is the same bar, frame
    /// for frame, as a launch without the opt-in, and its hero still records.
    @MainActor
    func testOlderOSAndGateOffKeepTodaysBar() {
        let noBeta = ["-AtumScriptedBetaFeatures", "NO"]
        let standardSlots = ["chats", "drive", "store", "voiceCapture"]
        let todayNoBeta = slotFrames(launchShell(mark: false, extra: noBeta), slots: standardSlots)
        let gatedOff = launchShell(extra: noBeta)
        XCTAssertFalse(phoneTab(gatedOff, "team_space").exists)
        assertFramesEqual(slotFrames(gatedOff, slots: standardSlots), todayNoBeta, "gate off changed the bar")
        _ = tapMark(phoneTab(gatedOff, "voiceCapture"), in: gatedOff)
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 1 }, "\(voiceCaptures())")

        guard !Self.drawsProminentRole else { return }
        let slots = ["chats", "drive", "voiceCapture", "store", "team_space"]
        let today = slotFrames(launchShell(mark: false), slots: slots)
        let older = launchShell()
        keepScreenshot("voice-mark-older-os", of: older)
        assertFramesEqual(slotFrames(older, slots: slots), today, "the opt-in changed the bar below iOS 27")
    }

    // MARK: Helpers

    @MainActor
    private func launchShell(mark: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN", "-AtumScriptedLabelledBar"]
            + (mark ? ["-AtumScriptedFloatingMark"] : [])
            + probeArguments + extra
        app.launch()
        XCTAssertTrue(element(app, "home.list").waitForExistence(timeout: 15), "Home list did not appear")
        XCTAssertTrue(phoneTab(app, "chats").waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(phoneTab(app, "voiceCapture").waitForExistence(timeout: 5), boundedHierarchy(app))
        return app
    }

    @MainActor
    private func phoneTab(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.buttons.matching(identifier: "phone.tab." + identifier).firstMatch
    }

    @MainActor
    private func voiceCaptures() -> [String] {
        probeLines("home-actions.txt").map(\.text).filter { $0.hasPrefix("voiceCapture ") }
    }

    @MainActor
    private func destinationFrames(_ app: XCUIApplication) -> [CGRect] {
        Self.destinations.map { phoneTab(app, $0) }.filter(\.exists).map(\.frame)
    }

    @MainActor
    private func slotFrames(_ app: XCUIApplication, slots: [String]) -> [CGRect] {
        slots.map { slot in
            let tab = phoneTab(app, slot)
            XCTAssertTrue(tab.waitForExistence(timeout: 3), "phone.tab.\(slot) missing")
            return tab.frame
        }
    }

    /// The four destinations resolve by their unchanged identifiers, are
    /// hittable 44 pt targets and keep their order (mirrored allowed).
    @MainActor
    private func assertDestinations(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let tabs = Self.destinations.map { phoneTab(app, $0) }
        for (slot, tab) in zip(Self.destinations, tabs) {
            XCTAssertTrue(tab.waitForExistence(timeout: 3), "phone.tab.\(slot) stopped resolving", file: file, line: line)
            XCTAssertTrue(tab.isHittable, "phone.tab.\(slot) is not hittable", file: file, line: line)
            XCTAssertGreaterThanOrEqual(tab.frame.width, 44, "phone.tab.\(slot) narrower than 44 pt", file: file, line: line)
            XCTAssertGreaterThanOrEqual(tab.frame.height, 44, "phone.tab.\(slot) shorter than 44 pt", file: file, line: line)
        }
        let centres = tabs.map(\.frame.midX)
        XCTAssertTrue(centres == centres.sorted() || centres == centres.sorted(by: >),
                      "slot order changed: \(zip(Self.destinations, centres).map { "\($0) \($1)" })",
                      file: file, line: line)
    }

    @MainActor
    private func assertFramesEqual(_ lhs: [CGRect], _ rhs: [CGRect], _ message: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.count, rhs.count, message, file: file, line: line)
        for (a, b) in zip(lhs, rhs) {
            let tolerance = Self.framePoints
            XCTAssertTrue(abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
                          && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance,
                          "\(message): \(a) vs \(b)", file: file, line: line)
        }
    }

    /// Taps through accessibility when the mark is hittable, else at its
    /// frame's centre (a detached circle may sit outside `tabBars`).
    @MainActor
    private func tapMark(_ mark: XCUIElement, in app: XCUIApplication) -> String {
        if mark.isHittable {
            mark.tap()
            return "element"
        }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: mark.frame.midX, dy: mark.frame.midY)).tap()
        return "coordinate"
    }
}
