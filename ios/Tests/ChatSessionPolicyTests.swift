import XCTest
@testable import AtumNativeAPI

final class ChatSessionPolicyTests: XCTestCase {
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

    func testRereadGateCoalescesRequestsAndStaysPendingUntilAReadStarts() {
        var gate = MobileDomainRereadGate()
        XCTAssertFalse(gate.trigger(), "nothing failed, nothing to reread")
        gate.markFailed()
        XCTAssertTrue(gate.trigger())
        XCTAssertFalse(gate.trigger())
        XCTAssertFalse(gate.trigger())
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
