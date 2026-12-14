import AtumChat
import XCTest

/// Full-screen voice capture overlay tests (`REQ-W5A-ACTION-BUTTON-FULLSCREEN-01` /
/// `REQ-W5A-NAV-HERO-FABLE-UX-01`) on the scripted host. Verifies the 3-element
/// accessibility structure (Stop button, top-leading Discard button,
/// top-trailing cloud assistant destination chip), inert top header band,
/// tap-anywhere stop below the top band, destination switching, and
/// immediate vs >= 10s confirmed Discard.
final class VoiceCaptureOverlayUITests: VoiceCaptureUITestCase {
    @MainActor
    private func overlay(_ app: XCUIApplication) -> XCUIElement {
        element(app, "capture.overlay")
    }

    /// VoiceOver sees three structured elements: Stop and send button, top-leading
    /// Discard button, and the top-trailing assistant destination chip.
    @MainActor
    func testOverlayAccessibilityStructure() {
        let app = launchCapture("recording")
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let stopButton = app.buttons["capture.overlay.stop"]
        let discardButton = app.buttons["capture.overlay.discard"]
        let destination = element(app, "capture.overlay.destination")
        XCTAssertTrue(stopButton.waitForExistence(timeout: 3))
        XCTAssertTrue(discardButton.waitForExistence(timeout: 3))
        XCTAssertTrue(destination.waitForExistence(timeout: 3))
        XCTAssertEqual(stopButton.label, "Stop and send")
        XCTAssertEqual(discardButton.label, "Discard")
        XCTAssertEqual(destination.label, "Goes to Raymond")
        assertNoPriceText([stopButton.label, discardButton.label, destination.label])
        keepScreenshot("c3-overlay-recording", of: app)
    }

