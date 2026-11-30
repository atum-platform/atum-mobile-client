import AtumChat
import XCTest

/// R17 VN2: voice notes as desktop draws them at `2ee373b7`
/// (`voice-note/composer.tsx`, `player.tsx`), checked as rendered on the real
/// `ChatScreen`. `-AtumScriptedVoiceNote` gives the scripted chat the real
/// `VoiceNoteEngine` on a tone recorder: no microphone, the production
/// minimum length, Ogg Opus encoding, review and send.
///
/// - The record control sits beside Send and never takes its place; typing
///   hides it and Send keeps its frame.
/// - Record, then Stop, then review with a player, then Discard (or Send):
///   Discard leads the ledge, the player sits between, Send is the round
///   button at the trailing edge.
/// - The half-second minimum and every error line are unit-tested
///   (`VoiceNotePresentationTests`, `VoiceNoteEngineTests`): a UI tap cannot
///   reliably stop a recording inside half a second.
/// - Timeline notes play in their bubbles, sent and received.
final class VoiceNoteUITests: TranscriptUITestCase {
    @MainActor
    private func launch(_ scenario: ScriptedScenario, voiceNotes: Bool = true, send: String? = nil,
                        size: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: scenario)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", size]
            + probeArguments
            + (voiceNotes ? [AtumLaunchArguments.scriptedVoiceNoteFlag] : [])
            + (send.map { [AtumLaunchArguments.scriptedVoiceNoteSendFlag, $0] } ?? [])
        app.launch()
        return app
    }

    /// Record about a second, then Stop, and wait for review's Send.
    @MainActor
    private func recordANote(_ app: XCUIApplication) -> XCUIElement {
        let record = element(app, AccessibilityID.voiceNoteStart)
        XCTAssertTrue(record.waitForExistence(timeout: 15), boundedHierarchy(app))
        record.tap()
        let time = element(app, AccessibilityID.voiceNoteTime)
        XCTAssertTrue(time.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { time.label == "0:01" }, "the elapsed time runs: \(time.label)")
        element(app, AccessibilityID.voiceNoteStop).tap()
        let send = element(app, AccessibilityID.voiceNoteSend)
        XCTAssertTrue(send.waitForExistence(timeout: 10), boundedHierarchy(app))
        return send
    }

    @MainActor
    func testRecordSitsBesideSendAndNeverReplacesIt() {
        let app = launch(.chatPeople)
        let send = element(app, AccessibilityID.composerSend)
        let record = element(app, AccessibilityID.voiceNoteStart)
        XCTAssertTrue(send.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(record.waitForExistence(timeout: 5), "an admitted room offers Record beside Send")
        XCTAssertEqual(record.label, "Record voice note")
        XCTAssertLessThan(record.frame.maxX, send.frame.minX + 1, "Record is before Send")
        XCTAssertEqual(record.frame.midY, send.frame.midY, accuracy: Self.framePoints, "one controls row")
        XCTAssertEqual(send.frame.width, send.frame.height, accuracy: 0.5, "Send is still the circle")
        let idle = send.frame
        keepScreenshot("r17-vn2-record-beside-send", of: app)

        let field = element(app, AccessibilityID.composerField)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15), "the keyboard did not open")
        field.typeText("xin chào")
        XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertTrue(record.waitForNonExistence(timeout: 5), "a draft hides Record (desktop)")
        XCTAssertEqual(send.frame.maxX, idle.maxX, accuracy: 0.5, "Send does not move")
        XCTAssertEqual(send.frame.width, idle.width, accuracy: 0.5, "Send does not resize")
    }

    @MainActor
    func testRecordStopReviewThenDiscardInDesktopOrder() {
        let app = launch(.chatPeople)
        let record = element(app, AccessibilityID.voiceNoteStart)
        XCTAssertTrue(record.waitForExistence(timeout: 15), boundedHierarchy(app))
        record.tap()

        // Recording: Discard, the elapsed time and meter, then Stop as the round button.
        let ledge = element(app, AccessibilityID.voiceNoteLedge)
        let stop = element(app, AccessibilityID.voiceNoteStop)
        let discard = element(app, AccessibilityID.voiceNoteDiscard)
        XCTAssertTrue(stop.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(ledge.exists)
        XCTAssertFalse(element(app, AccessibilityID.composerField).exists, "the ledge replaces the field")
        XCTAssertFalse(element(app, AccessibilityID.composerSend).exists, "the ledge replaces the composer row")
        XCTAssertEqual(stop.label, "Stop recording")
        XCTAssertEqual(discard.label, "Discard voice note")
        let time = element(app, AccessibilityID.voiceNoteTime)
        XCTAssertTrue(time.waitForExistence(timeout: 3))
        XCTAssertTrue(waitFor(5) { time.label == "0:01" }, "the elapsed time runs: \(time.label)")
        XCTAssertLessThan(discard.frame.maxX, time.frame.minX)
        XCTAssertLessThan(time.frame.maxX, stop.frame.minX)
        keepScreenshot("r17-vn2-recording", of: app)

        stop.tap()
        // Review: Discard, the player, then Send.
        let play = element(app, AccessibilityID.voiceNotePlay)
        let send = element(app, AccessibilityID.voiceNoteSend)
        XCTAssertTrue(play.waitForExistence(timeout: 10), boundedHierarchy(app))
        XCTAssertTrue(send.exists)
        XCTAssertFalse(stop.exists)
        XCTAssertEqual(play.label, "Play voice note")
        XCTAssertEqual(send.label, "Send voice note")
        XCTAssertTrue(send.isEnabled)
        XCTAssertLessThan(discard.frame.maxX, play.frame.minX)
        XCTAssertLessThan(play.frame.maxX, send.frame.minX)
        XCTAssertEqual(send.frame.width, send.frame.height, accuracy: 0.5, "Send is the round button")
        keepScreenshot("r17-vn2-review", of: app)

        play.tap()
        XCTAssertTrue(waitFor(3) { play.label == "Pause voice note" }, "the review plays: \(play.label)")
        keepScreenshot("r17-vn2-review-playing", of: app)

        discard.tap()
        XCTAssertTrue(ledge.waitForNonExistence(timeout: 5), "Discard closes the ledge")
        XCTAssertTrue(element(app, AccessibilityID.composerField).exists, "the composer is back")
        XCTAssertTrue(element(app, AccessibilityID.composerSend).exists, "Send is back")
        XCTAssertTrue(probeLines("voice-note.txt").isEmpty, "a discarded note is never sent")
    }

    @MainActor
    func testReviewSendSendsTheNoteAndClearsTheLedge() {
        let app = launch(.chatPeople)
        let record = element(app, AccessibilityID.voiceNoteStart)
        XCTAssertTrue(record.waitForExistence(timeout: 15), boundedHierarchy(app))
        record.tap()
        let time = element(app, AccessibilityID.voiceNoteTime)
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(5) { time.label == "0:01" })
        element(app, AccessibilityID.voiceNoteStop).tap()
        let send = element(app, AccessibilityID.voiceNoteSend)
        XCTAssertTrue(send.waitForExistence(timeout: 10), boundedHierarchy(app))
        send.tap()
        XCTAssertTrue(element(app, AccessibilityID.voiceNoteLedge).waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitFor(3) { self.probeLines("voice-note.txt").last?.text == "sent true none" })
        XCTAssertTrue(element(app, AccessibilityID.composerSend).exists)
    }

    /// Fix r2, finding 4: at AX5 the send error reads on its own line under
    /// the Discard, player and Send row, never squeezed into it.
    @MainActor
    func testSendFailedAtAX5PutsTheErrorUnderTheRow() {
        let app = launch(.chatPeople, send: "fail", size: "UICTContentSizeCategoryAccessibilityXXXL")
        let send = recordANote(app)
        send.tap()
        let status = element(app, AccessibilityID.voiceNoteStatus)
        XCTAssertTrue(status.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(3) { self.probeLines("voice-note.txt").last?.text == "failed" })
        XCTAssertEqual(status.label, "Could not send. Try again.", "the export draws desktop English in vi")
        let play = element(app, AccessibilityID.voiceNotePlay)
        let discard = element(app, AccessibilityID.voiceNoteDiscard)
        XCTAssertTrue(play.exists, "the note stays for a retry")
        XCTAssertTrue(send.isEnabled, "Send retries")
        XCTAssertGreaterThanOrEqual(status.frame.minY, max(send.frame.maxY, play.frame.maxY, discard.frame.maxY) - 1,
                                    "the error is under the row")
        XCTAssertLessThan(discard.frame.maxX, play.frame.minX)
        XCTAssertLessThan(play.frame.maxX, send.frame.minX)
        XCTAssertGreaterThan(status.frame.width, send.frame.width * 2, "the error has the ledge's width")
        keepScreenshot("r17-vn2-send-failed-ax5", of: app)
    }

    /// Fix r2, finding 10: "Transcribe with Groq?" holds Send; Not now hides
    /// it and the next Send asks again; OK sends with the provider.
    @MainActor
    func testConsentNotNowAsksAgainOnTheNextSendAndOKSends() {
        let app = launch(.chatPeople, send: "consent")
        let send = recordANote(app)
        send.tap()
        let consent = element(app, AccessibilityID.voiceNoteConsent)
        let ok = element(app, AccessibilityID.voiceNoteConsentOK)
        let notNow = element(app, AccessibilityID.voiceNoteConsentNotNow)
        XCTAssertTrue(consent.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(ok.exists)
        // Wave 4r: desktop's `copies.notNow` is "Not now" in every locale.
        XCTAssertEqual(notNow.label, "Not now")
        XCTAssertFalse(send.isEnabled, "Send waits for an answer")
        keepScreenshot("r17-vn2-consent", of: app)

        notNow.tap()
        XCTAssertTrue(consent.waitForNonExistence(timeout: 5), "Not now hides the question")
        XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        XCTAssertTrue(element(app, AccessibilityID.voiceNotePlay).exists, "the note stays")
        XCTAssertFalse(probeLines("voice-note.txt").contains { $0.text.hasPrefix("sent") })

        send.tap()
        XCTAssertTrue(consent.waitForExistence(timeout: 5), "the next Send asks again")
        XCTAssertTrue(waitFor(3) { self.probeLines("voice-note.txt").filter { $0.text == "consent groq" }.count == 2 })
        ok.tap()
        XCTAssertTrue(element(app, AccessibilityID.voiceNoteLedge).waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitFor(3) { self.probeLines("voice-note.txt").last?.text == "sent true groq" })
        XCTAssertTrue(element(app, AccessibilityID.composerSend).exists)
    }

    @MainActor
    func testWithoutAnEngineTheComposerHasNoRecordControl() {
        let app = launch(.chatPeople, voiceNotes: false)
        XCTAssertTrue(element(app, AccessibilityID.composerSend).waitForExistence(timeout: 15))
        XCTAssertFalse(element(app, AccessibilityID.voiceNoteStart).exists)
    }

    @MainActor
    func testTimelineNotesPlayInTheirBubbles() {
        let app = launch(.chatVoiceNotes)
        let received = element(app, AccessibilityID.voiceNoteBubble(id: "chat.voice-notes.0002"))
        let sent = element(app, AccessibilityID.voiceNoteBubble(id: "chat.voice-notes.0003"))
        XCTAssertTrue(received.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(sent.exists)
        XCTAssertEqual(received.label, "Play voice note")
        XCTAssertGreaterThan(sent.frame.midX, received.frame.midX, "my note is on the trailing side")
        keepScreenshot("r17-vn2-timeline", of: app)
        received.tap()
        XCTAssertTrue(waitFor(3) { received.label == "Pause voice note" }, "the note plays: \(received.label)")
        sent.tap()
        XCTAssertTrue(waitFor(3) { sent.label == "Pause voice note" && received.label == "Play voice note" },
                      "one note plays at a time")
        keepScreenshot("r17-vn2-timeline-playing", of: app)
    }
}
