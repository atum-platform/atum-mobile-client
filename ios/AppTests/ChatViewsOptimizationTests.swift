@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import Observation
import SwiftUI
import XCTest

@MainActor
final class ChatViewsOptimizationTests: XCTestCase {
    func testReadingAnchorTracksScrollAndInvalidatesEarlierMeasurements() {
        var positions = TranscriptRowPositions()
        let marker = DisplayIdentityTable.readMarkerID
        positions.order = ["first", marker, "tall", "unmeasured", "last"]
        positions.minY = ["first": 0, marker: 320, "tall": 100, "last": 500]
        func row(at top: Double) -> TranscriptAnchor? {
            positions.readingAnchor(.init(distanceFromBottom: 0, distanceFromTop: top, viewportHeight: 80,
                                          contentHeight: 600, offsetY: top - 12, insetTop: 12))
        }
        XCTAssertEqual(row(at: 315)?.id, "tall")
        XCTAssertEqual(row(at: 500.5)?.viewportY, -0.5)
        XCTAssertEqual(row(at: 10)?.id, "first")
        XCTAssertEqual(row(at: 499)?.id, "last")
        positions.minY["unmeasured"] = 490
        XCTAssertEqual(row(at: 485)?.id, "unmeasured")
        positions.minY["first"] = 495 // Earlier in display order, even during out-of-order layout.
        XCTAssertEqual(row(at: 490)?.id, "first")
        positions.order = ["last", "first"]
        XCTAssertEqual(row(at: 490)?.id, "last")
        positions.order.removeAll()
        XCTAssertNil(row(at: 490))
    }

