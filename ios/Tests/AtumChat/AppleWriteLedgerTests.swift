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

    func testTheLedgerStaysBoundedOnceTurnsEnd() {
        var ledger = AppleWriteLedger()
        for index in 0..<(AppleWriteLedger.capacity + 20) {
            let at = now.addingTimeInterval(Double(index))
            XCTAssertEqual(ledger.begin(effectID: "fx-\(index)", ownerEventID: "$t\(index)", args: .fixture(.remindersCreate),
                                        turnExpiresAt: at.addingTimeInterval(1), now: at), .proceed)
            ledger.finish(effectID: "fx-\(index)", outcome: saved, now: at)
        }
        XCTAssertEqual(ledger.records.count, AppleWriteLedger.capacity)
        XCTAssertNil(ledger.record(effectID: "fx-0"))
        XCTAssertNotNil(ledger.record(effectID: "fx-\(AppleWriteLedger.capacity + 19)"))
    }

    // MARK: Sol R1 P1 #1: eviction never weakens the live turn

    /// Fills the ledger with terminal records (done and outcome_unknown
    /// alternating) whose turns end at `turnEnd(index)`.
    private func filledLedger(count: Int = AppleWriteLedger.capacity, prefix: String = "fill",
                              turnEnd: (Int) -> Date) -> AppleWriteLedger {
        var ledger = AppleWriteLedger()
        for index in 0..<count {
            let id = "\(prefix)-\(index)"
            XCTAssertEqual(ledger.begin(effectID: id, ownerEventID: "$\(prefix)\(index)", args: .fixture(.remindersCreate),
                                        turnExpiresAt: turnEnd(index), now: now), .proceed)
            if index.isMultiple(of: 2) {
                ledger.finish(effectID: id, outcome: saved, now: now)
            } else {
                ledger.markOutcomeUnknown(effectID: id, now: now)
            }
        }
        return ledger
    }

    func testAFullLedgerOfLiveTurnsFailsClosedAndNeverEvictsALiveRecord() {
        var ledger = filledLedger { _ in self.now.addingTimeInterval(600) }
        let before = ledger.records
        let later = now.addingTimeInterval(300)
        let refused = ledger.begin(effectID: "fx-new", ownerEventID: "$new", args: .fixture(.remindersCreate), now: later)
        XCTAssertEqual(refused, .unavailable)
        XCTAssertEqual(refused.status, .unavailable)
        XCTAssertEqual(ledger.records, before, "no live done or outcome_unknown record was evicted")
        XCTAssertNil(ledger.record(effectID: "fx-new"))
        XCTAssertEqual(ledger.begin(effectID: "fill-0", ownerEventID: "$fill0", args: .fixture(.remindersCreate), now: later),
                       .replay(saved), "a retransmit still finds its receipt: no second save")
        XCTAssertEqual(ledger.begin(effectID: "fill-1", ownerEventID: "$fill1", args: .fixture(.remindersCreate), now: later),
                       .outcomeUnknown)
        ledger.prune(now: now.addingTimeInterval(599))
        XCTAssertEqual(ledger.records, before, "prune at capacity with every turn live drops nothing")
    }

    func testPendingRecordsAreNeverReclaimedEvenAfterTheirTurn() {
        var ledger = AppleWriteLedger()
        for index in 0..<AppleWriteLedger.capacity {
            _ = ledger.begin(effectID: "p-\(index)", ownerEventID: "$p", args: .fixture(.remindersCreate),
                             turnExpiresAt: now.addingTimeInterval(1), now: now)
        }
        XCTAssertEqual(ledger.begin(effectID: "fx-new", ownerEventID: "$new", args: .fixture(.remindersCreate),
                                    now: now.addingTimeInterval(AppleWriteLedger.retention * 2)), .unavailable)
        XCTAssertEqual(ledger.records.count, AppleWriteLedger.capacity)
        XCTAssertTrue(ledger.records.values.allSatisfy { $0.state == .pending })
    }

    func testExpiredTurnsAreReclaimedOldestFirst() {
        var ledger = filledLedger { self.now.addingTimeInterval(60 + Double($0)) }
        let at = now.addingTimeInterval(70)
        XCTAssertEqual(ledger.begin(effectID: "fx-new", ownerEventID: "$new", args: .fixture(.remindersCreate), now: at),
                       .proceed)
        XCTAssertEqual(ledger.records.count, AppleWriteLedger.capacity)
        XCTAssertNil(ledger.record(effectID: "fill-0"), "the oldest expired terminal record goes first")
        XCTAssertNotNil(ledger.record(effectID: "fill-1"))
        XCTAssertEqual(ledger.record(effectID: "fx-new")?.state, .pending)
        XCTAssertEqual(ledger.record(effectID: "fx-new")?.turnExpiresAt, at.addingTimeInterval(AppleWriteLedger.turnLifetime),
                       "turnExpiresAt defaults to the 10-minute turn lifetime")
        // Exactly at `turnExpiresAt` the record is reclaimable.
        XCTAssertEqual(ledger.begin(effectID: "fx-new2", ownerEventID: "$new", args: .fixture(.calendarCreate),
                                    now: now.addingTimeInterval(61)), .proceed)
        XCTAssertNil(ledger.record(effectID: "fill-1"))
        XCTAssertNotNil(ledger.record(effectID: "fill-2"))
    }

    func testLedgerSaturationCannotBypassTheThreeCompletionCap() {
        // Live filler: the fourth completion is refused, and nothing is evicted.
        var live = filledLedger(count: AppleWriteLedger.capacity - 3) { _ in self.now.addingTimeInterval(600) }
        for index in 1...3 {
            XCTAssertEqual(live.begin(effectID: "c-\(index)", ownerEventID: "$t", args: .complete("R\(index)"), now: now),
                           .proceed)
            live.finish(effectID: "c-\(index)", outcome: saved, now: now)
        }
        XCTAssertEqual(live.begin(effectID: "c-4", ownerEventID: "$t", args: .complete("R4"), now: now), .limitReached)
        XCTAssertEqual(live.begin(effectID: "c-5", ownerEventID: "$other", args: .complete("R5"), now: now), .unavailable,
                       "full of live records: fail closed, never evict to make room")
        XCTAssertEqual(live.completionCount(ownerEventID: "$t"), 3)

        // Expired filler: new writes reclaim filler, never the live completions.
        var expiring = filledLedger(count: AppleWriteLedger.capacity - 3) { _ in self.now.addingTimeInterval(60) }
        for index in 1...3 {
            _ = expiring.begin(effectID: "c-\(index)", ownerEventID: "$t", args: .complete("R\(index)"),
                               turnExpiresAt: now.addingTimeInterval(600), now: now)
        }
        let at = now.addingTimeInterval(120)
        for index in 0..<40 {
            XCTAssertEqual(expiring.begin(effectID: "x-\(index)", ownerEventID: "$t", args: .fixture(.remindersCreate),
                                          now: at), .proceed)
            XCTAssertEqual(expiring.begin(effectID: "c-extra-\(index)", ownerEventID: "$t",
                                          args: .complete("RX\(index)"), now: at), .limitReached)
        }
        XCTAssertEqual(expiring.completionCount(ownerEventID: "$t"), 3)
        for index in 1...3 { XCTAssertEqual(expiring.record(effectID: "c-\(index)")?.state, .pending) }
    }

    // MARK: Sol R1 P1 #2: an effect ID is bound to its exact arguments

    func testAnIdenticalRetryReturnsTheReceiptOrOutcomeUnknown() {
        var ledger = AppleWriteLedger()
        let create = AppleDeviceArgs.calendarCreate(.init(title: "Dentist", start: now, end: now.addingTimeInterval(3_600),
                                                          location: "Q1", externalContentReadInTurn: false))
        XCTAssertEqual(ledger.begin(effectID: "fx", ownerEventID: "$t", args: create, now: now), .proceed)
        XCTAssertEqual(ledger.begin(effectID: "fx", ownerEventID: "$t", args: create, now: now), .outcomeUnknown,
                       "pending: never re-executed")
        ledger.finish(effectID: "fx", outcome: saved, now: now)
        XCTAssertEqual(ledger.begin(effectID: "fx", ownerEventID: "$t", args: create, now: now), .replay(saved))
    }

    func testAnEffectIDReusedWithChangedArgumentsIsAConflict() {
        let start = now, end = now.addingTimeInterval(3_600)
        let base = AppleDeviceArgs.CalendarCreate(title: "Dentist", start: start, end: end, location: "Q1",
                                                  externalContentReadInTurn: false)
        var changed: [AppleDeviceArgs] = []
        var title = base; title.title = "Dentist!"; changed.append(.calendarCreate(title))
        var time = base; time.start = start.addingTimeInterval(60); changed.append(.calendarCreate(time))
        var subSecond = base; subSecond.end = end.addingTimeInterval(0.25); changed.append(.calendarCreate(subSecond))
        var place = base; place.location = "Q3"; changed.append(.calendarCreate(place))
        var allDay = base; allDay.allDay = true; changed.append(.calendarCreate(allDay))
        var flag = base; flag.externalContentReadInTurn = true; changed.append(.calendarCreate(flag))

        for state in ["pending", "done", "unknown"] {
            var ledger = AppleWriteLedger()
            XCTAssertEqual(ledger.begin(effectID: "fx", ownerEventID: "$t", args: .calendarCreate(base), now: now), .proceed)
            if state == "done" { ledger.finish(effectID: "fx", outcome: saved, now: now) }
            if state == "unknown" { ledger.markOutcomeUnknown(effectID: "fx", now: now) }
            let stored = ledger.record(effectID: "fx")
            for args in changed {
                XCTAssertEqual(ledger.begin(effectID: "fx", ownerEventID: "$t", args: args, now: now), .conflict,
                               "\(state): \(args)")
            }
            XCTAssertEqual(ledger.record(effectID: "fx"), stored, "a conflict changes nothing")
        }

        var reminders = AppleWriteLedger()
        _ = reminders.begin(effectID: "fc", ownerEventID: "$t", args: .complete("R1"), now: now)
        reminders.finish(effectID: "fc", outcome: saved, now: now)
        XCTAssertEqual(reminders.begin(effectID: "fc", ownerEventID: "$t", args: .complete("R2"), now: now), .conflict,
                       "a different reminder ID never gets the first completion's receipt")
        XCTAssertEqual(reminders.begin(effectID: "fc", ownerEventID: "$t", args: .complete("R1"), now: now), .replay(saved))
        let milk = AppleDeviceArgs.remindersCreate(.init(title: "Milk", due: .date(AppleLocalDate(year: 2026, month: 12, day: 11)!),
                                                         externalContentReadInTurn: false))
        let milkLater = AppleDeviceArgs.remindersCreate(.init(title: "Milk", due: .date(AppleLocalDate(year: 2026, month: 12, day: 12)!),
                                                              externalContentReadInTurn: false))
        _ = reminders.begin(effectID: "fm", ownerEventID: "$t", args: milk, now: now)
        XCTAssertEqual(reminders.begin(effectID: "fm", ownerEventID: "$t", args: milkLater, now: now), .conflict)
    }

    func testTheArgumentsDigestIsStableCanonicalSHA256() {
        let one = AppleDeviceArgs.remindersCreate(.init(title: "Milk", notes: "2%", externalContentReadInTurn: false))
        let same = AppleDeviceArgs.remindersCreate(.init(title: "Milk", notes: "2%", externalContentReadInTurn: false))
        let digest = AppleWriteLedger.argumentsDigest(one)
        XCTAssertEqual(digest, AppleWriteLedger.argumentsDigest(same))
        XCTAssertEqual(digest.count, 64)
        XCTAssertTrue(digest.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertNotEqual(digest, AppleWriteLedger.argumentsDigest(.complete("Milk")))
    }

    func testBeginFromAParsedRequestBindsItsEffectIDAndArguments() throws {
        var ledger = AppleWriteLedger()
        let request = AppleDeviceRequest(id: "rq", effectID: "fx", args: .complete("R1"), roomID: "!r:x",
                                         ownerEventID: "$t", nonce: "n", expiresAtMillis: 1)
        let parsed = try AppleDeviceRequest.parse(request.contentJSON)
        XCTAssertEqual(ledger.begin(parsed, now: now), .proceed)
        XCTAssertEqual(ledger.record(effectID: "fx")?.argumentsDigest, AppleWriteLedger.argumentsDigest(.complete("R1")))
        var other = parsed
        other.args = .complete("R2")
        XCTAssertEqual(ledger.begin(other, now: now), .conflict)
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

private extension AppleDeviceArgs {
    /// One fixed argument set per write operation, so a repeat of the same
    /// effect ID carries the same digest.
    static func fixture(_ operation: AppleDeviceOperation) -> AppleDeviceArgs {
        let start = Date(timeIntervalSince1970: 1_796_000_000)
        switch operation {
        case .calendarCreate:
            return .calendarCreate(.init(title: "Standup", start: start, end: start.addingTimeInterval(900),
                                         externalContentReadInTurn: false))
        case .remindersCreate: return .remindersCreate(.init(title: "Milk", externalContentReadInTurn: false))
        case .remindersComplete: return .complete("R1")
        case .calendarEvents: return .calendarEvents(start: start, end: start.addingTimeInterval(86_400), limit: 10)
        case .remindersList: return .remindersList(scope: .open, days: nil, limit: 10)
        case .contactsSearch: return .contactsSearch(query: "Linh", limit: 3)
        case .status: return .status
        }
    }

    static func complete(_ reminderID: String) -> AppleDeviceArgs {
        .remindersComplete(reminderID: reminderID, externalContentReadInTurn: false)
    }
}

private extension AppleWriteLedger {
    /// The pre-digest call shape, kept for the state-machine tests: the
    /// operation's fixed arguments.
    mutating func begin(effectID: String, ownerEventID: String, operation: AppleDeviceOperation, now: Date) -> Begin {
        begin(effectID: effectID, ownerEventID: ownerEventID, args: .fixture(operation), now: now)
    }
}
