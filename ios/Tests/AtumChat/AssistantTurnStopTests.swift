import XCTest
@testable import AtumChat

/// Review C1: the composer's working state and its Stop. Which turn is in
/// progress (the desktop's `matrixCloudStopTarget` fallback) and the stop
/// state machine (in progress → stopping → stopped or failed; a retry re-sends
/// the same idempotency key).
final class AssistantTurnSignalTests: XCTestCase {
    private func rows(_ items: [ChatItem]) -> [ChatRow] { items.map { ChatRow(item: $0) } }
    private let typing = ChatItem(id: "atum.typing", kind: .typing(names: ["Atum"]))

    private func working(_ id: String, replyTo: String, phase: ChatProgress.Phase = .working) -> ChatItem {
        var item = F.notice(id, from: F.agent, "Đang tìm", replyTo: replyTo)
        item.progress = ChatProgress(phase: phase)
        return item
    }

    func testMyUnansweredQuestionWhileTheAgentTypesIsATurnInProgress() {
        let signal = AssistantTurnSignal.read(rows([F.mine("q1"), typing]), kind: .assistant)
        XCTAssertEqual(signal, AssistantTurnSignal(unanswered: "$q1", working: true))
    }

    func testALiveWorkingLineIsWorkingAndASettledOneIsNot() {
        XCTAssertTrue(AssistantTurnSignal.read(rows([F.mine("q1"), working("w", replyTo: "$q1")]),
                                               kind: .assistant).working)
        XCTAssertFalse(AssistantTurnSignal.read(rows([F.mine("q1"), working("w", replyTo: "$q1", phase: .settled)]),
                                                kind: .assistant).working)
    }

    func testTheAnswerOrAStatusLineNamingTheQuestionEndsIt() {
        let answered = AssistantTurnSignal.read(
            rows([F.mine("q1"), F.text("a1", from: F.agent, "Đây", replyTo: "$q1")]), kind: .assistant)
        XCTAssertNil(answered.unanswered)
        let noticed = AssistantTurnSignal.read(
            rows([F.mine("q1"), F.notice("n1", from: F.agent, "Đã dừng", replyTo: "$q1")]), kind: .assistant)
        XCTAssertNil(noticed.unanswered)
    }

    func testAnInterimRemarkOrAWorkingLineDoesNotEndIt() {
        var interim = F.text("i1", from: F.agent, "Một lát", replyTo: "$q1")
        interim.interim = true
        let signal = AssistantTurnSignal.read(rows([F.mine("q1"), interim, working("w", replyTo: "$q1")]),
                                              kind: .assistant)
        XCTAssertEqual(signal, AssistantTurnSignal(unanswered: "$q1", working: true))
    }

    func testOnlyMyNewestTopLevelSentQuestionCounts() {
        // A send still on its way has no event ID yet: nothing to name.
        XCTAssertNil(AssistantTurnSignal.read(rows([F.mine("q1"), F.echo("q2"), typing]), kind: .assistant).unanswered)
        // An answer to an older question does not answer the newer one.
        let newer = AssistantTurnSignal.read(
            rows([F.mine("q1"), F.text("a1", from: F.agent, replyTo: "$q1"), F.mine("q2"), typing]), kind: .assistant)
        XCTAssertEqual(newer.unanswered, "$q2")
        // A thread message starts no turn.
        var threaded = F.mine("t1")
        threaded.threadRoot = "$root"
        XCTAssertEqual(AssistantTurnSignal.read(rows([F.mine("q1"), threaded, typing]), kind: .assistant).unanswered,
                       "$q1")
    }

    func testAnAgentMessageWithNoReplyAfterTheQuestionHidesStop() {
        let signal = AssistantTurnSignal.read(rows([F.mine("q1"), F.text("a1", from: F.agent), typing]),
                                              kind: .assistant)
        XCTAssertNil(signal.unanswered)
    }

    func testOnlyMyAssistantsChatHasTurns() {
        for kind in [RoomKind.person, .group, .appBot] {
            XCTAssertEqual(AssistantTurnSignal.read(rows([F.mine("q1"), typing]), kind: kind), .idle, "\(kind)")
        }
    }
}

final class AssistantTurnStopTests: XCTestCase {
    private let working = AssistantTurnSignal(unanswered: "$q1", working: true)

    private func inProgress() -> AssistantTurnStop {
        var stop = AssistantTurnStop()
        stop.observe(working)
        return stop
    }

    func testNoTurnNoStop() {
        var stop = AssistantTurnStop()
        stop.observe(.idle)
        XCTAssertEqual(stop.phase, .idle)
        XCTAssertFalse(stop.offersStop)
        XCTAssertNil(stop.beginStop(newRequestID: "r1"))
        // An unanswered question with no sign of work is not a turn in progress.
        stop.observe(AssistantTurnSignal(unanswered: "$q1", working: false))
        XCTAssertEqual(stop.phase, .idle)
    }

