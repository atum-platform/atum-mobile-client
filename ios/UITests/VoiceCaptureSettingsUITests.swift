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

    @MainActor
    func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let gone = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: element)],
                                timeout: timeout) == .completed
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
        XCTAssertTrue(element(app, "capture.settings.intro").label.contains("send directly to Raymond"))

        let allowMic = element(app, "capture.setup.microphone.allow")
        XCTAssertTrue(allowMic.waitForExistence(timeout: 2))
        XCTAssertFalse(element(app, "capture.setup.consent.allow").label.isEmpty)
        allowMic.tap()
        XCTAssertTrue(waitForAbsence(allowMic))

        let consent = element(app, "capture.setup.consent.allow")
        XCTAssertTrue(reveal(consent, in: app))
        consent.tap()
        XCTAssertTrue(waitForAbsence(consent))
        // REQ-CAPTURE-DELIVERY-01: the exact provider is named before any grant.
        let provider = element(app, "capture.setup.consent.disclosure.provider")
        XCTAssertTrue(provider.waitForExistence(timeout: 3))
        XCTAssertEqual(provider.label, "Transcribe with OpenRouter?")
        let confirm = element(app, "capture.setup.consent.disclosure.confirm")
        XCTAssertTrue(reveal(confirm, in: app))
        confirm.tap()
        XCTAssertTrue(waitForAbsence(confirm))
        XCTAssertFalse(element(app, "capture.setup.room.create").exists, "Hermes-native setup creates no separate capture room")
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
        XCTAssertTrue(body.label.hasPrefix("Voice captures are sent directly to your cloud assistant"))
        XCTAssertEqual(element(app, "capture.setup.consent.title").label, "Allow voice transcription")
        XCTAssertFalse(element(app, "capture.setup.room.create").exists, "Hermes-native setup has no separate room step")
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
        let chat = element(app, "capture.status.openChat")
        XCTAssertTrue(reveal(chat, in: app))
        XCTAssertEqual(chat.label, "Open Raymond chat")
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
    func testHeldRecordingShowsRoomAndWaitsForOwnerConfirmation() {
        let app = launchCapture("held", page: true)
        let check = element(app, "capture.held.recovery.check")
        XCTAssertTrue(reveal(check, in: app))
        check.tap()
        let room = element(app, "capture.held.recovery.room")
        XCTAssertTrue(room.waitForExistence(timeout: 5))
        XCTAssertEqual(room.label, "!recovery:atum.test")
        let cancel = element(app, "capture.held.recovery.cancel")
        XCTAssertTrue(reveal(cancel, in: app))
        cancel.tap()
        XCTAssertTrue(reveal(check, in: app))
        check.tap()
        let confirm = element(app, "capture.held.recovery.confirm")
        XCTAssertTrue(reveal(confirm, in: app))
        XCTAssertTrue(confirm.label.contains("Raymond"))
        confirm.tap()
        XCTAssertTrue(waitForAbsence(confirm))
        XCTAssertTrue(reveal(element(app, "capture.status.waiting"), in: app))
    }

    @MainActor
    func testHeldTooLargeOffersShareAndDelete() {
        let app = launchCapture("held", page: true)
        let reasons = app.descendants(matching: .any).matching(identifier: "capture.held.reason")
        let share = element(app, "capture.held.share")
        XCTAssertTrue(reveal(share, in: app))
        // Scroll to the button below both held rows so the lazy List materializes
        // the second held row even after the shorter 3-step setup section.
        XCTAssertTrue(reveal(element(app, "capture.status.openChat"), in: app))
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
        let sentences = (0..<2).map { "capture.privacy.\($0)" }
        for id in ["capture.command.stop", "capture.setup.button"] + sentences {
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

}

/// Owner report on 1.0.17: "I can't find my recordings". The Voice capture
/// row lived only inside Settings › Notifications and vanished whenever the
/// owner-bound page did not exist yet, which is every cold start until the
/// delivery session attaches. These walk that cold start on the scripted
/// shell (`ScriptedCaptureHistoryShell`: the real tab bar hero, the
/// recorder's blocked-state screen, the Settings sheet and the Voice capture
/// page over a real `CaptureQueue` an earlier build left behind):
/// - the recorder's own entry reaches the recordings without recording,
///   sending or granting anything, and the read writes nothing to the store;
/// - a v1 recording queued by the earlier build (older account generation,
///   no target) is listed, another account's recording is not;
/// - the Settings index carries Voice capture at the top level;
/// - with no identifiable account the page says the recordings are
///   unavailable and lists nothing.
final class VoiceCaptureHistoryColdStartUITests: VoiceCaptureUITestCase {
    private let probeFolder = TranscriptUITestCase.liveEvidence
        .appendingPathComponent("probe/\(UUID().uuidString)", isDirectory: true)

    @MainActor
    private func launchShell(_ state: String) -> XCUIApplication {
        launchCapture(state, extra: ["-AtumUITestProbeDir", probeFolder.path])
    }

    /// `capture-history.txt` without its timestamps.
    private func historyProbe() -> [String] {
        let url = probeFolder.appendingPathComponent("capture-history.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            line.split(separator: " ", maxSplits: 1).last.map(String.init)
        }
    }

    @MainActor
    private func hero(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "phone.tab.voiceCapture").firstMatch
    }

    @MainActor
    private func openRecordingsFromRecorder(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let hero = hero(app)
        XCTAssertTrue(hero.waitForExistence(timeout: 15), "no voice hero", file: file, line: line)
        hero.tap()
        XCTAssertTrue(element(app, "capture.attention").waitForExistence(timeout: 3),
                      "the recorder did not show its blocked state", file: file, line: line)
        let open = element(app, "capture.attention.openRecordings")
        XCTAssertTrue(open.waitForExistence(timeout: 2), "the recorder offers no way to the recordings",
                      file: file, line: line)
        XCTAssertEqual(open.label, "See recordings", file: file, line: line)
        open.tap()
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 5),
                      "See recordings did not open Voice capture", file: file, line: line)
    }

    @MainActor
    func testActionButtonHistoryCanOpenBeforeTabsMount() {
        let app = launchCapture("history-legacy", extra: ["-AtumScriptedCaptureBootWithoutTabs"])
        let seeRecordings = element(app, "capture.attention.openRecordings")
        XCTAssertTrue(seeRecordings.waitForExistence(timeout: 15))
        XCTAssertFalse(hero(app).exists)
        seeRecordings.tap()
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "capture.recording.delivery").exists)
    }

    @MainActor
    func testColdStartRecorderEntryListsTheLegacyRecordingWithoutWriting() {
        let app = launchShell("history-legacy")
        openRecordingsFromRecorder(app)

        XCTAssertTrue(element(app, "capture.history.connecting").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "capture.history.connecting").label.hasPrefix("Showing recordings saved on this iPhone"))
        let deliveries = app.descendants(matching: .staticText).matching(identifier: "capture.recording.delivery")
        let held = deliveries.matching(NSPredicate(format: "label == %@",
                                                   "Allow voice transcription to send this recording.")).firstMatch
        let legacy = deliveries.matching(NSPredicate(format: "label == %@", "On this iPhone · waiting to send")).firstMatch
        XCTAssertTrue(held.waitForExistence(timeout: 10))
        XCTAssertTrue(legacy.waitForExistence(timeout: 10))
        XCTAssertLessThan(held.frame.minY, legacy.frame.minY, "newer recording first")
        let whens = app.descendants(matching: .any).matching(identifier: "capture.recording.when")
        XCTAssertTrue(whens.element(boundBy: 1).label.hasSuffix("· Raymond"), whens.element(boundBy: 1).label)
        keepScreenshot("history-cold-start-legacy", of: app)

        // Recovery stays (Share, Delete); nothing that records, sends or consents.
        XCTAssertTrue(element(app, "capture.held.share").exists)
        XCTAssertTrue(element(app, "capture.held.delete").exists)
        for absent in ["capture.held.allowTranscription", "capture.setup.microphone", "capture.setup.consent.allow",
                       "capture.status.tryNow", "capture.status.openChat", "capture.liveActivities.off"] {
            XCTAssertFalse(element(app, absent).exists, "\(absent) is offered before delivery attaches")
        }
        let waiting = element(app, "capture.status.waiting")
        XCTAssertTrue(reveal(waiting, in: app))
        XCTAssertEqual(waiting.label, "1 waiting to send")

        // Opening and reading wrote nothing: every read saw the store as seeded.
        let reads = historyProbe().filter { $0.hasPrefix("read ") }
        XCTAssertGreaterThanOrEqual(reads.count, 2, "\(historyProbe())")
        XCTAssertTrue(reads.allSatisfy { $0.hasPrefix("read access=historyOnly rows=2 held=1 ") }, "\(reads)")
        let stores = Set(reads.compactMap { $0.components(separatedBy: "store=").last })
        XCTAssertEqual(stores.count, 1, "the store changed while the history was read: \(reads)")
        XCTAssertFalse(historyProbe().contains { $0.hasPrefix("write ") }, "\(historyProbe())")

        // Back on Notifications the row is there, and says what waits on the owner.
        app.navigationBars.buttons.firstMatch.tap()
        let row = element(app, "account.settings.voiceCapture")
        XCTAssertTrue(row.waitForExistence(timeout: 3), "the Notifications row disappeared")
        XCTAssertEqual(row.label, "Voice capture, Action needed · 1")

        // The existing recovery control still works when the owner asks for it.
        row.tap()
        let history = app.collectionViews["capture.settings"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        let delete = history.buttons["capture.held.delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        if !delete.isHittable { history.swipeUp() }
        XCTAssertTrue(delete.isHittable)
        delete.tap()
        XCTAssertTrue(waitForAbsence(held))
        XCTAssertTrue(legacy.exists)
        XCTAssertEqual(historyProbe().filter { $0.hasPrefix("write ") },
                       ["write delete 1e9ac1e0-0000-4000-8000-0000000000b2"])
    }

    @MainActor
    func testSettingsIndexOpensVoiceCaptureAtTopLevel() {
        let app = launchShell("history-legacy")
        let settings = element(app, "capture.history.home.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let row = element(app, "account.settings.index.voiceCapture")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "the Settings index has no Voice capture row")
        XCTAssertEqual(row.label, "Voice capture, Action needed · 1")
        XCTAssertTrue(element(app, "account.settings.index.notifications").exists)
        XCTAssertLessThan(element(app, "account.settings.index.notifications").frame.minY, row.frame.minY,
                          "Voice capture sits right after Notifications")
        row.tap()
        XCTAssertTrue(element(app, "capture.settings").waitForExistence(timeout: 3))
        let rows = app.descendants(matching: .any).matching(identifier: "capture.recording")
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: rows)
        waitForExpectations(timeout: 3)
        XCTAssertFalse(historyProbe().contains { $0.hasPrefix("write ") }, "\(historyProbe())")
    }

    @MainActor
    func testUnidentifiedAccountShowsUnavailableAndListsNothing() {
        let app = launchShell("history-locked")
        openRecordingsFromRecorder(app)
        let locked = element(app, "capture.history.locked")
        XCTAssertTrue(locked.waitForExistence(timeout: 3), "no locked explanation")
        XCTAssertEqual(locked.label, "Recordings can’t be shown right now. Unlock your iPhone and make sure"
                       + " you’re signed in to Atum, then try again.")
        XCTAssertFalse(element(app, "capture.recording").exists, "a locked page listed a recording")
        XCTAssertFalse(element(app, "capture.history.connecting").exists)
        XCTAssertFalse(element(app, "capture.held").exists)
        XCTAssertFalse(element(app, "capture.setup.microphone").exists)
        keepScreenshot("history-cold-start-locked", of: app)

        app.navigationBars.buttons.firstMatch.tap()
        let row = element(app, "account.settings.voiceCapture")
        XCTAssertTrue(row.waitForExistence(timeout: 3), "the Notifications row disappeared while locked")
        XCTAssertEqual(row.label, "Voice capture, Unavailable")
        app.navigationBars.buttons.firstMatch.tap()
        let index = element(app, "account.settings.index.voiceCapture")
        XCTAssertTrue(index.waitForExistence(timeout: 3), "the Settings index lost Voice capture while locked")
        XCTAssertEqual(index.label, "Voice capture, Unavailable")

        let reads = historyProbe().filter { $0.hasPrefix("read ") }
        XCTAssertFalse(reads.isEmpty)
        XCTAssertTrue(reads.allSatisfy { $0.hasPrefix("read access=locked rows=0 held=0 ") }, "\(reads)")
        XCTAssertFalse(historyProbe().contains { $0.hasPrefix("write ") }, "\(historyProbe())")
    }
}
