import AtumChat
import XCTest

/// RD-2 (plan `docs/plans/2026-12-12-ios-redesign-plan.md`): the redesigned
/// root bar for a beta account, through the real shell (`RootTabs` in the
/// scripted Home host, `-AtumScriptedLabelledBar`). Every bar is icon-only
/// (owner, REQ-MOBILE-WORK-GRAFT-NAV-01: no names under the icons); the
/// spoken names, `phone.tab.*` identifiers, slot order, 44 pt targets,
/// badges, re-tap, chat push and the voice hero behave as today, and the
/// redesigned bar never minimises. Without beta features the gate is off and
/// the bar is today's.
final class RootBarUITests: TranscriptUITestCase {
    private static let slots = ["chats", "drive", "voiceCapture", "store", "team_space"]

    /// The redesigned bar at the simulator's own width: same spoken names,
    /// order, targets and badge as today's bar.
    @MainActor
    func testLabelledBarKeepsSpokenNamesOrderTargetsAndBadge() {
        let today = spokenNames(launchBar(labelled: false))
        let app = launchBar(labelled: true)
        keepScreenshot("root-bar-labelled", of: app)
        XCTAssertEqual(spokenNames(app), today, "the redesigned bar changed a spoken name")
        assertBarShape(app, slots: Self.slots)
        XCTAssertTrue((phoneTab(app, "team_space").value as? String ?? "").contains("7"),
                      "the Team space mention mark went away")
    }

    /// 320 pt (iPhone SE, Display Zoom): icon-only, every slot still a 44 pt
    /// target inside the bar's width, the same names and order.
    @MainActor
    func testCompactWidthKeepsTargetsAndNames() {
        let today = spokenNames(launchBar(labelled: false, extra: ["-AtumScriptedBarWidth", "320"]))
        let app = launchBar(labelled: true, extra: ["-AtumScriptedBarWidth", "320"])
        keepScreenshot("root-bar-compact", of: app)
        XCTAssertEqual(spokenNames(app), today)
        assertBarShape(app, slots: Self.slots)
        let window = app.windows.firstMatch.frame
        let left = window.midX - 160 - Self.framePoints
        let right = window.midX + 160 + Self.framePoints
        for slot in Self.slots {
            let frame = phoneTab(app, slot).frame
            XCTAssertTrue(frame.minX >= left && frame.maxX <= right, "\(slot) \(frame) left the 320 pt bar")
        }
    }

    /// Without beta features the gate is off: today's three tabs and the
    /// trailing hero, with today's names.
    @MainActor
    func testWithoutBetaFeaturesTheBarIsTodays() {
        let noBeta = ["-AtumScriptedBetaFeatures", "NO"]
        let today = spokenNames(launchBar(labelled: false, extra: noBeta), slots: ["chats", "drive", "store", "voiceCapture"])
        let app = launchBar(labelled: true, extra: noBeta)
        keepScreenshot("root-bar-standard", of: app)
        XCTAssertFalse(phoneTab(app, "team_space").exists)
        XCTAssertEqual(spokenNames(app, slots: ["chats", "drive", "store", "voiceCapture"]), today)
        assertBarShape(app, slots: ["chats", "drive", "store", "voiceCapture"], heroCentred: false)
    }

    /// Re-tap scrolls Home's root to its top; the bar never minimises while
    /// the roster scrolls; a pushed chat hides the bar and the hero; a tab
    /// return keeps each stack.
    @MainActor
    func testRetapScrollNeverMinimisesAndChatPushHidesTheBar() {
        let app = launchBar(labelled: true, extra: ["-AtumDebugLongRoster"])
        let list = element(app, "home.list")
        let chats = phoneTab(app, "chats")
        let store = phoneTab(app, "store")
        let hero = phoneTab(app, "voiceCapture")
        let atum = app.buttons["home.roster.row.!atum-plain:atum.test"]
        guard atum.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            return XCTFail("Missing first assistant. \(boundedHierarchy(app))")
        }
        let initialY = atum.frame.midY
        let barTop = chats.frame.minY

        // The normal roster can fit on a tall phone. Use the existing long
        // fixture and allow a recycled offscreen cell to remain in the AX tree.
        for _ in 0..<3 where atum.exists && atum.isHittable { list.swipeUp() }
        guard waitFor(5, { !atum.exists || !atum.isHittable }) else {
            return XCTFail("First assistant remained tappable after scrolling. \(boundedHierarchy(app))")
        }
        for slot in Self.slots {
            XCTAssertTrue(phoneTab(app, slot).isHittable, "\(slot) minimised or hid on scroll")
        }
        XCTAssertEqual(chats.frame.minY, barTop, accuracy: Self.framePoints, "the bar minimised on scroll")

