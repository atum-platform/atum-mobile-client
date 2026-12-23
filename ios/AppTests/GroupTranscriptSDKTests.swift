import AtumChat
import AtumNativeAPI
import MatrixRustSDK
import XCTest
@testable import AtumMobile

@MainActor
final class GroupTranscriptSDKTests: XCTestCase {
    private let own = "@me:example.test"
    private let replier = "@guest:example.test"

    func testMappedRootSuppliesCapsuleWithoutThreadList() async throws {
        let latest = EmbeddedEventDetails.ready(content: content(), sender: replier,
                                                senderProfile: .unavailable, timestamp: 2_000,
                                                eventOrTransactionId: .eventId(eventId: "$latest"))
        let mapped = mapper().map(event(content: content(summary: Summary(count: 7, latest: latest))))
        let live = GroupRoomLive(key: .init(roomID: "!group:example.test",
                                           session: ObjectIdentifier(GroupRoomLive.self), scope: .peopleGroup),
                                 list: nil, pins: nil)
        await live.updateTranscriptRoots(GroupRoomLive.transcriptRoots(in: [ChatRow(item: mapped.item)],
                                                                        roomID: live.roomID, ownUserID: own))
        let thread = try XCTUnwrap(live.summaries["$root"])
        XCTAssertNil(live.threads)
        XCTAssertEqual(thread.replyCount, 7)
        XCTAssertEqual(thread.latest?.eventID, "$latest")
        XCTAssertEqual(thread.latest?.senderID, replier)
        XCTAssertEqual(thread.lastActivityAt, 2_000)
    }

    func testCountSurvivesPendingLatestEventAndSummaryMappingIsGroupOnly() {
        let root = event(content: content(summary: Summary(count: 2, latest: .pending)))
        XCTAssertEqual(mapper().map(root).item.threadSummary, .init(replyCount: 2, latest: nil))
        for kind in RoomKind.allCases {
            XCTAssertNil(mapper(kind: kind, showsGroupThreads: false).map(root).item.threadSummary)
        }
    }

    func testLegacyResultMarkerComesFromOriginalEventEvenAfterAnEdit() {
        let original = #"{"content":{"msgtype":"m.text","io.atum.result":{"transaction":"legacy"}}}"#
        let replacement = #"{"content":{"m.new_content":{"msgtype":"m.text","body":"Updated"}}}"#
        let legacy = event(id: "$legacy", content: content(threadRoot: "$root", edited: true),
                           json: JSONProvider(latest: replacement, original: original))
        let ordinary = event(id: "$reply", content: content(threadRoot: "$root"),
                             json: JSONProvider(latest: #"{"content":{"io.atum.result":false}}"#))
        let mapper = mapper()
        XCTAssertTrue(mapper.map(legacy).item.isLegacyThreadResult)
        XCTAssertFalse(mapper.map(ordinary).item.isLegacyThreadResult)
    }

    func testLearningSuppressionUsesTheOriginalEventAfterAnEdit() {
        let learning = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Learn this","io.atum.work_request":{"intent":"learning"}}}"#
        let question = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"A question","io.atum.work_request":{"intent":"question"}}}"#
        let edited = content(summary: Summary(count: 1, latest: .pending), edited: true)
        let mapper = mapper()
        let hidden = mapper.map(event(id: "$learning", content: edited,
                                      json: JSONProvider(latest: question, original: learning)))
        XCTAssertEqual(hidden.item.kind, .roomState)
        XCTAssertEqual(hidden.item.body, "")
        XCTAssertNil(hidden.item.threadSummary)
        XCTAssertNil(hidden.replyDetails)
        XCTAssertFalse(hidden.isHiddenPlaintext)

        let visible = mapper.map(event(id: "$question", content: edited,
                                       json: JSONProvider(latest: learning, original: question)))
        XCTAssertEqual(visible.item.kind, .message)
        XCTAssertEqual(visible.item.body, "Text")
        XCTAssertEqual(visible.item.threadSummary, .init(replyCount: 1, latest: nil))
    }

    func testFirstRunGreetingSeedIsHiddenForOwnMessagesAndStrippedFromReplyPreviews() {
        let seedBody = "io.atum.first-run.greeting/1 en Minh"
        let seedJSON = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 vi"}}"#
        let mapper = mapper(kind: .assistant, showsGroupThreads: false)

        let ownSeed = mapper.map(event(id: "$seed", content: content(body: seedBody), isOwn: true))
        XCTAssertEqual(ownSeed.item.kind, .roomState)
        XCTAssertEqual(ownSeed.item.body, "")
        XCTAssertNil(ownSeed.replyDetails)

        let editedSeed = mapper.map(event(
            id: "$edited-seed",
            content: content(body: "Edited text", edited: true),
            isOwn: true,
            json: JSONProvider(latest: #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Edited text"}}"#,
                               original: seedJSON)
        ))
        XCTAssertEqual(editedSeed.item.kind, .roomState)
        XCTAssertEqual(editedSeed.item.body, "")

        let peerSeed = mapper.map(event(id: "$peer-seed", content: content(body: seedBody),
                                        sender: replier, isOwn: false))
        XCTAssertEqual(peerSeed.item.kind, .message)
        XCTAssertEqual(peerSeed.item.body, seedBody)

        let ownNoticeSeed = TimelineItemContent.msgLike(content: MsgLikeContent(
            kind: .message(content: MessageContent(msgType: .notice(content: .init(body: seedBody, formatted: nil)),
                                                   body: seedBody, isEdited: false, mentions: nil)),
            inReplyTo: nil, threadRoot: nil, threadSummary: nil))
        let ownEmoteSeed = TimelineItemContent.msgLike(content: MsgLikeContent(
            kind: .message(content: MessageContent(msgType: .emote(content: .init(body: seedBody, formatted: nil)),
                                                   body: seedBody, isEdited: false, mentions: nil)),
            inReplyTo: nil, threadRoot: nil, threadSummary: nil))
        XCTAssertEqual(mapper.map(event(id: "$own-emote", content: ownEmoteSeed, isOwn: true)).item.kind, .message)

        // Reply quote filtering checks exact ownership (`sender == ownUserID`) and `m.text` kind.
        XCTAssertNil(ItemMapper.replyPreview(for: content(body: seedBody), sender: own, ownUserID: own))
        XCTAssertEqual(ItemMapper.replyPreview(for: content(body: seedBody), sender: replier, ownUserID: own),
                       ReplyPreview(kind: .message, body: seedBody))
        XCTAssertEqual(ItemMapper.replyPreview(for: ownNoticeSeed, sender: own, ownUserID: own),
                       ReplyPreview(kind: .notice, body: seedBody))
        XCTAssertEqual(ItemMapper.replyPreview(for: ownEmoteSeed, sender: own, ownUserID: own),
                       ReplyPreview(kind: .message, body: seedBody))
        XCTAssertEqual(ItemMapper.replyPreview(for: content(body: "Hello"), sender: own, ownUserID: own),
                       ReplyPreview(kind: .message, body: "Hello"))
    }

