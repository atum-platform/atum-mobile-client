import AtumChat
import XCTest

/// W4-AF (owner, 2026-11-29, TestFlight r13). Synthetic scripted data only.
///
/// - The picker opens short: each provider's current and top models, the rest
///   behind "Show all models" (`-AtumScriptedSubscriptions many`). The relay's
///   long-context alias (`gpt-6.1-900k`) is never listed.
/// - Atum's models read by their plain names and the Sonnet announcement is disabled.
/// - While the offer read is in flight (`-AtumScriptedPickerReads slow-offer`)
///   the chip says "Loading model…", never a default model name.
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
        XCTAssertEqual(chip.label, "Đang tải mô hình…", "the neutral loading word while reads are in flight")
        keepScreenshot("chip-loading-\(tag)", of: app)
        XCTAssertTrue(waitFor(30) { chip.label == "GPT-6 Luna" }, "chip: \(chip.label)")
        keepScreenshot("chip-loaded-\(tag)", of: app)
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
