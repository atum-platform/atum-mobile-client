import XCTest
@testable import AtumNativeAPI

/// Behaviour contracts for the 2026-10-10 phone chat hotfix: session
/// keep-alive timing, failed-send recovery, instant-send draft handling and
/// transcript following.
final class ChatSessionPolicyTests: XCTestCase {
    private typealias KeepAlive = MobileMatrixSessionKeepAlivePolicy
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Keep-alive

    func testKeepAliveWaitsUntilTheLeadBeforeExpiry() {
        let expiresAt = now.addingTimeInterval(300)
        XCTAssertFalse(KeepAlive.needsRefresh(expiresAt: expiresAt, now: now))
        XCTAssertEqual(KeepAlive.nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: nil),
                       .wait(seconds: 300 - KeepAlive.refreshLeadSeconds))
    }

    func testKeepAliveRenewsInsideTheLeadAndWhenExpired() {
        for remaining in [KeepAlive.refreshLeadSeconds, 1, 0, -120] {
            let expiresAt = now.addingTimeInterval(remaining)
            XCTAssertTrue(KeepAlive.needsRefresh(expiresAt: expiresAt, now: now), "\(remaining)")
            XCTAssertEqual(KeepAlive.nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: nil),
                           .renewNow, "\(remaining)")
        }
    }

    func testKeepAliveNeverWakesSoonerThanTheMinimum() {
        let expiresAt = now.addingTimeInterval(KeepAlive.refreshLeadSeconds + 1)
        XCTAssertEqual(KeepAlive.nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: nil),
                       .wait(seconds: KeepAlive.minimumWaitSeconds))
    }

    func testKeepAliveSpacesAttemptsSoOfflineOrShortGrantsCannotSpin() {
        let expiresAt = now.addingTimeInterval(10)
        let recent = now.addingTimeInterval(-10)
        XCTAssertEqual(KeepAlive.nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: recent),
                       .wait(seconds: KeepAlive.attemptSpacingSeconds - 10))
        let old = now.addingTimeInterval(-KeepAlive.attemptSpacingSeconds)
        XCTAssertEqual(KeepAlive.nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: old), .renewNow)
        // A clock that moved backwards does not block renewal.
        let future = now.addingTimeInterval(60)
        XCTAssertEqual(KeepAlive.nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: future), .renewNow)
    }

    func testFollowingThePolicyRenewsInsideTheLeadAndBeforeExpiry() {
        // Invariant: for any grant longer than the lead, a loop that obeys the
        // policy only ever waits a positive time and renews while the token
        // still has between 0 and `refreshLeadSeconds` left.
        for lifetime in stride(from: KeepAlive.refreshLeadSeconds + 1, through: 3_600, by: 37) {
            let expiresAt = now.addingTimeInterval(lifetime)
            var clock = now
            var steps = 0
            while case let .wait(seconds) = KeepAlive.nextStep(expiresAt: expiresAt, now: clock,
                                                               lastAttemptAt: nil) {
                XCTAssertGreaterThan(seconds, 0)
                clock = clock.addingTimeInterval(seconds)
                steps += 1
                guard steps < 10 else { return XCTFail("lifetime \(lifetime) never renews") }
            }
            let remaining = expiresAt.timeIntervalSince(clock)
            XCTAssertGreaterThan(remaining, 0, "lifetime \(lifetime)")
            XCTAssertLessThanOrEqual(remaining, KeepAlive.refreshLeadSeconds, "lifetime \(lifetime)")
        }
    }

    func testInvalidSessionRenewsOnlyForForegroundExpiry() {
        let expired = now.addingTimeInterval(-1)
        let valid = now.addingTimeInterval(30)
        XCTAssertTrue(KeepAlive.renewsInvalidSession(expiresAt: expired, now: now, isForeground: true,
                                                     lastAttemptAt: nil))
        XCTAssertFalse(KeepAlive.renewsInvalidSession(expiresAt: expired, now: now, isForeground: false,
                                                      lastAttemptAt: nil))
        XCTAssertFalse(KeepAlive.renewsInvalidSession(expiresAt: valid, now: now, isForeground: true,
                                                      lastAttemptAt: nil),
                       "an invalid session that has not expired is a custody decision, not a renewal")
        XCTAssertFalse(KeepAlive.renewsInvalidSession(expiresAt: expired, now: now, isForeground: true,
                                                      lastAttemptAt: now.addingTimeInterval(-5)))
    }

    // MARK: Failed sends

    func testRetryMapsRecoverableToTheRoomQueueAndParkedToAnItemRetry() {
        XCTAssertEqual(MobileSendRecoveryPolicy.retryAction(isRecoverable: true), .enableRoomQueue)
        XCTAssertEqual(MobileSendRecoveryPolicy.retryAction(isRecoverable: false), .retryParkedRequest)
    }

    func testOnlyATokenParkedRequestIsRetriedWithoutAskingAndOnlyOnce() {
        XCTAssertTrue(MobileSendRecoveryPolicy.autoRetriesAfterRenewal(failureIsExpiredToken: true,
                                                                       isRecoverable: false,
                                                                       alreadyRetried: false))
        XCTAssertFalse(MobileSendRecoveryPolicy.autoRetriesAfterRenewal(failureIsExpiredToken: true,
                                                                        isRecoverable: false,
                                                                        alreadyRetried: true))
        XCTAssertFalse(MobileSendRecoveryPolicy.autoRetriesAfterRenewal(failureIsExpiredToken: false,
                                                                        isRecoverable: false,
                                                                        alreadyRetried: false))
        XCTAssertFalse(MobileSendRecoveryPolicy.autoRetriesAfterRenewal(failureIsExpiredToken: true,
                                                                        isRecoverable: true,
                                                                        alreadyRetried: false))
    }

    // MARK: Instant send

    func testARefusedSendNeverLosesTheText() {
        typealias Draft = MobileComposerDraftPolicy
        XCTAssertEqual(Draft.draftAfterRefusedSend(currentDraft: "", sentBody: "xin chào", sameRoomOpen: true),
                       .init(draft: "xin chào", droppedRefusedText: false))
        // Text typed after the tap is kept, and the refused text follows it.
        XCTAssertEqual(Draft.draftAfterRefusedSend(currentDraft: "new", sentBody: "old", sameRoomOpen: true),
                       .init(draft: "new\nold", droppedRefusedText: false))
        // Another room's composer never receives this room's text; the drop is reported.
        XCTAssertEqual(Draft.draftAfterRefusedSend(currentDraft: "", sentBody: "old", sameRoomOpen: false),
                       .init(draft: "", droppedRefusedText: true))
        XCTAssertEqual(Draft.draftAfterRefusedSend(currentDraft: "here", sentBody: "old", sameRoomOpen: false),
                       .init(draft: "here", droppedRefusedText: true))
    }

    func testTwoChainedRefusedSendsComeBackInTapOrder() {
        // The draft clears at each tap; refusals arrive in tap order.
        var draft = ""
        for body in ["first", "second"] {
            draft = MobileComposerDraftPolicy.draftAfterRefusedSend(currentDraft: draft, sentBody: body,
                                                                    sameRoomOpen: true).draft
        }
        XCTAssertEqual(draft, "first\nsecond")
    }

    // MARK: Renewal handover

    private typealias Handover = MobileTimelineHandoverPolicy

    func testHandoverKeepsOlderRowsAboveAShorterNewTimeline() {
        let shown = ["e1", "e2", "e3", "e4", "e5"]
        XCTAssertEqual(Handover.rows(displayed: shown, incoming: ["e4", "e5", "e6"], id: { $0 }),
                       ["e1", "e2", "e3", "e4", "e5", "e6"])
    }

    func testHandoverIsTheNewTimelineOnceItReachesTheOldestShownRow() {
        let shown = ["e2", "e3", "e4"]
        XCTAssertEqual(Handover.rows(displayed: shown, incoming: ["e2", "e3", "e4", "e5"], id: { $0 }),
                       ["e2", "e3", "e4", "e5"])
        XCTAssertEqual(Handover.rows(displayed: shown, incoming: ["e1", "e2", "e3"], id: { $0 }),
                       ["e1", "e2", "e3"], "an item the new timeline removed does not come back")
    }

    func testHandoverNeverBlanksAndNeverMixesUnrelatedRows() {
        XCTAssertEqual(Handover.rows(displayed: ["e1", "e2"], incoming: [String](), id: { $0 }), ["e1", "e2"])
        XCTAssertEqual(Handover.rows(displayed: ["e1", "e2"], incoming: ["x9"], id: { $0 }), ["x9"])
        XCTAssertEqual(Handover.rows(displayed: [String](), incoming: ["e1"], id: { $0 }), ["e1"])
    }

    func testHandoverAppliedToEachPublishConvergesOnTheNewTimeline() {
        // Invariant: as the new timeline pages older events in, the shown
        // list never loses a row it had and ends equal to the new timeline.
        let all = (1...40).map { "e\($0)" }
        var shown = Array(all[10...])
        let original = shown
        for start in stride(from: 35, through: 0, by: -5) {
            let incoming = Array(all[start...])
            let next = Handover.rows(displayed: shown, incoming: incoming, id: { $0 })
            XCTAssertTrue(Set(original).isSubset(of: Set(next)), "start \(start)")
            XCTAssertEqual(next.suffix(incoming.count), incoming[...], "start \(start)")
            XCTAssertEqual(Set(next).count, next.count, "no duplicate rows")
            shown = next
        }
        XCTAssertEqual(shown, all)
    }

    // MARK: Renewal single flight

    @MainActor
    func testSingleFlightJoinsAConcurrentCallerInsteadOfRunningTwice() async {
        let flight = MobileSingleFlight()
        var runs = 0
        let gate = AsyncGate()
        let first = Task { @MainActor in
            await flight.run {
                runs += 1
                await gate.wait()
            }
        }
        // Let the first run start and park on the gate.
        while runs == 0 { await Task.yield() }
        XCTAssertTrue(flight.isRunning)
        let second = Task { @MainActor in await flight.run { runs += 1 } }
        let joiner = Task { @MainActor in await flight.joinIfRunning() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(runs, 1, "a caller during a run never starts another")
        await gate.open()
        let firstRan = await first.value
        let secondRan = await second.value
        let joined = await joiner.value
        XCTAssertTrue(firstRan)
        XCTAssertFalse(secondRan)
        XCTAssertTrue(joined)
        XCTAssertEqual(runs, 1)
        XCTAssertFalse(flight.isRunning)
        let noneToJoin = await flight.joinIfRunning()
        XCTAssertFalse(noneToJoin)
    }

    @MainActor
    func testSingleFlightRunsAgainAfterTheRunFinishes() async {
        let flight = MobileSingleFlight()
        var runs = 0
        let firstRan = await flight.run { runs += 1 }
        let secondRan = await flight.run { runs += 1 }
        XCTAssertTrue(firstRan)
        XCTAssertTrue(secondRan)
        XCTAssertEqual(runs, 2)
    }

    // MARK: Shared (value-returning) flight: the auth herd coalescer

    @MainActor
    func testSharedFlightGivesNConcurrentCallersOneRunAndOneSettledReport() async throws {
        var settled: [(Int, Bool)] = []
        let flight = MobileSharedFlight<String> { callers, failure in settled.append((callers, failure != nil)) }
        var runs = 0
        let gate = AsyncGate()
        let callers = (0..<8).map { _ in
            Task { @MainActor in
                try await flight.run {
                    runs += 1
                    await gate.wait()
                    return "successor"
                }
            }
        }
        while runs == 0 { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(flight.isRunning)
        await gate.open()
        var values: [String] = []
        for caller in callers { values.append(try await caller.value) }
        XCTAssertEqual(runs, 1, "eight concurrent callers share one renewal")
        XCTAssertEqual(values, Array(repeating: "successor", count: 8))
        XCTAssertEqual(settled.count, 1)
        XCTAssertEqual(settled.first?.0, 8)
        XCTAssertEqual(settled.first?.1, false)
        XCTAssertFalse(flight.isRunning)
    }

    @MainActor
    func testSharedFlightFailureReachesEveryJoinedCallerAndTheNextCallRunsAgain() async throws {
        struct Offline: Error {}
        var settled: [(Int, Bool)] = []
        let flight = MobileSharedFlight<Int> { callers, failure in settled.append((callers, failure != nil)) }
        var runs = 0
        let gate = AsyncGate()
        let first = Task { @MainActor in
            try await flight.run { runs += 1; await gate.wait(); throw Offline() }
        }
        while runs == 0 { await Task.yield() }
        let second = Task { @MainActor in try await flight.run { runs += 1; return 2 } }
        for _ in 0..<20 { await Task.yield() }
        await gate.open()
        do { _ = try await first.value; XCTFail("the failure reaches the first caller") } catch is Offline {}
        do { _ = try await second.value; XCTFail("the failure reaches the joined caller") } catch is Offline {}
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(settled.count, 1)
        XCTAssertEqual(settled.first?.0, 2)
        XCTAssertEqual(settled.first?.1, true)
        let next = try await flight.run { runs += 1; return 3 }
        XCTAssertEqual(next, 3)
        XCTAssertEqual(runs, 2, "a settled failure never blocks the next renewal")
    }

    @MainActor
    func testSharedFlightLateCallerJoinsTheRunInsteadOfStartingOne() async throws {
        let flight = MobileSharedFlight<String>()
        let none = try await flight.joinIfRunning()
        XCTAssertNil(none, "nothing to join")
        let gate = AsyncGate()
        var runs = 0
        let first = Task { @MainActor in try await flight.run { runs += 1; await gate.wait(); return "successor" } }
        while runs == 0 { await Task.yield() }
        let late = Task { @MainActor in try await flight.joinIfRunning() }
        for _ in 0..<20 { await Task.yield() }
        await gate.open()
        let joined = try await late.value
        let value = try await first.value
        XCTAssertEqual(joined, "successor")
        XCTAssertEqual(value, "successor")
        XCTAssertEqual(runs, 1)
    }

    // MARK: Domain reread after a runtime swap (Sol R1 P1)

    /// The 1.0.19 R1 ordering: the agents read starts on runtime A, its
    /// authorization waits for keep-alive, keep-alive installs runtime B, and
    /// the read then succeeds. The response is not published to B (guards
    /// kept) but asks for one reread instead of leaving the roster stale.
    func testSuccessfulResponseAfterARuntimeSwapAsksForARereadNotAPublish() {
        typealias Publication = MobileDomainReadPublication
        XCTAssertEqual(Publication.decide(sameInstallation: true, sameRuntime: false, sameClient: true,
                                          signingOut: false), .rereadAfterRuntimeSwap)
        XCTAssertEqual(Publication.decide(sameInstallation: true, sameRuntime: true, sameClient: true,
                                          signingOut: false), .publish)
        XCTAssertEqual(Publication.decide(sameInstallation: false, sameRuntime: false, sameClient: true,
                                          signingOut: false), .drop, "another account never rereads")
        XCTAssertEqual(Publication.decide(sameInstallation: true, sameRuntime: false, sameClient: false,
                                          signingOut: false), .drop, "a replaced client owns its own reads")
        XCTAssertEqual(Publication.decide(sameInstallation: true, sameRuntime: false, sameClient: true,
                                          signingOut: true), .drop)
        XCTAssertEqual(Publication.decide(sameInstallation: true, sameRuntime: true, sameClient: true,
                                          signingOut: false, cancelled: true), .drop)
    }

    func testRereadGateCoalescesRequestsAndStaysPendingUntilAReadStarts() {
        var gate = MobileDomainRereadGate()
        XCTAssertFalse(gate.trigger(), "nothing failed, nothing to reread")
        // A herd of discarded responses schedules one reread.
        XCTAssertTrue(gate.request())
        XCTAssertFalse(gate.request())
        XCTAssertFalse(gate.request())
        // The task found a refresh still running: the request stays pending.
        XCTAssertFalse(gate.start(busy: true))
        XCTAssertTrue(gate.pending)
        XCTAssertFalse(gate.scheduled)
        // The next trigger schedules it again, and it starts once.
        XCTAssertTrue(gate.trigger())
        XCTAssertTrue(gate.start(busy: false))
        XCTAssertFalse(gate.pending)
        XCTAssertFalse(gate.start(busy: false), "one start per pending request")
        // An auth failure waits for recovery: it never schedules by itself.
        gate.markFailed()
        XCTAssertTrue(gate.pending)
        XCTAssertFalse(gate.scheduled)
        XCTAssertTrue(gate.trigger())
        gate.reset()
        XCTAssertFalse(gate.pending)
        XCTAssertFalse(gate.trigger())
    }

    @MainActor
    func testSessionSwapRetryRunsOnceMoreOnTheReplacementOnly() async throws {
        final class Session { let name: String; init(_ name: String) { self.name = name } }
        struct Retired: Error {}
        let old = Session("old"), replacement = Session("new")
        var current: Session? = old
        var ran: [String] = []
        var retries = 0
        let value = try await MobileSessionSwapRetry.run(current: { current }, onRetry: { retries += 1 }) { session in
            ran.append(session.name)
            if session === old {
                current = replacement // renewal installs the replacement mid-step
                throw Retired()
            }
            return "confirmed-on-" + session.name
        }
        XCTAssertEqual(value, "confirmed-on-new")
        XCTAssertEqual(ran, ["old", "new"])
        XCTAssertEqual(retries, 1)

        // No swap: the failure is the answer, nothing runs twice.
        current = old
        ran = []
        do {
            _ = try await MobileSessionSwapRetry.run(current: { current }) { session -> String in
                ran.append(session.name)
                throw Retired()
            }
            XCTFail("expected the failure")
        } catch is Retired {}
        XCTAssertEqual(ran, ["old"])

        // A replacement that also fails is not retried a third time.
        var sessions = [Session("a"), Session("b"), Session("c")]
        current = sessions.removeFirst()
        ran = []
        do {
            _ = try await MobileSessionSwapRetry.run(current: { current }) { session -> String in
                ran.append(session.name)
                if !sessions.isEmpty { current = sessions.removeFirst() }
                throw Retired()
            }
            XCTFail("expected the failure")
        } catch is Retired {}
        XCTAssertEqual(ran, ["a", "b"])
    }

    @MainActor
    func testBoundedWaitReportsAFastOperationAndStopsWaitingForASlowOne() async {
        var finished = false
        let fast = await MobileBoundedWait.run(atMost: .seconds(2)) { finished = true }
        XCTAssertTrue(fast)
        XCTAssertTrue(finished)
        let gate = AsyncGate()
        let started = ContinuousClock.now
        let slow = await MobileBoundedWait.run(atMost: .milliseconds(50)) { await gate.wait() }
        XCTAssertFalse(slow, "a stalled operation never holds the caller past the limit")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
        await gate.open()
    }
}

/// Opens once; every waiter before and after the opening proceeds.
private actor AsyncGate {
    private var isOpen = false
    private var waiters = [CheckedContinuation<Void, Never>]()

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
