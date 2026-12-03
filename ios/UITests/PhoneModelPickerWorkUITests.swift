import AtumChat
import XCTest

/// W4-Y2: the assistant's Work (Mac plan) model on the phone, as desktop #143
/// shows it. Synthetic scripted data only (`-AtumScriptedSubscriptions ready`,
/// `-AtumScriptedConnections work`, `-AtumScriptedWork claude:claude-opus-5-5`).
///
/// - The composer chip and the card's Model row name the saved Work model
///   ("Claude Opus 5.5"), never Atum's line-up name.
/// - The picker lists the plan's Work models as real picks: the saved one is
///   checked and Current, and no cloud row is Current while it answers.
/// - Opening the chip, the card or the picker writes nothing. A Work pick
///   writes only the Work selection; a cloud row is written only when the
///   owner taps it, and that is what clears the Work choice.
///
/// `ATUM_PICKER_AX=1` runs at an accessibility text size; `ATUM_CAPTURE_TAG`
/// names the captures. Light or dark comes from the simulator.
final class PhoneModelPickerWorkUITests: TranscriptUITestCase {
    private let opus = "phone.model.work.claude-plan.model.claude-opus-5-5"
    private let sonnet = "phone.model.work.claude-plan.model.claude-sonnet-5-5"

    private var tag: String {
        let environment = ProcessInfo.processInfo.environment
        let appearance = XCUIDevice.shared.appearance == .dark ? "dark" : "light"
        let size = environment["ATUM_PICKER_AX"] == "1" ? "-ax" : ""
        return (environment["ATUM_CAPTURE_TAG"] ?? "w4y2") + "-\(appearance)\(size)"
    }

    @MainActor
    func testChipAndPickerNameTheWorkModelAndAPickWritesOnlyWork() {
        let app = launchPicker()
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Opus 5.5") }, "chip: \(chip.label)")
        XCTAssertFalse(chip.label.contains("GPT-6 Luna"), "never the cloud default: \(chip.label)")
        keepScreenshot("chip-\(tag)", of: app)

        chip.tap()
        let saved = reveal(app, opus)
        XCTAssertTrue(saved.isSelected, "the saved Work model must be checked")
        XCTAssertEqual(saved.value as? String, "Đang dùng")
        XCTAssertTrue(element(app, "phone.model.section.claude-plan").exists, "the plan's provider section")
        let atum = element(app, "phone.model.row.nguyet-thuc")
        if atum.exists {
            XCTAssertFalse(atum.isSelected, "no cloud row is Current while a Work model answers")
            XCTAssertEqual(atum.value as? String ?? "", "")
        }
        XCTAssertTrue(writes().isEmpty, "opening the chip and picker wrote: \(writes())")
        keepScreenshot("picker-work-\(tag)", of: app)

        // T3: a tap stages the model; nothing is written until Save.
        reveal(app, sonnet).tap()
        XCTAssertTrue(waitFor(3) { self.element(app, self.sonnet).isSelected })
        XCTAssertTrue(writes().isEmpty, "staging a model wrote: \(writes())")
        keepScreenshot("picker-work-staged-\(tag)", of: app)
        element(app, "phone.model.confirm").tap()
        XCTAssertTrue(waitFor(10) { self.writes().last == "work claude claude-sonnet-5-5 5" },
                      "the Work pick did not reach the scripted write: \(writes())")
        XCTAssertFalse(writes().contains { $0.hasPrefix("saved ") }, "a Work pick wrote a cloud choice")
        // A landed Save closes the sheet, as T3's does.
        XCTAssertTrue(waitFor(10) { !self.element(app, self.sonnet).exists }, "the sheet stayed open")
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Sonnet 5.5") }, "chip: \(chip.label)")
        keepScreenshot("chip-picked-\(tag)", of: app)
    }

