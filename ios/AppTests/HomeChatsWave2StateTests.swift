@testable import AtumMobile
import AtumChat
import XCTest

/// Wave 2 HC-3/HC-5: Home's live-only row facts.
@MainActor
final class HomeChatsWave2StateTests: XCTestCase {
    private let rows = [
        HomeRow(id: "!atum", kind: .atum, name: "Atum"),
        HomeRow(id: "!lan", kind: .person, name: "Lan"),
        HomeRow(id: "!team", kind: .group, name: "Team"),
        HomeRow(id: "!moon", kind: .app, name: "Moon"),
    ]

    private var rosterTyping: [String: RosterTypingState] {
        Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            let typer = TypingParticipant(id: "@typer:atum.test", name: "Lan")
            return RosterTypingState(kind: row.kind.roomKind, participants: [typer]).map { (row.roomID, $0) }
        })
    }

    /// REQ-CHATS-DISCOVER-FOOTER-01: the end-of-Chats Discover row shows in
    /// the Personal space once the roster has loaded, chats or none.
    func testDiscoverFooterShowsOnlyOnALoadedPersonalRoster() {
        let populated = HomeRosterSections(rows: rows)
        let assistantsOnly = HomeRosterSections(rows: [HomeRow(id: "!atum", kind: .atum, name: "Atum")])
        let requestsOnly = HomeRosterSections(rows: [HomeRow(id: "!ask", kind: .invitation, name: "Ask")])
        XCTAssertFalse(populated.chats.isEmpty)
        XCTAssertTrue(assistantsOnly.chats.isEmpty)
        XCTAssertTrue(requestsOnly.chats.isEmpty)

        for sections in [populated, assistantsOnly, requestsOnly] {
            for state in [HomeLoadState.ready, .empty] {
                XCTAssertTrue(HomeDiscoverFooterPolicy.shows(isCompany: false, state: state, sections: sections))
                XCTAssertFalse(HomeDiscoverFooterPolicy.shows(isCompany: true, state: state, sections: sections))
            }
            for state in [HomeLoadState.loading, .offline, .error] {
                XCTAssertFalse(HomeDiscoverFooterPolicy.shows(isCompany: false, state: state, sections: sections))
            }
        }

        // No roster at all: Home draws its empty state, not the list.
        XCTAssertFalse(HomeDiscoverFooterPolicy.shows(isCompany: false, state: .ready,
                                                      sections: HomeRosterSections(rows: [])))
        // Rows hidden as upgraded predecessors leave nothing listed either.
        XCTAssertFalse(HomeDiscoverFooterPolicy.shows(isCompany: false, state: .ready,
                                                      sections: HomeRosterSections(rows: [rows[1]], hiding: [rows[1].roomID])))
    }

    func testAllRosterKindsReceiveTypingAndOnlyAssistantsWork() {
        let live = HomeRow.applyingLive(rows, typingByRoom: rosterTyping, memberCounts: [:])
        XCTAssertEqual(live.compactMap(\.typing).count, rows.count)
        XCTAssertEqual(live.filter(\.isWorking).map(\.id), ["!atum"])
    }

    func testRosterTimeUsesTheMessageEvenWhileTyping() {
        var rows = HomeRow.applyingLive(self.rows, typingByRoom: rosterTyping, memberCounts: [:])
        for index in rows.indices {
            rows[index].latestEventAt = Date(timeIntervalSince1970: 10)
            XCTAssertFalse(rows[index].showsRosterTime())
            rows[index].preview = .init(prefix: .none, value: .text("Hello"), sendState: .sent)
            XCTAssertTrue(rows[index].showsRosterTime())
        }
        rows[1].handle = "lan_test"
        XCTAssertFalse(rows[1].showsRosterTime(searching: true))
        rows[0].isWaitingForRoom = true
        rows[3].awaitsStart = true
        XCTAssertFalse(rows[0].showsRosterTime())
        XCTAssertFalse(rows[3].showsRosterTime())
        let founder = HomeRow(id: "!founder", kind: .person, name: "Founder",
                              latestEventAt: Date(timeIntervalSince1970: 10), isFounder: true)
        XCTAssertFalse(founder.showsRosterTime())
    }

    func testMemberCountsReachGroupsOnly() {
        let live = HomeRow.applyingLive(rows, memberCounts: ["!team": 4, "!lan": 2])
        XCTAssertEqual(live.first { $0.id == "!team" }?.memberCount, 4)
        XCTAssertNil(live.first { $0.id == "!lan" }?.memberCount)
    }

    /// A cold launch paints the cached list: the working state is never in it.
    func testTheWorkingStateIsNeverCached() {
        let live = HomeRow.applyingLive(rows, typingByRoom: rosterTyping, memberCounts: ["!team": 4])
        let restored = live.map { HomeRow(snapshot: $0.snapshotRow) }
        XCTAssertFalse(restored.contains(where: \.isWorking))
        XCTAssertTrue(restored.allSatisfy { $0.typing == nil })
        XCTAssertTrue(restored.allSatisfy { $0.memberCount == nil })
    }

    func testAuthoritativeHomeKeepsLiveSendStateAndLowPriority() {
        var failed = rows[1]
        failed.preview = .init(prefix: .currentUser, value: .text("Hello"), sendState: .cannotBeSent)
        failed.isLowPriority = true
        let live = ChatListSnapshot.restoringPreviews(in: [failed]) {
            XCTFail("A live message preview does not need the disk snapshot")
            return []
        }
        XCTAssertEqual(live, [failed])
        let restored = HomeRow(snapshot: failed.snapshotRow)
        XCTAssertEqual(restored.preview.sendState, .sent)
        XCTAssertFalse(restored.isLowPriority)
    }

    func testPreviewRestorationKeepsSendingRowsAndDoesNotAppendCachedAssistants() {
        var sending = rows[1]
        sending.preview = .init(prefix: .currentUser, value: .text("Sending"), sendState: .sending)
        let live = ChatListSnapshot.restoringPreviews(in: [sending]) {
            XCTFail("A sending preview does not need the disk snapshot")
            return []
        }
        XCTAssertEqual(live, [sending])

        var cached = rows[0].snapshotRow
        cached.preview = .init(prefix: .none, value: .text("Previous answer"), sendState: .sent)
        let cachedAssistant = HomeRow(id: "!other", kind: .assistant, name: "Other").snapshotRow
        var unresolved = rows[0]
        unresolved.previewState = .unresolved
        let restored = ChatListSnapshot.restoringPreviews(in: [sending, unresolved]) { [cached, cachedAssistant] }
        XCTAssertEqual(restored.map(\.id), [sending.id, unresolved.id])
        XCTAssertEqual(restored.first, sending)
        XCTAssertEqual(restored.last?.preview, cached.preview)
        XCTAssertEqual(restored.last?.previewState, .resolved)
    }

    func testSuppressedNoticeBorrowsItsPreviewAndTime() {
        var notice = rows[3]
        notice.latestWasDeliveryNotice = true
        notice.isLowPriority = true
        var cached = notice.snapshotRow
        cached.preview = .init(prefix: .sender("Bot"), value: .text("Previous answer"), sendState: .sent)
        cached.latestEventAt = Date(timeIntervalSince1970: 10)
        cached.name = "Old name"
        var expected = notice
        expected.preview = cached.preview
        expected.latestEventAt = cached.latestEventAt
        XCTAssertEqual(ChatListSnapshot.restoringPreviews(in: [notice], cachedRows: { [cached] }), [expected])
    }

    func testTheWorkingAtomClearsWhenTypingStops() {
        let working = HomeRow.applyingLive(rows, typingByRoom: rosterTyping, memberCounts: [:])
        let idle = HomeRow.applyingLive(working, memberCounts: ["!team": 3])
        XCTAssertFalse(idle.contains(where: \.isWorking))
    }

    /// HC-4: a starter fills the composer and asks for the keyboard; it never sends.
    func testAStarterFillsTheDraftWithoutSending() {
        let store = LiveConversationStore(info: ConversationRoomInfo(
            roomID: "!atum:atum.test", title: "Atum",
            context: RoomContext(kind: .assistant, ownUserID: "@me:atum.test"),
            knownNames: [:], catalogBotUserIDs: [], languageCode: "en",
            roomIsEncrypted: false
        ))
        let before = store.composerFocusRequest
        store.pickStarter("Help me plan a trip to ")
        XCTAssertEqual(store.draft, "Help me plan a trip to ")
        XCTAssertEqual(store.composerFocusRequest, before &+ 1)
        XCTAssertTrue(store.snapshot.rows.isEmpty)
    }
    /// A room opened before `/agents` is classified as a person. Receiving
    /// the directory must request a fresh mapper, even with no new event.
    func testLateAgentIdentityRefreshesAnOpenChatAndItsCachedWorkingLine() async throws {
        let owner = "@me:atum.test", agent = "@luna:atum.test"
        let cold = RoomContext(kind: .person, ownUserID: owner, knownAgentUserIDs: [])
        let ready = RoomContext(kind: .assistant, ownUserID: owner, agentUserIDs: [agent],
                                knownAgentUserIDs: [agent])
        func info(_ context: RoomContext) -> ConversationRoomInfo {
            ConversationRoomInfo(roomID: "!luna:atum.test", title: "Luna", context: context,
                                 knownNames: [agent: "Luna"], catalogBotUserIDs: [], languageCode: "vi", roomIsEncrypted: false)
        }
        let raw = #"{"type":"m.room.message","content":{"msgtype":"m.notice","body":"Đang chạy tác vụ…","io.atum.progress":{"phase":"working"}}}"#
        func cachedSource(_ context: RoomContext) -> ScriptedTimelineSource {
            let marker = context.transientAgentUserIDs.contains(agent) ? AtumTurnMarkers.parse(json: raw).progress : nil
            let item = ChatItem(id: "same-cached-event", kind: .notice, sender: agent,
                                body: "Đang chạy tác vụ…", progress: marker)
            return ScriptedTimelineSource(script: ScriptedScript(name: "identity-race", title: "Luna",
                context: context, initial: [item], startsAfterOlderPages: false,
                steps: [ScriptedStep(at: 0.1, .typing([agent]))], names: [agent: "Luna"]))
        }
        let store = LiveConversationStore(info: info(cold), draft: "Keep my draft")
        defer { store.close() }
        await store.attach(source: cachedSource(cold))
        for _ in 0..<100 where store.snapshot.rows.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.snapshot.rows.first?.item.kind, .notice)
        for _ in 0..<200 where store.snapshot.rows.last?.id != Projection.typingRowID {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.snapshot.rows.last?.typingParticipants.map(\.name), ["Luna"])
        XCTAssertEqual(store.snapshot.rows.last?.showsTypingDots, true)
        XCTAssertTrue(store.updateRoomInfo(info(ready)), "the app must reattach/remap on directory arrival")
        XCTAssertEqual(store.kind, .assistant)
        XCTAssertEqual(store.agentUserIDs, [agent])
        XCTAssertEqual(store.draft, "Keep my draft")
        // Same production sequence as refreshConversationIdentity: keep the
        // store, reopen its source, and remap the SDK cache with the new facts.
        await store.attach(source: cachedSource(ready))
        let footerIsPublished = { store.snapshot.rows.last?.id == Projection.typingRowID }
        for _ in 0..<200 where !footerIsPublished() {
            try await Task.sleep(for: .milliseconds(10))
        }
        let displayedContent = store.snapshot.rows.filter {
            $0.item.kind.isEventContent || $0.id == Projection.typingRowID
        }
        XCTAssertEqual(displayedContent.map(\.id), [Projection.typingRowID])
        XCTAssertEqual(store.snapshot.rows.last?.item.body, "Đang chạy tác vụ…")
        XCTAssertEqual(store.snapshot.rows.last?.showsTypingDots, true,
                       "assistant typing draws the dots bubble above its working line")
        XCTAssertFalse(store.updateRoomInfo(info(ready)), "unchanged room publications must not reopen the timeline")
        XCTAssertEqual(store.draft, "Keep my draft")
    }

}

