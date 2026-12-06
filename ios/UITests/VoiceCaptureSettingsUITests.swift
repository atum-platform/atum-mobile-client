import AtumChat
import XCTest

/// Lane C3 (action-button-voice §3.5, §3.6): Settings › Voice capture on the
/// scripted host, `-AtumScripted voice-capture -AtumScriptedCaptureState <state>`.
/// The host signs in to nothing; its scripted routes answer cancel, decision
/// and alias calls, and one-point probes (`capture.scripted.*`) report what
/// the page asked for. English copy, default text size unless a test says.
class VoiceCaptureUITestCase: AtumUITestCase {
    /// AX3 (`accessibility-extra-large`).
    static let ax3 = "UICTContentSizeCategoryAccessibilityXL"
    /// Prices, currencies and Proton never appear on these surfaces (§3).
    static let priceText = try! NSRegularExpression(
        pattern: #"[$€£¥₫]|\bUSD\b|\bVND\b|\bProton|\bprice|/\s?mo(nth)?\b|\d+[.,]\d{2}\s?(đ|円|元)"#,
        options: [.caseInsensitive])

    @MainActor
    func launchCapture(_ state: String, page: Bool = false, contentSize: String = "UICTContentSizeCategoryL",
                       extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenarios.voiceCapture)
            + ["-AtumScriptedCaptureState", state,
               "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-UIPreferredContentSizeCategoryName", contentSize]
            + (page ? ["-AtumScriptedCapturePage"] : [])
            + extra
        app.launch()
        return app
    }

    @MainActor func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor func probe(_ app: XCUIApplication, _ name: String) -> String {
        element(app, "capture.scripted." + name).label
    }

    /// Scrolls the page's list until `target` can be tapped.
    @MainActor @discardableResult
    func reveal(_ target: XCUIElement, in app: XCUIApplication) -> Bool {
        let list = app.collectionViews.firstMatch
        for _ in 0..<14 {
            if target.exists && target.isHittable { return true }
            list.swipeUp()
        }
        for _ in 0..<14 {
            if target.exists && target.isHittable { return true }
            list.swipeDown()
        }
        return target.exists && target.isHittable
    }

    /// `reveal`, then short held drags until all of `target` is inside the
    /// list. At AX3 a tall row is hittable while most of it is still off
    /// screen, so `reveal` alone does not bring it fully into view.
    @MainActor @discardableResult
    func revealFully(_ target: XCUIElement, in app: XCUIApplication) -> Bool {
        guard reveal(target, in: app) else { return false }
        let list = app.collectionViews.firstMatch
        for _ in 0..<8 {
            let inner = target.frame
            let outer = list.frame
            let step = outer.height * 0.35
            let distance: CGFloat
            if inner.minY < outer.minY {
                distance = min(outer.minY - inner.minY + 16, step)
            } else if inner.maxY > outer.maxY {
                distance = -min(inner.maxY - outer.maxY + 16, step)
            } else {
                return true
            }
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        return target.frame.minY >= list.frame.minY && target.frame.maxY <= list.frame.maxY
    }

    /// XCUITest frames carry floating-point error from the conversion to
    /// screen coordinates: a 44 pt control at a fractional y reads
    /// 43.99999999999994. A thousandth of a point is far below one pixel, so a
    /// control that is really shorter than 44 pt still fails.
    static let frameRounding: CGFloat = 0.001

    @MainActor
    func openPage(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let row = element(app, "account.settings.voiceCapture")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no Voice capture row", file: file, line: line)
        row.tap()
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 3),
                      "the Voice capture page did not open", file: file, line: line)
    }

    /// Every label on screen, walking the list top to bottom.
    @MainActor
    func allLabels(_ app: XCUIApplication) -> [String] {
        var labels = Set<String>()
        let list = app.collectionViews.firstMatch
        for _ in 0..<10 {
            for text in app.staticTexts.allElementsBoundByIndex where text.exists { labels.insert(text.label) }
            for button in app.buttons.allElementsBoundByIndex where button.exists { labels.insert(button.label) }
            guard list.exists else { break }
            list.swipeUp()
        }
        return Array(labels)
    }

    @MainActor
    func assertNoPriceText(_ labels: [String], file: StaticString = #filePath, line: UInt = #line) {
        for label in labels {
            let range = NSRange(label.startIndex..., in: label)
            XCTAssertNil(Self.priceText.firstMatch(in: label, range: range),
                         "price text on a voice capture surface: \(label)", file: file, line: line)
        }
    }
}

