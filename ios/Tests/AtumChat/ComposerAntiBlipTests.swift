import XCTest
@testable import AtumChat

/// Owner 2026-12-14: in my assistant's chat the voice-note mic "shows up and
/// disappears repeatedly when the agent starts answering". The composer's
/// trailing controls follow three readings that each changed at a different
/// moment of one turn: the draft clearing at the tap, the local echo landing
/// and being accepted, and the agent's typing bringing Stop. These replay a
/// whole turn through the same decisions `Composer` and
/// `LiveConversationStore.sync()` make, and pin that the mic leaves once and
/// comes back once, and that Stop never flickers.
final class ComposerAntiBlipTests: XCTestCase {
    private typealias P = VoiceNotePresentation

    /// The composer's inputs, kept the way the store keeps them.
    private struct Composer {
        let context = F.assistantRoom()
        var stop = AssistantTurnStop()
        var handoff = ComposerSendHandoff()
        var rows: [ChatRow] = []
        var rowsSendInFlight = false
        var awaitingAnswer = false
        var draftHasText = false

        /// `LiveConversationStore.sync()` for a new snapshot.
        mutating func snapshot(_ items: [ChatItem], typing: Bool = false, now: Date = F.at(0)) {
            rows = Projection.rows(items, context: context, typingNames: typing ? ["Atum"] : [],
                                   options: .s1, now: now)
            stop.observe(AssistantTurnSignal.read(rows, kind: context.kind))
            rowsSendInFlight = P.sendInFlight(rows)
            handoff.observe(rows)
            awaitingAnswer = P.awaitingAnswer(rows, context: context)
        }

        /// `send()`: the draft clears in the same frame and the handoff begins.
        @discardableResult
        mutating func tapSend() -> UUID {
            draftHasText = false
            let token = handoff.began()
            handoff.dispatch(token, rows: rows)
            return token
        }

        var showsStop: Bool { stop.control(canSend: draftHasText) != .hidden }

        var showsMic: Bool {
            P.showsStart(available: true, draftHasText: draftHasText, hasAttachments: false, isEditing: false,
                         isReplying: false, showsTurnStop: showsStop,
                         sending: rowsSendInFlight || handoff.isPending, awaitingAnswer: awaitingAnswer)
        }

        /// The rule before this fix: `sending` was the rows alone and nothing
        /// covered the wait for the agent's first signal.
        var showedMicBeforeFix: Bool {
            P.showsStart(available: true, draftHasText: draftHasText, hasAttachments: false, isEditing: false,
                         isReplying: false, showsTurnStop: showsStop, sending: rowsSendInFlight)
        }
    }

    private func echo(_ id: String, _ delivery: ChatDelivery, minute: Int = 0) -> ChatItem {
        ChatItem(id: "local." + id, kind: .message, sender: F.me, isOwn: true, isLocalEcho: true,
                 timestamp: F.at(minute), delivery: delivery, eventOrTransactionId: .transaction("txn-" + id),
                 body: "question")
    }

    private func accepted(_ id: String, minute: Int = 0) -> ChatItem {
        echo(id, .sent(eventID: "$" + id), minute: minute)
    }

    private let history = [F.mine("q0"), F.text("a0", from: F.agent, "earlier answer", replyTo: "$q0")]

    private func toggles(_ values: [Bool]) -> Int {
        zip(values, values.dropFirst()).filter { $0 != $1 }.count
    }