@MainActor
final class ConversationStopStateTests: XCTestCase {
    private let owner = "@me:atum.test"
    private let agent = "@agent:atum.test"
    private let room = "!assistant:atum.test"

    func testReopeningKeepsTheExactPendingAndStoppedAttemptInItsRoomAndAccount() async throws {
        let model = LiveAppModel()
        let controller = model.turnStopController(roomID: room, ownUserID: owner)
        let original = makeStore(controller)
        defer { original.close() }
        await open(original, with: workingTurn("$question"))
        try await waitUntil { original.snapshot.rows.contains { $0.item.eventID == "$question" } }
        XCTAssertEqual(controller.stop.selection, .turn(eventID: "$question"))

        let (receipts, reply) = AsyncStream<AssistantTurnStopResult>.makeStream()
        defer { reply.finish() }
        var sent = [AssistantTurnStopIntent]()
        let send: @MainActor (AssistantTurnStopIntent) async -> AssistantTurnStopResult = { intent in
            sent.append(intent)
            for await receipt in receipts { return receipt }
            return .failed
        }
        let pending = try XCTUnwrap(original.turnStop.tap(newRequestID: "original", send: send))
        try await waitUntil { sent.count == 1 }
        original.close()

        let reopened = makeStore(model.turnStopController(roomID: room, ownUserID: owner))
        defer { reopened.close() }
        await open(reopened, with: [])
        try await waitUntil { reopened.snapshot.generation > 0 }
        XCTAssertFalse(reopened.canPresentTurnStop)
        XCTAssertEqual(reopened.turnStop.stop.phase, .stopping)
        let unreadable = ChatItem(id: "$question", kind: .placeholder(.undecryptable),
                                  sender: owner, isOwn: true, eventOrTransactionId: .event("$question"))
        await open(reopened, with: [unreadable])
        try await waitUntil { reopened.snapshot.rows.contains { $0.item.kind == .placeholder(.undecryptable) } }
        XCTAssertEqual(reopened.turnStop.stop.control, .hidden)
        await open(reopened, with: workingTurn("$question"))
        try await waitUntil {
            reopened.snapshot.rows.contains { $0.item.eventID == "$question" && $0.item.kind == .message }
        }
        XCTAssertTrue(reopened.canPresentTurnStop)
        XCTAssertNil(reopened.turnStop.tap(newRequestID: "duplicate", send: send))

        reply.yield(.stopped)
        await pending.value
        XCTAssertEqual(reopened.turnStop.stop.phase, .stopped)
        reopened.close()

        let settled = makeStore(model.turnStopController(roomID: room, ownUserID: owner))
        defer { settled.close() }
        await open(settled, with: workingTurn("$question"))
        try await waitUntil { settled.snapshot.rows.contains { $0.item.eventID == "$question" } }
        XCTAssertNil(settled.turnStop.tap(newRequestID: "duplicate", send: send))
        XCTAssertEqual(sent, [AssistantTurnStopIntent(eventID: "$question", requestID: "original")])

        XCTAssertFalse(model.turnStopController(roomID: "!other:atum.test", ownUserID: owner) === controller)
        XCTAssertFalse(model.turnStopController(roomID: room, ownUserID: "@other:atum.test") === controller)
        await open(settled, with: workingTurn("$newer"))
        try await waitUntil { settled.snapshot.rows.contains { $0.item.eventID == "$newer" } }
        XCTAssertEqual(settled.turnStop.stop.selection, .turn(eventID: "$newer"))
        XCTAssertTrue(settled.turnStop.stop.offersStop)
        XCTAssertNil(settled.turnStop.stop.requestID)
    }

