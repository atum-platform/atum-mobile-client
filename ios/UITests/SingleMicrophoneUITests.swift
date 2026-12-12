import AtumChat
import XCTest

/// One microphone (owner, 2026-12-12): the composer's only mic records a
/// voice note, reviewed and sent through the existing voice-note path. The
/// separate in-app dictation control is retired; the keyboard's own
/// dictation is the system's and is not drawn by the app. A room without a
/// voice-note transport draws no mic at all, never one that cannot send.
///
/// `-AtumScriptedVoiceNote` gives the scripted chat the real `VoiceNoteEngine`
/// on a tone recorder (`VoiceNoteUITests`). Written as a new file, not in the
/// RD-1-owned shared test files.
final class SingleMicrophoneUITests: TranscriptUITestCase {
    @MainActor
    private func launch(_ scenario: ScriptedScenario, voiceNotes: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: scenario)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
            + (voiceNotes ? [AtumLaunchArguments.scriptedVoiceNoteFlag] : [])
        app.launch()
        return app
    }

    @MainActor
    private func mics(_ app: XCUIApplication) -> Int {
        [AccessibilityID.voiceNoteStart, AccessibilityID.composerMic]
            .filter { element(app, $0).exists }.count
    }

    @MainActor
    func testPeopleAndAssistantChatsDrawExactlyOneMicThatRecordsAVoiceNote() {
        for scenario in [ScriptedScenario.chatPeople, .chatEmpty] {
            let app = launch(scenario, voiceNotes: true)
            let send = element(app, AccessibilityID.composerSend)
            let mic = element(app, AccessibilityID.voiceNoteStart)
            XCTAssertTrue(send.waitForExistence(timeout: 15), boundedHierarchy(app))
            XCTAssertTrue(mic.waitForExistence(timeout: 5), "\(scenario): the voice-note mic is drawn")
            XCTAssertFalse(element(app, AccessibilityID.composerMic).exists, "\(scenario): dictation mic is retired")
            XCTAssertEqual(mics(app), 1, "\(scenario): exactly one mic")
            keepScreenshot("single-mic-\(scenario.rawValue)", of: app)

            // The one mic records a voice note: the ledge replaces the pill.
            mic.tap()
            XCTAssertTrue(element(app, AccessibilityID.voiceNoteStop).waitForExistence(timeout: 5),
                          "\(scenario): the mic did not start a voice note")
            element(app, AccessibilityID.voiceNoteDiscard).tap()
            XCTAssertTrue(send.waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    @MainActor
    func testARoomWithoutAVoiceNoteTransportDrawsNoMic() {
        let app = launch(.chatEmpty, voiceNotes: false)
        XCTAssertTrue(element(app, AccessibilityID.composerSend).waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertEqual(mics(app), 0, "no mic without a voice-note transport")
    }

    @MainActor
    func testADraftHidesTheMicAndNoDictationMicTakesItsPlace() {
        let app = launch(.chatPeople, voiceNotes: true)
        let mic = element(app, AccessibilityID.voiceNoteStart)
        XCTAssertTrue(mic.waitForExistence(timeout: 15), boundedHierarchy(app))
        let field = element(app, AccessibilityID.composerField)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15), "the keyboard did not open")
        field.typeText("xin chào")
        XCTAssertTrue(mic.waitForNonExistence(timeout: 5), "a draft hides the voice-note mic (desktop)")
        XCTAssertEqual(mics(app), 0, "no second mic appears with a draft")
    }
}
