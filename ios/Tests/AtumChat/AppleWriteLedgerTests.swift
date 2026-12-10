import XCTest
@testable import AtumChat

/// Plan §2.2 W2/W4, §7.1 P0-3, §7.4 OD-2 and audit G3/G4: the effect-ID
/// ledger and the auto-save versus confirm decision.
final class AppleWriteLedgerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)
    private let saved = AppleWriteOutcome(status: .ok, result: .object(["id": .string("R1"), "title": .string("Milk")]))

    // MARK: State machine

    func testPendingThenDoneAndARepeatReturnsTheStoredReceiptWithoutRunning() {
        var ledger = AppleWriteLedger()
        XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now), .proceed)
        XCTAssertEqual(ledger.record(effectID: "fx-1")?.state, .pending)
        ledger.finish(effectID: "fx-1", outcome: saved, now: now)
        XCTAssertEqual(ledger.record(effectID: "fx-1")?.state, .done)
        let repeated = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now)
        XCTAssertEqual(repeated, .replay(saved))
        XCTAssertEqual(repeated.status, .ok)
    }

    func testACancelledConfirmIsAKnownOutcomeAndRepeatsAsCancelled() {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .calendarCreate, now: now)
        ledger.finish(effectID: "fx-1", outcome: AppleWriteOutcome(status: .cancelled, result: .object([:])), now: now)
        XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .calendarCreate, now: now).status,
                       .cancelled)
        XCTAssertNil(ledger.record(effectID: "fx-1")?.outcome?.result, "only ok carries a result")
    }

    func testARepeatWhilePendingIsOutcomeUnknownAndNeverRuns() {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now)
        XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now),
                       .outcomeUnknown)
    }

    func testAThrownSaveIsTerminalOutcomeUnknown() {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now)
        ledger.markOutcomeUnknown(effectID: "fx-1", now: now)
        ledger.finish(effectID: "fx-1", outcome: saved, now: now)
        XCTAssertEqual(ledger.record(effectID: "fx-1")?.state, .outcomeUnknown, "terminal; a late finish changes nothing")
        for _ in 0..<3 {
            XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now),
                           .outcomeUnknown)
        }
    }

    func testCrashRecoveryMovesEveryPendingRecordToOutcomeUnknown() throws {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now)
        _ = ledger.begin(effectID: "fx-2", ownerEventID: "$t", operation: .calendarCreate, now: now)
        ledger.finish(effectID: "fx-2", outcome: saved, now: now)

        // The process dies; the persisted JSON is read back at launch.
        let data = try JSONEncoder().encode(ledger)
        var restored = try JSONDecoder().decode(AppleWriteLedger.self, from: data)
        XCTAssertEqual(restored, ledger)
        XCTAssertEqual(restored.markInFlightAsOutcomeUnknown(), 1)
        XCTAssertEqual(restored.record(effectID: "fx-1")?.state, .outcomeUnknown)
        XCTAssertEqual(restored.record(effectID: "fx-2")?.state, .done)
        XCTAssertEqual(restored.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now),
                       .outcomeUnknown)
        XCTAssertEqual(restored.begin(effectID: "fx-2", ownerEventID: "$t", operation: .calendarCreate, now: now),
                       .replay(saved))
    }

    func testAnEffectIDReusedForADifferentWriteIsAConflictNotAReplay() {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now)
        ledger.finish(effectID: "fx-1", outcome: saved, now: now)
        XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .calendarCreate, now: now), .conflict)
        XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$other", operation: .remindersCreate, now: now),
                       .conflict)
        XCTAssertEqual(ledger.begin(effectID: "fx-r", ownerEventID: "$t", operation: .calendarEvents, now: now),
                       .conflict, "a read never enters the ledger")
    }

    // MARK: W2 cap

    func testAtMostThreeCompletionsPerOwnerMessage() {
        var ledger = AppleWriteLedger()
        for index in 1...3 {
            XCTAssertEqual(ledger.begin(effectID: "fx-\(index)", ownerEventID: "$t", operation: .remindersComplete,
                                        now: now), .proceed)
        }
        ledger.markOutcomeUnknown(effectID: "fx-3", now: now)
        XCTAssertEqual(ledger.begin(effectID: "fx-4", ownerEventID: "$t", operation: .remindersComplete, now: now),
                       .limitReached, "an unknown completion may have happened, so it counts")
        XCTAssertEqual(ledger.begin(effectID: "fx-4", ownerEventID: "$t", operation: .remindersComplete, now: now)
            .status, .limitReached)
        XCTAssertEqual(ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersComplete, now: now),
                       .outcomeUnknown, "a repeat of a counted completion is not a fourth")
        XCTAssertEqual(ledger.begin(effectID: "fx-5", ownerEventID: "$next", operation: .remindersComplete, now: now),
                       .proceed, "the cap is per owner message")
        XCTAssertEqual(ledger.begin(effectID: "fx-6", ownerEventID: "$t", operation: .remindersCreate, now: now),
                       .proceed, "creates do not count against completions")
    }

    // MARK: Retention

    func testPruneDropsOldTerminalRecordsButNeverPending() {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "old-done", ownerEventID: "$a", operation: .remindersCreate, now: now)
        ledger.finish(effectID: "old-done", outcome: saved, now: now)
        _ = ledger.begin(effectID: "old-pending", ownerEventID: "$a", operation: .remindersCreate, now: now)
        ledger.prune(now: now.addingTimeInterval(AppleWriteLedger.retention + 1))
        XCTAssertNil(ledger.record(effectID: "old-done"))
        XCTAssertEqual(ledger.record(effectID: "old-pending")?.state, .pending)
    }

    func testTheLedgerStaysBounded() {
        var ledger = AppleWriteLedger()
        for index in 0..<(AppleWriteLedger.capacity + 20) {
            let at = now.addingTimeInterval(Double(index))
            _ = ledger.begin(effectID: "fx-\(index)", ownerEventID: "$t\(index)", operation: .remindersCreate, now: at)
            ledger.finish(effectID: "fx-\(index)", outcome: saved, now: at)
        }
        XCTAssertLessThanOrEqual(ledger.records.count, AppleWriteLedger.capacity)
        XCTAssertNil(ledger.record(effectID: "fx-0"))
        XCTAssertNotNil(ledger.record(effectID: "fx-\(AppleWriteLedger.capacity + 19)"))
    }

    func testPurgeOnSignOut() {
        var ledger = AppleWriteLedger()
        _ = ledger.begin(effectID: "fx-1", ownerEventID: "$t", operation: .remindersCreate, now: now)
        ledger.purge()
        XCTAssertTrue(ledger.records.isEmpty)
    }

    // MARK: OD-2

    func testOD2AutoSavesOnlyWhenEveryConditionHolds() {
        let personal = AppleWriteDestination(verifiedPersonal: true)
        for kind in [AppleWriteKind.create, .completion] {
            XCTAssertEqual(AppleWriteLedger.decide(kind: kind, liveOwnerTurn: true, externalContentReadInTurn: false,
                                                   destination: personal), .autoSave)
        }
    }

    func testOD2ConfirmMatrixNamesTheFirstReason() {
        let personal = AppleWriteDestination(verifiedPersonal: true)
        let shared = AppleWriteDestination(verifiedPersonal: false)
        let cases: [(AppleWriteKind, Bool, Bool, AppleWriteDestination, AppleWriteDecision.Reason)] = [
            (.update, true, false, personal, .mutationRequiresConfirm),
            (.delete, true, false, personal, .mutationRequiresConfirm),
            (.update, false, true, shared, .mutationRequiresConfirm),
            (.create, false, false, personal, .notLiveOwnerTurn),
            (.create, true, true, personal, .externalContentRead),
            (.completion, true, true, shared, .externalContentRead),
            (.create, true, false, shared, .destinationUnverifiedOrShared),
            (.completion, true, false, shared, .destinationUnverifiedOrShared)
        ]
        for (kind, live, external, destination, reason) in cases {
            XCTAssertEqual(AppleWriteLedger.decide(kind: kind, liveOwnerTurn: live, externalContentReadInTurn: external,
                                                   destination: destination),
                           .confirmRequired(reason: reason), "\(kind) live=\(live) external=\(external)")
        }
    }

    func testG4OnlyALocalUnsubscribedCalendarIsVerifiedPersonal() {
        XCTAssertTrue(AppleWriteDestination.eventKit(isLocal: true, isSubscribed: false).verifiedPersonal)
        XCTAssertFalse(AppleWriteDestination.eventKit(isLocal: true, isSubscribed: true).verifiedPersonal)
        XCTAssertFalse(AppleWriteDestination.eventKit(isLocal: false, isSubscribed: false).verifiedPersonal,
                       "iCloud, CalDAV and Exchange cannot be shown to be unshared")
        let iCloud = AppleWriteDestination.eventKit(isLocal: false, isSubscribed: false)
        XCTAssertEqual(AppleWriteLedger.decide(kind: .create, liveOwnerTurn: true, externalContentReadInTurn: false,
                                               destination: iCloud),
                       .confirmRequired(reason: .destinationUnverifiedOrShared))
    }

    func testDecideReadsTheFlagFromTheParsedRequest() {
        func request(_ args: AppleDeviceArgs) -> AppleDeviceRequest {
            AppleDeviceRequest(id: "rq", effectID: "fx", args: args, roomID: "!r:x", ownerEventID: "$t", nonce: "n",
                               expiresAtMillis: 1)
        }
        let local = AppleWriteDestination.eventKit(isLocal: true, isSubscribed: false)
        XCTAssertEqual(AppleWriteLedger.decide(request(.remindersCreate(.init(title: "A", externalContentReadInTurn: true))),
                                               liveOwnerTurn: true, destination: local),
                       .confirmRequired(reason: .externalContentRead))
        XCTAssertEqual(AppleWriteLedger.decide(request(.remindersComplete(reminderID: "R", externalContentReadInTurn: false)),
                                               liveOwnerTurn: true, destination: local), .autoSave)
        XCTAssertNil(AppleWriteLedger.decide(request(.status), liveOwnerTurn: true, destination: local))
    }
}