    func testPublishedNewerReplyRejectsAnOlderScheduledReceiptWithoutAView() async throws {
        try await assertNewerReplySuppressesScheduledReceipt(finished: false)
    }

    func testPublishedFinishedReplyRejectsAnOlderScheduledReceiptWithoutAView() async throws {
        try await assertNewerReplySuppressesScheduledReceipt(finished: true)
    }

    private func assertNewerReplySuppressesScheduledReceipt(finished: Bool) async throws {
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "run"))
        let controller = AssistantTurnStopController()
        let store = makeStore(controller)
        defer { store.close() }
        var progress = ChatProgress(phase: .working)
        progress.isScheduled = true
        progress.schedule = execution
        let now = Date()
        let marker = ChatItem(id: "$schedule", kind: .notice, sender: agent,
                              timestamp: now, eventOrTransactionId: .event("$schedule"),
                              progress: progress)
        let oldReply = ChatItem(id: "$previous", kind: .message, sender: agent,
                                timestamp: now.addingTimeInterval(-10), eventOrTransactionId: .event("$previous"))
        await open(store, with: [oldReply, marker])
        try await waitUntil { store.snapshot.rows.last?.item.progress?.schedule == execution }
        XCTAssertEqual(controller.stop.selection, .schedule(execution))

        let (receipts, reply) = AsyncStream<AssistantTurnStopResult>.makeStream()
        defer { reply.finish() }
        var announcements = [AssistantTurnStopController.Announcement]()
        store.setTurnStopAnnouncement { announcements.append($0) }
        let pending = try XCTUnwrap(controller.tap(newRequestID: "scheduled", send: { _ in
            for await receipt in receipts { return receipt }
            return .failed
        }))
        let nextItems: [ChatItem]
        let latestID: String
        let selection: AssistantTurnStopIntent.Target?
        if finished {
            let answer = ChatItem(id: "$finished", kind: .message, sender: agent,
                                  timestamp: now.addingTimeInterval(2), eventOrTransactionId: .event("$finished"),
                                  body: "Answer", replyTo: "$newer")
            nextItems = [oldReply, question("$newer"), answer]
            latestID = "$finished"
            selection = nil
        } else {
            nextItems = [oldReply] + workingTurn("$newer")
            latestID = "$newer"
            selection = .turn(eventID: "$newer")
        }
        await open(store, with: nextItems)
        try await waitUntil { store.snapshot.rows.contains { $0.item.eventID == latestID } }
        XCTAssertEqual(controller.stop.selection, selection)
        reply.yield(.stopped)
        await pending.value
        XCTAssertEqual(announcements, [.stopping])
        XCTAssertNil(controller.stop.notice)
        XCTAssertEqual(controller.stop.selection, selection)
    }

    private func makeStore(_ controller: AssistantTurnStopController) -> LiveConversationStore {
        LiveConversationStore(info: ConversationRoomInfo(
            roomID: room, title: "Atum",
            context: RoomContext(kind: .assistant, ownUserID: owner, agentUserIDs: [agent]),
            knownNames: [:], catalogBotUserIDs: [], languageCode: "en"
        ), turnStop: controller)
    }

    private func open(_ store: LiveConversationStore, with items: [ChatItem]) async {
        let context = RoomContext(kind: .assistant, ownUserID: owner, agentUserIDs: [agent])
        let script = ScriptedScript(name: "stop", title: "Atum", context: context, initial: items)
        await store.attach(source: ScriptedTimelineSource(script: script))
    }

    private func workingTurn(_ eventID: String) -> [ChatItem] {
        [
            question(eventID),
            ChatItem(id: "$progress", kind: .notice, sender: agent,
                     replyTo: eventID, progress: ChatProgress(phase: .working)),
        ]
    }

    private func question(_ eventID: String) -> ChatItem {
        ChatItem(id: eventID, kind: .message, sender: owner, isOwn: true,
                 eventOrTransactionId: .event(eventID), body: "Question")
    }

    private func waitUntil(file: StaticString = #filePath, line: UInt = #line,
                           _ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(ready(), "timed out waiting for the test condition", file: file, line: line)
    }
}

