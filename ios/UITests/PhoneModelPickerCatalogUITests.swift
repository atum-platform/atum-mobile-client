import AtumChat
import XCTest

/// Model first paint and catalog coverage, using synthetic scripted data.
///
/// - The picker is T3 Code's (r17): one section per provider with every model
///   listed, primary providers open, the rest folded with their count, and no
///   short list (`-AtumScriptedSubscriptions many`). The relay's long-context
///   alias (`gpt-6.1-900k`) is never listed.
/// - Atum's models read by their plain names. No coming-soon or unavailable
///   model is listed (SMALL1: the Sonnet announcement is gone for every account).
/// - A slow offer keeps the last resolved face visible, or a globe on cold open.
///
/// `ATUM_PICKER_AX=1` runs at an accessibility text size; `ATUM_CAPTURE_TAG`
/// names the captures. Light or dark comes from the simulator.
final class PhoneModelPickerCatalogUITests: TranscriptUITestCase {
    private var tag: String {
        let environment = ProcessInfo.processInfo.environment
        let appearance = XCUIDevice.shared.appearance == .dark ? "dark" : "light"
        let size = environment["ATUM_PICKER_AX"] == "1" ? "-ax" : ""
        return (environment["ATUM_CAPTURE_TAG"] ?? "r17") + "-\(appearance)\(size)"
    }

    /// HDR2: the model picker sheet keeps the soft top scroll edge.
    @MainActor
    func testThePickerKeepsTheSoftTopEdge() {
        let app = launch(["-AtumScriptedSubscriptions", "many", "-AtumUITestScrollEdgeProbe"])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        chip.tap()
        XCTAssertTrue(element(app, "phone.model.row.nguyet-thuc").waitForExistence(timeout: 10))
        assertSoftTopEdges("model-picker", in: app, probe: probeFolder, requiresScrollView: true)
    }

