@testable import AtumMobile
import AtumChat
@testable import AtumNativeAPI
import XCTest

/// R19 fix rounds (REL-B2, guideline 5.1.2(i)): the store asks the dispatch
/// fence with its own context right before a send reaches the SDK. A refused
/// send goes back to the composer whole and never reaches the timeline
/// source; an undecided room holds the send and retries it; a refusal after
/// Back keeps the whole item for the room's next composer.
@MainActor
final class AIConsentDispatchFenceTests: XCTestCase {
    private let room = "!room:example.test"
    private let own = "@me:example.test"
    private let agent = "@agent:example.test"

    func testDeskRequiresAFreshAllowForEachControlThatEnablesWork() async throws {
        var authorizations = 0
        let client = NativeDomainClient(testAuthorization: { _ in
            authorizations += 1
            throw NativeDomainClientFailure.cancelled
        }, protocolClasses: [])
        let principal = try NativeID("01234567-89ab-4def-8123-456789abcdef")
        var answer = AIProviderConsentFreshAnswer.allowed
        var reads = 0
        let control = AgentDeskActions.liveControl(client: client, agent: principal, current: { true }) {
            reads += 1
            return answer
        }
        let allowed = await control(.resume)
        XCTAssertEqual(allowed, .cancelled)
        XCTAssertEqual(authorizations, 1)

        for refused: AIProviderConsentFreshAnswer in [.notAsked, .notAllowed, .unreadable] {
            answer = refused
            let resume = await control(.resume)
            let enableRoutine = await control(.routineOn(job: "fixture"))
            XCTAssertEqual(resume, .failed)
            XCTAssertEqual(enableRoutine, .failed)
        }
        XCTAssertEqual(reads, 7)
        XCTAssertEqual(authorizations, 1, "Refused controls never reach the client")

        _ = await control(.pause)
        _ = await control(.routineOff(job: "fixture"))
        XCTAssertEqual(reads, 7)
        XCTAssertEqual(authorizations, 3)
    }

    func testARefusedSendReturnsToTheComposerAndNeverReachesTheSource() async {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = LiveConversationStore(info: info(context))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        var asked = [RoomContext]()
        store.aiConsentDispatch = { context in
            asked.append(context)
            return .restore
        }
        store.draft = "hello"
        store.send()
        await eventually { store.draft == "hello" }
        let sent = await source.sent
        XCTAssertEqual(sent, [])
        XCTAssertEqual(asked.map(\.kind), [.assistant])
    }

    func testAnAdmittedSendGoesOut() async {
        let context = RoomContext(kind: .person, ownUserID: own)
        let store = LiveConversationStore(info: info(context))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        store.aiConsentDispatch = { _ in .admit }
        store.draft = "hello"
        store.send()
        await eventually { await source.sent == ["hello"] }
        XCTAssertEqual(store.draft, "")
    }

    /// A Team Space thread's agent binding lives in the thread store's own
    /// context; the fence and the consent card both see it.
    func testAFocusedThreadHandsItsBindingToTheFence() async {
        var context = RoomContext(kind: .group, ownUserID: own)
        context.companyTurnScope = .channel(threadRoot: "$root", binding: nil)
        var thread = info(context)
        thread.threadRootID = "$root"
        let store = LiveConversationStore(info: thread)
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        let binding = CompanyTurnBinding(companyID: "c1", agentPrincipal: "agent:cos", agentUserID: agent,
                                         roomID: room, audience: .channel(id: "ch1"))
        store.updateChannelThreadBinding(binding)
        XCTAssertEqual(store.aiConsentContext.companyTurnScope, .channel(threadRoot: "$root", binding: binding))
        var asked = [RoomContext]()
        store.aiConsentDispatch = { context in
            asked.append(context)
            return .restore
        }
        store.draft = "hello"
        store.send()
        await eventually { store.draft == "hello" }
        XCTAssertEqual(asked.first?.companyTurnScope, .channel(threadRoot: "$root", binding: binding))
        let sent = await source.sent
        XCTAssertEqual(sent, [])
    }

    // MARK: R19 consent round 2