    func testReadingAnchorIgnoresNonFiniteGeometryAndNonFiniteRowPositions() {
        var positions = TranscriptRowPositions()
        positions.order = ["bad", "first", "second"]
        positions.minY = ["bad": .nan, "first": 100, "second": 300]

        let valid = TranscriptGeometry(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: 80,
                                       contentHeight: 500, offsetY: 108, insetTop: 12)
        XCTAssertEqual(positions.readingAnchor(valid)?.id, "first")
        XCTAssertTrue(positions.hasAnchorPrefix)

        let badGeometries: [TranscriptGeometry] = [
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: .nan,
                  contentHeight: 500, offsetY: 108, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: .infinity,
                  contentHeight: 500, offsetY: 108, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: -.infinity,
                  contentHeight: 500, offsetY: 108, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: 80,
                  contentHeight: 500, offsetY: .nan, insetTop: 12),
            .init(distanceFromBottom: 0, distanceFromTop: 120, viewportHeight: 80,
                  contentHeight: 500, offsetY: 108, insetTop: .infinity),
        ]
        for bad in badGeometries {
            XCTAssertNil(positions.readingAnchor(bad))
        }
        // Prefix remains intact and subsequent valid queries still resolve cleanly.
        XCTAssertTrue(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(valid)?.id, "first")
    }

    func testUpdateMinYPreservesAnchorPrefixWhenUnchangedAndInvalidatesWhenChanged() {
        var positions = TranscriptRowPositions()
        positions.order = ["first", "second", "third"]
        positions.minY = ["first": 0, "second": 200, "third": 400]

        let geometry = TranscriptGeometry(distanceFromBottom: 0, distanceFromTop: 210, viewportHeight: 80,
                                          contentHeight: 600, offsetY: 198, insetTop: 12)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "second")
        XCTAssertTrue(positions.hasAnchorPrefix)

        // Writing an identical minY must not reset the cached scroll-anchor prefix.
        positions.updateMinY(200, for: "second")
        XCTAssertTrue(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "second")

        // Writing a changed minY invalidates the prefix and updates anchor selection.
        positions.updateMinY(215, for: "first")
        XCTAssertFalse(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "first")
        XCTAssertTrue(positions.hasAnchorPrefix)

        // Recording a newly measured row invalidates the prefix.
        positions.updateMinY(0, for: "first")
        positions.order = ["first", "second", "fourth", "third"]
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "second")
        XCTAssertTrue(positions.hasAnchorPrefix)
        positions.updateMinY(212, for: "fourth")
        XCTAssertFalse(positions.hasAnchorPrefix)
        XCTAssertEqual(positions.readingAnchor(geometry)?.id, "fourth")
    }

    func testMessageFoldMeasureUncacheableCallDoesNotPoisonSubsequentCachedResult() {
        let id = "b5-uncacheable-\(UUID().uuidString)"
        let body = (1...25).map { "Long paragraph \($0) for fold threshold." }.joined(separator: "\n\n")
        let shortBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Short"))
        let longBlocks = MarkdownBlocks.blocks(MessageMarkup.parse(body))
        XCTAssertEqual(longBlocks.count, 25)

        // Transient uncacheable estimate (e.g. handover fallback) must not cache under `id`.
        XCTAssertFalse(MessageFoldMeasure.isLong(id: id, body: body, blocks: shortBlocks,
                                                 isOwn: false, gutter: 0, flat: false,
                                                 size: .large, cacheable: false))
        XCTAssertTrue(MessageFoldMeasure.isLong(id: id, body: body, blocks: longBlocks,
                                                isOwn: false, gutter: 0, flat: false,
                                                size: .large, cacheable: true))

        // Reverse direction: a long uncacheable fallback must not shadow a short cached result.
        let reverseID = "b5-uncacheable-reverse-\(UUID().uuidString)"
        XCTAssertTrue(MessageFoldMeasure.isLong(id: reverseID, body: body, blocks: longBlocks,
                                                isOwn: false, gutter: 0, flat: false,
                                                size: .large, cacheable: false))
        XCTAssertFalse(MessageFoldMeasure.isLong(id: reverseID, body: body, blocks: shortBlocks,
                                                 isOwn: false, gutter: 0, flat: false,
                                                 size: .large, cacheable: true))
    }

    func testMessageFoldMeasurePrivateCosHandoverRefreshesWhenParsedBodyArrives() throws {
        let sender = "@private-cos:atum.example"
        let boardURL = "https://atumplatform.com/#atum-board/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222"
        let title = "Open company board"
        let lines = (1...25).map { "Line \($0)" }.joined(separator: "\n\n")
        let body = "\(PrivateCosGreeting.agentLabel) welcome.\n\n\(lines)\n\n\(title): \(boardURL)"
        let formatted = "<a href=\"https://matrix.to/#/\(sender)\">\(PrivateCosGreeting.agentLabel)</a> welcome.<br><br><a href=\"\(boardURL)\">\(title)</a>"
        let greeting = try XCTUnwrap(PrivateCosGreeting.parse(sender: sender, body: body,
                                                              format: "org.matrix.custom.html",
                                                              formattedBody: formatted))
        let id = "b5-handover-\(UUID().uuidString)"
        let item = ChatItem(id: id, kind: .message, sender: sender, body: body, privateCosGreeting: greeting)
        XCTAssertNotEqual(item.markdownBody, item.body)

        let shortParsed = MessageMarkup.parse("Short projected body")
        let shortBlocks = MarkdownBlocks.blocks(shortParsed)
        let longBlocks = MarkdownBlocks.blocks(MessageMarkup.parse(body))
        XCTAssertGreaterThan(longBlocks.count, MessageFold.foldsAfterLines)

        // Pass 1 (handover, parsedBody == nil): measures raw `body` without caching or evaluating `blocks`.
        var blocksEvaluated = false
        func load(_ blocks: [MarkdownBlocks.Block]) -> [MarkdownBlocks.Block] {
            blocksEvaluated = true
            return blocks
        }
        let beforeParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: nil,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(beforeParsed)
        XCTAssertFalse(blocksEvaluated)

        // Pass 2 (parsedBody arrives): recomputes from `blocks` and caches under `markdownBody`.
        blocksEvaluated = false
        let afterParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: shortParsed,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertFalse(afterParsed)
        XCTAssertTrue(blocksEvaluated)

        // Pass 3 (subsequent render): hits the cache without re-evaluating `blocks`.
        blocksEvaluated = false
        let cached = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: shortParsed,
            blocks: load(longBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertFalse(cached)
        XCTAssertFalse(blocksEvaluated)
    }

    func testMessageFoldMeasurePrivateCosHandoverParsesAndCachesProjectedMarkdownBody() throws {
        let sender = "@private-cos:atum.example"
        let boardURL = "https://atumplatform.com/#atum-board/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222"
        let title = "Open company board"
        let lines = (1...25).map { "Line \($0)" }.joined(separator: "\n\n")
        let body = "\(PrivateCosGreeting.agentLabel) welcome.\n\n\(lines)\n\n\(title): \(boardURL)"
        let formatted = "<a href=\"https://matrix.to/#/\(sender)\">\(PrivateCosGreeting.agentLabel)</a> welcome.<br><br><a href=\"\(boardURL)\">\(title)</a>"
        let greeting = try XCTUnwrap(PrivateCosGreeting.parse(sender: sender, body: body,
                                                              format: "org.matrix.custom.html",
                                                              formattedBody: formatted))
        let id = "b5-handover-projected-\(UUID().uuidString)"
        let item = ChatItem(id: id, kind: .message, sender: sender, body: body, privateCosGreeting: greeting)
        XCTAssertNotEqual(item.markdownBody, item.body)

        let parsedProjected = MessageMarkup.parse(item.markdownBody)
        let projectedBlocks = MarkdownBlocks.blocks(parsedProjected)
        let shortBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Short"))
        XCTAssertGreaterThan(projectedBlocks.count, MessageFold.foldsAfterLines)
        XCTAssertFalse(projectedBlocks.contains { String($0.text.characters).contains(boardURL) })
        XCTAssertTrue(projectedBlocks.contains { String($0.text.characters).contains(title) })

        var blocksEvaluated = false
        func load(_ blocks: [MarkdownBlocks.Block]) -> [MarkdownBlocks.Block] {
            blocksEvaluated = true
            return blocks
        }

        // Pass 1 (handover, parsedBody == nil): measures raw `body` without caching or evaluating `blocks`.
        let beforeParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: nil,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(beforeParsed)
        XCTAssertFalse(blocksEvaluated)

        // Pass 2 (parsedBody for `item.markdownBody` arrives): evaluates `projectedBlocks` and caches under `markdownBody`.
        blocksEvaluated = false
        let afterParsed = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: parsedProjected,
            blocks: load(projectedBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(afterParsed)
        XCTAssertTrue(blocksEvaluated)

        // Pass 3 (subsequent render): hits the cache populated by Pass 2 without re-evaluating `blocks`.
        blocksEvaluated = false
        let cached = MessageFoldMeasure.isLong(
            item: item, id: id, parsedBody: parsedProjected,
            blocks: load(shortBlocks),
            gutter: 0, flat: false, size: .large
        )
        XCTAssertTrue(cached)
        XCTAssertFalse(blocksEvaluated)
    }

    func testNativeRichTextEndsInTextUsesSharedMarkdownBlocks() {
        let paragraphBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Hello world"))
        XCTAssertTrue(NativeRichText.endsInText(paragraphBlocks))

        let codeBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("```swift\nlet x = 1\n```"))
        XCTAssertFalse(NativeRichText.endsInText(codeBlocks))
    }
}

