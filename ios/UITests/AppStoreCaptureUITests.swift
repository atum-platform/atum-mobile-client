import AtumChat
import XCTest

/// Run through scripts/app-store-shots.sh against a disposable iPhone simulator.
final class AppStoreCaptureUITests: AtumUITestCase {
    private static let locales: [String: (region: String, pause: String)] = [
        "en": ("en_US", "Pause"), "vi": ("vi_VN", "Tạm dừng"), "ja": ("ja_JP", "一時停止"),
        "zh-Hans": ("zh_CN", "暂停"), "zh-Hant": ("zh_TW", "暫停"),
    ]

    @MainActor
    func testChats() throws {
        let app = try launchCapture(.homeRoster, extra: ["-AtumScriptedDrive"])
        XCTAssertTrue(element(app, "home.list").waitForExistence(timeout: 20))
        XCTAssertTrue(element(app, "home.section.chats").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["phone.tab.team_space"].exists)
        capture("01-chats")
    }

    @MainActor
    func testAssistantChat() throws {
        try captureChat(.chatBubbles, as: "02-assistant-chat")
    }

    @MainActor
    func testGroupChat() throws {
        try captureChat(.chatBubblesGroup, as: "03-group-chat")
    }

    @MainActor
    func testRoutines() throws {
        let language = try captureLanguage()
        let app = try launchCapture(.chatEmpty)
        let title = element(app, "chat.title")
        waitFor(title)
        title.tap()
        let routines = app.buttons.matching(identifier: "assistant.card.routines").firstMatch
        for _ in 0..<5 where !(routines.exists && routines.isHittable) {
            app.swipeUp()
        }
        waitFor(routines)
        routines.tap()
        let rowID = "assistant.routine.22800000-0000-4000-8000-000000000003"
        let row = element(app, rowID)
        waitFor(row)
        // Reveal the action with a partial swipe, leaving the routine enabled.
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5))
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        let pause = try XCTUnwrap(Self.locales[language]?.pause)
        waitFor(app.buttons[pause].firstMatch)
        capture("04-routines")
    }

    @MainActor
    func testMoonChat() throws {
        try captureChat(.botMoonChat, as: "05-moon-chat")
    }

    @MainActor
    func testDrive() throws {
        let app = try launchCapture(.homeRoster, extra: ["-AtumScriptedDrive", "-AtumDebugDrive"])
        XCTAssertTrue(element(app, "drive.grid").waitForExistence(timeout: 20))
        let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Q3 board report.pdf"))
        waitFor(file.firstMatch)
        capture("06-drive")
    }

    @MainActor
    private func captureChat(_ scenario: ScriptedScenario, as name: String) throws {
        let app = try launchCapture(scenario)
        XCTAssertTrue(element(app, AccessibilityID.transcript).waitForExistence(timeout: 20))
        waitFor(element(app, AccessibilityID.rowLatest))
        capture(name)
    }

    private func captureLanguage() throws -> String {
        guard let language = ProcessInfo.processInfo.environment["ATUM_APP_STORE_CAPTURE_LOCALE"] else {
            throw XCTSkip("App Store screenshots are opt-in through scripts/app-store-shots.sh")
        }
        return language
    }

    @MainActor
    private func launchCapture(_ scenario: ScriptedScenario, extra: [String] = []) throws -> XCUIApplication {
        let language = try captureLanguage()
        let locale = try XCTUnwrap(Self.locales[language], "Unsupported screenshot locale: \(language)")
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: scenario)
            + [AtumLaunchArguments.scriptedAppStoreFlag, language, "-AtumScriptedBetaFeatures", "NO",
               "-AppleLanguages", "(\(language))", "-AppleLocale", locale.region,
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
               "-atum.appearance", "light"]
            + extra
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 20),
                      "Screenshot content did not appear: \(element)", file: file, line: line)
    }

    @MainActor
    private func capture(_ name: String) {
        keepScreenshot(name, screenshot: XCUIScreen.main.screenshot())
    }
}
