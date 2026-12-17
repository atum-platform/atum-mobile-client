import AtumChat
@testable import AtumMobile
import XCTest

/// RD-4: the accessory's projection from the owner-bound Recordings state.
/// Waiting, action needed, upload, network confirmation and reported
/// processing stay apart; an unreported result is never "processing"; a byte
/// fraction belongs to one live attempt; nothing shows when locked.
@MainActor
final class CaptureTransferStatusTests: XCTestCase {
    private typealias State = VoiceCaptureSettingsState
    private typealias Row = VoiceCaptureSettingsState.Recording

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let agent = "@aria:atum.test"

    private func row(_ delivery: Row.Delivery, processing: Row.Processing? = nil, recovered: Bool = false,
                     id: UUID = UUID(), assistant: String? = nil) -> Row {
        Row(id: id, recordedAt: now.addingTimeInterval(-60), assistantUserID: assistant, delivery: delivery,
            processing: processing, recovered: recovered)
    }

    private func state(_ rows: [Row], held: [State.HeldRecording] = [], confirmations: Int = 0,
                       access: State.Access = .live) -> State {
        State(confirmations: (0..<confirmations).map { _ in
                  State.Confirmation(captureID: UUID(), transcript: "t", transcriptSha256: "d", candidates: [agent])
              },
              held: held, recordings: rows, access: access)
    }

    private func project(_ state: State, at date: Date? = nil, live: CaptureUploadAttempt? = nil,
                         measured: CaptureUploadMeasurement? = nil) -> CaptureTransferStatus? {
        CaptureTransferStatus.project(state, now: date ?? now, liveAttempt: live, measurement: measured)
    }

    // MARK: Nothing to say

    func testNothingToSayWithoutRecordingsOrWhenLocked() {
        XCTAssertNil(project(state([])))
        XCTAssertNil(project(.locked))
        var signedOut = state([row(.onPhone)])
        signedOut.signedIn = false
        XCTAssertNil(project(signedOut))
        XCTAssertNil(project(state([row(.onPhone)], access: .locked)))
        XCTAssertEqual(CaptureTransferStatus.badge(.locked), .none)
    }

    func testSavingAloneIsNotWaiting() {
        XCTAssertNil(project(state([row(.saving)])))
    }

    // MARK: Every delivery state

    func testEachDeliveryStateHasItsOwnCase() {
        XCTAssertEqual(project(state([row(.onPhone)])), .waiting(count: 1, recovered: 0))
        XCTAssertEqual(project(state([row(.retrying)])), .waiting(count: 1, recovered: 0))
        XCTAssertEqual(project(state([row(.sending)])), .uploading(count: 1, fraction: nil))
        XCTAssertEqual(project(state([row(.checking)])), .confirming(1))
        let held = State.HeldRecording(id: UUID(), reason: .tooLarge, file: nil)
        XCTAssertEqual(project(state([row(.held(.tooLarge), id: held.id)], held: [held])), .actionNeeded(1))
    }

    func testHeldIsActionNotWaiting() {
        let held = [State.HeldRecording(id: UUID(), reason: .transcriptionConsentRequired, file: nil),
                    State.HeldRecording(id: UUID(), reason: .unrecoverable, file: nil)]
        let rows = [row(.held(.transcriptionConsentRequired), id: held[0].id), row(.onPhone), row(.retrying)]
        XCTAssertEqual(project(state(rows, held: held)), .actionNeeded(2))
        let badge = CaptureTransferStatus.badge(state(rows, held: held))
        XCTAssertEqual(badge.waiting, 2)
        XCTAssertEqual(badge.needsAction, 2)
    }

    func testRecoveredWaitingRecordingsAreCounted() {
        XCTAssertEqual(project(state([row(.onPhone, recovered: true), row(.retrying), row(.onPhone, recovered: true)])),
                       .waiting(count: 3, recovered: 2))
    }

    // MARK: Priority

    func testPriorityActionThenConfirmThenUploadThenCheckThenWaiting() {
        let held = State.HeldRecording(id: UUID(), reason: .roomChanged, file: nil)
        let all = [row(.onPhone), row(.checking), row(.sending), row(.delivered(at: now))]
        XCTAssertEqual(project(state(all, held: [held], confirmations: 1)), .actionNeeded(1))
        XCTAssertEqual(project(state(all, confirmations: 2)), .needsConfirmation(2))
        XCTAssertEqual(project(state(all)), .uploading(count: 1, fraction: nil))
        XCTAssertEqual(project(state([all[0], all[1], all[3]])), .confirming(1))
        XCTAssertEqual(project(state([all[0], all[3]])), .waiting(count: 1, recovered: 0))
    }