    @MainActor
    func testAnExplicitCloudPickIsTheOnlyWriteThatClearsWork() {
        let app = launchPicker()
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Opus 5.5") }, "chip: \(chip.label)")
        chip.tap()
        let hard = reveal(app, "phone.model.row.nhat-thuc")
        XCTAssertTrue(writes().isEmpty, "opening the picker wrote: \(writes())")
        hard.tap()
        XCTAssertTrue(writes().isEmpty, "staging a model wrote: \(writes())")
        element(app, "phone.model.confirm").tap()
        XCTAssertTrue(waitFor(10) { self.writes().contains { $0.hasPrefix("destination cloud nhat-thuc") } },
                      "the owner's cloud pick was not written: \(writes())")
        XCTAssertTrue(waitFor(10) { self.writes().contains { $0.hasPrefix("work cleared") } })
        XCTAssertTrue(waitFor(10) { !chip.label.hasPrefix("Claude Opus 5.5") }, "chip: \(chip.label)")
        // Reopened, the cleared Work model no longer reads as Current.
        chip.tap()
        let cleared = reveal(app, opus)
        XCTAssertTrue(waitFor(10) { cleared.exists && !cleared.isSelected },
                      "the cleared Work model still reads as Current")
    }

    @MainActor
    func testCardModelRowNamesTheWorkModelWithoutWriting() {
        let app = launchPicker()
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        let model = app.buttons.matching(identifier: "assistant.card.model").firstMatch
        if !model.waitForExistence(timeout: 8) { app.swipeUp() }
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(10) { model.label.contains("Claude Opus 5.5") }, "card: \(model.label)")
        XCTAssertFalse(model.label.contains("GPT-6 Luna"), "never the cloud default: \(model.label)")
        keepScreenshot("card-\(tag)", of: app)
        model.tap()
        let saved = reveal(app, opus)
        XCTAssertTrue(saved.isSelected)
        XCTAssertTrue(writes().isEmpty, "opening the card and its picker wrote: \(writes())")
        keepScreenshot("card-picker-\(tag)", of: app)
    }

    /// Mac choice (work-route/1.5, design mac-choice-1203 §1.3): with two
    /// ranked Macs the sheet shows "Runs on" with Automatic checked and "Now:
    /// Mac mini" under it, the asleep MacBook Pro marked but selectable; a tap
    /// writes that Mac at once, reopening shows it checked, Automatic writes
    /// null. With one Mac there is no section.
    @MainActor
    func testRunsOnShowsWithTwoMacsAndRoundTripsTheChoice() {
        let app = launchPicker(macs: "two")
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        chip.tap()
        let automatic = reveal(app, "phone.model.runsOn.automatic")
        XCTAssertTrue(automatic.isSelected, "Automatic is the default")
        XCTAssertTrue(automatic.label.contains("Mac mini"), "Now: names the awake Mac: \(automatic.label)")
        let laptop = reveal(app, "phone.model.runsOn.mac.00000000-0000-4000-8000-0000000000d2")
        XCTAssertTrue(laptop.isEnabled, "an asleep Mac stays selectable")
        XCTAssertFalse(laptop.isSelected)
        XCTAssertTrue(element(app, "phone.model.runsOn.mac.00000000-0000-4000-8000-0000000000d1").exists)
        XCTAssertTrue(writes().isEmpty, "opening the sheet wrote: \(writes())")
        keepScreenshot("runs-on-\(tag)", of: app)

        laptop.tap()
        XCTAssertTrue(waitFor(10) { self.writes().last == "mac 00000000-0000-4000-8000-0000000000d2 5" },
                      "the Mac choice did not reach the scripted write: \(writes())")
        XCTAssertTrue(waitFor(5) { laptop.isSelected }, "the chosen Mac is checked")
        XCTAssertFalse(automatic.isSelected)
        keepScreenshot("runs-on-chosen-\(tag)", of: app)

        // Reopen: the saved choice comes back from the read.
        element(app, "phone.model.confirm").tap() // Done: nothing staged, so it closes
        XCTAssertTrue(waitFor(10) { !laptop.exists }, "the sheet stayed open")
        chip.tap()
        XCTAssertTrue(waitFor(10) {
            self.reveal(app, "phone.model.runsOn.mac.00000000-0000-4000-8000-0000000000d2").isSelected
        }, "the chosen Mac must be checked after reopening")

        reveal(app, "phone.model.runsOn.automatic").tap()
        XCTAssertTrue(waitFor(10) { self.writes().last == "mac automatic 6" }, "Automatic: \(writes())")
    }

    @MainActor
    func testRunsOnIsHiddenWithOneMac() {
        let app = launchPicker(macs: "one")
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        chip.tap()
        XCTAssertTrue(reveal(app, opus).exists)
        XCTAssertFalse(element(app, "phone.model.runsOn.automatic").waitForExistence(timeout: 3),
                       "one Mac is no choice, so no section")
        keepScreenshot("runs-on-one-mac-\(tag)", of: app)
    }

    /// W4-UI-A plan cues (desktop `bf9d4732`): each Work row names its Macs
    /// for VoiceOver, and a model whose Macs are all off says "Your Macs are
    /// off" and cannot be staged. Synthetic Macs (`macs-mixed`): the MacBook
    /// Air is on and lists Sonnet; the Mac mini is off and alone lists Opus.
    @MainActor
    func testWorkRowsNameTheirMacsAndAModelWithEveryMacOffWaits() {
        let app = launchPicker(language: "en", saved: "none", pickerReads: "macs-mixed")
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        chip.tap()
        let sonnetRow = reveal(app, sonnet)
        XCTAssertTrue(waitFor(10) { sonnetRow.label.contains("MacBook Air is on") }, "sonnet: \(sonnetRow.label)")
        XCTAssertTrue(sonnetRow.isEnabled)
        let opusRow = reveal(app, opus)
        XCTAssertTrue(waitFor(10) { opusRow.label.contains("Your Macs are off") }, "opus: \(opusRow.label)")
        XCTAssertTrue(opusRow.label.contains("Mac mini is off"), "opus: \(opusRow.label)")
        XCTAssertFalse(opusRow.isEnabled, "a model whose Macs are all off cannot be chosen")
        keepScreenshot("picker-work-macs-\(tag)", of: app)
        XCTAssertTrue(writes().isEmpty, "opening the picker wrote: \(writes())")
    }

    // MARK: Helpers

    /// Not named `launch`: with every parameter defaulted, `launch()` is
    /// ambiguous with `AtumUITestCase.launch(_ scenario: = nil)`, and Swift
    /// picked the base one (no scenario, no scripted work) once W4-UI-A gave
    /// this helper defaults, so three tests ran the live app (r19 hosted).
    @MainActor
    private func launchPicker(language: String = "vi", saved: String = "claude:claude-opus-5-5",
                              pickerReads: String? = nil, macs: String? = nil) -> XCUIApplication {
        let size = ProcessInfo.processInfo.environment["ATUM_PICKER_AX"] == "1"
            ? "UICTContentSizeCategoryAccessibilityXL" : "UICTContentSizeCategoryL"
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .chatEmpty)
            + ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-UIPreferredContentSizeCategoryName", size]
            + ["-AtumScriptedSubscriptions", "ready", "-AtumScriptedConnections", "work",
               "-AtumScriptedWork", saved]
            + (pickerReads.map { ["-AtumScriptedPickerReads", $0] } ?? [])
            + (macs.map { ["-AtumScriptedMacs", $0] } ?? [])
            + probeArguments
        app.launch()
        return app
    }

    /// Every write the scripted host saw, cloud ("saved …") and Work ("work …").
    @MainActor
    private func writes() -> [String] { probeLines("model-choice.txt").map(\.text) }

    /// The sheet opens at the medium detent and the list is lazy: scroll until
    /// `identifier` is on screen and clear of the search bar at the foot.
    @MainActor
    @discardableResult
    private func reveal(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        let target = element(app, identifier)
        let barTop = app.frame.maxY * 0.86
        var scrolls = 0
        while !target.waitForExistence(timeout: 1) || !target.isHittable || target.frame.maxY > barTop,
              scrolls < 12 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
            scrolls += 1
        }
        XCTAssertTrue(target.exists, "missing \(identifier)")
        return target
    }
}
