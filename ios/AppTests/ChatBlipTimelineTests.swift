@testable import AtumMobile
import AtumChat
import Observation
import XCTest

@MainActor
final class ChatBlipTimelineTests: XCTestCase {
    private let room = "!room:example.test"
    private let own = "@me:example.test"
    private let agent = "@agent:example.test"
    private let company = "00000000-0000-4000-8000-000000000001"
    private let principal = "00000000-0000-4000-8000-000000000002"
    private let channel = "00000000-0000-4000-8000-000000000003"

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

    func testRefusedAttachmentRestoresItsCaptionAfterBackAndReopen() async {
        let room = info(RoomContext(kind: .person, ownUserID: own))
        let media = ChatMediaComposerState()
        let first = LiveConversationStore(info: room, mediaComposer: media)
        let reopened = LiveConversationStore(info: room, mediaComposer: media)
        first.onUnsentAfterClose = { reopened.restoreUnsent($0) }
        let source = BlipTimelineSource(items: [])
        await first.attach(source: source)
        let file = OutgoingChatAttachment(id: "file", kind: .file, filePath: "fixture",
                                          filename: "fixture.txt", mimetype: "text/plain", byteSize: 1)
        media.restore([file])
        first.draft = "Original caption"
        first.send()
        first.close() // Back before the source refuses the attachment.
        reopened.draft = "New draft"

        await eventually { await source.sendEvents.last == .stopped }
        XCTAssertEqual(reopened.mediaComposer.takeReadyAttachments(), [file])
        XCTAssertEqual(reopened.draft, "New draft\nOriginal caption")
        reopened.close()
    }

    func testThreadCloseSavesHeldRepliesAndCurrentComposerTextInOrder() {
        let drafts = ThreadDrafts()
        let root = "$root"
        let first = threadStore(root)
        drafts.present(first, rootID: root)
        first.draft = "Held reply"
        first.send() // Detached. Closing returns this reply to the composer.
        XCTAssertEqual(first.draft, "")
        first.draft = "Still typing"
        drafts.close(first, rootID: root)

        let other = threadStore("$other")
        drafts.present(other, rootID: "$other")
        XCTAssertEqual(other.draft, "")
        drafts.close(other, rootID: "$other")

        let reopened = threadStore(root)
        drafts.present(reopened, rootID: root)
        XCTAssertEqual(reopened.draft, "Held reply\nStill typing")
        drafts.close(reopened, rootID: root)
    }

    func testRefusedThreadReplyReturnsToItsDraftAcrossBackAndReopen() async {
        for reopenBeforeRefusal in [false, true] {
            let drafts = ThreadDrafts()
            let root = "$root"
            let first = threadStore(root)
            drafts.present(first, rootID: root)
            let (gate, release) = AsyncStream<Void>.makeStream()
            defer { release.finish() }
            let source = BlipTimelineSource(items: [message("prior", sender: agent)],
                                            firstSendGate: gate, refuseFirstSend: true)
            await first.attach(source: source)
            await eventually { first.snapshot.rows.contains { $0.id == "prior" } }
            first.draft = "Reply"
            first.send()
            await eventually { await source.sendEvents == [.began("Reply")] }
            first.draft = "New draft"
            drafts.close(first, rootID: root)

            let reopened = threadStore(root)
            if reopenBeforeRefusal { drafts.present(reopened, rootID: root) }
            release.finish()
            await eventually { await source.sendEvents.last == .stopped }
            if !reopenBeforeRefusal { drafts.present(reopened, rootID: root) }
            XCTAssertEqual(reopened.draft, "New draft\nReply")
            drafts.close(reopened, rootID: root)
        }
    }

    func testRetiredThreadDraftIgnoresLateRestorationAndClose() {
        let drafts = ThreadDrafts()
        let root = "$root"
        let old = threadStore(root)
        drafts.present(old, rootID: root)
        old.draft = "Prior draft"
        drafts.clear()
        let current = threadStore(root)
        drafts.present(current, rootID: root)
        current.draft = "Current draft"
        old.onUnsentAfterClose?("Late")
        drafts.close(old, rootID: root)
        drafts.close(current, rootID: root)
        let reopened = threadStore(root)
        drafts.present(reopened, rootID: root)
        XCTAssertEqual(reopened.draft, "Current draft")
        drafts.close(reopened, rootID: root)
    }