    func testHistoryOnlyNeverOffersConfirmations() {
        XCTAssertNil(project(state([], confirmations: 1, access: .historyOnly)))
        XCTAssertEqual(project(state([row(.onPhone)], access: .historyOnly)), .waiting(count: 1, recovered: 0))
    }

    // MARK: Delivered × processing

    func testDeliveredBrieflyWithEveryReportedResult() {
        let cases: [(Row.Processing?, CaptureTransferStatus.Result)] = [
            (nil, .notReported), (.notReported, .notReported), (.done, .processed), (.failed, .failed),
            (.needsConfirmation, .needsConfirmation), (.stopped, .ended), (.cancelled, .ended),
        ]
        let at = now.addingTimeInterval(-3)
        for (processing, result) in cases {
            XCTAssertEqual(project(state([row(.delivered(at: at), processing: processing, assistant: agent)])),
                           .delivered(assistantUserID: agent, result: result, at: at), "\(String(describing: processing))")
        }
    }

    func testProcessingOnlyWhenReported() {
        let at = now.addingTimeInterval(-120)
        XCTAssertEqual(project(state([row(.delivered(at: at), processing: .inProgress)])),
                       .processing(acknowledgedAt: at))
        // Unknown or not reported is never processing, and is old news after the brief window.
        XCTAssertNil(project(state([row(.delivered(at: at), processing: .notReported)])))
        XCTAssertNil(project(state([row(.delivered(at: at), processing: nil)])))
        // A stale "in progress" from long ago is not shown.
        let old = now.addingTimeInterval(-CaptureTransferStatus.processingWindow - 1)
        XCTAssertNil(project(state([row(.delivered(at: old), processing: .inProgress)])))
    }

    func testConfirmedCancellationSuppressesOldProcessingUntilPollCatchesUp() {
        let recording = row(.delivered(at: now), processing: .inProgress)
        let snapshot = state([recording])
        XCTAssertNil(CaptureTransferStatus.project(snapshot, now: now, cancelled: [recording.id]))
        XCTAssertEqual(CaptureTransferStatus.project(snapshot, now: now, cancelled: [UUID()]),
                       .processing(acknowledgedAt: now))
    }

    func testDeliveredExpiresAndUnknownAgeIsNeverShown() {
        let at = now.addingTimeInterval(-CaptureTransferStatus.deliveredWindow)
        XCTAssertNil(project(state([row(.delivered(at: at))])))
        XCTAssertNil(project(state([row(.delivered(at: nil))])))
        let future = now.addingTimeInterval(60)
        XCTAssertNil(project(state([row(.delivered(at: future))])), "a clock skewed acknowledgement is not news")
        let status = project(state([row(.delivered(at: now))]))
        XCTAssertEqual(status?.expiresAt, now.addingTimeInterval(CaptureTransferStatus.deliveredWindow))
    }

    func testTheLatestAcknowledgementWins() {
        let older = row(.delivered(at: now.addingTimeInterval(-10)), processing: .done, assistant: "@old:atum.test")
        let newer = row(.delivered(at: now.addingTimeInterval(-2)), processing: .notReported, assistant: agent)
        XCTAssertEqual(project(state([older, newer])),
                       .delivered(assistantUserID: agent, result: .notReported, at: now.addingTimeInterval(-2)))
    }

    // MARK: Byte progress (A7)