/// v1.0.12 S1 (Typing & Composer 120 Hz): the store stays the one owner of
/// the draft, and the composer reads mirrors of it that change only when
/// their value does. A keystroke must not invalidate a reader of
/// `draftHasText`, `draftIsEmpty` or `mentionQuery` unless that value
/// changes, and a streaming edit must not invalidate a reader of
/// `latestAnswerFallback`.
@MainActor
final class ComposerDraftMirrorTests: XCTestCase {
    private let room = "!composer:example.test"
    private let own = "@me:example.test"
    private let agent = "@agent:example.test"
    private let lan = MentionCandidate(userID: "@lan:example.test", name: "Lan")

    // MARK: Invalidation contract

    func testDraftHasTextInvalidatesOnlyOnTheEmptyToTextFlip() {
        let store = makeStore(kind: .person)
        defer { store.close() }
        XCTAssertFalse(store.draftHasText)
        XCTAssertTrue(invalidates({ _ = store.draftHasText }) { store.draft = "a" })
        XCTAssertTrue(store.draftHasText)
        XCTAssertFalse(invalidates({ _ = store.draftHasText }) { store.draft = "ab" })
        XCTAssertFalse(invalidates({ _ = store.draftHasText }) { store.draft = "ab " })
        XCTAssertTrue(invalidates({ _ = store.draftHasText }) { store.draft = "  " })
        XCTAssertFalse(store.draftHasText, "whitespace is nothing to send")
    }

