@testable import AtumMobile
import AtumChat
import XCTest

/// R19 fix round (REL-B2, guideline 5.1.2(i)): the store asks the dispatch
/// fence with its own context right before a send reaches the SDK. A refused
/// send goes back to the composer and never reaches the timeline source.
@MainActor
final class AIConsentDispatchFenceTests: XCTestCase {
    private let room = "!room:example.test"
    private let own = "@me:example.test"
    private let agent = "@agent:example.test"

    func testARefusedSendReturnsToTheComposerAndNeverReachesTheSource() async {
        let context = RoomContext(kind: .assistant, ownUserID: own, agentUserIDs: [agent])
        let store = LiveConversationStore(info: info(context))
        let source = FenceRecordingSource()
        await store.attach(source: source)
        defer { store.close() }
        var asked = [RoomContext]()
        store.aiConsentDispatch = { context in
            asked.append(context)
            return false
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
        store.aiConsentDispatch = { _ in true }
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
            return false
        }
        store.draft = "hello"
        store.send()
        await eventually { store.draft == "hello" }
        XCTAssertEqual(asked.first?.companyTurnScope, .channel(threadRoot: "$root", binding: binding))
        let sent = await source.sent
        XCTAssertEqual(sent, [])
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