    func testInProgressThenStoppingThenStopped() {
        var stop = inProgress()
        XCTAssertEqual(stop.phase, .working)
        XCTAssertTrue(stop.offersStop)
        let intent = stop.beginStop(newRequestID: "r1")
        XCTAssertEqual(intent, AssistantTurnStopIntent(eventID: "$q1", requestID: "r1"))
        XCTAssertEqual(intent.map { String(describing: $0.eventID) }, "$q1",
                       "legacy event-only probes keep the unwrapped ID")
        XCTAssertEqual(stop.phase, .stopping)
        XCTAssertFalse(stop.offersStop, "no second request while one is out")
        XCTAssertNil(stop.beginStop(newRequestID: "r2"))
        stop.resolve(.stopped, for: intent!)
        XCTAssertEqual(stop.phase, .stopped)
        XCTAssertTrue(stop.isWorking, "the turn stays shown until the room ends it")
        // The agent's stopped line names the question: the turn is over.
        stop.observe(.idle)
        XCTAssertEqual(stop.phase, .idle)
    }

    func testStopRequestedStaysStoppingUntilTheTurnEnds() {
        var stop = inProgress()
        let intent = stop.beginStop(newRequestID: "r1")!
        stop.resolve(.stopRequested, for: intent)
        XCTAssertEqual(stop.phase, .stopping, "never shown as stopped on stop_requested")
        stop.observe(AssistantTurnSignal(unanswered: "$q1", working: false))
        XCTAssertEqual(stop.phase, .stopping)
        stop.observe(.idle)
        XCTAssertEqual(stop.phase, .idle)
    }

    func testCompletedMeansNothingWasStopped() {
        var stop = inProgress()
        let intent = stop.beginStop(newRequestID: "r1")!
        stop.resolve(.completed, for: intent)
        XCTAssertEqual(stop.phase, .finishing)
        XCTAssertFalse(stop.offersStop)
    }

    func testAFailureIsReportedAndTheRetryResendsTheSameKey() {
        var stop = inProgress()
        let first = stop.beginStop(newRequestID: "r1")!
        stop.resolve(.failed, for: first)
        XCTAssertEqual(stop.phase, .failed, "not stopped")
        XCTAssertTrue(stop.isWorking, "the turn is still shown as in progress")
        XCTAssertTrue(stop.offersStop)
        let retry = stop.beginStop(newRequestID: "r2")
        XCTAssertEqual(retry, first, "idempotent on (owner, requestId)")
        stop.resolve(.stopped, for: retry!)
        XCTAssertEqual(stop.phase, .stopped)
    }

    func testTheLatchKeepsStopAfterTypingLapses() {
        var stop = inProgress()
        stop.observe(AssistantTurnSignal(unanswered: "$q1", working: false))
        XCTAssertEqual(stop.phase, .working)
        XCTAssertEqual(stop.target, "$q1")
    }

    func testANewQuestionIsANewTurnWithANewKey() {
        var stop = inProgress()
        let first = stop.beginStop(newRequestID: "r1")!
        stop.resolve(.failed, for: first)
        stop.observe(AssistantTurnSignal(unanswered: "$q2", working: true))
        XCTAssertEqual(stop.phase, .working)
        XCTAssertNil(stop.requestID)
        XCTAssertEqual(stop.beginStop(newRequestID: "r3"), AssistantTurnStopIntent(eventID: "$q2", requestID: "r3"))
    }

    func testALateReplyForAnEarlierTurnChangesNothing() {
        var stop = inProgress()
        let first = stop.beginStop(newRequestID: "r1")!
        stop.observe(AssistantTurnSignal(unanswered: "$q2", working: true))
        stop.resolve(.stopped, for: first)
        XCTAssertEqual(stop.phase, .working)
        XCTAssertEqual(stop.target, "$q2")
    }

    /// `atum.agent-turns/1` `client-stopped.sequence.json`: sent → working →
    /// stopping → stopped, through this machine's phases.
    func testFollowsTheClientStoppedFixture() {
        var stop = AssistantTurnStop()
        stop.observe(working)                                  // turn_state_claimed_or_dispatched
        XCTAssertEqual(stop.phase, .working)
        let intent = stop.beginStop(newRequestID: "r1")!        // stop_sent
        XCTAssertEqual(stop.phase, .stopping)
        stop.resolve(.stopped, for: intent)                    // stop_result_or_outcome_stopped
        XCTAssertEqual(stop.phase, .stopped)
    }
}

final class MessageMenuLayoutTests: XCTestCase {
    private let bounds = 60.0...800.0
    private let reactions = 52.0, menu = 140.0, gap = 8.0

    /// The three parts never overlap and stay inside the band.
    private func assertSeparate(_ layout: MessageMenuLayout, file: StaticString = #filePath, line: UInt = #line) {
        var spans = [(layout.previewTop, layout.previewTop + layout.previewHeight)]
        if let top = layout.reactionsTop { spans.append((top, top + reactions)) }
        spans.append((layout.menuTop, layout.menuTop + menu))
        for span in spans {
            XCTAssertGreaterThanOrEqual(span.0, bounds.lowerBound - 0.001, "above the band", file: file, line: line)
            XCTAssertLessThanOrEqual(span.1, bounds.upperBound + 0.001, "below the band", file: file, line: line)
        }
        let sorted = spans.sorted { $0.0 < $1.0 }
        for (upper, lower) in zip(sorted, sorted.dropFirst()) {
            XCTAssertLessThanOrEqual(upper.1, lower.0 + 0.001, "overlap \(upper) \(lower)", file: file, line: line)
        }
    }

