import AtumChat
import XCTest

/// Model first paint and catalog coverage, using synthetic scripted data.
///
/// - The picker opens short: each provider's current and top models, the rest
///   behind "Show all models" (`-AtumScriptedSubscriptions many`). The relay's
///   long-context alias (`gpt-6.1-900k`) is never listed.
/// - Atum's models read by their plain names and the Sonnet announcement is disabled.
/// - A slow offer keeps the last resolved face visible, or a globe on cold open.
///
/// `ATUM_PICKER_AX=1` runs at an accessibility text size; `ATUM_CAPTURE_TAG`
/// names the captures. Light or dark comes from the simulator.
final class PhoneModelPickerShortlistUITests: TranscriptUITestCase {
    private var tag: String {
        let environment = ProcessInfo.processInfo.environment
        let appearance = XCUIDevice.shared.appearance == .dark ? "dark" : "light"
        let size = environment["ATUM_PICKER_AX"] == "1" ? "-ax" : ""
        return (environment["ATUM_CAPTURE_TAG"] ?? "w4af") + "-\(appearance)\(size)"
    }

    @MainActor
    func testThePickerOpensShortAndShowAllListsTheRest() {
        let app = launch(["-AtumScriptedSubscriptions", "many"])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("GPT-6.1") }, "chip: \(chip.label)")
        chip.tap()

        XCTAssertTrue(element(app, "phone.model.row.nguyet-thuc").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["GPT-6 Luna"].firstMatch.exists, "Atum's default reads by its plain name")
        XCTAssertFalse(element(app, "phone.model.row.gpt-6.1-900k").exists, "a size alias is never a model")
        // ChatGPT: the saved model first, then the catalog's top models.
        XCTAssertTrue(element(app, "phone.model.row.gpt-6.1").exists)
        XCTAssertFalse(element(app, "phone.model.row.gpt-5.6-codex").exists, "held back by the short list")
        let announcement = reveal(app, "phone.model.row.announced-sonnet-5.5")
        XCTAssertTrue(announcement.label.contains("Sonnet 5.5"))
        XCTAssertFalse(announcement.isEnabled)
        let showAll = reveal(app, "phone.model.show-all")
        XCTAssertEqual(showAll.label, "Hiện tất cả mô hình")
        keepScreenshot("picker-short-\(tag)", of: app)

        showAll.tap()
        // The extra rows push the disclosure below the lazy list's viewport.
        let showFewer = reveal(app, "phone.model.show-all")
        XCTAssertTrue(waitFor(5) { showFewer.exists && showFewer.label == "Ẩn bớt mô hình" })
        XCTAssertTrue(reveal(app, "phone.model.row.gpt-5.6-codex", swipeUp: false).exists)
        XCTAssertFalse(element(app, "phone.model.row.gpt-6.1-900k").exists)
        keepScreenshot("picker-all-\(tag)", of: app)
    }

    @MainActor
    func testTheChipNamesNoModelWhileTheOfferIsInFlight() {
        let app = launch(["-AtumScriptedPickerReads", "slow-offer"])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertEqual(chip.label, "Mô hình", "the globe has the picker’s accessibility label")
        XCTAssertFalse(app.staticTexts["Mô hình"].exists, "a cold open has no visible model placeholder text")
        XCTAssertFalse(app.staticTexts["Đang tải mô hình…"].exists)
        assertHeaderAndChipUsePlainNames(app, chip: chip)
        keepScreenshot("chip-loading-\(tag)", of: app)
        XCTAssertTrue(waitFor(30) { chip.label == "GPT-6 Luna" }, "chip: \(chip.label)")
        keepScreenshot("chip-loaded-\(tag)", of: app)
    }

    @MainActor
    func testFirstFrameOnReopeningUsesTheLastChoiceThenRefreshes() {
        let scope = ["-AtumScriptedModelMemory", probeFolder.lastPathComponent, "-AtumScriptedSubscriptions", "overlap"]
        let first = launch(scope + ["-AtumScriptedWork", "codex:gpt-6.1"])
        let firstChip = element(first, AccessibilityID.composerModel)
        XCTAssertTrue(waitFor(15) { firstChip.exists && firstChip.label == "GPT-6.1" })
        first.terminate()

        let reopened = launch(scope + ["-AtumScriptedWork", "codex:gpt-6-sol", "-AtumScriptedPickerReads", "slow-offer"])
        let chip = element(reopened, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertEqual(chip.label, "GPT-6.1", "the first observable frame uses the persisted model")
        assertHeaderAndChipUsePlainNames(reopened, chip: chip)
        XCTAssertTrue(waitFor(30) { chip.label == "GPT-6 Sol" }, "chip: \(chip.label)")
        assertHeaderAndChipUsePlainNames(reopened, chip: chip)
    }

    @MainActor
    func testChatGPTWorkAndRelayProjectOneListEvenWithASavedSizeAlias() {
        let app = launch(["-AtumScriptedSubscriptions", "overlap", "-AtumScriptedWork", "codex:gpt-6.1-900k"])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(waitFor(15) { chip.exists && chip.label == "GPT-6.1" })
        chip.tap()

        let workRow = "phone.model.work.openai-codex.model.gpt-6.1"
        let allRow = "phone.model.work.openai-codex.model.gpt-5.6-codex"
        XCTAssertTrue(reveal(app, workRow).exists)
        XCTAssertFalse(element(app, allRow).exists)
        assertOnlyWorkChatGPT(app)
        reveal(app, "phone.model.show-all").tap()
        XCTAssertTrue(reveal(app, allRow).exists)
        assertOnlyWorkChatGPT(app)
    }

    @MainActor
    private func assertHeaderAndChipUsePlainNames(_ app: XCUIApplication, chip: XCUIElement) {
        let header = element(app, "chat.title")
        XCTAssertTrue(header.exists)
        for label in [header.label, header.value as? String ?? "", chip.label] {
            XCTAssertNotEqual(label, "Model")
            XCTAssertFalse(label.localizedCaseInsensitiveContains("Nguyệt Thực"))
            XCTAssertFalse(label.localizedCaseInsensitiveContains("Nguyet Thuc"))
        }
    }

    @MainActor
    private func assertOnlyWorkChatGPT(_ app: XCUIApplication) {
        XCTAssertFalse(element(app, "phone.model.row.gpt-6.1").exists, "no duplicate relay row")
        XCTAssertFalse(element(app, "phone.model.row.gpt-6.1-900k").exists)
        XCTAssertFalse(element(app, "phone.model.work.openai-codex.model.gpt-6.1-900k").exists)
    }

    // MARK: Helpers

    @MainActor
    private func launch(_ extra: [String]) -> XCUIApplication {
        let size = ProcessInfo.processInfo.environment["ATUM_PICKER_AX"] == "1"
            ? "UICTContentSizeCategoryAccessibilityXL" : "UICTContentSizeCategoryL"
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .chatEmpty)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN", "-UIPreferredContentSizeCategoryName", size]
            + extra + probeArguments
        app.launch()
        return app
    }

    /// The sheet opens at the medium detent and the list is lazy: scroll until
    /// `identifier` is on screen and clear of the search bar at the foot.
    @MainActor
    @discardableResult
    private func reveal(_ app: XCUIApplication, _ identifier: String, swipeUp: Bool = true) -> XCUIElement {
        let target = element(app, identifier)
        let barTop = app.frame.maxY * 0.86
        var scrolls = 0
        while !target.waitForExistence(timeout: 1) || !target.isHittable || target.frame.maxY > barTop,
              scrolls < 12 {
            let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            (swipeUp ? lower : upper).press(forDuration: 0.05, thenDragTo: swipeUp ? upper : lower)
            scrolls += 1
        }
        XCTAssertTrue(target.exists, "missing \(identifier)")
        return target
    }
}