    func testDraftIsEmptyInvalidatesOnlyOnRawEmptiness() {
        let store = makeStore(kind: .person)
        defer { store.close() }
        XCTAssertTrue(store.draftIsEmpty)
        XCTAssertTrue(invalidates({ _ = store.draftIsEmpty }) { store.draft = " " })
        XCTAssertFalse(store.draftIsEmpty, "a lone space is not empty")
        XCTAssertFalse(store.draftHasText)
        XCTAssertFalse(invalidates({ _ = store.draftIsEmpty }) { store.draft = "  " })
        XCTAssertTrue(invalidates({ _ = store.draftIsEmpty }) { store.draft = "" })
        XCTAssertTrue(store.draftIsEmpty)
    }

    func testMentionQueryInvalidatesOnlyWhileAnAtWordChanges() {
        let store = makeStore(kind: .group)
        defer { store.close() }
        store.draft = "hi"
        XCTAssertNil(store.mentionQuery)
        XCTAssertFalse(invalidates({ _ = store.mentionQuery }) { store.draft = "hi t" })
        XCTAssertTrue(invalidates({ _ = store.mentionQuery }) { store.draft = "hi @" })
        XCTAssertEqual(store.mentionQuery, "")
        XCTAssertTrue(invalidates({ _ = store.mentionQuery }) { store.draft = "hi @a" })
        XCTAssertEqual(store.mentionQuery, "a")
        XCTAssertTrue(invalidates({ _ = store.mentionQuery }) { store.draft = "hi @a " })
        XCTAssertNil(store.mentionQuery)
    }

    func testTheComposerReadsNoDraftForMentionsAndRoomsWithoutMentionsHaveNoQuery() {
        let group = makeStore(kind: .group)
        defer { group.close() }
        group.setMentionCandidates([lan])
        group.draft = "hi"
        // What `ChatComposer.lineState` reads: no `@word`, no invalidation per key.
        let lineState = { _ = group.mentionQuery != nil && (!group.mentionSuggestions.isEmpty || group.offersRoomMention) }
        XCTAssertFalse(invalidates(lineState) { group.draft = "hi there" })
        group.draft = "hi @l"
        XCTAssertEqual(group.mentionSuggestions, [lan])

        let assistant = makeStore(kind: .assistant)
        defer { assistant.close() }
        assistant.draft = "hi @l"
        XCTAssertNil(assistant.mentionQuery, "assistant chats offer no mentions")
        XCTAssertEqual(assistant.mentionSuggestions, [])
        XCTAssertFalse(assistant.offersRoomMention)
    }

