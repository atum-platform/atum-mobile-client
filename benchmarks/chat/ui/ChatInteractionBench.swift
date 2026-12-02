import AtumChat
import XCTest

/// Included only by the paired benchmark runner, in the UI test target of both revisions.
final class ChatInteractionBench: TranscriptUITestCase {
    private var options: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 5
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
        for sample in 0..<5 {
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
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: manual) {
            app.launch()
            XCTAssertTrue(latest(app).waitForExistence(timeout: 15))
            startMeasuring()
            transcript(app).swipeDown(velocity: .fast)
            stopMeasuring()
            app.terminate()
        }
    }
}
