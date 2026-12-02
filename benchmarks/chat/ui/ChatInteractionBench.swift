import AtumChat
import XCTest

/// Included only by the paired benchmark runner, in the UI test target of both revisions.
final class ChatInteractionBench: TranscriptUITestCase {
    private var options: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        return options
    }

    @MainActor private func application(_ scenario: ScriptedScenario) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: scenario.rawValue, disablesAnimations: false)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        return app
    }

    @MainActor func testRosterLaunch() {
        let app = application(.homeRoster)
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            app.launch()
            XCTAssertTrue(element(app, "home.list").waitForExistence(timeout: 15))
            app.terminate()
        }
    }

    @MainActor func testOpenAndSend() {
        // App-side monotonic probes time store creation to first publication and tap to echo.
        // The assertions below additionally require a real accessible row at each destination.
        for sample in 0..<3 {
            let app = application(.chatKeyboard)
            app.launch()
            XCTAssertTrue(latest(app).waitForExistence(timeout: 15))
            let text = "Benchmark message \(sample)"
            composerField(app).tap()
            app.typeText(text)
            element(app, AccessibilityID.composerSend).tap()
            let echo = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "message.body.", text)).firstMatch
            XCTAssertTrue(echo.waitForExistence(timeout: 15))
            app.terminate()
        }
    }

    @MainActor func testTranscriptScroll() {
        let app = application(.chatLong)
        let manual = options
        manual.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTHitchMetric(application: app)],
                options: manual) {
            app.launch()
            XCTAssertTrue(latest(app).waitForExistence(timeout: 15))
            startMeasuring()
            transcript(app).swipeDown(velocity: .fast)
            stopMeasuring()
            app.terminate()
        }
    }

    @MainActor func testPhotoViewerZoom() {
        let app = application(.chatMedia)
        let manual = options
        manual.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTHitchMetric(application: app), XCTMemoryMetric(application: app)], options: manual) {
            app.launch()
            let row = element(app, AccessibilityID.mediaImage(id: "chat.media.0005"))
            XCTAssertTrue(row.waitForExistence(timeout: 15))
            startMeasuring()
            row.tap()
            let photo = element(app, AccessibilityID.mediaViewerPhoto)
            XCTAssertTrue(photo.waitForExistence(timeout: 15))
            let share = element(app, AccessibilityID.mediaShare)
            XCTAssertTrue(share.wait(for: \.isEnabled, toEqual: true, timeout: 15))
            photo.pinch(withScale: 2, velocity: 1)
            stopMeasuring()
            XCTAssertTrue(photo.exists)
            app.terminate()
        }
    }
}

/// Runs after the timing blocks so accessibility queries cannot warm either timed build.
final class ChatLayoutComparison: TranscriptUITestCase {
    @MainActor func testScriptedFrames() throws {
        continueAfterFailure = false
        var frames = [String: [Double]]()
        func capture(_ name: String, _ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 15), name)
            let frame = element.frame
            XCTAssertGreaterThan(frame.width, 0, name)
            XCTAssertGreaterThan(frame.height, 0, name)
            frames[name] = [frame.minX, frame.minY, frame.width, frame.height].map { Double($0) }
        }

        let home = XCUIApplication()
        home.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        home.launch()
        for id in ["home.section.assistants", "home.section.chats", "home.list", "home.account",
                   "home.search.open", "home.create", "phone.tab.chats", "phone.tab.drive",
                   "phone.tab.store", "phone.tab.team_space", "home.roster.row.!atum-plain:atum.test",
                   "home.roster.row.!lan:atum.test"] {
            capture(id, element(home, id))
        }
        home.terminate()

        let folded = launchChat(ScriptedScenario.chatBubbles.rawValue)
        capture("folded.latest", latest(folded))
        capture("folded.toggle", element(folded, "message.fold.chat.bubbles.long"))
        capture("folded.question", element(folded, AccessibilityID.row(id: "chat.bubbles.0003")))
        capture("folded.transcript", transcript(folded))
        capture("folded.composer", composerField(folded))
        folded.terminate()

        let keyboard = launchChat(ScriptedScenario.chatKeyboard.rawValue)
        composerField(keyboard).tap()
        keyboard.typeText("Layout")
        capture("typing.keyboard", keyboard.keyboards.firstMatch)
        capture("typing.send", element(keyboard, AccessibilityID.composerSend))
        capture("typing.composer", composerField(keyboard))
        capture("typing.transcript", transcript(keyboard))
        capture("typing.latest", latest(keyboard))
        keyboard.terminate()

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        print("ATUM_LAYOUT_FRAMES " + String(decoding: try encoder.encode(frames), as: UTF8.self))
    }
}
