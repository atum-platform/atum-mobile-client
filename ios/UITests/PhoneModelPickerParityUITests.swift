import AtumChat
import XCTest

/// Picker parity with T3 Code's nitro picker (owner, 2026-12-12: "T3 picker
/// parity on mobile in Chats and Work, the same as Desktop"), checked on the
/// real entry point: an assistant chat's composer chip, whose sheet lists the
/// Atum line-up and the assistant's Work (Mac plan) models. Synthetic
/// scripted data only (`-AtumScriptedSubscriptions ready`,
/// `-AtumScriptedConnections work`, `-AtumScriptedWork …`,
/// `-AtumScriptedPickerReads work-efforts`).
///
/// - The chip shows the short name beside the mark ("Opus 5.5"); its label
///   keeps the full name ("Claude Opus 5.5").
/// - Previewing writes nothing: staging a model, and choosing a level for
///   it, change no route until Save; closing discards both.
/// - The Options follow the staged model across providers: a staged Work
///   model shows the Work read's levels while the applied model is Atum's,
///   and Save writes that model with the level chosen for it.
///
/// The legacy fold ("Show more") has no UI test: no contract marks a model
/// legacy yet, so nothing folds (`PhoneModelPickerCatalogTests` pins the rule).
final class PhoneModelPickerParityUITests: TranscriptUITestCase {
    private let opus = "phone.model.work.claude-plan.model.claude-opus-5-5"
    private let sonnet = "phone.model.work.claude-plan.model.claude-sonnet-5-5"

    @MainActor
    func testChipShowsTheShortNameAndKeepsTheFullNameAsItsLabel() {
        let app = launchPicker(saved: "claude:claude-opus-5-5")
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Opus 5.5") }, "chip: \(chip.label)")
        XCTAssertTrue(waitFor(10) { self.chipNames().last == "Opus 5.5" },
                      "the chip draws T3's short name: \(chipNames())")
        keepScreenshot("parity-chip-short-name", of: app)
    }

    @MainActor
    func testPreviewingAModelAndItsLevelWritesNothingUntilSave() {
        let app = launchPicker(saved: "claude:claude-opus-5-5", reads: "work-efforts")
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Opus 5.5") }, "chip: \(chip.label)")
        chip.tap()
        reveal(app, sonnet).tap()
        XCTAssertTrue(waitFor(3) { self.element(app, self.sonnet).isSelected }, "the tap stages Sonnet")
        chooseLevel(app, "high")
        XCTAssertTrue(writes().isEmpty, "previewing a model and its level wrote: \(writes())")

        // ✕ discards the preview: no route changed, the chip still names Opus.
        let close = element(app, "composer.model.close")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(waitFor(10) { !self.element(app, self.sonnet).exists }, "the sheet stayed open")
        XCTAssertTrue(writes().isEmpty, "closing a preview wrote: \(writes())")
        XCTAssertTrue(chip.label.hasPrefix("Claude Opus 5.5"), "chip: \(chip.label)")

        // Reopened, the saved model is the one checked again.
        chip.tap()
        let saved = reveal(app, opus)
        XCTAssertTrue(waitFor(10) { saved.isSelected }, "the preview outlived the sheet")
        XCTAssertFalse(element(app, sonnet).isSelected)
    }

    @MainActor
    func testAStagedWorkModelShowsItsOwnLevelsAndSaveWritesTheChosenOne() {
        // The applied model is Atum's (no Work choice); the staged one is a
        // Claude plan model, another provider.
        let app = launchPicker(saved: "none", reads: "work-efforts")
        let chip = element(app, AccessibilityID.composerModel)
        XCTAssertTrue(chip.waitForExistence(timeout: 15))
        chip.tap()
        reveal(app, sonnet).tap()
        XCTAssertTrue(waitFor(3) { self.element(app, self.sonnet).isSelected }, "the tap stages Sonnet")
        chooseLevel(app, "high")
        XCTAssertTrue(writes().isEmpty, "staging wrote: \(writes())")
        keepScreenshot("parity-staged-work-reasoning", of: app)

        element(app, "phone.model.confirm").tap()
        XCTAssertTrue(waitFor(10) {
            guard let last = self.writes().last else { return false }
            return last.hasPrefix("work claude claude-sonnet-5-5 ") && last.hasSuffix(" effort high")
        }, "Save did not write the staged Work model at its staged level: \(writes())")
        XCTAssertFalse(writes().contains { $0.hasPrefix("saved ") || $0.hasPrefix("destination ") },
                       "a Work pick wrote a cloud choice: \(writes())")
        XCTAssertTrue(waitFor(10) { chip.label.hasPrefix("Claude Sonnet 5.5") }, "chip: \(chip.label)")
    }

    // MARK: Helpers

    /// Opens the Reasoning page under Options and picks `level`; the page
    /// goes back by itself (T3's choice page).
    @MainActor
    private func chooseLevel(_ app: XCUIApplication, _ level: String) {
        let reasoning = reveal(app, "phone.model.reasoning")
        reasoning.tap()
        let choice = app.buttons.matching(identifier: "phone.model.reasoning." + level).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "no \(level) level for the staged model")
        choice.tap()
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5), "the choice page did not go back")
    }

    @MainActor
    private func launchPicker(saved: String, reads: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .chatEmpty)
            + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + ["-AtumScriptedSubscriptions", "ready", "-AtumScriptedConnections", "work",
               "-AtumScriptedWork", saved]
            + (reads.map { ["-AtumScriptedPickerReads", $0] } ?? [])
            + probeArguments
        app.launch()
        return app
    }

    /// Every write the scripted host saw, cloud ("saved …", "destination …")
    /// and Work ("work …").
    @MainActor
    private func writes() -> [String] { probeLines("model-choice.txt").map(\.text) }

    /// The names the chip drew (DEBUG probe `chip.name`).
    @MainActor
    private func chipNames() -> [String] {
        probeLines("model-chip.txt").map(\.text).compactMap { line in
            line.hasPrefix("chip.name ") ? String(line.dropFirst("chip.name ".count)) : nil
        }
    }

    /// The list is lazy: scroll until `identifier` is on screen and clear of
    /// the search bar at the foot (as `PhoneModelPickerWorkUITests` does).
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
