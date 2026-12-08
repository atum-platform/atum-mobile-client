import AtumChat
import XCTest

/// Lane C3 (action-button-voice §3.4): the full-screen recording overlay on
/// the scripted host (`-AtumScriptedCaptureState recording`). The whole screen
/// is one button and one accessibility element; a tap anywhere stops and
/// sends once, then the overlay shows saving and sent and dismisses itself.
final class VoiceCaptureOverlayUITests: VoiceCaptureUITestCase {
    @MainActor
    private func overlay(_ app: XCUIApplication) -> XCUIElement {
        element(app, "capture.overlay")
    }

    /// The overlay is exactly one element, a button VoiceOver reads as
    /// "Stop and send" with the instruction as its hint; its words are not
    /// separate elements a VoiceOver user could land on instead.
    @MainActor
    func testOverlayIsOneAccessibleButton() {
        let app = launchCapture("recording")
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        XCTAssertEqual(cover.elementType, .button)
        XCTAssertEqual(cover.label, "Stop and send")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "capture.overlay").count, 1)
        for inner in ["capture.overlay.timer", "capture.overlay.limit", "capture.overlay.instruction"] {
            XCTAssertFalse(element(app, inner).exists, "\(inner) must be inside the one element")
        }
        XCTAssertFalse(app.staticTexts["Tap anywhere to stop and send"].exists)
        assertNoPriceText([cover.label])
        keepScreenshot("c3-overlay-recording", of: app)
    }

    /// A tap far from the centre (a corner of the screen) stops and sends.
    @MainActor
    func testTapAnywhereStopsAndSendsOnce() {
        let app = launchCapture("recording")
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.92)).tap()
        let sent = NSPredicate(format: "label BEGINSWITH 'Sent'")
        expectation(for: sent, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(cover.label, "Sent, Results appear in Voice capture")
        XCTAssertEqual(probe(app, "stops"), "1")
        // A second tap after the stop does nothing. Tap through the window
        // coordinate rather than `cover` so the 1.5 s auto-dismiss cannot race
        // between `cover.exists` and XCTest's element snapshot.
        if cover.exists {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1)).tap()
        }
        XCTAssertEqual(probe(app, "stops"), "1")
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: cover)
        waitForExpectations(timeout: 4)
    }

    /// VoiceOver's activate on the focused element runs the button's action:
    /// the element is a button and activating it (what VoiceOver does with
    /// a double tap) stops the capture. Once saving, the overlay is no longer
    /// a button (nothing left to stop), so the label change is read from the
    /// overlay element itself.
    @MainActor
    func testAccessibilityActivateStops() {
        let app = launchCapture("recording")
        let button = app.buttons["capture.overlay"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(button.isHittable)
        button.tap()
        let cover = overlay(app)
        let saving = NSPredicate(format: "label != 'Stop and send'")
        expectation(for: saving, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(probe(app, "stops"), "1")
        XCTAssertFalse(app.buttons["capture.overlay"].exists, "after the stop there is nothing to activate")
    }

    /// At 320 pt and AX3 the overlay still covers its column and the words fit.
    @MainActor
    func testOverlayAt320PointsAndAX3() {
        let app = launchCapture("recording", contentSize: Self.ax3,
                                extra: ["-AtumScriptedCaptureWidth", "320", "-AtumScriptedCaptureElapsed", "575"])
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(cover.frame.width, 320 + Self.framePoints)
        XCTAssertGreaterThan(cover.frame.height, app.windows.firstMatch.frame.height * 0.8)
        keepScreenshot("c3-overlay-320-ax3-warning", of: app)
        cover.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        let stopped = NSPredicate(format: "label != 'Stop and send'")
        expectation(for: stopped, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(probe(app, "stops"), "1")
    }

    /// Tapping the separated Cancel button discards the live recording without
    /// triggering the full-screen stop-and-send backdrop.
    @MainActor
    func testCancelButtonDiscardsWithoutStopping() {
        let app = launchCapture("recording")
        let cover = overlay(app)
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        let cancel = app.buttons["capture.overlay.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: cover)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(probe(app, "stops"), "0")
        XCTAssertEqual(probe(app, "overlayCancels"), "1")
    }
}
