import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
import XCTest

/// action-button-voice.md §3.2–§3.3: the Live Activity's per-phase presentation, the Stop
/// affordances, the 1,770 s warning boundary, and that every widget, control and the activity
/// configuration instantiate with their registered kinds.
@MainActor
final class VoiceCaptureLiveActivityTests: XCTestCase {
    private typealias Phase = VoiceCaptureAttributes.ContentState.Phase
    private let allPhases: [Phase] = [.recording, .saving, .savedOnPhone, .sending, .needsAction,
                                    .sent, .tooShort, .micBusy, .failed]

    func testPhaseTableMatchesThePlan() {
        let expected: [Phase: (title: String, detail: String?)] = [
            .recording: ("capture.la.recording", "capture.la.tapToSend"),
            .saving: ("capture.la.saving", nil),
            .sent: ("capture.la.sent", "capture.la.sentDetail"),
            .savedOnPhone: ("capture.la.savedOnPhone", "capture.la.originalAccountDetail"),
            .sending: ("capture.la.sending", "capture.la.sendingDetail"),
            .needsAction: ("capture.la.needsAction", "capture.la.needsActionDetail"),
            .tooShort: ("capture.la.tooShort", nil),
            .micBusy: ("capture.la.micBusy", nil),
            .failed: ("capture.la.failed", nil),
        ]
        for phase in allPhases {
            let presentation = VoiceCapturePresentation.phase(phase)
            XCTAssertEqual(presentation.title.key, expected[phase]?.title, "\(phase)")
            XCTAssertEqual(presentation.detail?.key, expected[phase]?.detail, "\(phase)")
            XCTAssertEqual(presentation.stops, phase == .recording, "only a recording capture can be stopped")
            XCTAssertEqual(presentation.showsTimer, phase == .recording)
        }
        XCTAssertFalse(VoiceCapturePresentation.stopNeedsUnlock, "flips only on Gate V1 row 6 evidence")
    }

    func testWarningStartsAt1770SecondsOrWhenStale() {
        let state = WidgetFixtures.activeRecording
        let start = state.startedAt
        XCTAssertEqual(state.endsAt.timeIntervalSince(start), VoiceCaptureTiming.limit)
        XCTAssertEqual(VoiceCaptureTiming.limit, 1_800)
        XCTAssertFalse(VoiceCaptureTiming.isWarning(state, isStale: false, now: start.addingTimeInterval(1_769)))
        XCTAssertTrue(VoiceCaptureTiming.isWarning(state, isStale: false, now: start.addingTimeInterval(1_770)))
        XCTAssertTrue(VoiceCaptureTiming.isWarning(state, isStale: true, now: start))
        XCTAssertFalse(VoiceCaptureTiming.isWarning(WidgetFixtures.captureState(.saving), isStale: true,
                                                    now: start.addingTimeInterval(1_790)))
        XCTAssertEqual(VoiceCaptureTiming.warningDate(startedAt: start), start.addingTimeInterval(1_770))
    }

    func testTimerRangeIsAlwaysOrdered() {
        let start = WidgetFixtures.referenceDate
        let inverted = VoiceCaptureAttributes.ContentState(phase: .recording, startedAt: start,
                                                           endsAt: start.addingTimeInterval(-5))
        XCTAssertEqual(VoiceCaptureTiming.timerRange(inverted), start...start)
        XCTAssertEqual(VoiceCaptureTiming.timerRange(WidgetFixtures.activeRecording),
                       start...start.addingTimeInterval(1_800))
    }

    func testCompactStopURLCarriesOnlyTheCaptureID() throws {
        let url = try XCTUnwrap(VoiceCaptureTiming.stopURL(captureID: WidgetFixtures.captureID.uppercased()))
        XCTAssertEqual(url.absoluteString, "atum-capture://stop?id=\(WidgetFixtures.captureID)")
        XCTAssertNil(VoiceCaptureTiming.stopURL(captureID: "not-a-uuid"))
    }

    func testFinishedPhasesOpenTheRecordingStatusInsteadOfStopping() throws {
        let status = try XCTUnwrap(VoiceCaptureTiming.statusURL(captureID: WidgetFixtures.captureID.uppercased()))
        XCTAssertEqual(status.absoluteString, "atum-capture://status?id=\(WidgetFixtures.captureID)")
        XCTAssertNil(VoiceCaptureTiming.statusURL(captureID: "not-a-uuid"))
        for phase in allPhases {
            let stops = VoiceCapturePresentation.phase(phase).stops
            let url = VoiceCaptureTiming.url(captureID: WidgetFixtures.captureID, stops: stops)
            XCTAssertEqual(url?.host(), stops ? "stop" : "status", "\(phase)")
        }
    }

    func testStopIntentTargetsTheCurrentCapture() {
        let lockScreen = VoiceCaptureStopIntent(captureID: WidgetFixtures.captureID, fromDynamicIsland: false)
        let island = VoiceCaptureStopIntent(captureID: WidgetFixtures.captureID, fromDynamicIsland: true)
        XCTAssertEqual(lockScreen.captureID, WidgetFixtures.captureID)
        XCTAssertFalse(lockScreen.fromDynamicIsland)
        XCTAssertTrue(island.fromDynamicIsland)
    }

    func testLiveActivityViewsRenderEveryPhase() {
        for phase in allPhases {
            for stale in [false, true] {
                let view = VoiceCaptureLockScreenView(captureID: WidgetFixtures.captureID,
                                                      state: WidgetFixtures.captureState(phase), isStale: stale)
                let host = UIHostingController(rootView: view.frame(width: 360, height: 84))
                host.view.frame = CGRect(x: 0, y: 0, width: 360, height: 84)
                host.view.layoutIfNeeded()
                XCTAssertGreaterThan(host.view.intrinsicContentSize.height, 0, "\(phase)")
            }
        }
    }

    func testEveryBundleMemberInstantiatesWithItsKind() {
        XCTAssertEqual(ChatsWidget.kind, "com.atum.mobile.widget.chats")
        XCTAssertEqual(ChatWidget.kind, "com.atum.mobile.widget.chat")
        XCTAssertEqual(AskAtumControl.kind, "com.atum.mobile.control.ask")
        XCTAssertEqual(VoiceCaptureControl.kind, "com.atum.mobile.control.voice-capture")
        _ = ChatsWidget().body
        _ = ChatWidget().body
        _ = AskAtumControl().body
        _ = VoiceCaptureControl().body
        _ = VoiceCaptureLiveActivity().body
        XCTAssertEqual(AskAtumIntent().target, .askAtum, "Ask Atum opens; it never records or sends")
        XCTAssertFalse(VoiceCaptureToggleIntent().isShortcut, "the control starts capture as a control")
        XCTAssertEqual(VoiceCaptureToggleIntent.supportedModes, [.background, .foreground(.dynamic)],
                       "Action Button / Control / Shortcut starts in background and dynamically continues in foreground on start")
        XCTAssertEqual(VoiceCaptureStopIntent.supportedModes, .background,
                       "Live Activity stop stays runnable in background")
    }
}
