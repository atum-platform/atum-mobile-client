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
}
