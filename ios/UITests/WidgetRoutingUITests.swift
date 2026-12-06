import CryptoKit
import Foundation
import XCTest

final class WidgetRoutingUITests: AtumUITestCase {
    @MainActor
    func testChatURLReceivedDuringBootAndHomeURLReturnToRoster() {
        let app = launchWidgetHost()
        app.open(chatURL("!widget-route:example.test"))
        XCTAssertTrue(app.staticTexts["widget.scripted.held"].waitForExistence(timeout: 5))
        app.buttons["widget.scripted.restore"].tap()
        XCTAssertTrue(app.staticTexts["widget.scripted.chat"].waitForExistence(timeout: 5))
        app.open(URL(string: "atum-widget://home")!)
        XCTAssertTrue(app.buttons["widget.scripted.room"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testWithheldChatURLReturnsToRoster() {
        let app = launchWidgetHost()
        app.buttons["widget.scripted.restore"].tap()
        app.buttons["widget.scripted.room"].tap()
        XCTAssertTrue(app.staticTexts["widget.scripted.chat"].waitForExistence(timeout: 5))
        app.open(chatURL("!widget-withheld:example.test"))
        XCTAssertTrue(app.buttons["widget.scripted.room"].waitForExistence(timeout: 5))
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