/// Home search's People section (`docs/ports/home-search-people.md`).
final class HomePeopleSearchPolicyTests: XCTestCase {
    /// Home search's People (desktop roster global search): two characters
    /// before asking, and only people with no chat yet, each once.
    func testHomePeopleSearchAsksFromTwoCharactersAndListsOnlyNewPeople() {
        XCTAssertNil(HomePeopleSearchPolicy.term("@"))
        XCTAssertNil(HomePeopleSearchPolicy.term("  a "))
        XCTAssertEqual(HomePeopleSearchPolicy.term(" @s "), "@s")
        XCTAssertEqual(HomePeopleSearchPolicy.term("Đỗ"), "Đỗ")
        let found = [
            HomeGroupCandidate(id: "@new:atum.test", name: "New", kind: .person, handle: "new"),
            HomeGroupCandidate(id: "@lan:atum.test", name: "Lan", kind: .person),
            HomeGroupCandidate(id: "@bot:atum.test", name: "Bot", kind: .assistant),
            HomeGroupCandidate(id: "@new:atum.test", name: "New", kind: .person),
        ]
        XCTAssertEqual(HomePeopleSearchPolicy.shown(found) { $0 == "@lan:atum.test" }.map(\.id),
                       ["@new:atum.test"])
    }
}