    func testAWholeTurnHidesTheMicOnceAndStopNeverFlickers() {
        var composer = Composer()
        var mic = [Bool]()
        var stop = [Bool]()
        var legacyMic = [Bool]()
        func record() {
            mic.append(composer.showsMic)
            stop.append(composer.showsStop)
            legacyMic.append(composer.showedMicBeforeFix)
        }

        composer.snapshot(history)
        record()                                                // idle: the mic beside Send
        XCTAssertTrue(composer.showsMic)
        composer.draftHasText = true
        record()                                                // typing: Send is live
        composer.tapSend()
        record()                                                // the tap: no row of mine yet
        XCTAssertTrue(composer.handoff.isPending)
        composer.snapshot(history + [echo("q1", .sending())])
        record()                                                // the local echo lands
        XCTAssertFalse(composer.handoff.isPending, "the send's own row takes over")
        composer.snapshot(history + [accepted("q1")])
        record()                                                // the server accepted it
        XCTAssertTrue(composer.awaitingAnswer)
        XCTAssertFalse(composer.showsStop, "no Stop before the agent shows it is working")
        composer.snapshot(history + [accepted("q1")], typing: true)
        record()                                                // the agent types: Stop
        composer.snapshot(history + [accepted("q1")])
        record()                                                // typing lapses
        var interim = F.text("i1", from: F.agent, "one moment", replyTo: "$q1")
        interim.interim = true
        composer.snapshot(history + [accepted("q1"), interim], typing: true)
        record()                                                // an interim remark, typing renews
        var progress = F.notice("p1", from: F.agent, "searching", replyTo: "$q1")
        progress.progress = ChatProgress(phase: .working)
        composer.snapshot(history + [accepted("q1"), interim, progress])
        record()                                                // a working line
        composer.snapshot(history + [accepted("q1"), interim, progress], typing: true)
        record()
        let answer = F.text("a1", from: F.agent, "the answer", replyTo: "$q1")
        composer.snapshot(history + [accepted("q1"), interim, progress, answer])
        record()                                                // the final reply

        XCTAssertEqual(mic, [true, false, false, false, false, false, false, false, false, false, true])
        XCTAssertEqual(toggles(mic), 2, "the mic leaves when typing starts and returns with the answer, only")
        XCTAssertEqual(stop, [false, false, false, false, false, true, true, true, true, true, false])
        XCTAssertEqual(toggles(stop), 2, "Stop comes once and goes once")
        XCTAssertFalse(mic.indices.contains { mic[$0] && stop[$0] }, "the mic never sits beside Stop")
        // The rule this replaces popped the mic in at the tap and at the accept.
        XCTAssertGreaterThan(toggles(legacyMic), 2)
        XCTAssertTrue(legacyMic[2], "before the fix: the mic popped in at the tap")
        XCTAssertTrue(legacyMic[4], "before the fix: the mic popped in once the server accepted it")
    }

    func testAFailedSendBringsTheMicBack() {
        var composer = Composer()
        composer.snapshot(history)
        composer.draftHasText = true
        composer.tapSend()
        composer.snapshot(history + [echo("q1", .sending())])
        XCTAssertFalse(composer.showsMic)
        composer.snapshot(history + [echo("q1", .failed(isRecoverable: true))])
        XCTAssertFalse(composer.awaitingAnswer, "a failed send waits for nothing; its warning offers retry")
        XCTAssertTrue(composer.showsMic)
    }

    func testASendRefusedBeforeTheSDKReleasesTheHold() {
        var composer = Composer()
        composer.snapshot(history)
        composer.draftHasText = true
        let token = composer.tapSend()
        XCTAssertFalse(composer.showsMic)
        composer.handoff.finish(token)
        XCTAssertFalse(composer.handoff.isPending)
        XCTAssertTrue(composer.showsMic, "nothing is on its way: the mic is back")
    }

    func testAStoppedTurnBringsTheMicBack() {
        var composer = Composer()
        composer.snapshot(history)
        composer.tapSend()
        composer.snapshot(history + [accepted("q1")], typing: true)
        XCTAssertTrue(composer.showsStop)
        guard let intent = composer.stop.beginStop(newRequestID: "r1") else { return XCTFail("Stop is offered") }
        composer.stop.resolve(.stopped, for: intent)
        composer.snapshot(history + [accepted("q1")])
        XCTAssertFalse(composer.showsMic, "stopped but not yet ended: still the turn's controls")
        var ended = F.notice("s1", from: F.agent, "stopped", replyTo: "$q1")
        ended.turnStatus = .stopped
        composer.snapshot(history + [accepted("q1"), ended])
        XCTAssertFalse(composer.showsStop, "Stop is never stuck once the turn ends")
        XCTAssertTrue(composer.showsMic)
    }