final class VoiceCaptureSettingsUITests: VoiceCaptureUITestCase {
    // MARK: Setup states

    @MainActor
    func testFreshAccountWalksTheSetupStepsToOn() {
        let app = launchCapture("fresh")
        XCTAssertTrue(element(app, "account.settings.voiceCapture").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "account.settings.voiceCapture").label, "Voice capture, Set up")
        openPage(app)
        XCTAssertTrue(element(app, "capture.settings.intro").label.contains("“Raymond, …” asks that assistant"))

        let allowMic = element(app, "capture.setup.microphone.allow")
        XCTAssertTrue(allowMic.waitForExistence(timeout: 2))
        XCTAssertFalse(element(app, "capture.setup.consent.allow").label.isEmpty)
        allowMic.tap()
        XCTAssertTrue(waitForAbsence(allowMic))

        let consent = element(app, "capture.setup.consent.allow")
        XCTAssertTrue(reveal(consent, in: app))
        consent.tap()
        XCTAssertTrue(waitForAbsence(consent))

        let room = element(app, "capture.setup.room.create")
        XCTAssertTrue(reveal(room, in: app))
        XCTAssertEqual(room.label, "Turn on")
        room.tap()
        XCTAssertTrue(waitForAbsence(room))
        let roomBody = element(app, "capture.setup.room.body")
        XCTAssertTrue(roomBody.waitForExistence(timeout: 2))
        XCTAssertEqual(roomBody.label, "Your recordings and their results appear in this chat.")
        XCTAssertEqual(element(app, "capture.setup.room.title").value as? String, "On")
        keepScreenshot("c3-fresh-done", of: app)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "account.settings.voiceCapture").waitForExistence(timeout: 3))
        XCTAssertEqual(element(app, "account.settings.voiceCapture").label, "Voice capture, On")
    }

    @MainActor
    func testMicrophoneDeniedPointsToSettings() {
        let app = launchCapture("mic-denied", page: true)
        let denied = element(app, "capture.setup.microphone.body")
        XCTAssertTrue(denied.waitForExistence(timeout: 10))
        XCTAssertEqual(denied.label, "Microphone access is off for Atum. Turn it on in Settings › Atum.")
        XCTAssertFalse(element(app, "capture.setup.microphone.allow").exists)
        let open = element(app, "capture.setup.microphone.openSettings")
        XCTAssertEqual(open.label, "Open Settings")
        open.tap()
        XCTAssertEqual(probe(app, "openedSettings"), "1")
        keepScreenshot("c3-mic-denied", of: app)
    }

    @MainActor
    func testConsentPendingAsksToRoute() {
        let app = launchCapture("consent-pending", page: true)
        let consent = element(app, "capture.setup.consent.allow")
        XCTAssertTrue(consent.waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "capture.setup.microphone.allow").exists, "the microphone is already allowed")
        let body = element(app, "capture.setup.consent.body")
        XCTAssertTrue(body.label.hasPrefix("Atum transcribes each recording"))
        XCTAssertTrue(body.label.contains("Jev, Atum’s router run through OpenRouter"))
        XCTAssertEqual(element(app, "capture.setup.consent.title").label, "Let Atum route your recordings")
        XCTAssertTrue(element(app, "capture.setup.room.create").exists, "the chat comes after consent")
        keepScreenshot("c3-consent-pending", of: app)
    }

    @MainActor
    func testLiveActivitiesOffShowsItsCard() {
        let app = launchCapture("la-off", page: true)
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 10))
        // The card is the section after setup: below the fold of the lazy list.
        let card = element(app, "capture.liveActivities.off")
        XCTAssertTrue(reveal(card, in: app))
        XCTAssertTrue(card.label.hasPrefix("Live Activities are off for Atum"))
        let openSettings = element(app, "capture.liveActivities.openSettings")
        XCTAssertTrue(reveal(openSettings, in: app))
        openSettings.tap()
        XCTAssertEqual(probe(app, "openedSettings"), "1")
    }

    @MainActor
    func testRoomReadyIsOnWithRulesAndChat() {
        let app = launchCapture("ready")
        XCTAssertTrue(element(app, "account.settings.voiceCapture").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "account.settings.voiceCapture").label, "Voice capture, On")
        openPage(app)
        // The footer sits below the three rules: once it is on screen every
        // rule cell has been materialised by the lazy list.
        XCTAssertTrue(reveal(element(app, "capture.rules.queued"), in: app))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "capture.rules.row").count, 3)
        XCTAssertEqual(element(app, "capture.rules.queued").label,
                       "Tasks wait 10 seconds before they start, so you can stop them.")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'locked'")).firstMatch.exists,
                       "rules.locked is removed in r3")
        let chat = element(app, "capture.status.openChat")
        XCTAssertTrue(reveal(chat, in: app))
        chat.tap()
        XCTAssertEqual(probe(app, "openedChat"), "1")
        XCTAssertTrue(reveal(element(app, "capture.privacy.0"), in: app))
        XCTAssertTrue(element(app, "capture.privacy").exists)
    }

    // MARK: Status

    @MainActor
    func testTwoWaitingThenTryNow() {
        let app = launchCapture("waiting")
        XCTAssertTrue(element(app, "account.settings.voiceCapture").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "account.settings.voiceCapture").label, "Voice capture, 2 waiting to send")
        openPage(app)
        let waiting = element(app, "capture.status.waiting")
        XCTAssertTrue(reveal(waiting, in: app))
        XCTAssertEqual(waiting.label, "2 waiting to send")
        element(app, "capture.status.tryNow").tap()
        XCTAssertTrue(waitForAbsence(waiting))
    }

    @MainActor
    func testRecoveredRecordingAndHeldDelete() {
        let app = launchCapture("recovered", page: true)
        let recovered = element(app, "capture.status.recovered")
        XCTAssertTrue(reveal(recovered, in: app))
        XCTAssertEqual(recovered.label, "1 recording recovered after Atum closed")
        let delete = element(app, "capture.held.delete")
        XCTAssertTrue(reveal(delete, in: app))
        XCTAssertFalse(element(app, "capture.held.share").exists, "an unrecoverable capture has no file to share")
        delete.tap()
        XCTAssertTrue(waitForAbsence(element(app, "capture.held")))
    }

    @MainActor
    func testHeldTooLargeOffersShareAndDelete() {
        let app = launchCapture("held", page: true)
        let reasons = app.descendants(matching: .any).matching(identifier: "capture.held.reason")
        let share = element(app, "capture.held.share")
        XCTAssertTrue(reveal(share, in: app))
        XCTAssertEqual(share.label, "Share recording")
        XCTAssertTrue(share.isEnabled)
        XCTAssertEqual(reasons.firstMatch.label, "Too large to send")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "capture.held.share").count, 1,
                       "only the recording with a staged file can be shared")
        XCTAssertEqual(reasons.count, 2)
        XCTAssertEqual(reasons.element(boundBy: 1).label, "Couldn’t file this recording. It’s still here.")
        XCTAssertFalse(element(app, "capture.status.waiting").exists, "held recordings never count as waiting")
        keepScreenshot("c3-held-too-large", of: app)
        let deletes = app.descendants(matching: .any).matching(identifier: "capture.held.delete")
        XCTAssertEqual(deletes.count, 2)
        deletes.firstMatch.tap()
        let one = NSPredicate(format: "count == 1")
        expectation(for: one, evaluatedWith: app.descendants(matching: .any).matching(identifier: "capture.held"))
        waitForExpectations(timeout: 3)
        XCTAssertFalse(element(app, "capture.held.share").exists)
    }

    @MainActor
    func testSignedOutShowsOnlyTheHeader() {
        let app = launchCapture("signed-out", page: true)
        XCTAssertTrue(element(app, "capture.signedOut").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "capture.signedOut").label, "Sign in to use voice capture.")
        XCTAssertFalse(element(app, "capture.setup.microphone").exists)
        XCTAssertFalse(element(app, "capture.privacy").exists)
    }

    // MARK: Needs your OK (§3.6)

    @MainActor
    func testNeedsOKSendsToTheChosenAssistant() {
        let app = launchCapture("needs-ok")
        XCTAssertTrue(element(app, "account.settings.voiceCapture").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "account.settings.voiceCapture").label, "Voice capture, 1 needs your OK")
        openPage(app)
        let send = element(app, "capture.confirm.send")
        XCTAssertTrue(reveal(send, in: app))
        XCTAssertEqual(send.label, "Send to Raymond")
        XCTAssertTrue(element(app, "capture.confirm.recipient").exists, "two candidates offer a picker")
        XCTAssertEqual(element(app, "capture.confirm.header").label, "1 voice request needs your OK")
        keepScreenshot("c3-needs-ok", of: app)
        send.tap()
        XCTAssertTrue(waitForAbsence(element(app, "capture.confirm")))
        XCTAssertEqual(probe(app, "decisions"), "send:@raymond:atum.test")
    }

    @MainActor
    func testNeedsOKSavesToInbox() {
        let app = launchCapture("needs-ok", page: true)
        let inbox = element(app, "capture.confirm.inbox")
        XCTAssertTrue(reveal(inbox, in: app))
        XCTAssertEqual(inbox.label, "Save to Inbox")
        inbox.tap()
        XCTAssertTrue(waitForAbsence(element(app, "capture.confirm")))
        XCTAssertEqual(probe(app, "decisions"), "inbox:-")
    }

    // MARK: In progress (§3.5 item 4, §2.7)

    @MainActor
    func testQueuedStopCancels() {
        let app = launchCapture("queued", page: true)
        let text = element(app, "capture.command.text")
        XCTAssertTrue(reveal(text, in: app))
        XCTAssertEqual(text.label, "Queued for Raymond")
        let stop = element(app, "capture.command.stop")
        XCTAssertEqual(stop.label, "Stop")
        XCTAssertGreaterThanOrEqual(stop.frame.height, 44 - Self.frameRounding)
        stop.tap()
        XCTAssertTrue(waitForAbsence(stop))
        XCTAssertEqual(text.label, "Cancelled · saved to Inbox")
        XCTAssertEqual(probe(app, "cancels"), "1")
        keepScreenshot("c3-queued-cancelled", of: app)
    }

    @MainActor
    func testDispatchedStopNamesTheAssistant() {
        let app = launchCapture("dispatched", page: true)
        let text = element(app, "capture.command.text")
        XCTAssertTrue(reveal(text, in: app))
        XCTAssertEqual(text.label, "Sent to Raymond")
        let stop = element(app, "capture.command.stop")
        XCTAssertEqual(stop.label, "Stop Raymond")
        stop.tap()
        // 202 stop_requested, then the next scripted status poll reports it stopped.
        let stopped = NSPredicate(format: "label == 'Stopped Raymond.'")
        expectation(for: stopped, evaluatedWith: text)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(element(app, "capture.command.stop").exists)
    }

    // MARK: Spoken names (§3.5 item 7, §2.5)

    @MainActor
    func testSpokenNamesAddAndConflict() {
        let app = launchCapture("ready", page: true)
        let agent = app.descendants(matching: .any).matching(identifier: "capture.aliases.agent").firstMatch
        XCTAssertTrue(reveal(agent, in: app))
        XCTAssertTrue(agent.label.hasPrefix("Raymond"))
        agent.tap()
        XCTAssertTrue(element(app, "capture.aliases.field").waitForExistence(timeout: 3))
        let rows = app.descendants(matching: .any).matching(identifier: "capture.aliases.row")
        XCTAssertEqual(rows.count, 1, "Ray is registered")

        let field = element(app, "capture.aliases.field")
        field.tap()
        field.typeText("Boss")
        element(app, "capture.aliases.add").tap()
        let two = NSPredicate(format: "count == 2")
        expectation(for: two, evaluatedWith: rows)
        waitForExpectations(timeout: 3)

        field.tap()
        field.typeText("Linh")
        element(app, "capture.aliases.add").tap()
        let conflict = element(app, "capture.aliases.conflict")
        XCTAssertTrue(conflict.waitForExistence(timeout: 3))
        XCTAssertEqual(conflict.label, "Another assistant already uses this name.")
        XCTAssertEqual(rows.count, 2, "a conflict keeps the saved names")
        keepScreenshot("c3-aliases-conflict", of: app)

        element(app, "capture.aliases.done").tap()
        XCTAssertTrue(waitForAbsence(element(app, "capture.aliases.sheet")))
        XCTAssertTrue(agent.label.contains("Ray, Boss"))
    }

    // MARK: Words, width and size

    @MainActor
    func testNoPriceTextInAnyState() {
        for state in ["fresh", "needs-ok", "queued", "dispatched", "recovered", "held", "waiting", "la-off"] {
            let app = launchCapture(state, page: true)
            XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 10), state)
            assertNoPriceText(allLabels(app))
            app.terminate()
        }
    }

    @MainActor
    func testFitsA320PointColumnAtAX3() {
        let app = launchCapture("queued", page: true, contentSize: Self.ax3,
                                extra: ["-AtumScriptedCaptureWidth", "320"])
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 10))
        let page = app.collectionViews.firstMatch
        XCTAssertLessThanOrEqual(page.frame.width, 320 + Self.framePoints)
        // The privacy note is one text per sentence: the whole paragraph is
        // taller than the screen at AX3, every sentence must fit on it.
        let sentences = (0..<4).map { "capture.privacy.\($0)" }
        for id in ["capture.command.stop", "capture.setup.button", "capture.rules.queued"] + sentences {
            let target = element(app, id)
            XCTAssertTrue(revealFully(target, in: app), id)
            assertFullyInside(target, page)
            if id == "capture.command.stop" {
                XCTAssertGreaterThanOrEqual(target.frame.height, 44 - Self.frameRounding, "hit target")
                XCTAssertGreaterThanOrEqual(target.frame.width, 44 - Self.frameRounding, "hit target")
            }
        }
        keepScreenshot("c3-320-ax3", of: app)
    }

    @MainActor
    func testSettingsRowAtAX3StacksItsValue() {
        let app = launchCapture("waiting", contentSize: Self.ax3, extra: ["-AtumScriptedCaptureWidth", "320"])
        let row = element(app, "account.settings.voiceCapture")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertEqual(row.label, "Voice capture, 2 waiting to send")
        XCTAssertGreaterThanOrEqual(row.frame.height, 52)
        XCTAssertLessThanOrEqual(row.frame.width, 320 + Self.framePoints)
        assertFullyInside(row, app.collectionViews.firstMatch)
    }

    // MARK: Helpers

    @MainActor
    func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let gone = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: element)],
                                timeout: timeout) == .completed
    }
}