    func testAMessageMidScreenStaysInPlaceWithTheCapsuleAboveAndTheMenuBelow() {
        let layout = MessageMenuLayout.place(sourceTop: 300, bounds: bounds, reactions: reactions,
                                             preview: 80, menu: menu, gap: gap)
        XCTAssertEqual(layout.arrangement, .reactionsAbove)
        XCTAssertEqual(layout.previewTop, 300)
        XCTAssertEqual(layout.reactionsTop, 300 - gap - reactions)
        XCTAssertEqual(layout.menuTop, 380 + gap)
        assertSeparate(layout)
    }

    func testAMessageLowOnTheScreenFlipsInsteadOfMoving() {
        let layout = MessageMenuLayout.place(sourceTop: 680, bounds: bounds, reactions: reactions,
                                             preview: 60, menu: menu, gap: gap)
        XCTAssertEqual(layout.arrangement, .menuAbove)
        XCTAssertEqual(layout.previewTop, 680, "the message keeps its place")
        XCTAssertEqual(layout.reactionsTop, 740 + gap)
        assertSeparate(layout)
    }

    func testAMessageUnderTheBarMovesDownOnlyAsFarAsItMust() {
        let layout = MessageMenuLayout.place(sourceTop: 20, bounds: bounds, reactions: reactions,
                                             preview: 80, menu: menu, gap: gap)
        XCTAssertEqual(layout.arrangement, .reactionsAbove)
        XCTAssertEqual(layout.reactionsTop, bounds.lowerBound)
        assertSeparate(layout)
    }

    func testATallMessageIsCutSoTheStackFits() {
        let layout = MessageMenuLayout.place(sourceTop: 100, bounds: bounds, reactions: reactions,
                                             preview: 2_000, menu: menu, gap: gap)
        XCTAssertEqual(layout.previewHeight, (bounds.upperBound - bounds.lowerBound) - reactions - menu - 2 * gap)
        assertSeparate(layout)
    }

    func testNoCapsuleWhenTheMessageOffersNoReactions() {
        let layout = MessageMenuLayout.place(sourceTop: 300, bounds: bounds, reactions: nil,
                                             preview: 80, menu: menu, gap: gap)
        XCTAssertNil(layout.reactionsTop)
        XCTAssertEqual(layout.previewTop, 300)
        assertSeparate(layout)
    }

    func testEveryPositionOnTheScreenKeepsThePartsApart() {
        for sourceTop in stride(from: -100.0, through: 900.0, by: 10) {
            for preview in [40.0, 200.0, 420.0, 900.0] {
                assertSeparate(MessageMenuLayout.place(sourceTop: sourceTop, bounds: bounds, reactions: reactions,
                                                       preview: preview, menu: menu, gap: gap))
            }
        }
    }
}