/// The verified-handle bindings on Home, Start chat, the pickers and chat info
/// (desktop `person-handle-line.tsx`, `person-name.ts`, `roster-model.ts`).
@MainActor
final class PersonHandleBindingTests: XCTestCase {
    private let handles = ["@lan:atum.test": "lannguyen", "@self:atum.test": "self_named"]

    func testALineIsTheAtHandleUnlessItRepeatsTheName() {
        XCTAssertEqual(PersonHandleText.line("lannguyen", name: "Lan"), "@lannguyen")
        XCTAssertNil(PersonHandleText.line("lannguyen", name: " @lannguyen "))
        XCTAssertNil(PersonHandleText.line(nil, name: "Lan"))
        // Only a handle the directory could issue is ever shown.
        XCTAssertNil(PersonHandleText.line("Lan.Nguyen", name: "Lan"))
        XCTAssertNil(PersonHandleText.line("@lannguyen", name: "Lan"))
    }

    /// Desktop `chatRowHandle`: the second line until anyone writes, and always while searching.
    func testAChatRowShowsTheHandleOnlyWhileEmptyOrSearching() {
        XCTAssertEqual(PersonHandleText.chatRow("lannguyen", name: "Lan", hasMessages: false, searching: false),
                       "@lannguyen")
        XCTAssertNil(PersonHandleText.chatRow("lannguyen", name: "Lan", hasMessages: true, searching: false))
        XCTAssertEqual(PersonHandleText.chatRow("lannguyen", name: "Lan", hasMessages: true, searching: true),
                       "@lannguyen")
    }