    func testLatestAnswerFallbackIgnoresAnUnrelatedSnapshotChange() async throws {
        let fallback = ChatSubscriptionFallback(plan: .chatGPT, reason: .offline, servedBy: "m")
        var notice = ChatItem(id: "n", kind: .notice, sender: agent, eventOrTransactionId: .event("$n"),
                              body: "", replyTo: "$a")
        notice.subscriptionFallback = fallback
        let initial = [
            ChatItem(id: "q", kind: .message, sender: own, isOwn: true, eventOrTransactionId: .event("$q"),
                     body: "question"),
            ChatItem(id: "a", kind: .message, sender: agent, eventOrTransactionId: .event("$a"),
                     body: "answer", replyTo: "$q"),
            notice
        ]
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Atum", context: context, initial: initial,
            steps: [.init(at: 1.0, .edit(id: "q", body: "question, edited"))])))
        try await until("the transcript") { store.snapshot.rows.contains { $0.item.id == "a" } }
        XCTAssertEqual(store.latestAnswerFallback, fallback)

        let changed = Flag()
        withObservationTracking({ _ = store.latestAnswerFallback }, onChange: { changed.value = true })
        try await until("the edit") { store.snapshot.rows.contains { $0.item.body == "question, edited" } }
        XCTAssertFalse(changed.value, "a snapshot change that keeps the fallback re-rendered the chip")
        XCTAssertEqual(store.latestAnswerFallback, fallback)
    }

    // MARK: Every writer keeps the mirrors

    func testSendClearsTheDraftAndItsMirrorsInTheSameCall() async throws {
        let context = RoomContext(kind: .person, ownUserID: own)
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Lan", context: context, initial: [])))
        store.draft = "hello"
        XCTAssertTrue(store.draftHasText)
        store.send()
        // B6: before `send()` returns.
        XCTAssertEqual(store.draft, "")
        XCTAssertFalse(store.draftHasText)
        XCTAssertTrue(store.draftIsEmpty)
    }

    func testARefusedSendGivesTheMirrorsBackWithItsText() async throws {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Atum", context: context, initial: [])))
        store.aiConsentDispatch = { _ in .restore }
        store.draft = "hello"
        store.send()
        XCTAssertFalse(store.draftHasText, "B6 still clears at once")
        try await until("the refused text comes back") { store.draft == "hello" }
        XCTAssertTrue(store.draftHasText)
        XCTAssertFalse(store.draftIsEmpty)
    }

    func testRestoreStarterAndMentionPicksKeepTheMirrors() {
        let store = makeStore(kind: .group)
        defer { store.close() }
        store.restoreDraft("hi @l")
        XCTAssertTrue(store.draftHasText)
        XCTAssertFalse(store.draftIsEmpty)
        XCTAssertEqual(store.mentionQuery, "l")
        store.restoreDraft("")
        XCTAssertFalse(store.draftHasText)
        XCTAssertTrue(store.draftIsEmpty)
        XCTAssertNil(store.mentionQuery)

        store.pickStarter("Plan my week")
        XCTAssertTrue(store.draftHasText)
        XCTAssertNil(store.mentionQuery)

        store.setMentionCandidates([lan])
        store.draft = "hi @la"
        XCTAssertEqual(store.mentionSuggestions, [lan])
        store.pickMention(lan)
        XCTAssertEqual(store.draft, "hi @Lan ")
        XCTAssertNil(store.mentionQuery, "the pick ends the @word")
        XCTAssertEqual(store.mentionSuggestions, [])

        // Dictation writes through the same setter (`setDraft`).
        store.draft = ""
        XCTAssertFalse(store.draftHasText)
        XCTAssertTrue(store.draftIsEmpty)
    }

    func testOpeningAndClosingAnEditKeepsTheMirrors() async throws {
        let context = RoomContext(kind: .group, ownUserID: own)
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Nhóm", context: context,
            initial: [ChatItem(id: "m", kind: .message, sender: own, isOwn: true,
                               eventOrTransactionId: .event("$m"), body: "earlier words")])))
        try await until("my message") { store.snapshot.rows.contains { $0.item.id == "m" } }
        store.draft = "hi @"
        XCTAssertEqual(store.mentionQuery, "")

        XCTAssertTrue(invalidates({ _ = store.mentionQuery }) { store.beginEdit("m") })
        XCTAssertEqual(store.editTarget, "m")
        XCTAssertEqual(store.draft, "earlier words")
        XCTAssertNil(store.mentionQuery, "no mention picker while editing")
        store.draft = "earlier @"
        XCTAssertNil(store.mentionQuery, "still none while the edit is open")
        XCTAssertTrue(store.draftHasText)

        store.cancelEdit()
        XCTAssertNil(store.editTarget)
        XCTAssertEqual(store.draft, "hi @")
        XCTAssertEqual(store.mentionQuery, "", "the earlier draft's @word is back")
    }

    func testAStoreOpenedWithASavedDraftStartsWithItsMirrors() {
        let store = LiveConversationStore(info: info(RoomContext(kind: .person, ownUserID: own)), draft: "saved @x")
        defer { store.close() }
        XCTAssertTrue(store.draftHasText)
        XCTAssertFalse(store.draftIsEmpty)
        XCTAssertEqual(store.mentionQuery, "x")
    }

    // MARK: Helpers

    private final class Flag: @unchecked Sendable {
        var value = false
    }

    /// Whether `change` invalidates what `read` observed.
    private func invalidates(_ read: () -> Void, _ change: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read, onChange: { flag.value = true })
        change()
        return flag.value
    }

    private func makeStore(kind: RoomKind) -> LiveConversationStore {
        makeStore(context: RoomContext(kind: kind, ownUserID: own))
    }

    private func makeStore(context: RoomContext) -> LiveConversationStore {
        LiveConversationStore(info: info(context))
    }

    private func info(_ context: RoomContext) -> ConversationRoomInfo {
        ConversationRoomInfo(roomID: room, title: "Room", context: context, knownNames: [agent: "Atum"],
                             catalogBotUserIDs: [], languageCode: "en", confirmedMemberUserIDs: [own, agent])
    }

    private func until(_ description: String, _ condition: () -> Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        _ = try XCTUnwrap(condition() ? true : nil, "Timed out waiting for \(description)", file: file, line: line)
    }
}
