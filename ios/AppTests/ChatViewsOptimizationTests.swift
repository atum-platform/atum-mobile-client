@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import Observation
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ChatViewsOptimizationTests: XCTestCase {
    func testHostedMessageGesturesExcludeButtonsAndAttachments() {
        let content = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        let bubble = MessageGestureRegion.Marker(frame: CGRect(x: 20, y: 10, width: 240, height: 90))
        let button = MessageGestureRegion.Marker(frame: CGRect(x: 10, y: 40, width: 180, height: 44))
        button.isControl = true
        content.addSubview(bubble)
        bubble.addSubview(button)
        XCTAssertTrue(MessageGestureRegion.accepts(CGPoint(x: 50, y: 30), in: content))
        XCTAssertFalse(MessageGestureRegion.accepts(CGPoint(x: 50, y: 60), in: content))
        XCTAssertFalse(MessageGestureRegion.accepts(CGPoint(x: 50, y: 150), in: content))
    }

    func testHostedAssistantReceiptFillsTheReservedHeightExactly() throws {
        let theme = ChatTheme(design: try LiveDesign())
        let item = ChatItem(id: "question", kind: .message, isOwn: true, body: "Hello")
        let before = ChatRow(item: item)
        let after = ChatRow(item: item, delivery: .seen(readerCount: 1), readers: [ChatReader(userID: "reader")])
        func height(_ row: ChatRow) -> CGFloat {
            let slot = DeliveryLine.seenSlotRowID(in: [row], kind: .assistant, flat: false)
            let hosted = UIHostingConfiguration {
                ChatRowView(row: row, kind: .assistant, roomTitle: "Atum", parsed: nil)
                    .environment(\.chatRowEnvironment, ChatRowEnvironment(theme: theme, seenSlotRowID: slot))
            }.margins(.all, 0).makeContentView()
            return hosted.systemLayoutSizeFitting(CGSize(width: 320, height: 0),
                                                  withHorizontalFittingPriority: .required,
                                                  verticalFittingPriority: .fittingSizeLevel).height
        }
        let reserved = height(before)
        XCTAssertGreaterThan(reserved, ReaderAvatarMarks.lineHeight)
        XCTAssertEqual(height(after), reserved)
    }

    func testSkippedTranscriptPublicationRequiresFullComparison() {
        var next = TranscriptDerived(inPlaceFrom: .empty, rows: [], kind: .person,
                                     botReplyRowID: { _ in nil }, changedRowIDs: ["second"])
        next.contentRevision = 7
        XCTAssertNil(next.changes(since: 5))
        XCTAssertEqual(next.changes(since: 6), ["second"])
        XCTAssertEqual(next.changes(since: 7), [])
    }

    func testDiffableReconfigureTargetsOnlyChangedExistingRows() {
        let previousIDs = ["r1", "r2", "r3"]
        let previousValues = ["r1": "a", "r2": "b", "r3": "c"]
        let nextIDs = ["r0", "r1", "r2", "r3", "r4"]
        let nextValues = ["r0": "prepended", "r1": "a", "r2": "b-edited", "r3": "c", "r4": "appended"]

        XCTAssertEqual(
            TranscriptRowDiff.reconfigureIDs(previousIDs: previousIDs, previousValues: previousValues,
                                             nextIDs: nextIDs, nextValues: nextValues, environmentChanged: false),
            ["r2"],
            "only the edited existing row should be reconfigured; prepended/appended/unchanged rows skip reconfigure"
        )
        XCTAssertEqual(
            TranscriptRowDiff.reconfigureIDs(previousIDs: previousIDs, previousValues: previousValues,
                                             nextIDs: nextIDs, nextValues: nextValues, environmentChanged: true),
            ["r1", "r2", "r3"],
            "an environment change reconfigures all surviving rows and excludes newly inserted ones"
        )
    }

    func testAnchorEligibilityExcludesVirtualRows() {
        XCTAssertTrue(TranscriptRows.canAnchor("msg-1"))
        XCTAssertFalse(TranscriptRows.canAnchor(DisplayIdentityTable.readMarkerID))
        XCTAssertFalse(TranscriptRows.canAnchor(Projection.loadingEarlierRowID))
    }

    func testChatRowEnvironmentEqualityTracksInteractionsRelayIdentity() {
        let base = ChatRowEnvironment()
        let relay = ChatRowInteractionsRelay()
        var withRelay = base
        withRelay.interactionsRelay = relay
        withRelay.interactions = relay.interactions
        withRelay.openURL = relay.openURL
        XCTAssertNotEqual(base, withRelay, "installing a transcript relay must not compare equal to ChatScreen's nil-relay environment")

        var sameRelayAgain = base
        sameRelayAgain.interactionsRelay = relay
        sameRelayAgain.interactions = relay.interactions
        sameRelayAgain.openURL = relay.openURL
        XCTAssertEqual(withRelay, sameRelayAgain, "unchanged renders with the same relay instance must stay equal")
    }

    func testCollectionContextMenuOpensOverlayOnceAndAppliesRules() throws {
        let design = try LiveDesign()
        let presenter = MessageActionsPresenter()
        let row = ChatRow(item: ChatItem(id: "m1", kind: .message, sender: "@ann:atum.test", body: "Hello"))

        let opened = MessageMenuInteraction.openOverlay(
            row: row, kind: .person, roomTitle: "Ann", ownUserID: "@me:atum.test",
            parsedBody: nil, design: design, presenter: presenter, pins: nil, forward: nil,
            roomFace: nil, members: [:], loadMatrixThumbnail: nil
        )
        XCTAssertTrue(opened)
        XCTAssertEqual(presenter.actionsOverlay?.id, "m1")
        XCTAssertTrue(presenter.covers)

        // Second open while already presented is ignored.
        let duplicate = MessageMenuInteraction.openOverlay(
            row: row, kind: .person, roomTitle: "Ann", ownUserID: "@me:atum.test",
            parsedBody: nil, design: design, presenter: presenter, pins: nil, forward: nil,
            roomFace: nil, members: [:], loadMatrixThumbnail: nil
        )
        XCTAssertFalse(duplicate)

        // Non-actionable virtual rows never open an overlay.
        presenter.actionsOverlay = nil
        let divider = ChatRow(item: ChatItem(id: "d1", kind: .dayDivider(Date()), sender: "", body: ""))
        XCTAssertFalse(MessageMenuInteraction.openOverlay(
            row: divider, kind: .person, roomTitle: "Ann", ownUserID: "@me:atum.test",
            parsedBody: nil, design: design, presenter: presenter, pins: nil, forward: nil,
            roomFace: nil, members: [:], loadMatrixThumbnail: nil
        ))
        XCTAssertNil(presenter.actionsOverlay)
    }

    /// Show more must not reflow what was read (owner, 2026-12-11): a
    /// foldable bubble's stack is offered, and takes, the same width folded
    /// as open, so its text wraps the same. The one-space trim used to give
    /// a folded body (a fixed-height clip, which "keeps its height" at any
    /// width) a narrower width than the open one.
    func testAFoldedBubbleTakesTheSameWidthAsTheOpenOne() {
        let text = (1...400).map { index in
            "Dòng \(index): kế hoạch tuần tới gồm các cuộc họp quan trọng và việc cần chuẩn bị."
        }.joined(separator: " ")
        func bubble(folded: Bool) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
                    .messageFold(folded, size: .large)
                    .padding(.horizontal, 14)
            }
        }
        for width in stride(from: 240.0, through: 330.0, by: 9.0) {
            let offered = CGSize(width: width, height: .greatestFiniteMagnitude)
            let folded = UIHostingController(rootView: bubble(folded: true)).sizeThatFits(in: offered)
            let open = UIHostingController(rootView: bubble(folded: false)).sizeThatFits(in: offered)
            XCTAssertEqual(folded.width, open.width, accuracy: 0.01, "folded and open widths differ at \(width)")
            XCTAssertLessThan(folded.height, open.height, "the fold hides nothing at \(width)")
        }
    }

    func testMessageFoldMeasureUncacheableCallDoesNotPoisonSubsequentCachedResult() {
        let id = "b5-uncacheable-\(UUID().uuidString)"
        let body = (1...160).map { "Long paragraph \($0) for fold threshold." }.joined(separator: "\n\n")
        let shortBlocks = MarkdownBlocks.blocks(MessageMarkup.parse("Short"))
        let longBlocks = MarkdownBlocks.blocks(MessageMarkup.parse(body))
        XCTAssertEqual(longBlocks.count, 160)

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
        let lines = (1...160).map { "Line \($0)" }.joined(separator: "\n\n")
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
        XCTAssertGreaterThan(longBlocks.count, MessageFoldMeasure.rule(.large).foldsAfterLines)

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
        let lines = (1...160).map { "Line \($0)" }.joined(separator: "\n\n")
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
        XCTAssertGreaterThan(projectedBlocks.count, MessageFoldMeasure.rule(.large).foldsAfterLines)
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

    // MARK: S2a root quick wins: the tab bar

    /// The hero medallion is drawn once per (side, dark, solid, scale); a hit
    /// returns the same instance and does not even load the mark.
    func testVoiceHeroMedallionIsDrawnOncePerAppearance() throws {
        let mark = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        var loads = 0
        func medallion(side: CGFloat, dark: Bool = false, solid: Bool = false, scale: CGFloat = 2) -> UIImage? {
            AtumBrandTile.cachedHeroMedallion(side: side, dark: dark, solid: solid, scale: scale,
                                              markImage: { loads += 1; return mark }())
        }
        // Sides the bar never draws (whole pixels at 2x), so this test owns
        // its cache keys.
        let side: CGFloat = 41.5
        let first = try XCTUnwrap(medallion(side: side))
        XCTAssertEqual(first.size, CGSize(width: side, height: side))
        XCTAssertEqual(first.scale, 2)
        XCTAssertEqual(first.renderingMode, .alwaysOriginal)
        XCTAssertTrue(medallion(side: side) === first)
        XCTAssertEqual(loads, 1, "a hit neither loads the mark nor draws")

        let variants = [medallion(side: side, dark: true), medallion(side: side, solid: true),
                        medallion(side: side, scale: 3), medallion(side: side + 1)]
        for variant in variants {
            XCTAssertNotNil(variant)
            XCTAssertFalse(variant === first, "each key part draws its own medallion")
        }
        XCTAssertEqual(loads, 5)
        XCTAssertTrue(medallion(side: side) === first)
        XCTAssertTrue(medallion(side: side, dark: true) === variants[0])
        XCTAssertEqual(loads, 5)

        // A missing mark is not remembered: the next pass draws.
        XCTAssertNil(AtumBrandTile.cachedHeroMedallion(side: 93.5, dark: false, solid: false, scale: 2,
                                                       markImage: nil))
        XCTAssertNotNil(AtumBrandTile.cachedHeroMedallion(side: 93.5, dark: false, solid: false, scale: 2,
                                                          markImage: mark))
        // The shipped mark, as `RootTabs` asks for it.
        let shipped = try XCTUnwrap(AtumBrandTile.cachedHeroMedallion(side: 36, dark: true, solid: false, scale: 3))
        XCTAssertTrue(AtumBrandTile.cachedHeroMedallion(side: 36, dark: true, solid: false, scale: 3) === shipped)
    }

    /// A tab glyph is configured once per (name, size), so a shell pass hands
    /// the bar the image it already has.
    func testTabIconsAreConfiguredOncePerNameAndSize() throws {
        var loads = 0
        let load: (String) -> UIImage? = { name in
            loads += 1
            return UIImage(systemName: name)
        }
        let size: CGFloat = 24.125
        let first = try XCTUnwrap(RootTabIcons.image(named: "folder", pointSize: size, load: load))
        XCTAssertTrue(RootTabIcons.image(named: "folder", pointSize: size, load: load) === first)
        XCTAssertEqual(loads, 1, "a hit does not load or configure the symbol again")

        let otherName = try XCTUnwrap(RootTabIcons.image(named: "folder.fill", pointSize: size, load: load))
        let otherSize = try XCTUnwrap(RootTabIcons.image(named: "folder", pointSize: size + 1, load: load))
        XCTAssertFalse(otherName === first)
        XCTAssertFalse(otherSize === first)
        XCTAssertTrue(RootTabIcons.image(named: "folder.fill", pointSize: size, load: load) === otherName)
        XCTAssertEqual(loads, 3)

        // A missing asset is not remembered.
        XCTAssertNil(RootTabIcons.image(named: "s2a.absent", pointSize: size) { _ in nil })
        XCTAssertNotNil(RootTabIcons.image(named: "s2a.absent", pointSize: size) { _ in UIImage(systemName: "folder") })
    }

    /// A shell pass with the same slots, hero, bar visibility and selected
    /// tab schedules no bar work; any one of them changing does.
    func testTabBarBridgeSchedulesWorkOnlyWhenItsInputsChange() {
        let controller = TabBarItemIdentifiers.Controller()
        var inputs = TabBarItemIdentifiers.Inputs(
            identifiers: ["phone.tab.chats", "phone.tab.voiceCapture", "phone.tab.store"],
            voiceHeroIndex: 1, hidesTabBar: false, selectedTab: .home)
        XCTAssertTrue(controller.receive(inputs), "the first pass applies")
        XCTAssertFalse(controller.receive(inputs), "an unchanged pass schedules nothing")

        inputs.hidesTabBar = true
        XCTAssertTrue(controller.receive(inputs))
        inputs.selectedTab = .store
        XCTAssertTrue(controller.receive(inputs))
        inputs.voiceHeroIndex = nil
        XCTAssertTrue(controller.receive(inputs))
        inputs.identifiers.removeLast()
        XCTAssertTrue(controller.receive(inputs))
        XCTAssertFalse(controller.receive(inputs))
        XCTAssertEqual(controller.inputs, inputs)

        // Outside a tab bar there is nothing to settle, and nothing crashes.
        XCTAssertFalse(controller.needsApply)
        controller.loadViewIfNeeded()
        controller.apply()
        controller.viewDidLayoutSubviews()
        controller.refreshVoiceHeroAction()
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

        // Clearing the draft through the same setter empties the mirrors.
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

    // MARK: S2b: transcript and streaming

    func testRowInteractionsRelayKeepsOneValueThatForwardsToTheLatestHandlers() {
        let relay = ChatRowInteractionsRelay()
        let calls = Calls()
        // What a row captured from the environment on an earlier pass.
        let earlier = relay.interactions
        let earlierOpenURL = relay.openURL
        relay.showOriginal = { calls.values.append("show-1:\($0)") }
        relay.opening = { calls.values.append("open-1:\($0)") }
        relay.folded = { calls.values.append("fold-1:\($0)") }
        relay.openLink = { calls.values.append("link-1:\($0)") }
        earlier.showOriginal("a")
        earlier.opening("b")
        earlier.folded("c")
        earlierOpenURL(URL(string: "https://atum.ai/one")!)

        // A later transcript pass points the relay at its own handlers; the
        // value already in the environment follows without being replaced.
        relay.showOriginal = { calls.values.append("show-2:\($0)") }
        relay.opening = { calls.values.append("open-2:\($0)") }
        relay.folded = { calls.values.append("fold-2:\($0)") }
        relay.openLink = { calls.values.append("link-2:\($0)") }
        earlier.showOriginal("d")
        earlier.opening("e")
        earlier.folded("f")
        earlierOpenURL(URL(string: "https://atum.ai/two")!)
        relay.interactions.showOriginal("g")

        XCTAssertEqual(calls.values, [
            "show-1:a", "open-1:b", "fold-1:c", "link-1:https://atum.ai/one",
            "show-2:d", "open-2:e", "fold-2:f", "link-2:https://atum.ai/two",
            "show-2:g"
        ])
    }

    /// Rendering a `TranscriptView` wires `rowRelay` without capturing `self`
    /// (`_rowRelay` -> `rowRelay` -> `self`), so closing the chat releases the
    /// store and chrome immediately (Sol R1 P1 #1).
    func testTranscriptViewDoesNotRetainStoreThroughRowInteractionsRelay() async throws {
        weak var weakStore: LiveConversationStore?
        weak var weakChrome: ChatChrome?
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.rootViewController = nil
            window.isHidden = true
            previousKeyWindow?.makeKey()
        }
        do {
            let store = makeStore(kind: .person)
            let chrome = ChatChrome()
            weakStore = store
            weakChrome = chrome
            let host = UIHostingController(rootView: TranscriptView(store: store, chrome: chrome))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            window.rootViewController = UIViewController()
            window.layoutIfNeeded()
            store.close()
        }
        try await until("TranscriptView releases store and chrome") {
            weakStore == nil && weakChrome == nil
        }
    }

    func testParsedBodyBlocksAndLinksMatchAMainThreadParse() {
        let markdown = "## Plan\n\nSee [the docs](https://atum.ai/docs) and https://atum.ai/x\n\n- one\n- two\n\n"
            + "```\ncode\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |"
        let attributed = MessageMarkup.parse(markdown)
        let parsed = ParsedBody(body: markdown, markdownBody: markdown, botAPIFormattedBody: nil, isBotAPI: false,
                                attributed: attributed)
        XCTAssertEqual(parsed.blocks, MarkdownBlocks.blocks(attributed))
        XCTAssertFalse(parsed.blocks.isEmpty)
        let expected = MarkdownBlocks.links(in: attributed)
        XCTAssertEqual(parsed.links.map(\.text), expected.map(\.text))
        XCTAssertEqual(parsed.links.map(\.url), expected.map(\.url))
        XCTAssertEqual(parsed.links.count, 2)
        // Blocks and links follow the text; equality is the sources and text.
        XCTAssertEqual(parsed, ParsedBody(body: markdown, markdownBody: markdown, botAPIFormattedBody: nil,
                                          isBotAPI: false, attributed: attributed))
    }

    func testThePipelineParsesBlocksAndLinksOffMainAndRepublishesOnlyAChangedParse() async throws {
        let answer = "See [the docs](https://atum.ai/docs)\n\n- one\n- two"
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Atum", context: context,
            initial: [
                ChatItem(id: "q", kind: .message, sender: own, isOwn: true, eventOrTransactionId: .event("$q"),
                         body: "question"),
                ChatItem(id: "a", kind: .message, sender: agent, eventOrTransactionId: .event("$a"),
                         body: answer, replyTo: "$q")
            ],
            steps: [.init(at: 0.5, .edit(id: "q", body: "question, edited")),
                    .init(at: 1.0, .edit(id: "a", body: answer + "\n- three"))])))
        func answerRow() -> ChatRow? { store.snapshot.rows.first { $0.item.id == "a" } }
        try await until("the parsed answer") { answerRow().flatMap { store.parsed(for: $0) } != nil }
        let first = try XCTUnwrap(answerRow().flatMap { store.parsed(for: $0) })
        let mainThread = MessageMarkup.parse(answer)
        XCTAssertEqual(first.blocks, MarkdownBlocks.blocks(mainThread))
        XCTAssertEqual(first.links.map(\.url), MarkdownBlocks.links(in: mainThread).map(\.url))
        let row = try XCTUnwrap(answerRow())
        XCTAssertEqual(store.parsedBody(for: row), first.attributed)

        // My own message shows literally: its edit parses nothing, and the
        // parse cache is not published again.
        let ownEdit = Flag()
        withObservationTracking({ _ = store.parsedBodies }, onChange: { ownEdit.value = true })
        try await until("my edit") { store.snapshot.rows.contains { $0.item.body == "question, edited" } }
        XCTAssertFalse(ownEdit.value, "an unchanged parse cache was published again")

        let answerEdit = Flag()
        withObservationTracking({ _ = store.parsedBodies }, onChange: { answerEdit.value = true })
        try await until("the answer's edit") { answerRow()?.item.body == answer + "\n- three" }
        XCTAssertTrue(answerEdit.value, "a changed parse was not published")
        let edited = try XCTUnwrap(answerRow().flatMap { store.parsed(for: $0) })
        XCTAssertEqual(edited.blocks, MarkdownBlocks.blocks(MessageMarkup.parse(answer + "\n- three")))
    }

    func testTranscriptMirrorsMatchTheViewsFormerWorkAndCountOnlyTheirOwnChanges() async throws {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Atum", context: context,
            initial: [
                ChatItem(id: "q", kind: .message, sender: own, isOwn: true, eventOrTransactionId: .event("$q"),
                         body: "question"),
                ChatItem(id: "a", kind: .message, sender: agent, eventOrTransactionId: .event("$a"),
                         body: "answer", replyTo: "$q")
            ],
            steps: [.init(at: 0.5, .edit(id: "a", body: "answer, growing")),
                    .init(at: 1.0, .arrive(ChatItem(id: "b", kind: .message, sender: agent,
                                                    eventOrTransactionId: .event("$b"), body: "more"))),
                    .init(at: 1.5, .typing([agent]))])))
        func assertMirrorsMatch(_ moment: String, file: StaticString = #filePath, line: UInt = #line) {
            let rows = store.snapshot.rows
            let content = TranscriptRows.content(rows)
            let derived = store.transcript
            XCTAssertEqual(derived.contentRows, content, moment, file: file, line: line)
            XCTAssertEqual(derived.loadingEarlier, content.count != rows.count, moment, file: file, line: line)
            XCTAssertEqual(derived.rowIDs, content.map(\.id), moment, file: file, line: line)
            XCTAssertEqual(derived.growingIDs, MessageFold.growingIDs(in: content), moment, file: file, line: line)
            XCTAssertEqual(derived.seenSlot(flat: false),
                           DeliveryLine.seenSlotRowID(in: content, kind: .assistant, flat: false),
                           moment, file: file, line: line)
            XCTAssertNil(derived.seenSlot(flat: true), moment, file: file, line: line)
            XCTAssertEqual(derived.botReplyRowID, store.botReplyRowID(in: content), moment, file: file, line: line)
            XCTAssertEqual(store.isEmptyChat, ChatScreen.isEmptyChat(rows: rows, pagination: store.pagination),
                           moment, file: file, line: line)
            XCTAssertEqual(store.agentWorking, ChatScreen.agentWorking(rows), moment, file: file, line: line)
            XCTAssertEqual(store.hasCompletedFirstAssistantReply,
                           FirstWinCompanionBridgePolicy.hasCompletedFirstReply(rows.lazy.map(\.item), agent: agent),
                           moment, file: file, line: line)
        }

        try await until("the transcript") { store.snapshot.rows.contains { $0.item.id == "a" } }
        assertMirrorsMatch("opened")
        let order = store.rowOrderRevision
        let revision = store.snapshotRevision

        // Geometry alone replaces no snapshot and touches no mirror.
        let geometry = Flag()
        withObservationTracking({
            _ = store.transcript
            _ = store.snapshotRevision
            _ = store.rowOrderRevision
            _ = store.isEmptyChat
            _ = store.agentWorking
            _ = store.hasCompletedFirstAssistantReply
        }, onChange: { geometry.value = true })
        store.handle(.geometry(distanceFromBottom: 400, distanceFromTop: 5_000, viewportHeight: 600, motion: .user))
        store.handle(.geometry(distanceFromBottom: 0, distanceFromTop: 5_400, viewportHeight: 600, motion: .idle))
        XCTAssertFalse(geometry.value, "a geometry-only update invalidated the transcript's mirrors")
        XCTAssertEqual(store.snapshotRevision, revision)

        // An in-place streaming edit: a new snapshot, the same row order.
        try await until("the in-place edit") { store.snapshot.rows.contains { $0.item.body == "answer, growing" } }
        assertMirrorsMatch("in-place edit")
        XCTAssertGreaterThan(store.snapshotRevision, revision)
        XCTAssertEqual(store.rowOrderRevision, order, "an in-place edit bumped the row order")

        // A new row changes the order.
        try await until("the new message") { store.snapshot.rows.contains { $0.item.id == "b" } }
        assertMirrorsMatch("arrival")
        XCTAssertGreaterThan(store.rowOrderRevision, order)

        try await until("the typing row") { store.agentWorking }
        assertMirrorsMatch("typing")
    }

    func testChatScreenMirrorsIgnoreAStreamingTokenThatKeepsThem() async throws {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = makeStore(context: context)
        defer { store.close() }
        await store.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Atum", context: context,
            initial: [
                ChatItem(id: "q", kind: .message, sender: own, isOwn: true, eventOrTransactionId: .event("$q"),
                         body: "question"),
                ChatItem(id: "a", kind: .message, sender: agent, eventOrTransactionId: .event("$a"),
                         body: "answer", replyTo: "$q")
            ],
            steps: [.init(at: 0.5, .edit(id: "a", body: "answer, a token more"))])))
        try await until("the transcript") { store.snapshot.rows.contains { $0.item.id == "a" } }
        let empty = store.isEmptyChat
        let working = store.agentWorking
        let completed = store.hasCompletedFirstAssistantReply

        let changed = Flag()
        withObservationTracking({
            _ = store.isEmptyChat
            _ = store.agentWorking
            _ = store.hasCompletedFirstAssistantReply
        }, onChange: { changed.value = true })
        let transcript = Flag()
        withObservationTracking({ _ = store.transcript }, onChange: { transcript.value = true })
        try await until("the token") { store.snapshot.rows.contains { $0.item.body == "answer, a token more" } }
        XCTAssertTrue(transcript.value, "the transcript itself follows the token")
        XCTAssertFalse(changed.value, "a streaming token re-rendered the chat screen's mirrors")
        XCTAssertEqual(store.isEmptyChat, empty)
        XCTAssertEqual(store.agentWorking, working)
        XCTAssertEqual(store.hasCompletedFirstAssistantReply, completed)
    }

    // MARK: Helpers

    private final class Flag: @unchecked Sendable {
        var value = false
    }

    @MainActor
    private final class Calls {
        var values: [String] = []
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
