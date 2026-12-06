import CryptoKit
import Foundation
import XCTest

final class WidgetRoutingUITests: AtumUITestCase {
    /// The chat URL arrives with the launch, before the session restores
    /// (`XCUIApplication.open(_:)` cold-launches the app with it), and is
    /// held until Restore. The home URL then reaches the running, restored
    /// app and pops the chat back to the roster.
    @MainActor
    func testChatURLReceivedDuringBootAndHomeURLReturnToRoster() {
        let app = launchWidgetHost()
        app.open(chatURL("!widget-route:example.test"))
        XCTAssertTrue(app.staticTexts["widget.scripted.held"].waitForExistence(timeout: 5))
        app.buttons["widget.scripted.restore"].tap()
        XCTAssertTrue(app.staticTexts["widget.scripted.chat"].waitForExistence(timeout: 5))
        openWhileRunning(URL(string: "atum-widget://home")!, in: app)
        XCTAssertTrue(app.buttons["widget.scripted.room"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testWithheldChatURLReturnsToRoster() {
        let app = launchWidgetHost()
        app.buttons["widget.scripted.restore"].tap()
        app.buttons["widget.scripted.room"].tap()
        XCTAssertTrue(app.staticTexts["widget.scripted.chat"].waitForExistence(timeout: 5))
        openWhileRunning(chatURL("!widget-withheld:example.test"), in: app)
        XCTAssertTrue(app.buttons["widget.scripted.room"].waitForExistence(timeout: 5))
    }

    /// Delivers `url` to the app that is already running, as a widget tap on
    /// a live session does. `XCUIApplication.open(_:)` cannot: it terminates
    /// the app and cold-launches it with the URL, so the restored session the
    /// test set up is gone (the host is back at Restore session). The system
    /// open activates the running process instead.
    @MainActor
    private func openWhileRunning(_ url: URL, in app: XCUIApplication) {
        XCUIDevice.shared.system.open(url)
        // A custom scheme opened from another process may ask first.
        let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
        if confirm.waitForExistence(timeout: 2) { confirm.tap() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
    }

    @MainActor
    private func launchWidgetHost() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AtumScripted", "widget-route"]
        app.launch()
        return app
    }

    private func chatURL(_ roomID: String) -> URL {
        let generation = "a" + String(repeating: "0", count: 63)
        let hash = SHA256.hash(data: Data(("widget-room-v1" + generation + roomID).utf8))
        let key = Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "atum-widget://chat?room=" + key)!
    }
}