    private func threadStore(_ root: String) -> LiveConversationStore {
        var roomInfo = info(RoomContext(kind: .group, ownUserID: own))
        roomInfo.threadRootID = root
        return LiveConversationStore(info: roomInfo)
    }

    func testRapidSendsFinishInTapOrderAfterClosingAPublishedChat() async {
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let store = LiveConversationStore(info: info(RoomContext(kind: .person, ownUserID: own)))
        let source = BlipTimelineSource(items: [message("prior", sender: agent)], firstSendGate: gate)
        await store.attach(source: source)
        await eventually { store.snapshot.rows.contains { $0.id == "prior" } }

        store.draft = "First"
        store.send()
        XCTAssertEqual(store.draft, "")
        store.draft = "Second"
        store.send()
        XCTAssertEqual(store.draft, "")
        store.close()

        await eventually { await source.sendEvents == [.began("First")] }
        release.finish()
        await eventually { await source.sendEvents.last == .stopped }
        let events = await source.sendEvents
        XCTAssertEqual(events, [.began("First"), .finished("First"), .began("Second"), .finished("Second"), .stopped])
    }

    func testDirectoryNameAndUnrelatedBotUpdatesKeepTheTimelineAndProfiles() async {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = LiveConversationStore(info: info(context, names: [agent: "Old name"]), draft: "draft")
        let source = BlipTimelineSource(items: [message("answer", sender: agent)])
        await store.attach(source: source)
        defer { store.close() }
        await eventually { store.snapshot.rows.last?.item.senderName == "Old name" }
        let generation = store.timelineGeneration
        let scroll = store.scrollRequest
        var updated = info(context, names: [agent: "New name"], bots: ["@other:example.test"])
        updated.isMarkedUnread = true // A roster preview refresh does not remap.
        XCTAssertFalse(store.updateRoomInfo(updated))
        await eventually { store.snapshot.rows.last?.item.senderName == "New name" }
        XCTAssertEqual(store.timelineGeneration, generation)
        XCTAssertEqual(store.scrollRequest, scroll)
        XCTAssertEqual(store.draft, "draft")
        let starts = await source.starts
        XCTAssertEqual(starts, 1)
    }

    func testProofGrantRefreshAndExpiryKeepTheThreadTimelineAndReceiptUpdates() async {
        var context = RoomContext(kind: .group, ownUserID: own)
        context.companyTurnScope = .channel(threadRoot: "$root", binding: nil)
        var thread = info(context)
        thread.threadRootID = "$root"
        let store = LiveConversationStore(info: thread)
        let question = message("question", sender: own)
        let source = BlipTimelineSource(items: [question, progress()])
        await store.attach(source: source)
        defer { store.close() }
        await eventually { store.snapshot.rows.contains { $0.id == "line" } }
        let generation = store.timelineGeneration
        let binding = CompanyTurnBinding(companyID: company, agentPrincipal: principal, agentUserID: agent,
                                         roomID: room, audience: .channel(id: channel))
        let lease = CompanyTurnProofLease(lifetime: .seconds(2))
        defer { lease.reset() }
        let revoke: @MainActor @Sendable () -> Void = { store.updateChannelThreadBinding(nil) }
        XCTAssertTrue(lease.arm(from: .now, onExpiry: revoke))
        store.updateChannelThreadBinding(binding)
        await eventually { store.snapshot.rows.last?.id == Projection.typingRowID }
        let bound = store.snapshot
        XCTAssertTrue(lease.arm(from: .now, onExpiry: revoke))
        store.updateChannelThreadBinding(binding)
        XCTAssertEqual(store.snapshot, bound)

        // The same source still delivers an ordinary receipt update.
        var seen = question
        seen.receiptUserIDs = [agent]
        await source.replaceFirst(with: seen)
        await eventually { store.snapshot.rows.first { $0.id == "question" }?.item.receiptUserIDs == [self.agent] }
        XCTAssertEqual(store.timelineGeneration, generation)

        // A failed renewal leaves the previous deadline in charge. Use the
        // clock in the lease to withdraw the footer with no new SDK attach.
        await eventually(seconds: 3) { !store.snapshot.rows.contains { $0.id == Projection.typingRowID } }
        XCTAssertEqual(store.timelineGeneration, generation)
        let starts = await source.starts
        XCTAssertEqual(starts, 1)
    }