        chats.tap()
        XCTAssertTrue(waitFor(5) {
            atum.exists && atum.isHittable && abs(atum.frame.midY - initialY) <= Self.framePoints
        }, "Home re-tap did not restore the roster top")

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.tap()
        let destination = element(app, "home.scripted.destination")
        XCTAssertTrue(destination.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !chats.exists || !chats.isHittable }, "the bar stayed over a chat")
        XCTAssertTrue(waitFor(5) { !hero.exists || !hero.isHittable }, "the hero stayed over a chat")
        let opened = element(app, "home.scripted.destination.title").label
        element(app, "home.scripted.destination.store").tap()
        XCTAssertTrue(waitFor(3) { store.isSelected })
        XCTAssertTrue(chats.waitForExistence(timeout: 3) && chats.isHittable, boundedHierarchy(app))
        chats.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertEqual(element(app, "home.scripted.destination.title").label, opened, "Home lost its open chat")
    }

    /// The iOS 26.2 regression path `Home → Team space → Home → chat`: the
    /// chat still hides the labelled bar.
    @MainActor
    func testHomeTeamSpaceHomeChatHidesTheBar() {
        let app = launchBar(labelled: true)
        let chats = phoneTab(app, "chats")
        let teamSpace = phoneTab(app, "team_space")
        teamSpace.tap()
        XCTAssertTrue(waitFor(2) { teamSpace.isSelected })
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 3))
        chats.tap()
        XCTAssertTrue(waitFor(2) { chats.isSelected })
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.tap()
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !chats.exists || !chats.isHittable }, "the bar stayed over a chat")
    }

    /// Entry as after a notification (`-AtumScriptedRetainedChannel`: Team
    /// space keeps #general behind Home, `showHomeRoot`): the labelled bar is
    /// there on Home, and the Team space tab return opens the retained room
    /// with the bar hidden.
    @MainActor
    func testNotificationEntryRetainedRoomHidesTheLabelledBar() {
        let app = launchBar(labelled: true, extra: ["-AtumScriptedRetainedChannel"])
        assertBarShape(app, slots: Self.slots)
        let teamSpace = phoneTab(app, "team_space")
        teamSpace.tap()
        XCTAssertTrue(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 5),
                      boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !teamSpace.exists || !teamSpace.isHittable }, "the bar stayed over a room")
    }

    /// The hero is still an action, never a selection, in the labelled bar.
    @MainActor
    func testVoiceHeroStillCapturesWithoutSelecting() {
        let app = launchBar(labelled: true, extra: probeArguments)
        let chats = phoneTab(app, "chats")
        let hero = phoneTab(app, "voiceCapture")
        hero.tap()
        guard waitFor(3, { self.voiceCaptures().count == 1 }), let capture = voiceCaptures().first else {
            return XCTFail("Expected one capture, got \(voiceCaptures())")
        }
        XCTAssertTrue(capture.hasPrefix("voiceCapture tab=home home=0 "), capture)
        XCTAssertTrue(chats.isSelected)
        XCTAssertFalse(hero.isSelected, "the hero was selected")
    }

    /// Accessibility text sizes and right-to-left: every slot resolves, keeps
    /// its spoken name and a 44 pt target, and the order only mirrors.
    @MainActor
    func testAccessibilitySizeAndRightToLeft() {
        let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        let today = spokenNames(launchBar(labelled: false, extra: large))
        let app = launchBar(labelled: true, extra: large)
        keepScreenshot("root-bar-accessibility", of: app)
        XCTAssertEqual(spokenNames(app), today)
        assertBarShape(app, slots: Self.slots)

        let rtl = ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
        let mirrored = launchBar(labelled: true, extra: rtl)
        keepScreenshot("root-bar-rtl", of: mirrored)
        assertBarShape(mirrored, slots: Self.slots, mirroredAllowed: true)
    }

    // MARK: Helpers

    @MainActor
    private func launchBar(labelled: Bool, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN"]
            + (labelled ? ["-AtumScriptedLabelledBar"] : [])
            + extra
        app.launch()
        XCTAssertTrue(element(app, "home.list").waitForExistence(timeout: 15), "Home list did not appear")
        XCTAssertTrue(phoneTab(app, "chats").waitForExistence(timeout: 3), boundedHierarchy(app))
        return app
    }

    @MainActor
    private func spokenNames(_ app: XCUIApplication, slots: [String] = RootBarUITests.slots) -> [String] {
        slots.map { slot in
            let tab = phoneTab(app, slot)
            XCTAssertTrue(tab.waitForExistence(timeout: 3), "phone.tab.\(slot) missing")
            return tab.label
        }
    }

    /// Every slot resolves by its unchanged identifier, is a 44 pt target and
    /// sits in today's order (mirrored under right-to-left), with the hero in
    /// the centre of five.
    @MainActor
    private func assertBarShape(_ app: XCUIApplication, slots: [String], heroCentred: Bool = true,
                                mirroredAllowed: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let tabs = slots.map { phoneTab(app, $0) }
        for (slot, tab) in zip(slots, tabs) {
            XCTAssertTrue(tab.waitForExistence(timeout: 3), "phone.tab.\(slot) stopped resolving", file: file, line: line)
            XCTAssertTrue(tab.isHittable, "phone.tab.\(slot) is not hittable", file: file, line: line)
            XCTAssertGreaterThanOrEqual(tab.frame.width, 44, "phone.tab.\(slot) narrower than 44 pt", file: file, line: line)
            XCTAssertGreaterThanOrEqual(tab.frame.height, 44, "phone.tab.\(slot) shorter than 44 pt", file: file, line: line)
        }
        let centres = tabs.map(\.frame.midX)
        let ordered = centres == centres.sorted() || (mirroredAllowed && centres == centres.sorted(by: >))
        XCTAssertTrue(ordered, "slot order changed: \(zip(slots, centres).map { "\($0) \($1)" })", file: file, line: line)
        if heroCentred, let hero = slots.firstIndex(of: "voiceCapture"), let first = centres.first, let last = centres.last {
            XCTAssertEqual(centres[hero], (first + last) / 2, accuracy: 12, "the hero left the centre",
                           file: file, line: line)
        }
    }

    @MainActor
    private func phoneTab(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.buttons.matching(identifier: "phone.tab." + identifier).firstMatch
    }

    @MainActor
    private func voiceCaptures() -> [String] {
        probeLines("home-actions.txt").map(\.text).filter { $0.hasPrefix("voiceCapture ") }
    }
}
