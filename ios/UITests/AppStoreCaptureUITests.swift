import AtumChat
import XCTest

/// Run through scripts/app-store-shots.sh against a disposable iPhone simulator.
final class AppStoreCaptureUITests: AtumUITestCase {
    private static let locales: [String: String] = [
        "en": "en_US", "vi": "vi_VN", "ja": "ja_JP",
        "zh-Hans": "zh_CN", "zh-Hant": "zh_TW",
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
        for id in [
            "assistant.routine.22800000-0000-4000-8000-000000000003",
            "assistant.routine.22800000-0000-4000-8000-000000000005",
            "assistant.routine.22800000-0000-4000-8000-000000000006",
        ] {
            waitFor(element(app, id))
        }
        capture("04-routines")
    }

    @MainActor
    func testMoonChat() throws {
        try captureChat(.botMoonChat, as: "05-moon-chat")
    }

    @MainActor
    func testDrive() throws {
        let app = try launchCapture(.homeRoster, extra: ["-AtumScriptedDrive", "-AtumDebugDrive"])
        let list = element(app, "drive.list")
        XCTAssertTrue(list.waitForExistence(timeout: 20))
        let file = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Q3 board report.pdf")).firstMatch
        if !file.exists || !file.isHittable {
            _ = revealByScrolling(file, in: list, maxSwipes: 4)
        }
        waitFor(file)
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
        let region = try XCTUnwrap(Self.locales[language], "Unsupported screenshot locale: \(language)")
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: scenario)
            + [AtumLaunchArguments.scriptedAppStoreFlag, language, "-AtumScriptedBetaFeatures", "NO",
               "-AppleLanguages", "(\(language))", "-AppleLocale", region,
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