    /// Tapping inside the inert area of the top header band never triggers
    /// stop-and-send, while tapping anywhere below the top band stops and sends once.
    @MainActor
    func testTopBandIsInertAndTapBelowStopsOnce() {
        let app = launchCapture("recording", extra: ["-AtumScriptedCaptureElapsed", "2"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let topBand = element(app, "capture.overlay.topBand")
        XCTAssertTrue(topBand.waitForExistence(timeout: 3))

        // Tap the inert gap inside the top header band: must stay recording.
        topBand.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertTrue(app.buttons["capture.overlay.stop"].exists)

        // Tap in the lower canvas below the top band: stops and sends once.
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.72)).tap()
        let status = element(app, "capture.overlay.status")
        let sent = NSPredicate(format: "label BEGINSWITH 'Sent to Raymond'")
        expectation(for: sent, evaluatedWith: status)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(status.label, "Sent to Raymond, Replies appear in Raymond’s chat")
        XCTAssertEqual(probe(app, "stops"), "1")

        let history = app.buttons["capture.overlay.openVoiceCapture"]
        XCTAssertTrue(history.waitForExistence(timeout: 3))
        history.tap()
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 10))
        XCTAssertTrue(waitForAbsence(cover))
        XCTAssertEqual(probe(app, "stops"), "1")
    }

    /// Switching the cloud assistant destination chip updates the live target
    /// without interrupting recording, and completion confirms the chosen assistant.
    @MainActor
    func testDestinationChipSwitchesAssistantWithoutStopping() {
        let app = launchCapture("recording", extra: ["-AtumScriptedCaptureElapsed", "2"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let destination = element(app, "capture.overlay.destination")
        XCTAssertTrue(destination.waitForExistence(timeout: 3))
        XCTAssertEqual(destination.label, "Goes to Raymond")
        destination.tap()

        let linh = app.buttons["Linh"]
        XCTAssertTrue(linh.waitForExistence(timeout: 3))
        linh.tap()

        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertEqual(probe(app, "selectedDestination"), "@linh:atum.test")
        XCTAssertEqual(destination.label, "Goes to Linh")

        app.buttons["capture.overlay.stop"].tap()
        let status = element(app, "capture.overlay.status")
        let sent = NSPredicate(format: "label BEGINSWITH 'Sent to Linh'")
        expectation(for: sent, evaluatedWith: status)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(status.label, "Sent to Linh, Replies appear in Linh’s chat")
    }

    /// Activating the Stop pill button stops and sends once, and hides the Stop button.
    @MainActor
    func testStopButtonActivatesStop() {
        let app = launchCapture("recording", extra: ["-AtumScriptedCaptureElapsed", "2"])
        let button = app.buttons["capture.overlay.stop"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(button.isHittable)
        button.tap()
        let status = element(app, "capture.overlay.status")
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertEqual(probe(app, "stops"), "1")
        XCTAssertFalse(app.buttons["capture.overlay.stop"].exists, "after the stop there is nothing to activate")
    }

    /// At 320 pt and AX3 the overlay fits its column, keeps Discard and Stop reachable,
    /// and stops on a tap below the top header band.
    @MainActor
    func testOverlayAt320PointsAndAX3() {
        let app = launchCapture("recording", contentSize: Self.ax3,
                                extra: ["-AtumScriptedCaptureWidth", "320", "-AtumScriptedCaptureElapsed", "1775"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(cover.frame.width, 320 + Self.framePoints)
        XCTAssertGreaterThan(cover.frame.height, app.windows.firstMatch.frame.height * 0.8)
        XCTAssertTrue(app.buttons["capture.overlay.discard"].exists)
        XCTAssertTrue(app.buttons["capture.overlay.stop"].exists)
        keepScreenshot("c3-overlay-320-ax3-warning", of: app)
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
        let status = element(app, "capture.overlay.status")
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertEqual(probe(app, "stops"), "1")
    }

    /// Tapping Discard under 10 seconds discards immediately without sending.
    @MainActor
    func testDiscardUnderTenSecondsCancelsImmediately() {
        let app = launchCapture("recording", extra: ["-AtumScriptedCaptureElapsed", "3"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let discard = app.buttons["capture.overlay.discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        XCTAssertTrue(discard.isHittable)
        discard.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertEqual(probe(app, "overlayCancels"), "1")
    }

    /// Tapping Discard at >= 10 seconds shows confirmation; Keep continues recording,
    /// and confirming Discard cancels cleanly without sending.
    @MainActor
    func testDiscardAtTenSecondsRequiresConfirmation() {
        let app = launchCapture("recording", extra: ["-AtumScriptedCaptureElapsed", "12"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let discard = app.buttons["capture.overlay.discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3))
        discard.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        let keep = alert.buttons["Keep recording"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 3))
        keep.tap()
        XCTAssertTrue(app.buttons["capture.overlay.stop"].exists)
        XCTAssertEqual(probe(app, "overlayCancels"), "0")

        discard.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        let confirm = alert.buttons["Discard"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertEqual(probe(app, "overlayCancels"), "1")
    }

    /// REQ-VOICE-CAPTURE-MOCKUP-UX-01: first-time setup is one calm step. The
    /// screen names the exact transcription provider (App Store 5.1.1(i) /
    /// 5.1.2(i)) above one "Allow and start recording" button, and that one
    /// tap lands straight in the recorder: no second screen, no AI modal, no
    /// redirect to Settings.
    @MainActor
    func testFirstTimeSetupIsOneStepThatNamesTheProviderAndRecords() {
        let app = launchCapture("attention-needs-setup")
        XCTAssertTrue(element(app, "capture.attention").waitForExistence(timeout: 10))
        let disclosure = element(app, "capture.attention.disclosure")
        XCTAssertTrue(disclosure.waitForExistence(timeout: 3))
        expectation(for: NSPredicate(format: "label CONTAINS 'OpenRouter'"), evaluatedWith: disclosure)
        waitForExpectations(timeout: 3)
        let ai = element(app, "capture.attention.aiDisclosure")
        XCTAssertTrue(ai.waitForExistence(timeout: 3))
        XCTAssertTrue(ai.label.contains("OpenRouter"))
        XCTAssertTrue(ai.label.contains("messages and files"))
        let allow = app.buttons["capture.attention.allowAndStart"]
        XCTAssertTrue(allow.waitForExistence(timeout: 3))
        XCTAssertEqual(allow.label, "Allow and start recording")
        keepScreenshot("c3-attention-unified-setup", of: app)
        allow.tap()
        XCTAssertTrue(app.buttons["capture.overlay.stop"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "capture.attention").exists)
    }
}
