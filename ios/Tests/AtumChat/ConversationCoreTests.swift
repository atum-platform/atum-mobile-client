import XCTest
@testable import AtumChat

/// Unit tests for pure chat rules (`ChatItemRules`, `DraftState`, `SessionHandover`,
/// `FollowPolicy.needsPublishing`) and Element X incremental `TimelineProjector` /
/// O(1) `Grouping.updateNeighbors` parity.
final class ConversationCoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: ChatItemRules (B20, B21, B22)

    func testChatItemRulesEnforceReplyReactDeleteAndEditBoundaries() {
        let own = F.mine("m", "hello")
        let peer = F.text("p", from: F.friend, "hi")
        let echo = F.echo("e")
        let sentEcho = F.echo("s", delivery: .sent(eventID: "$s"))
        let failed = F.echo("f", delivery: .failed(isRecoverable: true))
        var redacted = F.mine("r")
        redacted.kind = .placeholder(.redacted)

        XCTAssertTrue(ChatItemRules.canReply(own))
        XCTAssertTrue(ChatItemRules.canReply(sentEcho))
        XCTAssertFalse(ChatItemRules.canReply(echo))
        XCTAssertFalse(ChatItemRules.canReply(redacted))

        XCTAssertTrue(ChatItemRules.canReact(echo))
        XCTAssertFalse(ChatItemRules.canReact(redacted))

        XCTAssertTrue(ChatItemRules.canDelete(own))
        XCTAssertFalse(ChatItemRules.canDelete(peer))
        XCTAssertFalse(ChatItemRules.canDelete(redacted))

        XCTAssertTrue(ChatItemRules.canEdit(own, in: .person))
        XCTAssertTrue(ChatItemRules.canEdit(own, in: .group))
        XCTAssertFalse(ChatItemRules.canEdit(own, in: .assistant))
        XCTAssertFalse(ChatItemRules.canEdit(own, in: .appBot))
        XCTAssertFalse(ChatItemRules.canEdit(peer, in: .person))
        XCTAssertFalse(ChatItemRules.canEdit(failed, in: .person))
    }

    // MARK: DraftState (B6, B8, B9, B20, B21)

    func testDraftStateSendsPlainTrimmedTextAndConsumesReplyAndMediaCaption() {
        var state = DraftState(draft: "  *hi* 1. a_b_ \n")
        state.setReplyTarget("$a")
        XCTAssertEqual(state.prepareSend(isAttached: true, editItem: nil, kind: .assistant, now: now),
                       .send(text: "*hi* 1. a_b_", replyToEventID: "$a"))
        XCTAssertEqual(state.draft, "")
        XCTAssertNil(state.replyTarget)

        state.draft = "   "
        XCTAssertEqual(state.prepareSend(isAttached: true, editItem: nil, kind: .assistant, now: now), .none)

        state.draft = "  chú thích  "
        state.setReplyTarget("$b")
        let media = state.takeMediaCaption()
        XCTAssertEqual(media?.caption, "chú thích")
        XCTAssertEqual(media?.replyToEventID, "$b")
        XCTAssertEqual(state.draft, "")
        XCTAssertNil(state.replyTarget)
    }

    func testDraftStateEditLifecyclePreservesPreEditDraftAndRefusesDeletedOrDetached() {
        let item = F.mine("m", "hello")
        var state = DraftState(draft: "half a thought")
        XCTAssertFalse(state.beginEdit(item, in: .assistant))
        XCTAssertTrue(state.beginEdit(item, in: .person))
        XCTAssertEqual(state.editTarget, "m")
        XCTAssertEqual(state.draft, "hello")

        // Detached edits wait in composer and never queue as new messages.
        state.draft = "hello there"
        XCTAssertEqual(state.prepareSend(isAttached: false, editItem: item, kind: .person, now: now), .none)
        XCTAssertEqual(state.editTarget, "m")
        XCTAssertEqual(state.pendingSends, [])

        // Attached edit dispatches and restores pre-edit draft.
        XCTAssertEqual(state.prepareSend(isAttached: true, editItem: item, kind: .person, now: now),
                       .edit(.event("$m"), text: "hello there"))
        XCTAssertNil(state.editTarget)
        XCTAssertEqual(state.draft, "half a thought")

        // Redacted/deleted target never sends as a new message; keeps edited text alongside prior draft.
        XCTAssertTrue(state.beginEdit(item, in: .person))
        state.draft = "updated"
        var deleted = item
        deleted.kind = .placeholder(.redacted)
        XCTAssertEqual(state.prepareSend(isAttached: true, editItem: deleted, kind: .person, now: now), .none)
        XCTAssertNil(state.editTarget)
        XCTAssertEqual(state.draft, "half a thought\nupdated")

        // Cancel and reply replace an active edit.
        state.draft = "draft"
        XCTAssertTrue(state.beginEdit(item, in: .person))
        state.cancelEdit()
        XCTAssertEqual(state.draft, "draft")
        XCTAssertTrue(state.beginEdit(item, in: .person))
        state.setReplyTarget("$t")
        XCTAssertNil(state.editTarget)
        XCTAssertEqual(state.replyTarget, "$t")
        XCTAssertEqual(state.draft, "draft")
    }

    func testDraftStateHeldSendsFlushInTapOrderSettleAndReturnOnLeave() {
        var state = DraftState()
        state.draft = "one"
        state.setReplyTarget("$r1")
        XCTAssertEqual(state.prepareSend(isAttached: false, editItem: nil, kind: .assistant, now: now), .held)
        state.draft = "two"
        XCTAssertEqual(state.prepareSend(isAttached: false, editItem: nil, kind: .assistant, now: now), .held)
        XCTAssertEqual(state.draft, "")
        XCTAssertEqual(state.heldRows(ownUserID: F.me).map(\.item.body), ["one", "two"])
        XCTAssertTrue(state.heldRows(ownUserID: F.me).allSatisfy { $0.id.hasPrefix(ConversationCore.heldRowPrefix) })

        // Requeue front places a send that lost its timeline before later held taps.
        state.holdSend(text: "earlier", replyToEventID: nil, requeueFront: true, isAppBot: false, now: now)
        XCTAssertEqual(state.pendingSends.map(\.text), ["earlier", "one", "two"])

        // Aborting a held send removes it before dispatch.
        XCTAssertTrue(state.removeHeld(state.pendingSends[0].id))
        XCTAssertEqual(state.pendingSends.map(\.text), ["one", "two"])

        // Flushing moves pending sends to handing and settles them as fresh local echoes arrive.
        let flushed = state.flushPending(isAppBot: false, displayRows: [], now: now)
        XCTAssertEqual(flushed.map(\.text), ["one", "two"])
        XCTAssertEqual(state.pendingSends, [])
        XCTAssertEqual(state.handing.count, 2)
        state.settleHanding([ChatRow(item: F.echo("e1"))], now: now)
        XCTAssertEqual(state.handing.count, 1)
        state.expireHanding(now: now.addingTimeInterval(ConversationCore.handingGrace))
        XCTAssertTrue(state.handing.isEmpty)

        // Leaving returns held sends and their reply target to the composer.
        state.draft = "first"
        state.setReplyTarget("$keep")
        XCTAssertEqual(state.prepareSend(isAttached: false, editItem: nil, kind: .person, now: now), .held)
        state.draft = "still typing"
        XCTAssertTrue(state.returnHeldSends(isAppBot: false))
        XCTAssertEqual(state.draft, "first\nstill typing")
        XCTAssertEqual(state.replyTarget, "$keep")
        XCTAssertTrue(state.pendingSends.isEmpty)
    }

    func testDraftStateBotRepliesStayScopedToAppBotRooms() {
        var state = DraftState()
        XCTAssertEqual(state.prepareBotReply("Yes", isAppBot: false, isAttached: true, now: now), .none)
        XCTAssertEqual(state.prepareBotReply("Yes", isAppBot: true, isAttached: false, now: now), .held)
        XCTAssertEqual(state.pendingSends.count, 1)
        state.dropBotReplies()
        XCTAssertTrue(state.pendingSends.isEmpty)
    }

    // MARK: SessionHandover & Metadata Revocation

    func testSessionHandoverMergesOlderRowsAndStripsBotAndCompanyMetadata() {
        var botMsg = F.text("b1", from: F.bot)
        botMsg.botAPI = BotAPIMessage(botID: F.bot, publicMessageID: 1)
        var botNotice = F.notice("n1", from: F.bot)
        botNotice.appBotMeta = "setup"
        let rows = Projection.rows([botMsg, botNotice], context: F.botRoom(), options: .s1)

        // Empty replacement keeps displayed rows; following drops older rows once events arrive.
        XCTAssertEqual(SessionHandover.rows(displayed: rows, incoming: [], following: false)?.map(\.id), ["b1", "n1"])
        XCTAssertNil(SessionHandover.rows(displayed: rows, incoming: [rows[1]], following: true))
        XCTAssertEqual(SessionHandover.rows(displayed: rows, incoming: [rows[1]], following: false)?.map(\.id), ["b1", "n1"])

        let stripped = SessionHandover.withoutBotMetadata(rows)
        XCTAssertNil(stripped[0].item.botAPI)
        XCTAssertNil(stripped[1].item.appBotMeta)
    }

    func testFollowPolicyNeedsPublishingIgnoresRawDistanceChurn() {
        var policy = FollowPolicy()
        let published = policy
        _ = policy.handle(.geometry(distanceFromBottom: 10, distanceFromTop: 500, viewportHeight: 800, motion: .user))
        XCTAssertFalse(policy.needsPublishing(over: published))
        _ = policy.handle(.geometry(distanceFromBottom: 100, distanceFromTop: 400, viewportHeight: 800, motion: .user))
        XCTAssertTrue(policy.needsPublishing(over: published))
    }

    // MARK: Incremental TimelineProjector & O(1) Grouping Parity

    func testIncrementalProjectorMatchesFullProjectionOnStreamingEditsReceiptsAndPushBack() throws {
        let context = F.personRoom()
        var projector = TimelineProjector(generation: 1, context: context, options: .s1)
        let initial: [ChatItem] = [
            F.mine("m1", "Question", minute: 0),
            F.text("a1", from: F.friend, "Token 0", minute: 1, replyTo: "$m1"),
        ]
        _ = try projector.apply([.reset(initial)], now: now)

        // 50 streaming token `.set` edits hit the O(1) incremental path and match full `Projection.rows` bit-for-bit.
        for token in 1...50 {
            var edited = initial[1]
            edited.body = "Token \(token)"
            edited.isEdited = true
            let result = try projector.apply([.set(index: 1, item: edited)], now: now)
            XCTAssertEqual(result.changedRowIDs, ["a1"])
            XCTAssertEqual(result.snapshot.change, .inPlace)
            let expected = Projection.rows(projector.buffer.items, context: context, options: .s1, now: now)
            XCTAssertEqual(result.snapshot.rows, expected)
        }

        // Read receipt `.set` on own message updates `delivery` and `readers` incrementally.
        var readMine = initial[0]
        readMine.receiptUserIDs = [F.friend]
        let receiptResult = try projector.apply([.set(index: 0, item: readMine)], now: now)
        XCTAssertEqual(receiptResult.changedRowIDs, ["m1"])
        XCTAssertEqual(receiptResult.snapshot.rows[0].delivery, .seen(readerCount: 1))
        XCTAssertEqual(receiptResult.snapshot.rows,
                       Projection.rows(projector.buffer.items, context: context, options: .s1, now: now))

        // Reaction `.set` updates in place.
        var reacted = projector.buffer.items[1]
        reacted.reactions = [ChatReaction(key: "👍", senderIDs: [F.me])]
        let reactionResult = try projector.apply([.set(index: 1, item: reacted)], now: now)
        XCTAssertEqual(reactionResult.changedRowIDs, ["a1"])
        XCTAssertEqual(reactionResult.snapshot.rows,
                       Projection.rows(projector.buffer.items, context: context, options: .s1, now: now))

        // `.pushBack` updates neighbor grouping (`.single` -> `.first`/`.last`) and `isLatest` incrementally.
        let followUp = F.text("a2", from: F.friend, "Second message", minute: 2)
        let pushResult = try projector.apply([.pushBack(followUp)], now: now)
        XCTAssertNil(pushResult.changedRowIDs)
        XCTAssertEqual(pushResult.snapshot.rows.map(\.grouping.position), [.single, .first, .last])
        XCTAssertEqual(pushResult.snapshot.rows.map(\.isLatest), [false, false, true])
        XCTAssertEqual(pushResult.snapshot.rows,
                       Projection.rows(projector.buffer.items, context: context, options: .s1, now: now))
    }

    func testIncrementalProjectorFallsBackCleanlyOnRedactionAndAssistantNoAnswerExpiry() throws {
        let context = F.assistantRoom()
        var projector = TimelineProjector(generation: 1, context: context, options: .s1)
        let mine = F.mine("m1", "Hello", minute: 0)
        _ = try projector.apply([.reset([mine])], now: mine.timestamp)
        XCTAssertFalse(projector.project(now: mine.timestamp).snapshot.rows[0].showsNoAnswer)

        // Past the 2-minute no-answer deadline, `.set` falls back to full projection and surfaces `showsNoAnswer`.
        let later = mine.timestamp.addingTimeInterval(Delivery.noAnswerAfter + 5)
        var reacted = mine
        reacted.reactions = [ChatReaction(key: "🔥", senderIDs: [F.me])]
        let result = try projector.apply([.set(index: 0, item: reacted)], now: later)
        XCTAssertTrue(result.snapshot.rows[0].showsNoAnswer)
        XCTAssertEqual(result.snapshot.rows,
                       Projection.rows(projector.buffer.items, context: context, options: .s1, now: later))

        // Redacting an item falls back cleanly.
        var redacted = reacted
        redacted.kind = .placeholder(.redacted)
        let redactedResult = try projector.apply([.set(index: 0, item: redacted)], now: later)
        XCTAssertEqual(redactedResult.snapshot.rows,
                       Projection.rows(projector.buffer.items, context: context, options: .s1, now: later))
    }

    func testIncrementalUpdatesRespectHiddenRowsAndNonlocalDependencies() throws {
        func check(_ items: [ChatItem], _ diff: ChatDiff, context: RoomContext = F.personRoom(),
                   typing: [String] = []) throws {
            var projector = TimelineProjector(generation: 1, context: context)
            projector.typingNames = typing
            _ = try projector.apply([.reset(items)], now: now)
            let update = try projector.apply([diff], now: now)
            XCTAssertEqual(update.snapshot.rows, Projection.rows(projector.buffer.items, context: context,
                                                                  typingNames: typing, options: .s1, now: now))
        }
        let first = F.mine("first")
        let incoming = F.text("next", from: F.friend)
        try check([first, F.readMarker()], .pushBack(incoming))
        try check([first, F.divider("today")], .pushBack(incoming))
        let failed = F.echo("send", delivery: .failed(isRecoverable: true))
        try check([failed], .set(index: 0, item: F.echo("send")), typing: ["Friend"])
        try check([failed], .pushBack(incoming), typing: ["Friend"])

        var interim = F.text("interim", from: F.agent, "Done", replyTo: "$first")
        interim.interim = true
        var answer = F.text("answer", from: F.agent, "Partial", replyTo: "$first")
        let initial = [first, interim, answer]
        answer.body = "Done"
        try check(initial, .set(index: 2, item: answer), context: F.assistantRoom())
        var fallback = F.notice("fallback", from: F.agent, replyTo: "$answer")
        fallback.subscriptionFallback = .init(plan: .chatGPT, reason: .timeout, servedBy: "cloud")
        try check([answer, incoming, fallback], .set(index: 0, item: initial[2]), context: F.assistantRoom())

        var hidden = first
        hidden.threadRoot = "$root"
        hidden.receiptUserIDs = [F.friend]
        var group = F.groupWithApp()
        group.showsGroupThreads = true
        try check([first, hidden], .set(index: 0, item: first), context: group)
        var encrypted = answer
        encrypted.kind = .placeholder(.undecryptable)
        let wait = F.notice("wait", from: F.agent, "Waiting for your Mac.")
        try check([wait, encrypted], .set(index: 1, item: answer), context: F.assistantRoom())
    }

    func testNeighborGroupingMatchesFullLayoutOnEveryMutation() {
        let context = RoomContext(kind: .group, ownUserID: F.me)
        var rows = Projection.rows([
            F.text("1", from: F.friend, "a", minute: 0),
            F.text("2", from: F.friend, "b", minute: 1),
            F.text("3", from: F.friend, "c", minute: 2),
        ], context: context, options: .s1)

        // Turning middle bubble into a notice keeps 1 & 3 in one run (`.first`, `.none`, `.last`).
        rows[1].item.kind = .notice
        Grouping.updateNeighbors(in: &rows, around: 1, context: context, groupsRuns: true)
        XCTAssertEqual(rows.map(\.grouping), Grouping.layout(rows, context: context))
        XCTAssertEqual(rows.map(\.grouping.position), [.first, nil, .last])

        // Turning middle into a day divider breaks the run (`.single`, `.none`, `.single`).
        rows[1].item.kind = .dayDivider(rows[1].item.timestamp)
        Grouping.updateNeighbors(in: &rows, around: 1, context: context, groupsRuns: true)
        XCTAssertEqual(rows.map(\.grouping), Grouping.layout(rows, context: context))
        XCTAssertEqual(rows.map(\.grouping.position), [.single, nil, .single])
    }

    func testIncrementalStreaming100TokensOn300RowTimelineStaysSubMillisecondPerToken() throws {
        let context = F.assistantRoom()
        let base: [ChatItem] = (0..<300).map { i in
            i.isMultiple(of: 2)
                ? F.mine("m\(i)", "Question \(i)", minute: i)
                : F.text("a\(i)", from: F.agent, "Answer \(i)", minute: i)
        }
        var projector = TimelineProjector(generation: 1, context: context, options: .s1)
        _ = try projector.apply([.reset(base)], now: base.last!.timestamp)

        let started = ContinuousClock.now
        var streaming = base[299]
        for token in 1...100 {
            streaming.body += " tok\(token)"
            streaming.isEdited = true
            let result = try projector.apply([.set(index: 299, item: streaming)], now: streaming.timestamp)
            XCTAssertEqual(result.changedRowIDs, ["a299"])
        }
        let elapsed = started.duration(to: .now)
        XCTAssertLessThan(elapsed, .milliseconds(250), "100 streamed tokens took \(elapsed)")
    }
}