extension AssistantTurnSignalTests {
    func testDesktop75NativeThreadInterimSurvivesFinalWithoutEndingTheRoomTurn() {
        // Desktop #75 forwards reply_to=$reply and thread_id=$thread to Matrix
        // adapter.py, which emits this unmarked text and thread fallback.
        let interimWire = #"""
        {"msgtype":"m.text","body":"Checking the calendar.","m.relates_to":{
          "rel_type":"m.thread","event_id":"$thread","is_falling_back":true,
          "m.in_reply_to":{"event_id":"$reply"}}}
        """#
        var interim = F.text("native", from: F.agent, "Checking the calendar.", replyTo: "$reply", threadRoot: "$thread")
        AtumTurnMarkers.parse(json: interimWire).apply(to: &interim)
        XCTAssertFalse(interim.interim)
        let question = F.mine("reply")
        let status = working("work", replyTo: "$reply")
        let context = F.assistantRoom()
        let live = Projection.rows([question, status, interim], context: context)
        XCTAssertEqual(F.ids(live), ["reply", "native", Projection.typingRowID])
        XCTAssertEqual(AssistantTurnSignal.read(live, kind: .assistant),
                       AssistantTurnSignal(unanswered: "$reply", working: true))

        let finalWire = #"{"msgtype":"m.text","body":"Checking the calendar.","m.relates_to":{"m.in_reply_to":{"event_id":"$reply"}}}"#
        var final = F.text("final", from: F.agent, interim.body, replyTo: "$reply")
        AtumTurnMarkers.parse(json: finalWire).apply(to: &final)
        let settled = Projection.rows([question, status, interim, final], context: context)
        XCTAssertEqual(F.ids(settled), ["reply", "native", "final"])
        XCTAssertEqual(AssistantTurnSignal.read(settled, kind: .assistant),
                       .init(unanswered: nil, working: false,
                             latestReply: .init(eventID: "$final", timestamp: final.timestamp)))
    }

    func testUnmarkedTopLevelTextHasTheSameShapeAsAFinalAnswer() {
        let native = #"{"msgtype":"m.text","body":"Checking the calendar.","m.relates_to":{"m.in_reply_to":{"event_id":"$reply"}}}"#
        let final = #"{"msgtype":"m.text","body":"Calendar checked.","m.relates_to":{"m.in_reply_to":{"event_id":"$reply"}}}"#
        XCTAssertEqual(AtumTurnMarkers.parse(json: native), AtumTurnMarkers.parse(json: final))
    }

    func testTerminalScheduleReceiptUnmasksCurrentTypedTurnBeforeRedaction() throws {
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "finished"))
        var scheduled = working("cron", replyTo: "$unrelated")
        scheduled.timestamp = F.at(0)
        scheduled.progress?.isScheduled = true
        scheduled.progress?.schedule = execution
        var projector = TimelineProjector(generation: 1, context: F.assistantRoom())
        projector.typingNames = ["Atum"]
        var stop = AssistantTurnStop()
        let before = try projector.apply([.append([scheduled, F.mine("question")])], now: F.at(1))
        let signal = AssistantTurnSignal.read(before.snapshot.rows, kind: .assistant)
        XCTAssertEqual(signal.scheduledSince, scheduled.timestamp)
        stop.observe(signal)
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "schedule"))
        XCTAssertEqual(intent.target, .schedule(execution))

        stop.resolve(.completed, for: intent)
        projector.settledSchedules.insert(execution)
        let after = projector.project(now: F.at(1))
        stop.observe(AssistantTurnSignal.read(after.snapshot.rows, kind: .assistant))
        XCTAssertEqual(stop.selection, .turn(eventID: "$question"))
        XCTAssertTrue(stop.offersStop)
        XCTAssertEqual(projector.buffer.items.first?.progress?.schedule, execution)

        let next = try XCTUnwrap(ChatScheduleExecution(job: execution.job, execution: "next"))
        scheduled.progress?.schedule = next
        let differentRun = try projector.apply([.set(index: 0, item: scheduled)], now: F.at(1))
        XCTAssertEqual(AssistantTurnSignal.read(differentRun.snapshot.rows, kind: .assistant).scheduled, next)
    }

    func testAbandonedScheduleExpiresWithoutAnotherTimelineEvent() throws {
        var scheduled = working("cron", replyTo: "$unrelated")
        scheduled.timestamp = F.at(0)
        scheduled.progress?.isScheduled = true
        scheduled.progress?.schedule = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "abandoned"))
        scheduled.progress?.scheduledRevisedAt = F.at(3)
        var projector = TimelineProjector(generation: 1, context: F.assistantRoom())
        let live = try projector.apply([.append([scheduled])], now: F.at(10))
        let expiry = try XCTUnwrap(live.nextNoAnswerChange)
        XCTAssertEqual(expiry, F.at(12).addingTimeInterval(0.001))
        XCTAssertTrue(AssistantTurnSignal.read(live.snapshot.rows, kind: .assistant).hasScheduledWork)
        let expired = projector.project(now: expiry)
        XCTAssertEqual(AssistantTurnSignal.read(expired.snapshot.rows, kind: .assistant), .idle)
        XCTAssertNil(expired.nextNoAnswerChange)
    }

    func testExactScheduleFooterOutlivesAnotherExecutionsAnswer() throws {
        var scheduled = working("cron", replyTo: "$unrelated")
        scheduled.progress?.isScheduled = true
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-a"))
        scheduled.progress?.schedule = execution
        let rows = Projection.rows([F.mine("question"), scheduled, F.text("other", from: F.agent)],
                                   context: F.assistantRoom())
        XCTAssertEqual(AssistantTurnSignal.read(rows, kind: .assistant).scheduled, execution)
        XCTAssertEqual(F.ids(rows), ["question", "other", Projection.typingRowID])

        scheduled.delivery = .sending()
        let local = Projection.rows([F.mine("question"), scheduled], context: F.assistantRoom())
        let unavailable = AssistantTurnSignal.read(local, kind: .assistant)
        XCTAssertNil(unavailable.scheduled)
        XCTAssertTrue(unavailable.hasScheduledWork)
        XCTAssertNil(unavailable.unanswered)
    }
}

extension AssistantTurnStopTests {
    func testScheduledStopSelectsTheExactExecutionAndIgnoresLateReceipts() throws {
        let a = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-a"))
        let b = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-b"))
        var stop = inProgress()
        stop.observe(.init(unanswered: "$question", working: true, scheduled: a))
        let first = try XCTUnwrap(stop.beginStop(newRequestID: "first"))
        XCTAssertEqual(first.target, .schedule(a))
        stop.retryPendingSchedule(for: first)
        XCTAssertEqual(stop.phase, .stopping, "still in flight")
        stop.resolve(.failed, for: first)
        XCTAssertEqual(stop.phase, .failed)
        XCTAssertEqual(stop.beginStop(newRequestID: "retry"), first)
        stop.resolve(.stopRequested, for: first)
        XCTAssertEqual(stop.phase, .stopping)
        stop.retryPendingSchedule(for: first)
        XCTAssertEqual(stop.phase, .working)
        XCTAssertEqual(stop.beginStop(newRequestID: "after pending"), first)

        stop.observe(.init(unanswered: "$question", working: true, scheduled: b))
        stop.retryPendingSchedule(for: first)
        stop.resolve(.stopped, for: first)
        XCTAssertEqual(stop.phase, .working)
        let second = try XCTUnwrap(stop.beginStop(newRequestID: "second"))
        XCTAssertEqual(second.target, .schedule(b))
        stop.resolve(.completed, for: second)
        XCTAssertEqual(stop.phase, .finishing)

        stop.observe(.init(unanswered: "$question", working: true, hasScheduledWork: true))
        XCTAssertNil(stop.selection)
        XCTAssertEqual(stop.phase, .working)
        XCTAssertFalse(stop.offersStop)
        XCTAssertNil(stop.beginStop(newRequestID: "unresolved"))
    }
}

/// Wave 4 E5: what the composer draws, state by state, as the desktop
/// composer renders it (atum-desktop #46 `e4ff060c`, #87).
extension AssistantTurnStopTests {
    func testTheTurnStopReadsStoppingThenSettlesQuietly() throws {
        var stop = AssistantTurnStop()
        XCTAssertEqual(stop.control, .hidden)
        XCTAssertNil(stop.notice)
        stop.observe(.init(unanswered: "$q1", working: true))
        XCTAssertEqual(stop.control, .stop(enabled: true))
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
        XCTAssertEqual(stop.control, .stopping, "Stopping… from the tap")
        stop.resolve(.stopRequested, for: intent)
        XCTAssertEqual(stop.control, .stopping, "stop_requested is never stopped")
        XCTAssertNil(stop.notice)
        stop.settlePendingTurn(for: AssistantTurnStopIntent(eventID: "$q1", requestID: "other"))
        XCTAssertEqual(stop.phase, .stopping, "another request's timer changes nothing")
        stop.settlePendingTurn(for: intent)
        XCTAssertEqual(stop.phase, .settled)
        XCTAssertEqual(stop.control, .stop(enabled: false), "the label goes; Stop stays disabled")
        XCTAssertNil(stop.notice, "settles without a word")
        XCTAssertNil(stop.beginStop(newRequestID: "r2"))
        stop.observe(.idle)
        XCTAssertEqual(stop.control, .hidden)
    }

    func testAConfirmedTurnStopOrACompletedTurnLeavesADisabledStopAndNoLine() throws {
        for result in [AssistantTurnStopResult.stopped, .completed] {
            var stop = inProgress()
            let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
            stop.resolve(result, for: intent)
            XCTAssertEqual(stop.control, .stop(enabled: false), "\(result)")
            XCTAssertNil(stop.notice, "desktop shows no band for a turn: \(result)")
            stop.observe(.idle)
            XCTAssertEqual(stop.control, .hidden)
            XCTAssertNil(stop.notice)
        }
    }

    func testAReadyDraftTakesTheSlotFromADisabledStop() throws {
        for result in [AssistantTurnStopResult.stopped, .completed, .stopRequested] {
            var stop = inProgress()
            XCTAssertEqual(stop.control(canSend: true), .stop(enabled: true))
            let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
            XCTAssertEqual(stop.control(canSend: true), .stopping)
            stop.resolve(result, for: intent)
            stop.settlePendingTurn(for: intent)
            XCTAssertEqual(stop.control(canSend: false), .stop(enabled: false))
            XCTAssertEqual(stop.control(canSend: true), .hidden)
        }
    }

    func testARefusedStopSaysSoAndOffersStopAgain() throws {
        var stop = inProgress()
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
        stop.resolve(.failed, for: intent)
        XCTAssertEqual(stop.control, .stop(enabled: true))
        XCTAssertEqual(stop.notice, .refused)
        _ = stop.beginStop(newRequestID: "r2")
        XCTAssertEqual(stop.control, .stopping)
        XCTAssertNil(stop.notice, "the band goes while the retry is out")
    }

    func testAConfirmedScheduledStopSaysStoppedUntilAnotherTurnIsNamed() throws {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-a"))
        var stop = AssistantTurnStop()
        stop.observe(.init(unanswered: nil, working: true, scheduled: run))
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
        stop.settlePendingTurn(for: intent)
        XCTAssertEqual(stop.phase, .stopping, "a scheduled Stop never settles; it is re-offered")
        stop.resolve(.stopped, for: intent)
        XCTAssertEqual(stop.control, .stop(enabled: false))
        XCTAssertEqual(stop.notice, .scheduledStopped)
        // The run's marker clears: the band stays, Stop goes.
        stop.observe(.idle)
        XCTAssertEqual(stop.control, .hidden)
        XCTAssertEqual(stop.notice, .scheduledStopped)
        XCTAssertFalse(stop.isWorking)
        stop.observe(.init(unanswered: "$q1", working: false))
        XCTAssertEqual(stop.notice, .scheduledStopped, "nothing named yet")
        // A new turn is named: the band goes.
        stop.observe(.init(unanswered: "$q1", working: true))
        XCTAssertNil(stop.notice)
        XCTAssertEqual(stop.control, .stop(enabled: true))
        XCTAssertFalse(stop.presentsScheduledStop)
    }

    func testAScheduledStopRequestedIsReofferedAndAnUnresolvedRunIsDisabled() throws {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-a"))
        var stop = AssistantTurnStop()
        stop.observe(.init(unanswered: nil, working: true, scheduled: run))
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
        stop.resolve(.stopRequested, for: intent)
        XCTAssertEqual(stop.control, .stopping)
        XCTAssertTrue(stop.presentsScheduledStop)
        stop.retryPendingSchedule(for: intent)
        XCTAssertEqual(stop.control, .stop(enabled: true))
        XCTAssertNil(stop.notice)

        var unresolved = AssistantTurnStop()
        unresolved.observe(.init(unanswered: "$q1", working: true, hasScheduledWork: true))
        XCTAssertEqual(unresolved.control, .stop(enabled: false), "no exact target: a disabled Stop")
        XCTAssertTrue(unresolved.presentsScheduledStop)
    }

    func testAScheduledStoppedBandClearsWhenAnUnresolvedRunAppears() throws {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-a"))
        var stop = AssistantTurnStop()
        stop.observe(.init(unanswered: nil, working: true, scheduled: run))
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
        stop.resolve(.stopped, for: intent)
        stop.observe(.init(unanswered: nil, working: true, hasScheduledWork: true))
        XCTAssertNil(stop.notice)
    }
}

/// Review r1, finding 2: a scheduled receipt that lands after the timeline
/// cleared the run's marker.
extension AssistantTurnStopTests {
    private func scheduledInFlight(_ name: String = "run-a") throws -> (AssistantTurnStop, AssistantTurnStopIntent) {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: name))
        var stop = AssistantTurnStop()
        stop.observe(.init(unanswered: nil, working: true, scheduled: run))
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "r1"))
        return (stop, intent)
    }

    func testALateScheduledConfirmationAfterTheMarkerClearedStillSaysStopped() throws {
        var (stop, intent) = try scheduledInFlight()
        stop.observe(.idle)
        XCTAssertTrue(stop.scheduleMarkerCleared, "the exact attempt is kept")
        XCTAssertEqual(stop.control, .stopping)
        XCTAssertTrue(stop.resolve(.stopped, for: intent))
        XCTAssertEqual(stop.notice, .scheduledStopped)
        XCTAssertEqual(stop.control, .hidden, "the run is over")
        XCTAssertFalse(stop.isWorking)
    }

    func testALateScheduledReceiptOtherThanStoppedSettlesQuietly() throws {
        for result in [AssistantTurnStopResult.failed, .completed, .stopRequested] {
            var (stop, intent) = try scheduledInFlight()
            stop.observe(.idle)
            XCTAssertTrue(stop.resolve(result, for: intent))
            XCTAssertEqual(stop.control, .hidden, "\(result)")
            XCTAssertNil(stop.notice, "\(result)")
        }
    }

    func testANewTurnTakesTheComposerFromTheClearedScheduledAttempt() throws {
        var (stop, intent) = try scheduledInFlight()
        stop.observe(.idle)
        stop.observe(.init(unanswered: "$newer", working: true))
        XCTAssertEqual(stop.selection, .turn(eventID: "$newer"))
        XCTAssertFalse(stop.resolve(.stopped, for: intent), "a late receipt never lands on a newer reply")
        XCTAssertNil(stop.notice)
        XCTAssertEqual(stop.control, .stop(enabled: true))
        // A new unresolved run takes over too.
        var (other, otherIntent) = try scheduledInFlight()
        other.observe(.idle)
        other.observe(.init(unanswered: nil, working: true, hasScheduledWork: true))
        XCTAssertFalse(other.resolve(.stopped, for: otherIntent))
        XCTAssertNil(other.notice)
    }

    func testAPendingScheduledStopIsNotReofferedOnceItsRunCleared() throws {
        var (stop, intent) = try scheduledInFlight()
        stop.resolve(.stopRequested, for: intent)
        stop.observe(.idle)
        XCTAssertEqual(stop.control, .stopping)
        stop.retryPendingSchedule(for: intent)
        XCTAssertEqual(stop.control, .hidden, "no Stop for a run that is gone")
        XCTAssertNil(stop.notice)
    }

    func testAReturningScheduleIsRetryableAfterThePendingTimer() throws {
        var (stop, intent) = try scheduledInFlight()
        guard case let .schedule(run) = intent.target else { return XCTFail("expected a schedule") }
        stop.resolve(.stopRequested, for: intent)
        stop.observe(.idle)
        stop.observe(.init(unanswered: nil, working: true, scheduled: run))
        XCTAssertFalse(stop.scheduleMarkerCleared)
        stop.retryPendingSchedule(for: intent)
        XCTAssertEqual(stop.beginStop(newRequestID: "retry"), intent)
    }

    func testAReturningScheduleIsRetryableAfterAFailedReceipt() throws {
        var (stop, intent) = try scheduledInFlight()
        guard case let .schedule(run) = intent.target else { return XCTFail("expected a schedule") }
        stop.observe(.idle)
        stop.observe(.init(unanswered: nil, working: true, scheduled: run))
        XCTAssertTrue(stop.resolve(.failed, for: intent))
        XCTAssertEqual(stop.notice, .refused)
        XCTAssertEqual(stop.beginStop(newRequestID: "retry"), intent)
    }

    func testAScheduleKeepsItsRequestWhileAnOlderQuestionIsShown() throws {
        var (stop, intent) = try scheduledInFlight()
        guard case let .schedule(run) = intent.target else { return XCTFail("expected a schedule") }
        let oldQuestion = AssistantTurnSignal(unanswered: "$older", working: true)
        let scheduled = AssistantTurnSignal(unanswered: nil, working: true, scheduled: run)
        stop.observe(oldQuestion)
        XCTAssertEqual(stop.target, "$older")
        stop.observe(scheduled)
        XCTAssertEqual(stop.control, .stopping)
        XCTAssertNil(stop.beginStop(newRequestID: "duplicate"))

        stop.observe(oldQuestion)
        XCTAssertFalse(stop.resolve(.stopRequested, for: intent))
        stop.retryPendingSchedule(for: intent)
        XCTAssertEqual(stop.target, "$older")
        stop.observe(scheduled)
        XCTAssertEqual(stop.beginStop(newRequestID: "retry"), intent)
    }

    func testDiscoveringAnOlderReplyDoesNotSuppressScheduledConfirmation() throws {
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run"))
        var stop = AssistantTurnStop()
        stop.observe(.init(unanswered: nil, working: true, scheduled: execution, scheduledSince: F.at(2)))
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "request"))
        stop.observe(.init(unanswered: nil, working: false,
                           latestReply: .init(eventID: "$older", timestamp: F.at(1))))
        XCTAssertTrue(stop.resolve(.stopped, for: intent))
        XCTAssertEqual(stop.notice, .scheduledStopped)
    }

    func testATurnReceiptAndTimerSettleEvenWhileTheQuestionIsHidden() throws {
        var stop = inProgress()
        let intent = try XCTUnwrap(stop.beginStop(newRequestID: "request"))
        stop.observe(.idle)
        XCTAssertFalse(stop.resolve(.stopRequested, for: intent))
        stop.settlePendingTurn(for: intent)
        stop.observe(working)
        XCTAssertEqual(stop.phase, .settled)
        XCTAssertNil(stop.beginStop(newRequestID: "duplicate"))
    }

    func testTerminalAttemptEvictionKeepsPendingAndInFlightRequests() throws {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "pending"))
        let scheduled = AssistantTurnSignal(unanswered: nil, working: true, scheduled: run)
        var stop = AssistantTurnStop()
        stop.observe(scheduled)
        let pending = try XCTUnwrap(stop.beginStop(newRequestID: "pending"))
        stop.resolve(.stopRequested, for: pending)
        stop.observe(working)
        let inFlight = try XCTUnwrap(stop.beginStop(newRequestID: "in-flight"))

        for index in 0...AssistantTurnStop.terminalAttemptLimit {
            stop.observe(.init(unanswered: "$terminal-\(index)", working: true))
            let intent = try XCTUnwrap(stop.beginStop(newRequestID: "terminal-\(index)"))
            XCTAssertTrue(stop.resolve(.completed, for: intent))
        }

        stop.observe(.init(unanswered: "$terminal-0", working: false))
        XCTAssertNil(stop.selection, "the oldest terminal attempt was evicted")
        stop.observe(.init(unanswered: "$terminal-1", working: false))
        XCTAssertEqual(stop.requestID, "terminal-1")
        XCTAssertEqual(stop.phase, .finishing)

        stop.observe(working)
        XCTAssertEqual(stop.requestID, inFlight.requestID)
        XCTAssertTrue(stop.resolve(.failed, for: inFlight))
        XCTAssertEqual(stop.beginStop(newRequestID: "retry-in-flight"), inFlight)

        stop.observe(scheduled)
        XCTAssertEqual(stop.phase, .stopping)
        stop.retryPendingSchedule(for: pending)
        XCTAssertEqual(stop.beginStop(newRequestID: "retry-pending"), pending)
    }
}

/// Review r1, findings 1 and 2: the room-scoped controller.
@available(macOS 14.0, *)
@MainActor
final class AssistantTurnStopControllerTests: XCTestCase {
    /// A Stop route the test answers by hand.
    @MainActor private final class Route {
        var sent = [AssistantTurnStopIntent]()
        var pending: CheckedContinuation<AssistantTurnStopResult, Never>?
        func send(_ intent: AssistantTurnStopIntent) async -> AssistantTurnStopResult {
            sent.append(intent)
            return await withCheckedContinuation { pending = $0 }
        }
        func waitForRequest() async {
            while pending == nil { await Task.yield() }
        }
        func answer(_ result: AssistantTurnStopResult) {
            let continuation = pending
            pending = nil
            continuation?.resume(returning: result)
        }
    }

    private let working = AssistantTurnSignal(unanswered: "$q1", working: true)

    func testStopSurvivesTheComposerBeingRebuiltAndNeverSendsASecondRequest() async throws {
        let controller = AssistantTurnStopController(sleep: { _ in })
        let route = Route()
        controller.observe(working)
        let first = try XCTUnwrap(controller.tap(newRequestID: "r1", send: route.send))
        await route.waitForRequest()
        // Search opened and closed: a new composer reads the same room
        // controller while the store continues to observe the transcript.
        controller.observe(working)
        XCTAssertEqual(controller.stop.control, .stopping, "still Stopping…, not Stop again")
        XCTAssertNil(controller.tap(newRequestID: "r2", send: route.send), "no second request while one is out")
        route.answer(.stopRequested)
        await first.value
        XCTAssertEqual(controller.stop.phase, .settled)
        controller.observe(working)
        XCTAssertNil(controller.tap(newRequestID: "r3", send: route.send), "nor once it settled")
        XCTAssertEqual(route.sent.map(\.requestID), ["r1"])
    }

    func testARetryAfterARefusalReusesTheRequestID() async throws {
        let controller = AssistantTurnStopController(sleep: { _ in })
        let route = Route()
        controller.observe(working)
        let first = try XCTUnwrap(controller.tap(newRequestID: "r1", send: route.send))
        await route.waitForRequest()
        route.answer(.failed)
        await first.value
        controller.observe(working)
        let retry = try XCTUnwrap(controller.tap(newRequestID: "r2", send: route.send))
        await route.waitForRequest()
        route.answer(.stopped)
        await retry.value
        XCTAssertEqual(route.sent.map(\.requestID), ["r1", "r1"])
    }

    func testScheduledRetryDoesNotAnnounceStoppedAfterANewerReplyFinished() async throws {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run"))
        let controller = AssistantTurnStopController(sleep: { _ in })
        let route = Route()
        var heard = [AssistantTurnStopController.Announcement]()
        controller.announce = { heard.append($0) }
        controller.observe(.init(unanswered: nil, working: true, scheduled: run, scheduledSince: F.at(1)))
        let first = try XCTUnwrap(controller.tap(newRequestID: "original", send: route.send))
        await route.waitForRequest()
        route.answer(.stopRequested)
        await first.value
        XCTAssertTrue(controller.stop.offersStop, "the pending Stop timed out")

        let newer = AssistantTurnSignal.Reply(eventID: "$finished", timestamp: F.at(2))
        controller.observe(.init(unanswered: nil, working: true, scheduled: run,
                                 scheduledSince: F.at(1), latestReply: newer))
        let retry = try XCTUnwrap(controller.tap(newRequestID: "retry", send: route.send))
        await route.waitForRequest()
        controller.observe(.init(unanswered: nil, working: false, latestReply: newer))
        route.answer(.stopped)
        await retry.value

        let intent = AssistantTurnStopIntent(target: .schedule(run), requestID: "original")
        XCTAssertEqual(route.sent, [intent, intent])
        XCTAssertEqual(controller.settledSchedules, [run])
        XCTAssertEqual(controller.stop.control, .hidden)
        XCTAssertNil(controller.stop.notice)
        XCTAssertEqual(heard, [.stopping, .stopping])
    }

    func testOnlyAcceptedTransitionsAreAnnounced() async throws {
        let run = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run-a"))
        var heard = [AssistantTurnStopController.Announcement]()
        let controller = AssistantTurnStopController(sleep: { _ in })
        controller.announce = { heard.append($0) }
        let route = Route()

        // A late confirmation after a newer reply took over: no "Stopped.".
        controller.observe(.init(unanswered: nil, working: true, scheduled: run))
        let late = try XCTUnwrap(controller.tap(newRequestID: "r1", send: route.send))
        await route.waitForRequest()
        controller.observe(.idle)
        controller.observe(.init(unanswered: "$newer", working: true))
        route.answer(.stopped)
        await late.value
        XCTAssertEqual(heard, [.stopping])
        XCTAssertNil(controller.stop.notice)

        // The same receipt for the attempt still shown (marker cleared, no
        // newer reply) is announced once.
        heard = []
        let fresh = AssistantTurnStopController(sleep: { _ in })
        fresh.announce = { heard.append($0) }
        fresh.observe(.init(unanswered: nil, working: true, scheduled: run))
        let kept = try XCTUnwrap(fresh.tap(newRequestID: "r1", send: route.send))
        await route.waitForRequest()
        fresh.observe(.idle)
        route.answer(.stopped)
        await kept.value
        XCTAssertEqual(heard, [.stopping, .scheduledStopped])
        XCTAssertEqual(fresh.stop.notice, .scheduledStopped)

        // A refusal is announced; with no screen shown, nothing is.
        heard = []
        let refused = AssistantTurnStopController(sleep: { _ in })
        refused.announce = { heard.append($0) }
        refused.observe(working)
        let attempt = try XCTUnwrap(refused.tap(newRequestID: "r1", send: route.send))
        await route.waitForRequest()
        refused.announce = nil
        route.answer(.failed)
        await attempt.value
        XCTAssertEqual(heard, [.stopping])
        XCTAssertEqual(refused.stop.notice, .refused)
    }
}
