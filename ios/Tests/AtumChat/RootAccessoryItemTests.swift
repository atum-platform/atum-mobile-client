import XCTest
@testable import AtumChat

/// RD-4: the accessory draws at most one line, the most urgent unexpired one,
/// and never a fraction that can't be a real measurement.
final class RootAccessoryItemTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ id: String, _ priority: RootAccessoryItem.Priority, fraction: Double? = nil,
                      expiresAt: Date? = nil) -> RootAccessoryItem {
        RootAccessoryItem(id: id, priority: priority, glyph: "Clock", title: id, route: .recordings,
                          fraction: fraction, expiresAt: expiresAt)
    }

    func testNothingToSayChoosesNothing() {
        XCTAssertNil(RootAccessoryItem.choose([], now: now))
        XCTAssertNil(RootAccessoryItem.choose([nil, nil], now: now))
    }

    func testMostUrgentWinsAndTiesKeepProviderOrder() {
        let chosen = RootAccessoryItem.choose([item("report", .report), item("first", .attention),
                                               item("active", .active), item("second", .attention)], now: now)
        XCTAssertEqual(chosen?.id, "first")
        XCTAssertEqual(RootAccessoryItem.choose([item("a", .pending), nil, item("b", .pending)], now: now)?.id, "a")
    }

    func testExpiredItemsAreNotChosen() {
        let expired = item("old", .attention, expiresAt: now)
        let live = item("live", .report, expiresAt: now.addingTimeInterval(1))
        XCTAssertFalse(expired.isShown(at: now))
        XCTAssertEqual(RootAccessoryItem.choose([expired, live], now: now)?.id, "live")
        XCTAssertNil(RootAccessoryItem.choose([expired], now: now))
    }

    func testNextExpiryIsTheEarliestFutureOne() {
        let soon = now.addingTimeInterval(5)
        let items = [item("a", .report, expiresAt: now.addingTimeInterval(30)), item("b", .report, expiresAt: soon),
                     item("past", .report, expiresAt: now.addingTimeInterval(-1)), item("c", .pending), nil]
        XCTAssertEqual(RootAccessoryItem.nextExpiry(items, after: now), soon)
        XCTAssertNil(RootAccessoryItem.nextExpiry([item("c", .pending)], after: now))
    }

    func testOnlyARealFractionIsKept() {
        XCTAssertEqual(item("ok", .active, fraction: 0.4).fraction, 0.4)
        XCTAssertEqual(item("zero", .active, fraction: 0).fraction, 0)
        XCTAssertEqual(item("full", .active, fraction: 1).fraction, 1)
        XCTAssertNil(item("over", .active, fraction: 1.2).fraction)
        XCTAssertNil(item("under", .active, fraction: -0.1).fraction)
        XCTAssertNil(item("nan", .active, fraction: .nan).fraction)
        XCTAssertNil(item("inf", .active, fraction: .infinity).fraction)
    }

    func testPriorityOrder() {
        XCTAssertEqual(RootAccessoryItem.Priority.allCases.sorted(), [.report, .pending, .active, .attention])
    }

    func testAnotherLaneCanNameItsOwnRoute() {
        XCTAssertNotEqual(RootAccessoryItem.Route(rawValue: "tasks"), .recordings)
        XCTAssertEqual(RootAccessoryItem.Route.recordings.rawValue, "recordings")
    }

    // MARK: UploadTransferProgress (A7)

    func testUploadTransferProgressValidatesLiveAttemptAndClamps() {
        let recordingID = UUID()
        let attemptID = UUID()

        let quarter = UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                             bytesSent: 250, totalBytes: 1_000)
        XCTAssertEqual(quarter.fraction, 0.25)
        XCTAssertEqual(quarter.fraction(forActiveRecordingID: recordingID, activeAttemptID: attemptID), 0.25)

        let zero = UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                          bytesSent: 0, totalBytes: 1_000)
        XCTAssertEqual(zero.fraction, 0)

        let over = UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                          bytesSent: 1_200, totalBytes: 1_000)
        XCTAssertEqual(over.fraction, 1)
        XCTAssertEqual(over.fraction(forActiveRecordingID: recordingID, activeAttemptID: attemptID), 1)

        // Passes cleanly into RootAccessoryItem.
        let accessory = item("upload", .active,
                             fraction: quarter.fraction(forActiveRecordingID: recordingID, activeAttemptID: attemptID))
        XCTAssertEqual(accessory.fraction, 0.25)
    }

    func testUploadTransferProgressDropsInvalidTotalOrNegativeSent() {
        let recordingID = UUID()
        let attemptID = UUID()

        XCTAssertNil(UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                            bytesSent: 10, totalBytes: 0).fraction)
        XCTAssertNil(UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                            bytesSent: 10, totalBytes: -1).fraction)
        XCTAssertNil(UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                            bytesSent: -1, totalBytes: 100).fraction)
    }

    func testUploadTransferProgressIgnoresFinishedOrMismatchedAttempts() {
        let recordingID = UUID()
        let attemptID = UUID()
        let progress = UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                              bytesSent: 500, totalBytes: 1_000)

        XCTAssertNil(progress.finished().fraction)
        XCTAssertNil(progress.finished().fraction(forActiveRecordingID: recordingID, activeAttemptID: attemptID))
        XCTAssertNil(UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                                            bytesSent: 500, totalBytes: 1_000, isFinished: true).fraction)

        XCTAssertNil(progress.fraction(forActiveRecordingID: recordingID, activeAttemptID: UUID()))
        XCTAssertNil(progress.fraction(forActiveRecordingID: UUID(), activeAttemptID: attemptID))
        XCTAssertNil(progress.fraction(forActiveRecordingID: nil, activeAttemptID: attemptID))
        XCTAssertNil(progress.fraction(forActiveRecordingID: recordingID, activeAttemptID: nil))
    }

    /// Sol R1 P1 #5: live progress tracker binds updates strictly to the active
    /// `(recordingID, attemptID)`, rejects stale/mismatched/late updates, and
    /// clears cleanly on finish or reset.
    func testUploadTransferTrackerBindsLiveAttemptAndRejectsStaleOrLateUpdates() {
        var tracker = UploadTransferTracker()
        let recordingA = UUID()
        let recordingB = UUID()

        // No active attempt -> updates ignored.
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: UUID(), bytesSent: 100, totalBytes: 1_000
        )))
        XCTAssertNil(tracker.fraction)

        // Start attempt 1 for recording A.
        let attempt1 = tracker.begin(recordingID: recordingA, attemptNumber: 1)
        XCTAssertEqual(tracker.activeRecordingID, recordingA)
        XCTAssertEqual(tracker.activeAttemptID, attempt1)
        XCTAssertEqual(tracker.activeAttemptNumber, 1)
        XCTAssertNil(tracker.fraction)

        // Valid live tick updates fraction.
        XCTAssertTrue(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: attempt1, bytesSent: 400, totalBytes: 1_000
        )))
        XCTAssertEqual(tracker.fraction, 0.4)

        // Wrong recording, wrong attempt, finished progress, or invalid total are rejected.
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingB, attemptID: attempt1, bytesSent: 900, totalBytes: 1_000
        )))
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: UUID(), bytesSent: 900, totalBytes: 1_000
        )))
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: attempt1, bytesSent: 900, totalBytes: 1_000, isFinished: true
        )))
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: attempt1, bytesSent: 900, totalBytes: 0
        )))
        XCTAssertEqual(tracker.fraction, 0.4, "rejected ticks must not overwrite the live measurement")

        // Retry attempt 2 supersedes attempt 1 and clears prior measurement.
        let attempt2 = tracker.begin(recordingID: recordingA, attemptNumber: 2)
        XCTAssertEqual(tracker.activeAttemptNumber, 2)
        XCTAssertNil(tracker.fraction)
        // Stale tick from attempt 1 is ignored.
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: attempt1, bytesSent: 800, totalBytes: 1_000
        )))
        XCTAssertNil(tracker.fraction)
        // Finishing attempt 1 does NOT clear active attempt 2.
        tracker.finish(attemptID: attempt1)
        XCTAssertEqual(tracker.activeAttemptID, attempt2)

        // Attempt 2 progress succeeds and finishing attempt 2 clears everything.
        XCTAssertTrue(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: attempt2, bytesSent: 750, totalBytes: 1_000
        )))
        XCTAssertEqual(tracker.fraction, 0.75)

        tracker.finish(attemptID: attempt2)
        XCTAssertNil(tracker.activeRecordingID)
        XCTAssertNil(tracker.activeAttemptID)
        XCTAssertNil(tracker.activeAttemptNumber)
        XCTAssertNil(tracker.latestProgress)
        XCTAssertNil(tracker.fraction)

        // Late callback after finish is ignored.
        XCTAssertFalse(tracker.record(UploadTransferProgress(
            recordingID: recordingA, attemptID: attempt2, bytesSent: 1_000, totalBytes: 1_000
        )))
        XCTAssertNil(tracker.fraction)

        // Reset clears an in-flight upload immediately.
        let attempt3 = tracker.begin(recordingID: recordingB, attemptNumber: 1)
        XCTAssertTrue(tracker.record(UploadTransferProgress(
            recordingID: recordingB, attemptID: attempt3, bytesSent: 200, totalBytes: 1_000
        )))
        tracker.reset()
        XCTAssertNil(tracker.activeRecordingID)
        XCTAssertNil(tracker.activeAttemptID)
        XCTAssertNil(tracker.fraction)
    }
}