    func testAnAgentThatNeverAnswersGivesTheMicBackWithTheQuietLine() {
        var composer = Composer()
        composer.snapshot(history)
        composer.tapSend()
        composer.snapshot(history + [accepted("q1")], now: F.at(1))
        XCTAssertFalse(composer.showsMic, "still inside the two-minute wait")
        composer.snapshot(history + [accepted("q1")], now: F.at(2))
        XCTAssertTrue(composer.rows.contains(where: \.showsNoAnswer))
        XCTAssertFalse(composer.awaitingAnswer)
        XCTAssertTrue(composer.showsMic, "the assistant is idle: a voice note can be recorded")
    }

    func testOnlyMyAssistantsChatWaitsForAnAnswer() {
        let items = [F.mine("q1")]
        for context in [F.personRoom(), F.botRoom(), F.groupWithApp()] {
            let rows = Projection.rows(items, context: context, options: .s1, now: F.at(0))
            XCTAssertFalse(P.awaitingAnswer(rows, context: context), "\(context.kind)")
        }
        var company = F.assistantRoom()
        company.isCompanyPrivateCos = true
        XCTAssertFalse(P.awaitingAnswer(items.map { ChatRow(item: $0) }, context: company))
        company.isCompanyPrivateCos = false
        company.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        XCTAssertFalse(P.awaitingAnswer(items.map { ChatRow(item: $0) }, context: company))
        var left = F.assistantRoom()
        left.isJoined = false
        XCTAssertFalse(P.awaitingAnswer(items.map { ChatRow(item: $0) }, context: left))
        XCTAssertTrue(P.awaitingAnswer(items.map { ChatRow(item: $0) }, context: F.assistantRoom()))
    }

    func testTheHandoffWaitsForEveryTapsRow() {
        var handoff = ComposerSendHandoff()
        let before = [ChatRow(item: echo("old", .sent(eventID: "$old")))]
        let first = handoff.began()
        let second = handoff.began()
        handoff.dispatch(first, rows: before)
        handoff.dispatch(second, rows: before)
        handoff.observe(before)
        XCTAssertTrue(handoff.isPending, "rows that were there at the tap are not this send's")
        handoff.observe(before + [ChatRow(item: echo("q1", .sent(eventID: "$q1")))])
        XCTAssertTrue(handoff.isPending, "the second tap has no row yet")
        handoff.finish(first)
        XCTAssertTrue(handoff.contains(second), "a late error on the first send cannot cancel the second")
        handoff.observe(before + [ChatRow(item: F.mine("q1")), ChatRow(item: echo("q2", .sending()))])
        XCTAssertFalse(handoff.isPending)
        // A remote message of mine from another device is never this tap's row.
        let next = handoff.began()
        handoff.dispatch(next, rows: before)
        handoff.observe(before + [ChatRow(item: F.mine("elsewhere"))])
        XCTAssertTrue(handoff.isPending)
        handoff.finish(next)
        XCTAssertFalse(handoff.isPending)
        handoff.finish(next)
        XCTAssertFalse(handoff.isPending, "never below zero")
    }

    func testRefusalAfterEarlierEchoNeedsNoFurtherSnapshot() {
        var handoff = ComposerSendHandoff()
        let first = handoff.began()
        let second = handoff.began()
        handoff.dispatch(first, rows: [])
        handoff.observe([ChatRow(item: accepted("first"))])
        XCTAssertTrue(handoff.contains(second))
        handoff.finish(second)
        XCTAssertFalse(handoff.isPending)
    }

    func testHeldRowsAndPartialAttachmentFailureCannotConsumeAnotherTap() {
        var handoff = ComposerSendHandoff()
        let files = (0..<3).map { _ in handoff.began() }
        let text = handoff.began()
        var held = echo("held", .sending())
        held.id = ConversationCore.heldRowPrefix + "1"
        handoff.dispatch(files[0], rows: [])
        handoff.observe([ChatRow(item: held)])
        XCTAssertTrue(handoff.contains(files[0]))
        var file = echo("file", .sending())
        file.kind = .file(name: "one")
        handoff.observe([ChatRow(item: file)])
        XCTAssertFalse(handoff.contains(files[0]))
        handoff.dispatch(files[1], rows: [ChatRow(item: file)])
        for token in files.dropFirst() { handoff.finish(token) }
        XCTAssertTrue(handoff.contains(text))
        handoff.dispatch(text, rows: [ChatRow(item: file)])
        handoff.observe([ChatRow(item: file), ChatRow(item: accepted("text"))])
        XCTAssertFalse(handoff.isPending)
    }

