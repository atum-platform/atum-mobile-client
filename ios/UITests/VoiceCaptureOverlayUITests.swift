import AtumChat
import XCTest

/// Full-screen voice capture overlay tests (`REQ-W5A-ACTION-BUTTON-FULLSCREEN-01` /
/// `REQ-W5A-NAV-HERO-FABLE-UX-01`) on the scripted host. Verifies the 3-element
/// accessibility structure (Stop button, top-leading Discard button, combined
/// guide), inert top header band, tap-anywhere stop below the top band, and
/// immediate vs >= 10s confirmed Discard.
final class VoiceCaptureOverlayUITests: VoiceCaptureUITestCase {
    @MainActor
    private func overlay(_ app: XCUIApplication) -> XCUIElement {
        element(app, "capture.overlay")
    }

    /// VoiceOver sees three structured elements: Stop and send button, top-leading
    /// Discard button, and the routing guide combined into one text element.
    @MainActor
    func testOverlayAccessibilityStructure() {
        let app = launchCapture("recording")
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let stopButton = app.buttons["capture.overlay.stop"]
        let discardButton = app.buttons["capture.overlay.discard"]
        let guide = element(app, "capture.overlay.guide")
        XCTAssertTrue(stopButton.waitForExistence(timeout: 3))
        XCTAssertTrue(discardButton.waitForExistence(timeout: 3))
        XCTAssertTrue(guide.waitForExistence(timeout: 3))
        XCTAssertEqual(stopButton.label, "Stop and send")
        XCTAssertEqual(discardButton.label, "Discard")
        assertNoPriceText([stopButton.label, discardButton.label, guide.label])
        keepScreenshot("c3-overlay-recording", of: app)
    }

    /// Tapping inside the top header band never triggers stop-and-send, while
    /// tapping anywhere below the top band stops and sends once.
    @MainActor
    func testTopBandIsInertAndTapBelowStopsOnce() {
        let app = launchCapture("recording", extra: ["-AtumScriptedCaptureElapsed", "2"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let topBand = element(app, "capture.overlay.topBand")
        XCTAssertTrue(topBand.waitForExistence(timeout: 3))

        // Tap trailing side of the top header band: must stay recording.
        topBand.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertTrue(app.buttons["capture.overlay.stop"].exists)

        // Tap in the lower canvas below the top band: stops and sends once.
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.72)).tap()
        let status = element(app, "capture.overlay.status")
        let sent = NSPredicate(format: "label BEGINSWITH 'Sent'")
        expectation(for: sent, evaluatedWith: status)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(status.label, "Sent, Results appear in Voice capture")
        XCTAssertEqual(probe(app, "stops"), "1")

        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: cover)
        waitForExpectations(timeout: 4)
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
                                extra: ["-AtumScriptedCaptureWidth", "320", "-AtumScriptedCaptureElapsed", "575"])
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

        let keep = app.buttons["Keep recording"]
        XCTAssertTrue(keep.waitForExistence(timeout: 3))
        keep.tap()
        XCTAssertTrue(app.buttons["capture.overlay.stop"].exists)
        XCTAssertEqual(probe(app, "overlayCancels"), "0")

        discard.tap()
        let confirm = app.sheets.buttons["Discard"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertEqual(probe(app, "overlayCancels"), "1")
    }
}