    func testThreadUnreadUsesLatestReplyAndScopedOrLegacyReceipts() {
        let latest = CompanyThreadMessage(eventID: "$latest", senderID: replier, senderName: nil,
                                          isOwn: false, body: "", sentAt: 2_000)
        let seenLatest = UserReceipt(eventId: "$latest", receipt: Receipt(timestamp: nil))
        let seenRoot = UserReceipt(eventId: "$root", receipt: Receipt(timestamp: 2_100))
        let laterLegacyReceipt = UserReceipt(eventId: "$later", receipt: Receipt(timestamp: 2_500))
        XCTAssertTrue(RoomThreadList.isUnread(latest: latest, scoped: [], unthreaded: []))
        XCTAssertTrue(RoomThreadList.isUnread(latest: latest, scoped: [seenRoot], unthreaded: []))
        XCTAssertFalse(RoomThreadList.isUnread(latest: latest, scoped: [seenLatest], unthreaded: []))
        XCTAssertFalse(RoomThreadList.isUnread(latest: latest, scoped: [], unthreaded: [laterLegacyReceipt]))
        let mine = CompanyThreadMessage(eventID: "$mine", senderID: own, senderName: nil,
                                        isOwn: true, body: "", sentAt: 2_000)
        XCTAssertFalse(RoomThreadList.isUnread(latest: mine, scoped: [], unthreaded: []))
    }

    private func mapper(kind: RoomKind = .group, showsGroupThreads: Bool = true) -> ItemMapper {
        var context = RoomContext(kind: kind, ownUserID: own)
        context.showsGroupThreads = showsGroupThreads
        return ItemMapper(room: .init(roomID: "!group:example.test", context: context, isEncrypted: false,
                                      knownNames: [:], catalogBotUserIDs: [], languageCode: "en"))
    }

    private func content(body: String = "Text", summary: ThreadSummary? = nil, threadRoot: String? = nil,
                         edited: Bool = false) -> TimelineItemContent {
        .msgLike(content: MsgLikeContent(
            kind: .message(content: MessageContent(msgType: .text(content: .init(body: body, formatted: nil)),
                                                   body: body, isEdited: edited, mentions: nil)),
            inReplyTo: nil, threadRoot: threadRoot, threadSummary: summary))
    }

    private func event(id: String = "$root", content: TimelineItemContent, sender: String? = nil,
                       isOwn: Bool = true, json: JSONProvider = JSONProvider()) -> TimelineItem {
        FixtureTimelineItem(id: id, item: EventTimelineItem(
            isRemote: true, eventOrTransactionId: .eventId(eventId: id), sender: sender ?? own,
            senderProfile: .unavailable, forwarder: nil, forwarderProfile: nil, isOwn: isOwn, isEditable: true,
            content: content, reactions: [], eventTypeRaw: "m.room.message", timestamp: 1_000, localSendState: nil,
            editSendState: nil, redactionSendState: nil, redactionReason: nil, localCreatedAt: nil, readReceipts: [:], origin: nil,
            canBeRepliedTo: true, lazyProvider: json))
    }
}

private final class FixtureTimelineItem: TimelineItem, @unchecked Sendable {
    let id: String
    let item: EventTimelineItem

    init(id: String, item: EventTimelineItem) {
        self.id = id
        self.item = item
        super.init(noHandle: .init())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Test fixture") }

    override func asEvent() -> EventTimelineItem? { item }
    override func asVirtual() -> VirtualTimelineItem? { nil }
    override func uniqueId() -> TimelineUniqueId { .init(id: id) }
}

private final class Summary: ThreadSummary, @unchecked Sendable {
    let count: UInt64
    let latest: EmbeddedEventDetails

    init(count: UInt64, latest: EmbeddedEventDetails) {
        self.count = count
        self.latest = latest
        super.init(noHandle: .init())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Test fixture") }

    override func numReplies() -> UInt64 { count }
    override func latestEvent() -> EmbeddedEventDetails { latest }
}

private final class JSONProvider: LazyTimelineItemProvider, @unchecked Sendable {
    let latest: String?
    let original: String?

    init(latest: String? = nil, original: String? = nil) {
        self.latest = latest
        self.original = original
        super.init(noHandle: .init())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Test fixture") }

    override func latestJson() -> String? { latest }
    override func debugInfo() -> EventTimelineItemDebugInfo {
        .init(model: "", originalJson: original, latestEditJson: latest)
    }
}
