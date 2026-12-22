import AtumChat
import XCTest

/// W4-AH2: look packs on the phone, against `-AtumScriptedLook` (a synthetic
/// Moon identity pack and an Atum gallery pack through the real reader and
/// resolver; no network). The chat stands on the resolved ground, the panel's
/// Background row opens the picker (desktop `look/look-picker.tsx`), a choice
/// shows at once and is saved, a refused save shows the failure band, and an
/// app chat's panel stands on the app's panel ground.
final class ChatLookUITests: TranscriptUITestCase {
    private static let duskID = "00000000-0000-4000-8000-0000000d05c0"
    private static let moonID = "00000000-0000-4000-8000-177920da9661"

    @MainActor private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @MainActor
    private func launch(_ scenario: ScriptedScenario, look: String, dark: Bool = false,
                        size: String = "UICTContentSizeCategoryL", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: scenario.rawValue)
            + [AtumLaunchArguments.scriptedLookFlag, look,
               "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-atum.appearance", dark ? "dark" : "light",
               "-UIPreferredContentSizeCategoryName", size]
            + extra + probeArguments
        app.launch()
        XCTAssertTrue(element(app, "chat.title").waitForExistence(timeout: 15), "no chat: \(boundedHierarchy(app))")
        return app
    }

    @MainActor
    private func groundLines(_ name: String) -> [String] {
        probeLines("look.txt").map(\.text).filter { $0.hasPrefix("ground \(name) ") }
    }

    @MainActor
    private func openPicker(_ app: XCUIApplication) {
        element(app, "chat.more").tap()
        XCTAssertTrue(element(app, "info.sheet").waitForExistence(timeout: 3), boundedHierarchy(app))
        let row = element(app, "info.background")
        XCTAssertTrue(revealByScrolling(row, in: panelList(app), up: true), "no Background row: \(boundedHierarchy(app))")
        XCTAssertEqual(row.label, "Hình nền")
        row.tap()
        XCTAssertTrue(element(app, "look.picker").waitForExistence(timeout: 3), boundedHierarchy(app))
    }

    @MainActor
    private func goBackFromPicker(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        let candidates = app.navigationBars.buttons.matching(identifier: "BackButton")
        // The covered chat still has a Back button in the accessibility tree.
        func hittableBack() -> XCUIElement? { candidates.allElementsBoundByIndex.first(where: \.isHittable) }
        XCTAssertTrue(waitFor(5) { hittableBack() != nil }, boundedHierarchy(app), file: file, line: line)
        XCTAssertFalse(element(app, "look.close").exists, "The pushed picker has Back only", file: file, line: line)
        try XCTUnwrap(hittableBack(), file: file, line: line).tap()
        XCTAssertTrue(element(app, "look.picker").waitForNonExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(element(app, "info.background").waitForExistence(timeout: 5), boundedHierarchy(app),
                      file: file, line: line)
    }

    /// Moon's chat stands on its ground with its own bubbles; the picker lists
    /// Default, Atum and From apps with Default chosen; Dusk shows at once,
    /// is saved once, and stays chosen when sync agrees.
    @MainActor
    func testMoonChatGroundAndPickerSaveInLight() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launch(.botMoonNotice, look: "moon")
        XCTAssertTrue(waitFor(5) { self.groundLines("chat").contains { $0.contains("#0E1D60 dark layers=1") } },
                      "the chat did not draw Moon's ground: \(probeLines("look.txt"))")
        XCTAssertTrue(app.staticTexts["Mình đã bắt đầu rồi."].waitForExistence(timeout: 3))
        keepScreenshot("ah2-moon-chat-light-vi", of: app)
        XCTAssertEqual(element(app, "chat.more").label, "Tùy chọn cuộc trò chuyện")

        openPicker(app)
        // No drawn "Hình nền" title (owner, 29 Nov 2026: no screen titles).
        XCTAssertFalse(app.navigationBars.staticTexts["Hình nền"].exists, boundedHierarchy(app))
        XCTAssertTrue(app.staticTexts["Chỉ bạn thấy hình nền này trên các thiết bị của mình."].exists)
        XCTAssertTrue(app.staticTexts["Atum"].exists)
        XCTAssertTrue(app.staticTexts["Từ ứng dụng"].exists)
        let defaultTile = element(app, "look.tile.default")
        let dusk = element(app, "look.tile.atum:" + Self.duskID)
        let moon = element(app, "look.tile.app:" + Self.moonID)
        XCTAssertTrue(defaultTile.waitForExistence(timeout: 3))
        XCTAssertEqual(defaultTile.label, "Mặc định")
        XCTAssertTrue(defaultTile.isSelected, "Default is the room's choice")
        XCTAssertEqual(dusk.label, "Hoàng hôn")
        XCTAssertFalse(dusk.isSelected)
        XCTAssertEqual(moon.label, "Moon")
        XCTAssertLessThan(defaultTile.frame.minY, dusk.frame.minY, "Default leads, then Atum")
        XCTAssertLessThan(dusk.frame.minY, moon.frame.minY, "Atum, then From apps")
        keepScreenshot("ah2-picker-light-vi", of: app)

        dusk.tap()
        XCTAssertTrue(waitFor(3) { dusk.isSelected }, "the choice did not show at once")
        XCTAssertTrue(waitFor(3) {
            self.probeLines("look.txt").map(\.text).filter { $0.hasPrefix("save") } == ["save pack \(Self.duskID)"]
        }, "the choice was not saved once: \(probeLines("look.txt"))")
        XCTAssertTrue(waitFor(5) { self.groundLines("chat").contains { $0.contains("#F4EFE6 light layers=1") } },
                      "the chat did not move to Dusk: \(probeLines("look.txt"))")
        // After the sync echo the choice stays chosen and nothing is re-sent.
        // Review r1: the room's own selection is Dusk (not only the preview),
        // confirmed by the post-save read.
        XCTAssertTrue(waitFor(3) {
            let lines = self.probeLines("look.txt").map(\.text)
            return lines.contains("confirm pack \(Self.duskID)") && lines.contains("room pack \(Self.duskID)")
        }, "the room's own selection is not Dusk: \(probeLines("look.txt"))")
        XCTAssertTrue(waitFor(2) { dusk.isSelected && !defaultTile.isSelected })
        XCTAssertEqual(probeLines("look.txt").map(\.text).filter { $0.hasPrefix("save") }.count, 1)
        XCTAssertFalse(element(app, "look.saveFailed").exists)
        keepScreenshot("ah2-picker-dusk-chosen-light-vi", of: app)

        try goBackFromPicker(app)
        let close = element(app, "info.close")
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5), boundedHierarchy(app))
        XCTAssertEqual(close.label, "Đóng thông tin hội thoại")
        close.tap()
        XCTAssertTrue(waitFor(3) { !self.element(app, "info.sheet").exists }, "Close did not close the panel")
        keepScreenshot("ah2-moon-bubbles-dusk-ground-light-vi", of: app)
    }

    /// Review r1: desktop writes Moon over the phone's Dusk and sync never
    /// reports it. The post-save read shows desktop's choice: Moon is chosen
    /// and the chat stands on Moon's ground. A preview-only phone would keep
    /// Dusk chosen and fail here.
    @MainActor
    func testAConflictingDesktopWriteWinsOverThePhonesPreview() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launch(.botMoonNotice, look: "conflict")
        openPicker(app)
        let defaultTile = element(app, "look.tile.default")
        let dusk = element(app, "look.tile.atum:" + Self.duskID)
        let moon = element(app, "look.tile.app:" + Self.moonID)
        XCTAssertTrue(dusk.waitForExistence(timeout: 3))
        dusk.tap()
        // ScriptedLook's conflict save (400 ms) + confirm (100 ms) can complete
        // before XCUITest finishes its post-tap idle wait on a loaded hosted
        // simulator (> 1 s). Accept either the immediate Dusk preview or the
        // already-completed Dusk save + Moon confirm pair.
        XCTAssertTrue(waitFor(3) {
            if dusk.isSelected { return true }
            let lines = self.probeLines("look.txt").map(\.text)
            return lines.contains("save pack \(Self.duskID)")
                && lines.contains("confirm pack \(Self.moonID)")
        }, "the choice did not show at once: \(probeLines("look.txt"))")
        XCTAssertTrue(waitFor(5) {
            self.probeLines("look.txt").map(\.text).contains("confirm pack \(Self.moonID)")
        }, "no post-save read: \(probeLines("look.txt"))")
        XCTAssertTrue(waitFor(5) { moon.isSelected && !dusk.isSelected && !defaultTile.isSelected },
                      "the phone's preview hid desktop's choice")
        XCTAssertTrue(waitFor(5) {
            self.groundLines("chat").last?.contains("#0E1D60 dark layers=1") == true
        }, "the chat did not return to Moon's ground: \(probeLines("look.txt"))")
        XCTAssertFalse(element(app, "look.saveFailed").exists)
    }

    /// A refused save shows the failure band and the room's own choice again.
    @MainActor
    func testRefusedSaveShowsTheFailureAndKeepsTheChoice() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launch(.botMoonNotice, look: "fails")
        openPicker(app)
        let defaultTile = element(app, "look.tile.default")
        let dusk = element(app, "look.tile.atum:" + Self.duskID)
        XCTAssertTrue(dusk.waitForExistence(timeout: 3))
        dusk.tap()
        let failed = element(app, "look.saveFailed")
        XCTAssertTrue(failed.waitForExistence(timeout: 3), "no failure band: \(boundedHierarchy(app))")
        XCTAssertTrue(app.staticTexts["Chưa lưu được. Thử lại."].exists)
        XCTAssertTrue(waitFor(2) { defaultTile.isSelected && !dusk.isSelected }, "the previous choice did not return")
        keepScreenshot("ah2-picker-save-failed-light-vi", of: app)
        // Leaving the picker clears the band.
        try goBackFromPicker(app)
        let row = element(app, "info.background")
        XCTAssertTrue(revealByScrolling(row, in: panelList(app), up: true), boundedHierarchy(app))
        row.tap()
        XCTAssertTrue(element(app, "look.picker").waitForExistence(timeout: 3))
        XCTAssertFalse(element(app, "look.saveFailed").exists)
    }

    /// Dark and the largest accessibility size: the Atum background in a
    /// person chat (opaque Kit bubbles), and the picker in two columns with
    /// every tile named.
    @MainActor
    func testAtumBackgroundAndPickerInDarkAtAccessibilityXL() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launch(.chatPeople, look: "atum", dark: true, size: "UICTContentSizeCategoryAccessibilityXL")
        XCTAssertTrue(waitFor(5) { self.groundLines("chat").contains { $0.contains("#1F1B24 dark layers=1") } },
                      "the chat did not draw Dusk's dark ground: \(probeLines("look.txt"))")
        keepScreenshot("ah2-atum-chat-dark-axxl-vi", of: app)
        openPicker(app)
        let dusk = element(app, "look.tile.atum:" + Self.duskID)
        XCTAssertTrue(dusk.waitForExistence(timeout: 3))
        XCTAssertTrue(dusk.isSelected)
        XCTAssertEqual(dusk.label, "Hoàng hôn")
        let defaultTile = element(app, "look.tile.default")
        XCTAssertEqual(defaultTile.label, "Mặc định")
        XCTAssertFalse(defaultTile.isSelected)
        keepScreenshot("ah2-picker-dark-axxl-vi", of: app)
        // Two columns at this size: the apps' section is further down.
        let moon = element(app, "look.tile.app:" + Self.moonID)
        XCTAssertTrue(revealByScrolling(moon, in: element(app, "look.picker")), boundedHierarchy(app))
        XCTAssertEqual(moon.label, "Moon")
        XCTAssertTrue(app.staticTexts["Từ ứng dụng"].exists)
        keepScreenshot("ah2-picker-dark-axxl-apps-vi", of: app)
    }

    /// The dark capture's light twin: Dusk's light ground in a person chat.
    @MainActor
    func testAtumBackgroundInLight() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launch(.chatPeople, look: "atum")
        XCTAssertTrue(waitFor(5) { self.groundLines("chat").contains { $0.contains("#F4EFE6 light layers=1") } },
                      "the chat did not draw Dusk's light ground: \(probeLines("look.txt"))")
        keepScreenshot("ah2-atum-chat-light-vi", of: app)
    }

    /// Owner, 30 Nov 2026 (r17a): the look ground stopped at the glass header
    /// and left a hard ledge of plain ground under it. On iPhone the ground
    /// runs edge to edge, under the status bar and the Liquid Glass bar, so
    /// its drawn area is the whole window, in light and dark.
    @MainActor
    func testLookGroundRunsUnderTheGlassHeader() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        for dark in [false, true] {
            let appearance = dark ? "dark" : "light"
            try? FileManager.default.removeItem(at: probeFolder.appendingPathComponent("look.txt"))
            let app = launch(.botMoonNotice, look: "moon", dark: dark)
            XCTAssertTrue(waitFor(5) { self.groundLines("chat").contains { $0.contains("#0E1D60 dark layers=1") } },
                          "the chat did not draw Moon's ground: \(probeLines("look.txt"))")
            XCTAssertTrue(app.staticTexts["Mình đã bắt đầu rồi."].waitForExistence(timeout: 3))
            keepScreenshot("look-edge-moon-chat-\(appearance)", of: app)
            let window = app.windows.firstMatch.frame.size
            let expected = "pt=\(Int(window.width.rounded()))x\(Int(window.height.rounded()))"
            XCTAssertTrue(groundLines("chat").last?.hasSuffix(expected) == true,
                          "the ground does not fill the window (\(expected)): \(groundLines("chat"))")
            app.terminate()
            try? FileManager.default.removeItem(at: probeFolder.appendingPathComponent("look.txt"))
            // A chat with no look stands on Atum's plain ground, also edge to edge.
            let plain = launch(.chatPeople, look: "moon", dark: dark)
            keepScreenshot("look-edge-no-look-chat-\(appearance)", of: plain)
            XCTAssertTrue(groundLines("chat").isEmpty, "a person chat on Default has no look ground")
            plain.terminate()
        }
    }

    /// An app chat's panel stands on the app's declared panel ground, with
    /// its pages in the panel's grouped list.
    @MainActor
    func testAppPanelStandsOnTheAppPanelGround() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launch(.botMoonNotice, look: "moon", extra: [AtumLaunchArguments.scriptedAppPanelFlag, "pages"])
        element(app, "chat.title").tap()
        XCTAssertTrue(element(app, "info.sheet").waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(element(app, "info.app.page.readings").waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { self.groundLines("panel").contains { $0.contains("#0E1D60 dark layers=1") } },
                      "the panel did not draw Moon's panel ground: \(probeLines("look.txt"))")
        keepScreenshot("ah2-app-panel-ground-light-vi", of: app)
    }
}