    func testFractionOnlyForTheLiveMeasuredAttempt() {
        let id = UUID()
        let attempt = CaptureUploadAttempt(recordingID: id, attempt: 2)
        let measured = CaptureUploadMeasurement(attempt: attempt, sentBytes: 250, totalBytes: 1_000)
        let sending = state([row(.sending, id: id)])
        XCTAssertEqual(project(sending, live: attempt, measured: measured), .uploading(count: 1, fraction: 0.25))
        XCTAssertEqual(CaptureTransferStatus.badge(sending, liveAttempt: attempt, measurement: measured).uploadFraction,
                       0.25)

        // A measurement from an earlier (finished) attempt is ignored.
        let earlier = CaptureUploadMeasurement(attempt: CaptureUploadAttempt(recordingID: id, attempt: 1),
                                               sentBytes: 900, totalBytes: 1_000)
        XCTAssertEqual(project(sending, live: attempt, measured: earlier), .uploading(count: 1, fraction: nil))
        // No live attempt: nothing is measured now.
        XCTAssertEqual(project(sending, measured: measured), .uploading(count: 1, fraction: nil))
        // The recording is no longer sending (retry pending): no fraction anywhere.
        XCTAssertEqual(project(state([row(.retrying, id: id)]), live: attempt, measured: measured),
                       .waiting(count: 1, recovered: 0))
        XCTAssertNil(CaptureTransferStatus.badge(state([row(.retrying, id: id)]), liveAttempt: attempt,
                                                 measurement: measured).uploadFraction)
        // Another recording's attempt never colours this one.
        let other = CaptureUploadAttempt(recordingID: UUID(), attempt: 2)
        XCTAssertEqual(project(sending, live: other,
                               measured: CaptureUploadMeasurement(attempt: other, sentBytes: 1, totalBytes: 2)),
                       .uploading(count: 1, fraction: nil))
        // Two sending at once: one ring would misstate the whole.
        XCTAssertEqual(project(state([row(.sending, id: id), row(.sending)]), live: attempt, measured: measured),
                       .uploading(count: 2, fraction: nil))
    }

    func testImpossibleMeasurementsAreDropped() {
        let attempt = CaptureUploadAttempt(recordingID: UUID(), attempt: 1)
        XCTAssertNil(CaptureUploadMeasurement(attempt: attempt, sentBytes: 1, totalBytes: 0).fraction)
        XCTAssertNil(CaptureUploadMeasurement(attempt: attempt, sentBytes: 5, totalBytes: 4).fraction)
        XCTAssertNil(CaptureUploadMeasurement(attempt: attempt, sentBytes: -1, totalBytes: 4).fraction)
        XCTAssertEqual(CaptureUploadMeasurement(attempt: attempt, sentBytes: 4, totalBytes: 4).fraction, 1)
    }

    // MARK: Accessory line (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01)

    func testAnUnreportedResultAddsNoLineToTheAccessory() throws {
        let design = try LiveDesign()
        let copy = CaptureCopy(design: design)
        let snapshot = state([row(.delivered(at: now), processing: .notReported, assistant: agent)])
        let delivered = CaptureTransferAccessory.item(
            .delivered(assistantUserID: agent, result: .notReported, at: now), state: snapshot,
            copy: copy, design: design)
        XCTAssertNil(delivered.detail, "no 'Its result isn’t reported here' on the home screen")
        let processed = CaptureTransferAccessory.item(
            .delivered(assistantUserID: agent, result: .processed, at: now), state: snapshot,
            copy: copy, design: design)
        XCTAssertEqual(processed.detail, copy.recordingProcessed, "a reported result still shows")
    }

    func testRunningWorkSpinsAndMeasuredUploadKeepsItsBar() throws {
        let design = try LiveDesign()
        let copy = CaptureCopy(design: design)
        let snapshot = state([row(.sending)])
        func item(_ status: CaptureTransferStatus) -> RootAccessoryItem {
            CaptureTransferAccessory.item(status, state: snapshot, copy: copy, design: design)
        }
        XCTAssertTrue(RootAccessory.showsSpinner(item(.uploading(count: 1, fraction: nil))))
        XCTAssertTrue(RootAccessory.showsSpinner(item(.confirming(1))))
        XCTAssertTrue(RootAccessory.showsSpinner(item(.processing(acknowledgedAt: now))))
        XCTAssertFalse(RootAccessory.showsSpinner(item(.uploading(count: 1, fraction: 0.4))),
                       "a measured upload draws its real bar instead")
        XCTAssertFalse(RootAccessory.showsSpinner(item(.waiting(count: 1, recovered: 0))))
        XCTAssertFalse(RootAccessory.showsSpinner(item(.actionNeeded(1))))
        XCTAssertFalse(RootAccessory.showsSpinner(
            item(.delivered(assistantUserID: agent, result: .notReported, at: now))))
    }

    // MARK: Badge (D7)

    func testBadgeNeverCountsProcessingOrDelivered() {
        let badge = CaptureTransferStatus.badge(state([row(.delivered(at: now), processing: .inProgress),
                                                       row(.checking), row(.sending), row(.saving)]))
        XCTAssertEqual(badge, .none)
    }
}