    /// F4: members or roster still loading hold the send as my own row; it
    /// goes out, once, when the fence admits it on a retry.
    func testAnUndecidedRoomHoldsTheSendAndRetriesItNeverBouncing() async {
        let store = LiveConversationStore(info: info(RoomContext(kind: .group, ownUserID: own)))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        let answer = FenceAnswer(.hold)
        store.aiConsentDispatch = { _ in answer.value ?? .restore }
        store.draft = "hello"
        store.send()
        await eventually { store.snapshot.rows.contains { $0.id.hasPrefix(ConversationCore.heldRowPrefix) } }
        XCTAssertEqual(store.draft, "", "held, not bounced into the composer")
        let held = await source.sent
        XCTAssertEqual(held, [])
        answer.value = .admit
        store.retryHeldDispatch()
        await eventually { await source.sent == ["hello"] }
        store.retryHeldDispatch()
        try? await Task.sleep(for: .milliseconds(50))
        let sent = await source.sent
        XCTAssertEqual(sent, ["hello"], "never twice")
    }

    /// F4: a later send never overtakes one still held.
    func testALaterSendWaitsBehindAHeldOne() async {
        let store = LiveConversationStore(info: info(RoomContext(kind: .group, ownUserID: own)))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        let answer = FenceAnswer(.hold)
        store.aiConsentDispatch = { _ in answer.value ?? .restore }
        store.draft = "one"
        store.send()
        await eventually { store.snapshot.rows.contains { $0.id.hasPrefix(ConversationCore.heldRowPrefix) } }
        answer.value = .admit
        store.draft = "two"
        store.send()
        await eventually {
            store.snapshot.rows.filter { $0.id.hasPrefix(ConversationCore.heldRowPrefix) }.count == 2
        }
        store.retryHeldDispatch()
        await eventually { await source.sent == ["one", "two"] }
    }

    /// F6: a refused reply comes back with its target.
    func testARefusedReplyComesBackWithItsTarget() async {
        let store = LiveConversationStore(info: info(RoomContext(kind: .assistant, ownUserID: own,
                                                                 agentUserIDs: [agent])))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        store.aiConsentDispatch = { _ in .restore }
        store.replyTarget = "$question"
        store.draft = "answer"
        store.send()
        await eventually { store.draft == "answer" }
        XCTAssertEqual(store.replyTarget, "$question")
    }

    /// F6: Back before the fence answered: the whole item (text, reply
    /// target, media and caption) goes to the room's keeper, once.
    func testARefusalAfterBackKeepsTheWholeItem() async {
        let store = LiveConversationStore(info: info(RoomContext(kind: .assistant, ownUserID: own,
                                                                 agentUserIDs: [agent])))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        let gate = FenceAnswer(nil)
        store.aiConsentDispatch = { _ in
            while gate.value == nil { try? await Task.sleep(for: .milliseconds(5)) }
            return gate.value ?? .restore
        }
        var kept = [LiveConversationStore.UnsentSend]()
        store.onUnsentAfterClose = { kept.append($0) }
        store.replyTarget = "$question"
        store.draft = "answer"
        store.send()
        let photo = OutgoingChatAttachment(id: "a1", kind: .image(width: 1, height: 1, isAnimated: false),
                                           filePath: "/tmp/a1.jpg", filename: "a1.jpg", mimetype: "image/jpeg",
                                           byteSize: 1)
        store.mediaComposer.restore([photo])
        store.draft = "caption"
        store.send()
        store.close()
        gate.value = .restore
        await eventually { kept.count == 2 }
        XCTAssertEqual(kept, [
            .init(text: "answer", replyToEventID: "$question"),
            .init(text: "caption", replyToEventID: nil, attachments: [photo]),
        ])
        XCTAssertTrue(store.mediaComposer.items.isEmpty, "media restored by the keeper only, not twice")
        let sent = await source.sent
        XCTAssertEqual(sent, [])
    }

