import AtumChat
import XCTest

/// W4-AG2: the agent's Screen (desktop #181) from Watch on the working line,
/// in light, dark and AX-XL. Scripted only: `-AtumScriptedAgentScreen <mode>`
/// on `chat.agent-desk` drives the real page with a synthetic RGBX frame and
/// records actions and input in the UI probe (`agent-screen.txt`).
final class AgentScreenUITests: TranscriptUITestCase {
    private static let axXL = "UICTContentSizeCategoryAccessibilityXL"

    @MainActor
    private func launch(mode: String, size: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.chatAgentDesk.rawValue)
            + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-UIPreferredContentSizeCategoryName", size,
               "-AtumScriptedAgentScreen", mode]
            + probeArguments
        app.launch()
        return app
    }

    @MainActor
    private func openScreen(_ app: XCUIApplication) {
        let watch = element(app, "chat.agentScreen.watch")
        XCTAssertTrue(watch.wait(for: \.isHittable, toEqual: true, timeout: 20), boundedHierarchy(app))
        XCTAssertEqual(watch.label, "Watch")
        let page = element(app, "agentScreen.page")
        watch.tap()
        if !page.waitForExistence(timeout: 8), watch.exists, watch.isHittable {
            watch.tap()
        }
        XCTAssertTrue(page.waitForExistence(timeout: 12), boundedHierarchy(app))
    }

    @MainActor
    private func wait(_ element: XCUIElement, label: String, timeout: TimeInterval = 12) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label),
                                                    object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    func testWatchTakeOverAndHandBackAndContinueInLightDarkAndAXXL() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone layout")
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        let runs: [(String, XCUIDevice.Appearance, String)] = [
            ("light", .light, "UICTContentSizeCategoryL"),
            ("dark", .dark, "UICTContentSizeCategoryL"),
            ("ax-xl", .light, Self.axXL),
        ]
        for (tag, appearance, size) in runs {
            XCUIDevice.shared.appearance = appearance
            let app = launch(mode: "watching", size: size)
            openScreen(app)

            let canvas = element(app, "agentScreen.canvas")
            XCTAssertTrue(canvas.waitForExistence(timeout: 5), boundedHierarchy(app))
            XCTAssertEqual(canvas.label, "Screen", "the frame is one image named by the tab")
            let chip = element(app, "agentScreen.chip")
            XCTAssertTrue(wait(chip, label: "Atum is using the screen"), chip.label)
            let primary = element(app, "agentScreen.primary")
            XCTAssertEqual(primary.label, "Take over")
            XCTAssertTrue(element(app, "agentScreen.reconnect").isHittable, "Reconnect: \(tag)")
            XCTAssertEqual(element(app, "agentScreen.reconnect").label, "Reconnect")
            XCTAssertTrue(element(app, "agentScreen.line").label.hasPrefix("Atum's browser in the cloud."))
            let back = app.navigationBars.buttons.matching(identifier: "agentScreen.back").firstMatch
            XCTAssertEqual(back.label, "Back to the chat")
            XCTAssertFalse(element(app, "agentScreen.keyboard").exists, "no keyboard while watching")
            keepScreenshot("w4-ag2-watch-\(tag)", of: app)

            primary.tap()
            XCTAssertTrue(wait(chip, label: "You're in control"), chip.label)
            XCTAssertTrue(wait(primary, label: "Hand back and continue"), primary.label)
            XCTAssertEqual(element(app, "agentScreen.line").label, "Atum waits while you're in control.")
            let keyboard = element(app, "agentScreen.keyboard")
            XCTAssertTrue(keyboard.waitForExistence(timeout: 2), boundedHierarchy(app))
            XCTAssertEqual(keyboard.label, "Keyboard")
            XCTAssertTrue(keyboard.isHittable, "Keyboard: \(tag)")
            let previousTaps = pointerEvents().count
            canvas.tap()
            XCTAssertTrue(waitFor(3) { self.pointerEvents().count >= previousTaps + 3 })
            let tap = pointerEvents().dropFirst(previousTaps)
            XCTAssertEqual(tap.map { $0.last }, ["0", "1", "0"])
            XCTAssertTrue(tap.allSatisfy { $0.dropLast() == tap.first?.dropLast() })

            let size = canvas.frame.size
            XCTAssertGreaterThan(size.height, size.width * 800 / 1280, "the centered frame has a vertical letterbox")
            let beforeDrag = pointerEvents().count
            let center = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let letterbox = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            center.press(forDuration: 0.1, thenDragTo: letterbox)
            XCTAssertTrue(waitFor(3) {
                let drag = self.pointerEvents().dropFirst(beforeDrag)
                return drag.count >= 3 && drag.last?.last == "0"
            })
            let drag = Array(pointerEvents().dropFirst(beforeDrag))
            XCTAssertEqual(drag.first?.last, "0")
            XCTAssertFalse(drag.dropFirst().dropLast().isEmpty)
            XCTAssertTrue(drag.dropFirst().dropLast().allSatisfy { $0.last == "1" })
            XCTAssertEqual(drag.last?.last, "0")
            XCTAssertEqual(drag.last?.dropLast(), drag.dropLast().last?.dropLast(),
                           "release in the letterbox uses the last accepted framebuffer position")
            keepScreenshot("w4-ag2-control-\(tag)", of: app)

            primary.tap()
            XCTAssertTrue(waitFor(3) {
                self.probeLines("agent-screen.txt").contains { $0.text == "hand back and continue" }
            })
            XCTAssertTrue(wait(chip, label: "Atum is using the screen"), chip.label)
            XCTAssertTrue(wait(primary, label: "Take over"), primary.label)

            back.tap()
            XCTAssertTrue(element(app, "chat.agentScreen.watch").waitForExistence(timeout: 5), boundedHierarchy(app))
            XCTAssertTrue(waitFor(3) { self.probeLines("agent-screen.txt").contains { $0.text == "close" } },
                          "closing the Screen closes the viewer and sends nothing")
            app.terminate()
        }
    }

    @MainActor
    private func pointerEvents() -> [[Substring]] {
        probeLines("agent-screen.txt").map { $0.text.split(separator: " ") }.filter { $0.first == "pointer" }
    }

    @MainActor
    func testLegacyEncryptedChatHandsBackPlainlyAndSaysHowToContinue() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone layout")
        let app = launch(mode: "legacy")
        openScreen(app)
        let primary = element(app, "agentScreen.primary")
        XCTAssertTrue(wait(primary, label: "Hand back"), primary.label)
        XCTAssertEqual(element(app, "agentScreen.chip").label, "You're in control")
        XCTAssertEqual(element(app, "agentScreen.line").label,
                       "Hand back, then reply in the chat so Atum carries on.")
        keepScreenshot("w4-ag2-legacy-light", of: app)
        primary.tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("agent-screen.txt").contains { $0.text == "hand back" } })
        XCTAssertFalse(probeLines("agent-screen.txt").contains { $0.text == "hand back and continue" })
    }

    @MainActor
    func testElsewhereLostAndIdleStates() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone layout")
        var app = launch(mode: "elsewhere")
        openScreen(app)
        let chip = element(app, "agentScreen.chip")
        XCTAssertTrue(wait(chip, label: "In control in another window"), chip.label)
        let force = element(app, "agentScreen.force")
        XCTAssertTrue(force.waitForExistence(timeout: 2), boundedHierarchy(app))
        XCTAssertEqual(force.label, "Hand back (force)")
        XCTAssertEqual(element(app, "agentScreen.primary").label, "Take over")
        XCTAssertEqual(element(app, "agentScreen.line").label, "Ends control that was left open")
        keepScreenshot("w4-ag2-elsewhere-light", of: app)
        force.tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("agent-screen.txt").contains { $0.text == "force" } })
        app.terminate()

        app = launch(mode: "lost")
        openScreen(app)
        let lost = element(app, "agentScreen.lost")
        XCTAssertTrue(lost.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertEqual(lost.label, "The screen stopped updating.")
        XCTAssertEqual(element(app, "agentScreen.retry").label, "Reconnect")
        keepScreenshot("w4-ag2-lost-light", of: app)
        element(app, "agentScreen.retry").tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("agent-screen.txt").contains { $0.text == "reconnect" } })
        app.terminate()

        app = launch(mode: "idle")
        openScreen(app)
        let card = element(app, "agentScreen.card")
        XCTAssertTrue(card.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertEqual(card.label, "Atum's screen opens here when it starts using the browser.")
        keepScreenshot("w4-ag2-idle-light", of: app)
    }
}
