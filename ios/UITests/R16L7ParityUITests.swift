import AtumChat
import XCTest

/// R16 L7: the remaining desktop #190 parity rows (parity-190 rows 26, 27 and
/// the Work launch hold), checked as rendered. Scripted synthetic data only.
///
/// - Send: the round ink Send is always drawn, disabled at idle, and does not
///   move or resize when a draft enables it; the mic stays the quiet control
///   beside it. (R17 VN2 adds the voice-note control beside Send; see
///   `VoiceNoteUITests` and `docs/ports/r17-voice-note-ui.md`.)
/// - Rail-foot circles: the account face, the roster funnel and the plus are
///   one circle size; the open face wears desktop's soft ring.
/// - Work startup hold: a Work assistant's chip pulses, unnamed and without a
///   warning, until its first plan read lands, then names the Work model.
final class R16L7ParityUITests: TranscriptUITestCase {
    @MainActor
    private func launch(_ scenario: ScriptedScenario, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: scenario)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments + extra
        app.launch()
        return app
    }

    // MARK: Row 26: Send arrow

    @MainActor
    func testIdleSendIsDrawnDisabledAndKeepsItsFrameWhenADraftEnablesIt() {
        let app = launch(.chatEmpty)
        let send = element(app, AccessibilityID.composerSend)
        let mic = element(app, AccessibilityID.composerMic)
        XCTAssertTrue(send.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(mic.exists, "the mic is the secondary control beside Send")
        XCTAssertFalse(send.isEnabled, "idle Send is drawn, disabled")
        XCTAssertEqual(send.frame.width, send.frame.height, accuracy: 0.5, "Send is a circle")
        XCTAssertEqual(mic.frame.midY, send.frame.midY, accuracy: Self.framePoints, "one controls row")
        let idle = send.frame
        keepScreenshot("r16-l7-send-idle", of: app)

        let field = element(app, AccessibilityID.composerField)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15), "the keyboard did not open")
        field.typeText("xin chào")
        XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 5), "Send enables with a draft")
        XCTAssertEqual(send.frame.width, idle.width, accuracy: 0.5, "Send does not resize when it enables")
        XCTAssertEqual(send.frame.maxX, idle.maxX, accuracy: 0.5, "Send does not move when it enables")
        keepScreenshot("r16-l7-send-live", of: app)
    }

    // MARK: Row 27: rail-foot circles

    @MainActor
    func testAccountFaceSharesTheControlCircleAndRingsWhileOpen() {
        // Something waits, so the face opens its list (desktop's account menu).
        let app = launch(.homeRoster, extra: ["-AtumScriptedSignInAgain"])
        let face = app.buttons.matching(identifier: "home.account").firstMatch
        let funnel = app.buttons.matching(identifier: "home.filter").firstMatch
        let plus = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(face.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(plus.exists, boundedHierarchy(app))
        XCTAssertEqual(face.frame.width, plus.frame.width, accuracy: 1, "face and plus: one circle size")
        XCTAssertEqual(face.frame.height, plus.frame.height, accuracy: 1)
        if funnel.exists {
            XCTAssertEqual(funnel.frame.width, plus.frame.width, accuracy: 1, "funnel and plus: one circle size")
        }
        XCTAssertFalse(face.isSelected, "a closed face has no ring")
        let closed = face.frame
        keepScreenshot("r16-l7-face-closed", of: app)

        face.tap()
        let settingsRow = app.buttons.matching(identifier: "home.account.settings").firstMatch
        XCTAssertTrue(settingsRow.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(waitFor(3) { self.probeLines("home-actions.txt").contains { $0.text == "account.face ring=true" } },
                      "the open face did not ring: \(probeLines("home-actions.txt").map(\.text))")
        keepScreenshot("r16-l7-face-open", of: app)

        // Settings from the list keeps the face open-ringed while it shows.
        settingsRow.tap()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 3), boundedHierarchy(app))
        app.buttons.matching(identifier: "account.close").firstMatch.tap()
        XCTAssertTrue(waitFor(3) { !self.element(app, "account.screen").exists })
        XCTAssertTrue(waitFor(3) { self.probeLines("home-actions.txt").last?.text == "account.face ring=false" },
                      "the ring stayed after Settings closed: \(probeLines("home-actions.txt").map(\.text))")
        XCTAssertFalse(face.isSelected)
        XCTAssertEqual(face.frame.width, closed.width, accuracy: 0.5, "the ring never resizes the face")
    }

    // MARK: Work startup hold

    @MainActor
    func testWorkChipHoldsUnnamedUntilTheFirstPlanReadLands() {
        let app = launch(.chatEmpty, extra: [
            "-AtumScriptedSubscriptions", "ready", "-AtumScriptedConnections", "work",
            "-AtumScriptedWork", "claude:claude-opus-5-5", "-AtumScriptedPickerReads", "slow-work",
        ])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(waitFor(3) { self.probeLines("model-chip.txt").contains { $0.text == "chip.startup held" } },
                      "the Work chip never held: \(probeLines("model-chip.txt").map(\.text))")
        // Held: no model name and no warning, only the picker's own name
        // (checked only while the probe has not yet seen the release).
        let label = chip.label
        if !probeLines("model-chip.txt").contains(where: { $0.text == "chip.startup released" }) {
            XCTAssertEqual(label, "Mô hình", "held chip guessed a name: \(label)")
        }
        let send = element(app, AccessibilityID.composerSend)
        XCTAssertTrue(send.exists, "the composer is live during the hold")
        keepScreenshot("r16-l7-work-chip-held", of: app)

        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Opus 5.5") }, "chip: \(chip.label)")
        XCTAssertTrue(probeLines("model-chip.txt").contains { $0.text == "chip.startup released" })
        XCTAssertFalse(chip.label.contains("GPT-6 Luna"), "never the cloud default: \(chip.label)")
        keepScreenshot("r16-l7-work-chip-named", of: app)
    }
}
