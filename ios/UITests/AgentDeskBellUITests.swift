import AtumChat
import XCTest

/// W4-E3: the agent's desk in its chat's side panel (desktop #51) and Home's
/// notification bell (desktop #48), in English and Vietnamese, light and dark.
/// Scripted only: `chat.agent-desk` fakes the Shell's host routes with their
/// exact JSON; `-AtumScriptedSignInAgain` raises the bell's "Sign in again".
final class AgentDeskBellUITests: TranscriptUITestCase {
    private struct Words {
        let working: String
        let bell: String
        let needsYou: String
        let signIn: String
        let nothing: String
    }

    private let words: [String: Words] = [
        "en": Words(working: "Working", bell: "Notifications", needsYou: "Needs you:",
                    signIn: "Sign in again", nothing: "Nothing needs you right now"),
        "vi": Words(working: "Đang làm", bell: "Thông báo", needsYou: "Cần bạn:",
                    signIn: "Đăng nhập lại", nothing: "Hiện không có gì cần bạn"),
    ]

    @MainActor
    private func launch(_ scenario: ScriptedScenario, language: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: scenario.rawValue)
            + ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments + extra
        app.launch()
        return app
    }

    @MainActor
    func testDeskAndBellInEnglishLight() throws {
        try checkDeskAndBell(language: "en", appearance: .light)
    }

    @MainActor
    func testDeskAndBellInEnglishDark() throws {
        try checkDeskAndBell(language: "en", appearance: .dark)
    }

    @MainActor
    func testDeskAndBellInVietnameseLight() throws {
        try checkDeskAndBell(language: "vi", appearance: .light)
    }

    @MainActor
    func testDeskAndBellInVietnameseDark() throws {
        try checkDeskAndBell(language: "vi", appearance: .dark)
    }

    /// One test per language and appearance: each launches the app four times,
    /// and all sixteen launches in one test outran XCTest's per-test limit.
    @MainActor
    private func checkDeskAndBell(language: String, appearance: XCUIDevice.Appearance) throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone sheet")
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        XCUIDevice.shared.appearance = appearance
        let tag = "\(language)-\(appearance == .dark ? "dark" : "light")"
        try checkDesk(language: language, tag: tag)
        try checkSave(tag: tag)
        try checkBell(language: language, tag: tag)
    }

    @MainActor
    private func checkDesk(language: String, tag: String) throws {
        let expected = try XCTUnwrap(words[language])
        let app = launch(.chatAgentDesk, language: language)
        XCTAssertTrue(element(app, "chat.more").waitForExistence(timeout: 15), boundedHierarchy(app))
        element(app, "chat.more").tap()
        // The panel opens on the agent's own page, at medium, with Now, Files and Controls.
        XCTAssertTrue(element(app, "desk.page").waitForExistence(timeout: 5), boundedHierarchy(app))
        let head = element(app, "desk.now.head")
        XCTAssertTrue(head.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(head.label.hasPrefix(expected.working), head.label)
        XCTAssertTrue(element(app, "desk.now.steps").exists, "no checklist")
        XCTAssertTrue(element(app, "desk.files.sent").exists, "no sent files")
        keepScreenshot("w4-e3-desk-\(tag)", of: app)

        // Large: its folder opens in place, Back returns; More shows the routines.
        // Swipe on the panel itself: it grows to large (a swipe on the app can land on the chat).
        // The desk is a list, which builds a group once it is on screen: the
        // agent's own files can sit under the medium fold.
        element(app, "desk.page").swipeUp()
        XCTAssertTrue(element(app, "desk.page").waitForExistence(timeout: 3), "the panel closed: \(boundedHierarchy(app))")
        XCTAssertTrue(element(app, "desk.files.own").waitForExistence(timeout: 3), "no own files")
        let folder = element(app, "desk.own.folder.reports")
        // On a loaded hosted simulator the lazy list can still be growing, or
        // the folder row can sit under the fold, after 3 s (CI run 46856104402,
        // shard 1, vi-light): wait longer, then scroll to it as a person does.
        XCTAssertTrue(folder.waitForExistence(timeout: 10)
                      || revealByScrolling(folder, in: element(app, "desk.page")), boundedHierarchy(app))
        folder.tap()
        XCTAssertTrue(element(app, "desk.own.file.q3-summary.md").waitForExistence(timeout: 3), boundedHierarchy(app))
        element(app, "desk.own.back").tap()
        XCTAssertTrue(element(app, "desk.own.file.notes.md").waitForExistence(timeout: 3))

        let pause = app.switches["desk.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertEqual(pause.value as? String, "0", "one routine is live: not paused")
        element(app, "desk.more").tap()
        let brief = app.switches["desk.routine.job-brief"]
        // More opens the routines under the controls, past the fold.
        XCTAssertTrue(revealByScrolling(brief, in: element(app, "desk.page")), boundedHierarchy(app))
        XCTAssertEqual(brief.value as? String, "1")
        XCTAssertEqual(app.switches["desk.routine.job-review"].value as? String, "0")
        keepScreenshot("w4-e3-desk-controls-\(tag)", of: app)

        // The labelled switch can cover the whole list row. Tap the native
        // switch inside it and keep it clear of the sheet's edges.
        let knob = pause.switches.firstMatch
        guard revealByScrolling(knob, in: element(app, "desk.page"), up: nil, verticalInset: 44) else {
            XCTFail("Pause switch did not come into the sheet's tap area: \(boundedHierarchy(app))")
            return
        }
        // The reveal can end on a swipe that is still decelerating; a tap on a
        // moving scroll view only stops it. Wait for the knob to come to rest.
        var knobFrame = CGRect.null
        XCTAssertTrue(waitFor(5) {
            let frame = knob.frame
            defer { knobFrame = frame }
            return knob.isHittable && frame == knobFrame
        }, "Pause switch never came to rest on screen: \(boundedHierarchy(app))")
        let probeCount = probeLines("agent-desk.txt").count
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !waitFor(3, { (pause.value as? String) == "1" }) {
            // On a loaded hosted simulator a settling sheet can absorb the
            // first coordinate tap; retry directly on the switch once.
            knob.tap()
        }
        XCTAssertTrue(waitFor(3) { (pause.value as? String) == "1" }, "Pause did not move: \(boundedHierarchy(app))")
        XCTAssertTrue(waitFor(3) { (brief.value as? String) == "0" }, "the routine did not pause with it")
        XCTAssertTrue(waitFor(3) {
            self.probeLines("agent-desk.txt").dropFirst(probeCount).contains { $0.text == "control pause" }
        }, "Pause did not reach the host")

        // All settings is the agent's card, one Back away. With two sent files it
        // sits below the fold: scroll to it as a person does and tap it once the
        // page is at rest. XCTest's own scroll-to-visible taps mid-scroll, and a
        // tap on a moving scroll view only stops it.
        let allSettings = element(app, "desk.allSettings")
        element(app, "desk.page").swipeUp()
        var lastFrame = CGRect.null
        XCTAssertTrue(waitFor(5) {
            let frame = allSettings.frame
            defer { lastFrame = frame }
            return allSettings.isHittable && frame == lastFrame
        }, "All settings never came to rest on screen: \(boundedHierarchy(app))")
        allSettings.tap()
        XCTAssertTrue(waitFor(3) { !self.element(app, "desk.page").exists }, "All settings stayed on the desk")
        XCTAssertTrue(element(app, "info.sheet").exists)
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }

    /// Save: a download that fails says so in an alert; one that works opens
    /// the system's export sheet for that file.
    @MainActor
    private func checkSave(tag: String) throws {
        // The probe folder is this test's: count only what this launch adds.
        let pickers = { self.probeLines("agent-desk.txt").filter { $0.text.hasPrefix("save picker ") && $0.text.hasSuffix("ke-hoach-q4.pdf") }.count }
        let opened = pickers()
        let app = launch(.chatAgentDesk, language: tag.hasPrefix("vi") ? "vi" : "en")
        XCTAssertTrue(element(app, "chat.more").waitForExistence(timeout: 15), boundedHierarchy(app))
        element(app, "chat.more").tap()
        XCTAssertTrue(element(app, "desk.page").waitForExistence(timeout: 5), boundedHierarchy(app))
        element(app, "desk.page").swipeUp()
        let broken = app.buttons["desk.file.save.chat.agent-desk.file.8"]
        XCTAssertTrue(broken.waitForExistence(timeout: 3), boundedHierarchy(app))
        broken.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "a failed Save said nothing: \(boundedHierarchy(app))")
        keepScreenshot("w4-e3-desk-save-failed-\(tag)", of: app)
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(waitFor(3) { !alert.exists }, "the alert stayed")
        XCTAssertTrue(waitFor(3) { broken.isEnabled }, "Save stayed disabled after the failure")
        XCTAssertEqual(pickers(), opened, "a failed download opened the export sheet")

        app.buttons["desk.file.save.chat.agent-desk.file"].tap()
        XCTAssertTrue(waitFor(8) { pickers() == opened + 1 }, "the export sheet never opened")
        keepScreenshot("w4-e3-desk-save-picker-\(tag)", of: app)
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }

    /// P6 (owner decision 6): the bell lives in the account face, as on
    /// desktop's rail account. The face wears the dot and says what waits;
    /// its list acts and ends with Settings. With nothing waiting the face
    /// opens Settings.
    @MainActor
    private func checkBell(language: String, tag: String) throws {
        let expected = try XCTUnwrap(words[language])
        let settings = language == "vi" ? "Cài đặt" : "Settings"
        // Something needs the person: the badged face says it, its list acts.
        var app = launch(.homeRoster, language: language, extra: ["-AtumScriptedSignInAgain"])
        let face = app.buttons.matching(identifier: "home.account").firstMatch
        let plus = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(face.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertEqual(face.label, settings + ", " + expected.needsYou + " " + expected.signIn)
        XCTAssertEqual(face.value as? String, "1")
        XCTAssertTrue(element(app, "home.account.badge").exists, boundedHierarchy(app))
        XCTAssertFalse(app.buttons.matching(identifier: "home.bell").firstMatch.exists, "the bell is gone")
        XCTAssertLessThan(face.frame.maxX, plus.frame.minX + Self.framePoints, "face leading, plus trailing")
        keepScreenshot("w4-e3-bell-badge-\(tag)", of: app)
        face.tap()
        let item = app.buttons.matching(identifier: "home.account.attention.sign_in").firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), boundedHierarchy(app))
        // Desktop names the list "Notifications" to assistive tech only.
        XCTAssertEqual(element(app, "home.account.attention.list").label, expected.bell)
        XCTAssertFalse(app.staticTexts[expected.bell].exists, "no visible heading, as on desktop")
        XCTAssertTrue(app.buttons.matching(identifier: "home.account.settings").firstMatch.exists,
                      "Settings is the list's last row")
        keepScreenshot("w4-e3-bell-list-\(tag)", of: app)
        item.tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("home-actions.txt").contains { $0.text == "reauthenticate" } })
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))

        // Nothing needs the person: a quiet face that opens Settings.
        app = launch(.homeRoster, language: language)
        let quiet = app.buttons.matching(identifier: "home.account").firstMatch
        XCTAssertTrue(quiet.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertEqual(quiet.label, settings)
        XCTAssertFalse(element(app, "home.account.badge").exists)
        keepScreenshot("w4-e3-bell-empty-\(tag)", of: app)
        let before = probeLines("home-actions.txt").count
        quiet.tap()
        if !element(app, "account.screen").waitForExistence(timeout: 8) {
            // Only the open/close signals from this tap belong in the failure.
            let rings = probeLines("home-actions.txt").dropFirst(before).compactMap { line -> Bool? in
                switch line.text {
                case "account.face ring=true": return true
                case "account.face ring=false": return false
                default: return nil
                }
            }
            XCTFail("Settings missing after one tap. Face ring changes \(rings.prefix(4)). \(boundedHierarchy(app))")
        }
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    }
}