    /// Desktop `matrixPersonLabel`: someone with no name is called by their handle.
    func testAMemberWithoutANameIsCalledByTheirHandle() {
        let unnamed = "Someone"
        XCTAssertEqual(PersonHandleText.member(name: "Lan", handle: "lannguyen", unnamed: unnamed).line, "@lannguyen")
        let nameless = PersonHandleText.member(name: unnamed, handle: "lannguyen", unnamed: unnamed)
        XCTAssertEqual(nameless.name, "@lannguyen")
        XCTAssertNil(nameless.line)
        let noHandle = PersonHandleText.member(name: unnamed, handle: nil, unnamed: unnamed)
        XCTAssertEqual(noHandle.name, unnamed)
        XCTAssertNil(noHandle.line)
    }

    /// Desktop `filterMatrixRoster`: a chat is found by its verified handle, a leading @ ignored.
    func testSearchMatchesAVerifiedHandle() {
        XCTAssertTrue(PersonHandleText.matches("lannguyen", needle: "nguyen"))
        XCTAssertTrue(PersonHandleText.matches("lannguyen", needle: "@lann"))
        XCTAssertFalse(PersonHandleText.matches("lannguyen", needle: "@"))
        XCTAssertFalse(PersonHandleText.matches(nil, needle: "lan"))
    }