    @MainActor
    func testThePickerListsEveryModelUnderItsProviderAndStagesAPickUntilSave() {
        let app = launch(["-AtumScriptedSubscriptions", "many"])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("GPT-6.1") }, "chip: \(chip.label)")
        chip.tap()

        XCTAssertTrue(element(app, "phone.model.row.nguyet-thuc").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["GPT-6 Luna"].firstMatch.exists, "Atum's default reads by its plain name")
        XCTAssertTrue(element(app, "phone.model.section.atum").exists, "Atum's models are one provider section")
        XCTAssertFalse(element(app, "phone.model.row.gpt-6.1-900k").exists, "a size alias is never a model")
        XCTAssertFalse(element(app, "phone.model.show-all").exists, "T3 has no short list")
        // ChatGPT is a primary provider: every model, in the catalog's order.
        let savedID = "phone.model.row.gpt-6.1"
        XCTAssertTrue(reveal(app, savedID).isSelected, "the fixture saved the ChatGPT model")
        reveal(app, "phone.model.row.gpt-5.6-codex")
        let confirm = element(app, "phone.model.confirm")
        XCTAssertEqual(confirm.label, "Xong", "nothing staged: the check is Done")
        keepScreenshot("picker-\(tag)", of: app)
        assertNoComingSoonRows(app)

        // A tap stages the model: the check moves to it and the bar's check is Save.
        let hard = reveal(app, "phone.model.row.nhat-thuc", swipeUp: false)
        hard.tap()
        XCTAssertTrue(waitFor(5) { hard.isSelected }, boundedHierarchy(app))
        XCTAssertTrue(waitFor(3) { confirm.label == "Lưu" }, "staged: the check is Save")
        XCTAssertNotEqual(hard.value as? String, "Đang dùng", "the staged model isn't current")
        XCTAssertTrue(probeLines("model-choice.txt").isEmpty, "staging wrote the model before Save")
        keepScreenshot("picker-staged-\(tag)", of: app)
        // A tap on the saved model clears it again.
        let saved = reveal(app, savedID)
        saved.tap()
        XCTAssertTrue(waitFor(3) { confirm.label == "Xong" })
        XCTAssertTrue(saved.isSelected)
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
        let beforeReopen = probeLines("model-chip.txt").count

        // Parallel bootstrap reads Work independently of slow-offer, so delay
        // Work as well and assert the first painted frame from the probe log.
        let reopened = launch(scope + ["-AtumScriptedWork", "codex:gpt-6-sol", "-AtumScriptedPickerReads", "slow-offer,slow-work"])
        let chip = element(reopened, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(3) {
            self.probeLines("model-chip.txt").dropFirst(beforeReopen).contains { $0.text.hasPrefix("chip.label ") }
        })
        let reopenedLabels = probeLines("model-chip.txt").dropFirst(beforeReopen)
            .filter { $0.text.hasPrefix("chip.label ") }.map(\.text)
        XCTAssertEqual(reopenedLabels.first, "chip.label GPT-6.1",
                       "the first observable frame uses the persisted model: \(reopenedLabels)")
        if !reopenedLabels.contains("chip.label GPT-6 Sol") {
            XCTAssertEqual(chip.label, "GPT-6.1", "the live chip uses the persisted model before refresh")
        }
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
        assertOnlyWorkChatGPT(app)
        XCTAssertTrue(reveal(app, allRow).exists, "every model is listed; there is no short list")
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

    /// SMALL1 (App Store 2.1/2.3): the picker lists no announced model and no
    /// "Coming soon" ("Sắp có") row. The list is lazy, so every screenful is
    /// checked on the way to its foot. Unavailable rows are pinned by
    /// `PhoneModelPickerCatalogTests`.
    @MainActor
    func testThePickerListsNoComingSoonModel() {
        let app = launch(["-AtumScriptedSubscriptions", "many"])
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        chip.tap()
        XCTAssertTrue(element(app, "phone.model.row.nguyet-thuc").waitForExistence(timeout: 10))
        assertNoComingSoonRows(app)
        keepScreenshot("picker-no-coming-soon-\(tag)", of: app)
    }

    @MainActor
    private func assertNoComingSoonRows(_ app: XCUIApplication) {
        let comingSoon = NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@", "Sắp có", "Coming soon")
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64))
        for _ in 0..<8 {
            XCTAssertFalse(app.buttons["phone.model.row.announced-sonnet-5.5"].exists,
                           "the announced model is never listed")
            XCTAssertEqual(app.buttons.matching(comingSoon).count, 0, boundedHierarchy(app))
            XCTAssertEqual(app.staticTexts.matching(comingSoon).count, 0, boundedHierarchy(app))
            lower.press(forDuration: 0.05, thenDragTo: upper)
        }
    }

    /// A lazy list row can exist behind either glass bar. Reveal the entire
    /// row before inspecting it or asking XCTest to tap it.
    @MainActor
    @discardableResult
    private func reveal(_ app: XCUIApplication, _ identifier: String, swipeUp: Bool = true) -> XCUIElement {
        let target = app.buttons[identifier]
        let heading = app.navigationBars.containing(.button, identifier: "phone.model.confirm").firstMatch
        let search = app.textFields["phone.model.search"]
        guard heading.waitForExistence(timeout: 5), search.waitForExistence(timeout: 5) else {
            XCTFail("missing picker bars: \(boundedHierarchy(app))")
            return target
        }
        let top = heading.frame.maxY
        let bottom = search.frame.minY - 8
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64))
        for attempt in 0...12 {
            var moveTowardLaterRows = swipeUp
            if target.exists {
                let frame = target.frame
                if !frame.isEmpty, frame.minY >= top, frame.maxY <= bottom,
                   !target.isEnabled || target.isHittable {
                    return target
                }
                if !frame.isEmpty { moveTowardLaterRows = frame.midY >= (top + bottom) / 2 }
            }
            if attempt == 12 { break }
            (moveTowardLaterRows ? lower : upper).press(forDuration: 0.05,
                                                        thenDragTo: moveTowardLaterRows ? upper : lower)
        }
        XCTFail("could not reveal \(identifier): \(boundedHierarchy(app))")
        return target
    }
}