    func testCapabilityChangeDuringConsentCheckRestoresBlockedFile() async {
        let store = LiveConversationStore(info: info(RoomContext(kind: .person, ownUserID: own)))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        let file = OutgoingChatAttachment(id: "file", kind: .file, filePath: "/tmp/file.pdf",
                                          filename: "file.pdf", mimetype: "application/pdf", byteSize: 1)
        store.attachmentCapability = { .all }
        store.aiConsentDispatch = { [weak store] _ in
            store?.attachmentCapability = { .resolve(kind: .appBot, isConversation: false, appTransport: .botAPI) }
            return .admit
        }
        store.mediaComposer.restore([file])
        store.draft = "caption"
        store.send()
        await eventually { store.mediaComposer.refusal == .photosOnly }
        let sent = await source.sent
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(store.mediaComposer.items.compactMap(\.outgoing), [file])
        XCTAssertEqual(store.draft, "caption")
    }

    func testConsentRevokedDuringMediaBatchRestoresOnlyUnsentAttachments() async {
        let store = LiveConversationStore(info: info(RoomContext(kind: .assistant, ownUserID: own,
                                                                 agentUserIDs: [agent])))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        let photos = ["first", "second"].map { id in
            OutgoingChatAttachment(id: id, kind: .image(width: 1, height: 1, isAnimated: false),
                                   filePath: "/tmp/\(id).jpg", filename: "\(id).jpg", mimetype: "image/jpeg",
                                   byteSize: 1)
        }
        store.aiConsentDispatch = { _ in await source.sent.isEmpty ? .admit : .restore }
        store.mediaComposer.restore(photos)
        store.draft = "caption"
        store.replyTarget = "$question"
        store.send()
        await eventually { store.mediaComposer.items.map(\.id) == ["second"] }
        let sent = await source.sent
        XCTAssertEqual(sent, ["first"])
        XCTAssertEqual(store.draft, "")
        XCTAssertNil(store.replyTarget)
    }

    /// F6: a thread's unsent item after Back lands in the thread's draft and
    /// its next store (reply target and media), or its open store.
    func testAThreadKeepsItsUnsentItemForItsNextComposer() {
        var drafts = ["!room#$root": "typed"]
        let unsent = ThreadUnsentDrafts()
        let first = LiveConversationStore(info: info(RoomContext(kind: .group, ownUserID: own)))
        unsent.adopt(first, key: "!room#$root", drafts: { drafts[$0] }, setDraft: { drafts["!room#$root"] = $0 })
        first.close()
        first.onUnsentAfterClose?(.init(text: "hello", replyToEventID: "$q"))
        XCTAssertEqual(drafts["!room#$root"], "typed\nhello")
        let next = LiveConversationStore(info: info(RoomContext(kind: .group, ownUserID: own)),
                                         draft: drafts["!room#$root"] ?? "")
        unsent.adopt(next, key: "!room#$root", drafts: { drafts[$0] }, setDraft: { drafts["!room#$root"] = $0 })
        XCTAssertEqual(next.replyTarget, "$q")
        first.onUnsentAfterClose?(.init(text: "late", replyToEventID: nil))
        XCTAssertTrue(next.draft.contains("late"), "the open thread composer takes it")
        next.close()
    }

    private func eventually(seconds: Double = 2, file: StaticString = #filePath, line: UInt = #line,
                            _ matches: () async -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < deadline {
            if await matches() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected the store to settle", file: file, line: line)
    }

    private func info(_ context: RoomContext) -> ConversationRoomInfo {
        ConversationRoomInfo(roomID: room, title: "Room", context: context, knownNames: [:],
                             catalogBotUserIDs: [], languageCode: "en", confirmedMemberUserIDs: [own, agent])
    }
}

@MainActor
private final class FenceAnswer {
    var value: AIProviderConsentDispatch?
    init(_ value: AIProviderConsentDispatch?) { self.value = value }
}

private actor FenceRecordingSource: UnreadFlagTimelineSource {
    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    private let continuation: AsyncStream<ChatTimelineOutput>.Continuation
    private(set) var sent = [String]()

    init() {
        (outputs, continuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
    }

    func start() {
        continuation.yield(.batch(.init(diffs: [.reset([])])))
        continuation.yield(.pagination(.idle(hitTimelineStart: true)))
    }

    func stop() { continuation.finish() }
    func sendReceipt(_ receipt: ChatReceipt) {}
    func clearUnreadFlag() throws {}
    func send(text: String, replyTo eventID: String?) async throws { sent.append(text) }
    func send(attachment: OutgoingChatAttachment, caption: String?, replyTo eventID: String?) async throws {
        sent.append(attachment.id)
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