    /// Only a real person's one-to-one row takes its partner's handle; never a
    /// group, an assistant or the Founder, and never anything cached.
    func testOnlyOneToOnePersonRowsTakeTheirPartnersHandle() {
        let rows = [
            HomeRow(id: "!lan", kind: .person, name: "Lan"),
            HomeRow(id: "!founder", kind: .person, name: "Founder", isFounder: true),
            HomeRow(id: "!team", kind: .group, name: "Team"),
            HomeRow(id: "!atum", kind: .atum, name: "Atum"),
        ]
        let partners = ["!lan": "@lan:atum.test", "!founder": "@self:atum.test",
                        "!team": "@lan:atum.test", "!atum": "@lan:atum.test"]
        let live = HomeRow.applyingLive(rows, memberCounts: [:], partners: partners,
                                        handle: { self.handles[$0] })
        XCTAssertEqual(live.first { $0.id == "!lan" }?.handle, "lannguyen")
        XCTAssertEqual(live.first { $0.id == "!lan" }?.partnerUserID, "@lan:atum.test")
        XCTAssertEqual(live.filter { $0.handle != nil }.map(\.id), ["!lan"])
        let restored = live.map { HomeRow(snapshot: $0.snapshotRow) }
        XCTAssertTrue(restored.allSatisfy { $0.handle == nil && $0.partnerUserID == nil })
    }

    // MARK: S3: one pass over the rows, and rows SwiftUI can skip

    /// The roster's three blocks hold what the three separate filters held,
    /// in the same order, without the rooms an upgrade replaced.
    func testRosterSectionsMatchTheSeparateFilters() {
        let rows = [
            HomeRow(id: "!atum", kind: .atum, name: "Atum"),
            HomeRow(id: "!old", kind: .person, name: "Old"),
            HomeRow(id: "!invite", kind: .invitation, name: "Invite"),
            HomeRow(id: "!team", kind: .group, name: "Team"),
            HomeRow(id: "!agent", kind: .assistant, name: "Agent"),
            HomeRow(id: "!moon", kind: .app, name: "Moon"),
        ]
        for hidden: Set<String> in [[], ["!old"], ["!old", "!agent", "!invite"]] {
            let listed = HomeRosterSections.listed(rows, hiding: hidden)
            let sections = HomeRosterSections(rows: rows, hiding: hidden)
            XCTAssertEqual(sections.ids, listed.map(\.id))
            XCTAssertEqual(sections.assistants, listed.filter { $0.kind.isAssistant })
            XCTAssertEqual(sections.chats, listed.filter { !$0.kind.isAssistant && !$0.isInvitation })
            XCTAssertEqual(sections.requests, listed.filter { !$0.kind.isAssistant && $0.isInvitation })
            XCTAssertEqual(sections.assistants.count + sections.chats.count + sections.requests.count,
                           listed.count)
        }
        XCTAssertEqual(HomeRosterSections(rows: rows, hiding: ["!old"]).ids,
                       ["!atum", "!invite", "!team", "!agent", "!moon"])
    }

    private func rowView(_ row: HomeRow, design: LiveDesign, now: Date, joining: Bool = false,
                         searching: Bool = false, loads: Bool = true) -> HomeRowView {
        HomeRowView(design: design, row: row, now: now,
                    loadMatrixThumbnail: loads ? { _, _ in nil } : nil,
                    isJoining: joining, isSearching: searching)
    }

    /// Equal rows are skipped by `.equatable()`, so `==` must hold only while
    /// nothing the row draws has changed.
    func testRowViewIsEqualWhileWhatItDrawsIsUnchanged() throws {
        let design = try LiveDesign()
        let minute = Date(timeIntervalSinceReferenceDate: 60 * 13_000_000)
        let row = HomeRow(id: "!lan", kind: .person, name: "Lan",
                          preview: RowPreview.Display(prefix: .none, value: .text("Hi"), sendState: .sent),
                          latestEventAt: minute.addingTimeInterval(-3_600))
        let base = rowView(row, design: design, now: minute)

        // A new loader closure, an equal row value and a later second of the
        // same minute are the same row.
        XCTAssertEqual(base, rowView(row, design: design, now: minute))
        let copy = row
        XCTAssertEqual(base, rowView(copy, design: design, now: minute))
        XCTAssertEqual(base, rowView(row, design: design, now: minute.addingTimeInterval(59.9)))
    }