    func testMissedEchoGraceReleasesOnlyItsSendAndExpiresFlushedRowsWithoutAnotherDiff() {
        var state = DraftState(draft: "one")
        _ = state.prepareSend(isAttached: false, editItem: nil, kind: .assistant, now: F.at(0))
        _ = state.flushPending(isAppBot: false, displayRows: [], now: F.at(0))
        var handoff = ComposerSendHandoff()
        let missed = handoff.began()
        let before = state.heldRows(ownUserID: F.me)
        handoff.dispatch(missed, rows: before)
        XCTAssertTrue(P.sendInFlight(before))
        let next = handoff.began()
        state.expireHanding(now: F.at(0).addingTimeInterval(ConversationCore.handingGrace))
        handoff.finish(missed)
        XCTAssertFalse(P.sendInFlight(state.heldRows(ownUserID: F.me)))
        XCTAssertTrue(handoff.contains(next))
        handoff.finish(next)
        XCTAssertFalse(handoff.isPending)
    }

    func testVoiceNoteLocalEchoSettlesSendHandoffLikeOtherAttachments() {
        var handoff = ComposerSendHandoff()
        let token = handoff.began()
        let existing = ChatRow(item: F.mine("elsewhere"))
        handoff.dispatch(token, rows: [existing])
        XCTAssertTrue(handoff.isPending)
        let voiceItem = ChatItem(
            id: "local.voice-1", kind: .file(name: "Voice note.ogg"), sender: F.me,
            isOwn: true, isLocalEcho: true, delivery: .sending(),
            eventOrTransactionId: .transaction("txn-voice-1"),
            media: ChatMedia(sourceHandle: "local:voice", mimetype: "audio/ogg",
                             filename: "Voice note.ogg", byteSize: 48,
                             nativeKind: .audio, isVoice: true,
                             voiceDurationMilliseconds: 500, voiceWaveform: [20, 240, 35])
        )
        handoff.observe([existing, ChatRow(item: voiceItem)])
        XCTAssertFalse(handoff.isPending)
    }

    func testRedactedAgentActivityCannotCancelTheOnlyQuietWake() throws {
        let context = F.assistantRoom()
        var projector = TimelineProjector(generation: 1, context: context)
        var redaction = F.notice("progress", from: F.agent, "working", replyTo: "$q")
        redaction.kind = .placeholder(.redacted)
        let first = try projector.apply([.reset([F.mine("q"), redaction])], now: F.at(1))
        XCTAssertTrue(P.awaitingAnswer(first.snapshot.rows, context: context))
        let wake = try XCTUnwrap(first.nextNoAnswerChange)
        XCTAssertEqual(wake, F.at(2))
        XCTAssertFalse(P.awaitingAnswer(projector.project(now: wake).snapshot.rows, context: context))
    }

    func testQuietWakeReleasesLatchedStopAfterTypingAndUnansweredStopRequests() throws {
        for result in [nil, AssistantTurnStopResult.stopped, .stopRequested, .completed] {
            var composer = Composer()
            let question = F.mine("other-device")
            composer.snapshot([question], now: F.at(1))
            XCTAssertFalse(composer.showsMic)
            composer.snapshot([question], typing: true, now: F.at(1))
            if let result {
                let intent = try XCTUnwrap(composer.stop.beginStop(newRequestID: "r"))
                composer.stop.resolve(result, for: intent)
                composer.stop.settlePendingTurn(for: intent)
            }
            composer.snapshot([question], now: F.at(1))
            XCTAssertTrue(composer.showsStop)
            var projector = TimelineProjector(generation: 1, context: composer.context)
            let first = try projector.apply([.reset([question])], now: F.at(1))
            let deadline = try XCTUnwrap(first.nextNoAnswerChange)
            XCTAssertEqual(deadline, F.at(2))
            composer.snapshot([question], now: deadline)
            XCTAssertFalse(composer.showsStop)
            XCTAssertTrue(composer.showsMic)
        }
    }
}