    func testUnreadClearFailureRetriesWithoutAnotherReceiptAndStaleTrueCannotRearm() async {
        var roomInfo = info(RoomContext(kind: .person, ownUserID: own))
        roomInfo.isMarkedUnread = true
        let store = LiveConversationStore(info: roomInfo)
        let source = BlipTimelineSource(items: [message("answer", sender: agent)], clearFailures: 1)
        await store.attach(source: source)
        defer { store.close() }
        await eventually { !store.snapshot.rows.isEmpty }
        store.bottomVisible = true
        await eventually { await source.clearAttempts == 2 }
        let receiptsAfterRetry = await source.receipts
        XCTAssertEqual(receiptsAfterRetry.count, 1)

        store.markedUnreadChanged(true)
        try? await Task.sleep(for: .milliseconds(450))
        let attemptsAfterStaleTrue = await source.clearAttempts
        XCTAssertEqual(attemptsAfterStaleTrue, 2)
        store.markedUnreadChanged(false)
        store.markedUnreadChanged(true)
        await eventually { await source.clearAttempts == 3 }
        let receiptsAfterRemark = await source.receipts
        XCTAssertEqual(receiptsAfterRemark.count, 1)
    }

    func testBotLinkEditWithUnchangedWordsReplacesParseAndRefusesItForTheOldRow() async throws {
        let store = LiveConversationStore(info: info(RoomContext(kind: .appBot, ownUserID: own)))
        var item = message("answer", sender: agent)
        item.botAPI = BotAPIMessage(botID: agent, publicMessageID: 1,
                                    formattedBody: #"<a href="https://example.org/before">Message</a>"#)
        let source = BlipTimelineSource(items: [item])
        func nextPublication(_ description: String) -> XCTestExpectation {
            let published = expectation(description: description)
            withObservationTracking {
                _ = store.parsedBodies
            } onChange: {
                published.fulfill()
            }
            return published
        }
        let initial = nextPublication("Publish the first parsed bot message")
        await store.attach(source: source)
        defer { store.close() }
        await fulfillment(of: [initial], timeout: 15)
        let before = try XCTUnwrap(store.snapshot.rows.first { $0.id == item.id })
        XCTAssertEqual(store.parsedBody(for: before)?.runs.compactMap { $0.link?.path }.first, "/before")

        item.botAPI?.formattedBody = #"<a href="https://example.org/after">Message</a>"#
        let edited = nextPublication("Publish the bot message's edited link")
        await source.replaceFirst(with: item)
        await fulfillment(of: [edited], timeout: 15)
        let after = try XCTUnwrap(store.snapshot.rows.first { $0.id == item.id })
        XCTAssertEqual(after.item.botAPI, item.botAPI)
        XCTAssertEqual(before.item.body, after.item.body)
        XCTAssertEqual(store.parsedBody(for: after)?.runs.compactMap { $0.link?.path }.first, "/after")
        XCTAssertNil(store.parsedBody(for: before))
    }

    func testDuplicateTypingNamesDoNotAdvanceTheProjector() async {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let pipeline = TimelinePipeline(roomID: room, context: context, generation: 1,
                                        calendar: .current, echoAliases: [:])
        let first = await pipeline.setTyping(["Assistant"], now: Date())
        let duplicate = await pipeline.setTyping(["Assistant"], now: Date())
        let cleared = await pipeline.setTyping([], now: Date())
        XCTAssertNotNil(first)
        XCTAssertNil(duplicate)
        XCTAssertEqual(cleared?.projected.sequence, 2)
    }

    private func eventually(seconds: Double = 2, file: StaticString = #filePath, line: UInt = #line,
                            _ matches: () async -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if await matches() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected the timeline update", file: file, line: line)
    }

    private func info(_ context: RoomContext, names: [String: String] = [:],
                      bots: Set<String> = []) -> ConversationRoomInfo {
        ConversationRoomInfo(roomID: room, title: "Room", context: context, knownNames: names,
                             catalogBotUserIDs: bots, languageCode: "en", confirmedMemberUserIDs: [agent])
    }

    private func message(_ id: String, sender: String) -> ChatItem {
        ChatItem(id: id, kind: .message, sender: sender, senderName: "Profile", isOwn: sender == own,
                 timestamp: Date(), eventOrTransactionId: .event("$" + id), body: "Message")
    }

    private func progress() -> ChatItem {
        var item = ChatItem(id: "line", kind: .notice, sender: agent, timestamp: Date(),
                            eventOrTransactionId: .event("$line"), body: "Company update",
                            replyTo: "$question", threadRoot: "$root")
        let json = """
        {"msgtype":"m.notice","body":"Company update","m.relates_to":{"rel_type":"m.thread","event_id":"$root",
         "is_falling_back":false,"m.in_reply_to":{"event_id":"$question"}},
         "io.atum.progress":{"profile":"atum.agent-turns/1.6","scope":"company","companyId":"\(company)",
         "agentPrincipal":"\(principal)","audience":{"kind":"channel","channelId":"\(channel)"},
         "roomId":"\(room)","threadRootEventId":"$root","revision":0,"phase":"working","kind":"todo",
         "taskId":"00000000-0000-4000-8000-000000000006","invocationId":"00000000-0000-4000-8000-000000000007"}}
        """
        AtumTurnMarkers.parse(json: json).apply(to: &item)
        return item
    }
}

private actor BlipTimelineSource: UnreadFlagTimelineSource {
    private enum ClearError: Error { case temporary }
    enum SendEvent: Equatable, Sendable { case began(String), finished(String), stopped }
    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    private let continuation: AsyncStream<ChatTimelineOutput>.Continuation
    private let items: [ChatItem]
    private let clearFailures: Int
    private let firstSendGate: AsyncStream<Void>?
    private let refuseFirstSend: Bool
    private(set) var sendEvents = [SendEvent]()
    private(set) var starts = 0
    private(set) var clearAttempts = 0
    private(set) var receipts = [ChatReceipt]()

    init(items: [ChatItem], clearFailures: Int = 0, firstSendGate: AsyncStream<Void>? = nil,
         refuseFirstSend: Bool = false) {
        self.items = items
        self.clearFailures = clearFailures
        self.firstSendGate = firstSendGate
        self.refuseFirstSend = refuseFirstSend
        (outputs, continuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
    }

    func start() {
        starts += 1
        continuation.yield(.batch(.init(diffs: [.reset(items)])))
        continuation.yield(.pagination(.idle(hitTimelineStart: true)))
    }

    func stop() {
        sendEvents.append(.stopped)
        continuation.finish()
    }
    func replaceFirst(with item: ChatItem) { continuation.yield(.batch(.init(diffs: [.set(index: 0, item: item)]))) }
    func sendReceipt(_ receipt: ChatReceipt) { receipts.append(receipt) }
    func clearUnreadFlag() throws {
        clearAttempts += 1
        if clearAttempts <= clearFailures { throw ClearError.temporary }
    }

    func send(text: String, replyTo eventID: String?) async throws {
        let isFirst = sendEvents.isEmpty
        sendEvents.append(.began(text))
        if isFirst, let firstSendGate {
            var iterator = firstSendGate.makeAsyncIterator()
            _ = await iterator.next()
        }
        if isFirst, refuseFirstSend { throw CancellationError() }
        sendEvents.append(.finished(text))
    }
    func edit(_ item: ChatEventRef, text: String) async throws {}
    func redact(_ item: ChatEventRef) async throws {}
    func toggleReaction(_ item: ChatEventRef, key: String) async throws {}
    func isSendQueueEnabled() async -> Bool { true }
    func enableSendQueue() async {}
    func retrySend(_ item: ChatEventRef) async throws {}
    func abortSend(_ item: ChatEventRef) async throws {}
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
    func fetchReplyDetails(eventID: String) async {}
}