    func testRowViewDiffersWhenAnInputItDrawsChanges() throws {
        let design = try LiveDesign()
        let minute = Date(timeIntervalSinceReferenceDate: 60 * 13_000_000)
        let row = HomeRow(id: "!lan", kind: .person, name: "Lan",
                          preview: RowPreview.Display(prefix: .none, value: .text("Hi"), sendState: .sent),
                          latestEventAt: minute.addingTimeInterval(-3_600))
        let base = rowView(row, design: design, now: minute)

        XCTAssertNotEqual(base, rowView(row, design: design, now: minute.addingTimeInterval(60)), "next minute")
        XCTAssertNotEqual(base, rowView(row, design: design, now: minute.addingTimeInterval(-0.5)), "minute before")
        XCTAssertNotEqual(base, rowView(row, design: design, now: minute, joining: true))
        XCTAssertNotEqual(base, rowView(row, design: design, now: minute, searching: true))
        XCTAssertNotEqual(base, rowView(row, design: design, now: minute, loads: false))
        XCTAssertNotEqual(base, rowView(row, design: try LiveDesign(), now: minute), "another design")

        let typer = TypingParticipant(id: "@lan:atum.test", name: "Lan")
        let changes: [(String, (inout HomeRow) -> Void)] = [
            ("preview", { $0.preview = RowPreview.Display(prefix: .none, value: .text("Hello"), sendState: .sent) }),
            ("send state", { $0.preview.sendState = .sending }),
            ("unread", { $0.badgeInput = Badge.Input(notifications: 2, hasUnreadActivity: true) }),
            ("mention", { $0.badgeInput = Badge.Input(highlights: 1, notifications: 1, hasUnreadActivity: true) }),
            ("marked unread", { $0.badgeInput.isMarkedUnread = true }),
            ("time", { $0.latestEventAt = minute }),
            ("muted", { $0.isMuted = true }),
            ("pinned", { $0.isPinned = true }),
            ("typing", { $0.typing = RosterTypingState(kind: .person, participants: [typer]) }),
            ("handle", { $0.handle = "lannguyen" }),
            ("photo", { $0.matrixAvatarURL = "mxc://atum.test/lan" }),
            ("waiting", { $0.isWaitingForRoom = true }),
            ("seal", { $0.verification = .official }),
        ]
        for (name, change) in changes {
            var changed = row
            change(&changed)
            XCTAssertNotEqual(changed, row, name)
            XCTAssertNotEqual(base, rowView(changed, design: design, now: minute), name)
        }
        XCTAssertNotEqual(base, rowView(HomeRow(id: "!lan", kind: .person, name: "Lan Nguyen",
                                                 preview: row.preview, latestEventAt: row.latestEventAt),
                                        design: design, now: minute), "name")
        XCTAssertNotEqual(base, rowView(HomeRow(id: "!lan", kind: .group, name: "Lan",
                                                 preview: row.preview, latestEventAt: row.latestEventAt),
                                        design: design, now: minute), "kind")
    }

    func testRowClockCountsWholeMinutes() {
        XCTAssertEqual(HomeRowView.clockMinute(Date(timeIntervalSinceReferenceDate: 120)), 2)
        XCTAssertEqual(HomeRowView.clockMinute(Date(timeIntervalSinceReferenceDate: 179.99)), 2)
        XCTAssertEqual(HomeRowView.clockMinute(Date(timeIntervalSinceReferenceDate: 180)), 3)
        XCTAssertEqual(HomeRowView.clockMinute(Date(timeIntervalSinceReferenceDate: -0.5)), -1)
    }
}
