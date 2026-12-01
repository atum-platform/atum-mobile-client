import Foundation
import XCTest
@testable import AtumNativeAPI

// The board view model with a fake client: reading the board, the open card's
// history, and the two edits (status, Assign to me) with their conflict,
// offline replay and refusal paths; and (review round 2) refusal purges,
// answers that finish out of order, paging consistency and conflict feedback.

// The store is macOS 14+ (Observation); the package's tests build for macOS 13.
@available(macOS 14.0, *)
@MainActor final class CompanyBoardStoreTests: XCTestCase {
    private typealias Fixture = BoardFixture
    private let member = CompanyBoardViewer(memberRef: BoardFixture.me, manages: false)
    private let admin = CompanyBoardViewer(memberRef: BoardFixture.me, manages: true)

    private func store(_ api: FakeBoardAPI) -> CompanyBoardStore {
        var serial = 0
        return CompanyBoardStore(companyID: Fixture.company, api: api, makeRequestID: {
            serial += 1
            return String(format: "00000000-0000-4000-8000-%012d", serial)
        })
    }

    func testTheBoardLoadsEveryPage() async throws {
        let api = FakeBoardAPI()
        var second = Fixture.Card()
        second.id = Fixture.cardB
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()], next: "next_1"),
                     "next_1": try Fixture.decodePage([second])]
        let board = store(api)
        await board.load(ownerMemberRef: Fixture.me)
        XCTAssertEqual(board.phase, .loaded)
        XCTAssertEqual(board.cards.map(\.id), [Fixture.cardA, Fixture.cardB])
        XCTAssertEqual(board.boardID, Fixture.board)
        XCTAssertEqual(api.listCalls.map(\.owner), [Fixture.me, Fixture.me], "Mine is the server's owner filter")
    }

    func testAFirstFailureShowsTheBoardUnavailableAndALaterOneMarksItStale() async throws {
        let api = FakeBoardAPI()
        api.failure = .offline
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.phase, .failed(.offline))

        api.failure = nil
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.phase, .loaded)
        api.failure = .unavailable
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.phase, .loaded, "cards on screen stay")
        XCTAssertTrue(board.isStale)
        XCTAssertEqual(board.cards.count, 1)
    }

    func testTheListsProfileIsUsedForCommandsAndAOneBoardHasNoHistory() async throws {
        let api = FakeBoardAPI()
        api.answerProfile = .v1
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.profile, .v1)
        await board.loadActivity(Fixture.cardA)
        XCTAssertEqual(board.activity[Fixture.cardA], .unsupported)
        XCTAssertTrue(api.activityCalls.isEmpty)
        api.outcome = .applied(try Fixture.decodeCard())
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(api.commands.first?.profile, .v1)
    }

    func testMovingSendsTheRevisionAndAdoptsTheAnswer() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        var after = Fixture.Card()
        after.status = "blocked"
        after.revision = 4
        api.outcome = .applied(try Fixture.decodeCard(after))
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        let sent = try XCTUnwrap(api.commands.first?.command)
        XCTAssertEqual(sent.change, .status(.blocked))
        XCTAssertEqual(sent.expectedRevision, 3)
        XCTAssertEqual(board.card(Fixture.cardA)?.status, .blocked)
        XCTAssertNil(board.notice)
        XCTAssertNil(board.busyCardID)
    }

    func testAStatusThePolicyDoesNotOfferIsNeverSent() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        await board.move(Fixture.cardA, to: .done, viewer: member)
        await board.move(Fixture.cardA, to: .suggested, viewer: admin)
        await board.move(Fixture.cardA, to: .toDo, viewer: admin)
        XCTAssertTrue(api.commands.isEmpty)
    }

    func testAcceptingASuggestedCard() async throws {
        var suggested = Fixture.Card()
        suggested.status = "suggested"
        suggested.origin = "cos"
        suggested.canAccept = true
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([suggested])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        var accepted = suggested
        accepted.status = "to_do"
        accepted.revision = 4
        api.outcome = .applied(try Fixture.decodeCard(accepted))
        await board.move(Fixture.cardA, to: .toDo, viewer: member)
        XCTAssertEqual(api.commands.first?.command.change, .accept(.toDo))
        XCTAssertEqual(board.card(Fixture.cardA)?.status, .toDo)
    }

    func testAConflictShowsTheCardAsItNowStands() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        var current = Fixture.Card()
        current.revision = 9
        current.title = "Renamed elsewhere"
        api.outcome = .conflict(current: try Fixture.decodeCard(current))
        await board.move(Fixture.cardA, to: .inProgress, viewer: member)
        XCTAssertEqual(board.card(Fixture.cardA)?.revision, 9)
        XCTAssertEqual(board.notice, .changed)
        XCTAssertEqual(board.noticeCardID, Fixture.cardA)
    }

    func testAConflictWithoutTheCardReadsItAgain() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        var current = Fixture.Card()
        current.revision = 11
        api.cards[Fixture.cardA] = try Fixture.decodeCard(current)
        api.outcome = .conflict(current: nil)
        await board.move(Fixture.cardA, to: .inProgress, viewer: member)
        XCTAssertEqual(api.cardCalls, [Fixture.cardA])
        XCTAssertEqual(board.card(Fixture.cardA)?.revision, 11)
        XCTAssertEqual(board.notice, .changed)
    }

    func testALostAnswerReplaysTheSameRequest() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.commandFailure = .offline
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(board.notice, .offline)
        api.commandFailure = nil
        var after = Fixture.Card()
        after.status = "blocked"
        after.revision = 4
        api.outcome = .applied(try Fixture.decodeCard(after))
        await board.retryPending()
        XCTAssertEqual(api.commands.count, 2)
        XCTAssertEqual(api.commands[0].command, api.commands[1].command, "same request id, same revision")
        XCTAssertNil(board.notice)
        XCTAssertEqual(board.card(Fixture.cardA)?.status, .blocked)
        await board.retryPending()
        XCTAssertEqual(api.commands.count, 2, "nothing left to replay")
    }

    func testAGoneCardLeavesTheBoardAndARefusalIsShown() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.commandFailure = .denied
        api.cards[Fixture.cardA] = try Fixture.decodeCard()
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(board.notice, .failed(.denied))
        XCTAssertEqual(api.cardCalls, [Fixture.cardA], "a refused edit reads whether the card is still visible")
        XCTAssertNotNil(board.card(Fixture.cardA), "still readable: only the edit was refused")
        api.commandFailure = .missing
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(board.notice, .failed(.missing))
        XCTAssertNil(board.card(Fixture.cardA))
    }

    func testAssignToMeSendsTheWholeOwnership() async throws {
        var card = Fixture.Card()
        card.participants = [Fixture.third]
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([card])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        var mine = card
        mine.owners = [Fixture.me]
        mine.primary = Fixture.me
        mine.revision = 4
        api.outcome = .applied(try Fixture.decodeCard(mine))
        await board.assignToMe(Fixture.cardA, viewer: member)
        XCTAssertEqual(api.commands.first?.command.change,
                       .owners(owners: [Fixture.me], primaryOwner: Fixture.me, participants: [Fixture.third]))
        XCTAssertEqual(board.card(Fixture.cardA)?.owners, [Fixture.me])
        await board.assignToMe(Fixture.cardA, viewer: member)
        XCTAssertEqual(api.commands.count, 1, "already an owner: nothing to send")
    }

    func testALinkedCardOutsideTheListIsReadAndKept() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        var linked = Fixture.Card()
        linked.id = Fixture.cardC
        api.cards[Fixture.cardC] = try Fixture.decodeCard(linked)
        let board = store(api)
        await board.load(ownerMemberRef: Fixture.me)
        board.focusedCardID = Fixture.cardC
        let found = await board.refreshCard(Fixture.cardC)
        XCTAssertEqual(found, .found)
        XCTAssertEqual(board.card(Fixture.cardC)?.id, Fixture.cardC)
        XCTAssertFalse(board.cards.contains(where: { $0.id == Fixture.cardC }))

        api.cardFailure = .offline
        let timedOut = await board.refreshCard(Fixture.cardC)
        XCTAssertEqual(timedOut, .unreachable, "a read that did not finish is not a refusal: the link stays")
        XCTAssertNotNil(board.card(Fixture.cardC))

        api.cardFailure = .missing
        let gone = await board.refreshCard(Fixture.cardC)
        XCTAssertEqual(gone, .refused)
        XCTAssertNil(board.card(Fixture.cardC))
        XCTAssertTrue(board.refused.contains(Fixture.cardC))
    }

    func testHistoryIsNewestFirstAndAFailedReadIsSaid() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        api.activity = try NativeAPI.decode(CompanyBoardActivityPage.self, from: Data(Fixture.activityJSON().utf8))
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        await board.loadActivity(Fixture.cardA)
        guard case let .loaded(events, more) = board.activity[Fixture.cardA] else { return XCTFail("loaded") }
        XCTAssertEqual(events.count, 1)
        XCTAssertFalse(more)
        api.activityFailure = .unavailable
        await board.loadActivity(Fixture.cardB)
        XCTAssertEqual(board.activity[Fixture.cardB], .failed)
    }

    // MARK: Review round 2 — P1-1 refusals

    func testABoardRefusalClearsTheBoardTheOpenCardItsHistoryAndAQueuedEdit() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        var linked = Fixture.Card()
        linked.id = Fixture.cardC
        api.cards[Fixture.cardC] = try Fixture.decodeCard(linked)
        api.activity = try Fixture.decodeActivity()
        let board = store(api)
        await board.load(ownerMemberRef: Fixture.me)
        board.focusedCardID = Fixture.cardC
        await board.refreshCard(Fixture.cardC)
        await board.loadActivity(Fixture.cardA)
        api.commandFailure = .offline
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(board.notice, .offline)

        api.failure = .denied
        await board.load(ownerMemberRef: Fixture.me)
        XCTAssertEqual(board.phase, .failed(.denied))
        XCTAssertTrue(board.cards.isEmpty)
        XCTAssertNil(board.card(Fixture.cardC), "a linked card is not kept for offline reading")
        XCTAssertTrue(board.activity.isEmpty)
        XCTAssertFalse(board.isStale)
        XCTAssertNil(board.notice)
        XCTAssertEqual(board.refused, [Fixture.cardA, Fixture.cardC], "an open card closes")
        api.commandFailure = nil
        await board.retryPending()
        XCTAssertEqual(api.commands.count, 1, "the queued edit is dropped, not replayed")

        api.failure = .missing
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.phase, .failed(.missing), "a 404 board is a refusal too")
    }

    func testARefusedCardOrHistoryReadEvictsThatCard() async throws {
        let api = FakeBoardAPI()
        var second = Fixture.Card()
        second.id = Fixture.cardB
        api.pages = [nil: try Fixture.decodePage([Fixture.Card(), second])]
        api.activity = try Fixture.decodeActivity()
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        await board.loadActivity(Fixture.cardA)
        api.activityFailure = .denied
        await board.loadActivity(Fixture.cardA)
        XCTAssertNil(board.card(Fixture.cardA), "previously loaded history does not survive a refusal")
        XCTAssertNil(board.activity[Fixture.cardA])
        XCTAssertTrue(board.refused.contains(Fixture.cardA))

        api.cardFailure = .denied
        let read = await board.refreshCard(Fixture.cardB)
        XCTAssertEqual(read, .refused)
        XCTAssertNil(board.card(Fixture.cardB))

        api.cardFailure = nil
        var foreign = second
        foreign.boardID = Fixture.channel
        api.cards[Fixture.cardB] = try Fixture.decodeCard(foreign)
        let other = await board.refreshCard(Fixture.cardB)
        XCTAssertEqual(other, .refused, "a card on another board is not this board's")

        api.cards[Fixture.cardB] = try Fixture.decodeCard(second)
        let back = await board.refreshCard(Fixture.cardB)
        XCTAssertEqual(back, .found, "a read asked after the removal may show it again")
        XCTAssertFalse(board.refused.contains(Fixture.cardB))
    }

    func testTheOpenLinkedCardIsReadAgainWithEachBoardReadAndOthersAreDropped() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        var linked = Fixture.Card()
        linked.id = Fixture.cardC
        api.cards[Fixture.cardC] = try Fixture.decodeCard(linked)
        var another = Fixture.Card()
        another.id = Fixture.cardB
        api.cards[Fixture.cardB] = try Fixture.decodeCard(another)
        let board = store(api)
        await board.load(ownerMemberRef: Fixture.me)
        await board.refreshCard(Fixture.cardB)
        board.focusedCardID = Fixture.cardC
        XCTAssertNil(board.card(Fixture.cardB), "a card no longer open is not cached")
        await board.refreshCard(Fixture.cardC)

        api.cards[Fixture.cardC] = nil
        await board.load(ownerMemberRef: Fixture.me)
        XCTAssertEqual(api.cardCalls.last, Fixture.cardC, "revalidated under the new scope")
        XCTAssertNil(board.card(Fixture.cardC))
        XCTAssertTrue(board.refused.contains(Fixture.cardC))
    }

    func testARefusalFencesAReadStillInFlight() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        var linked = Fixture.Card()
        linked.id = Fixture.cardC
        api.cards[Fixture.cardC] = try Fixture.decodeCard(linked)
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.held = ["card"]
        let reading = Task { await board.refreshCard(Fixture.cardC) }
        await settle { api.cardCalls.count == 1 }
        api.failure = .denied
        await board.load(ownerMemberRef: nil)
        api.release("card")
        let read = await reading.value
        XCTAssertEqual(read, .refused)
        XCTAssertNil(board.card(Fixture.cardC), "an answer asked before the refusal cannot restore the card")
    }

    // MARK: P2-5 answers out of order

    func testAnOlderListAnswerDoesNotUndoANewerEdit() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.held = ["list"]
        let reading = Task { await board.load(ownerMemberRef: nil) }
        await settle { api.listCalls.count == 2 }
        var after = Fixture.Card()
        after.status = "blocked"
        after.revision = 4
        api.outcome = .applied(try Fixture.decodeCard(after))
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        api.release("list")
        await reading.value
        XCTAssertEqual(board.card(Fixture.cardA)?.revision, 4)
        XCTAssertEqual(board.card(Fixture.cardA)?.status, .blocked)
    }

    func testAnOlderCardAnswerDoesNotUndoANewerEdit() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        api.cards[Fixture.cardA] = try Fixture.decodeCard()
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.held = ["card"]
        let reading = Task { await board.refreshCard(Fixture.cardA) }
        await settle { api.cardCalls.count == 1 }
        var after = Fixture.Card()
        after.status = "in_progress"
        after.revision = 5
        api.outcome = .applied(try Fixture.decodeCard(after))
        await board.move(Fixture.cardA, to: .inProgress, viewer: member)
        api.release("card")
        _ = await reading.value
        XCTAssertEqual(board.card(Fixture.cardA)?.revision, 5)
    }

    func testAConfirmedRemovalWinsOverAnOlderRead() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.held = ["list"]
        let reading = Task { await board.load(ownerMemberRef: nil) }
        await settle { api.listCalls.count == 2 }
        api.commandFailure = .missing
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        api.release("list")
        await reading.value
        XCTAssertNil(board.card(Fixture.cardA), "the list was asked before the server confirmed the removal")
        XCTAssertEqual(board.phase, .loaded)
    }

    func testAnOlderHistoryAnswerDoesNotReplaceANewerOne() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        api.activity = try Fixture.decodeActivity(eventID: Self.eventOld)
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.held = ["activity"]
        let first = Task { await board.loadActivity(Fixture.cardA) }
        await settle { api.activityCalls.count == 1 }
        api.held = []
        api.activity = try Fixture.decodeActivity(eventID: Self.eventNew, at: "2026-12-01T10:00:00Z")
        await board.loadActivity(Fixture.cardA)
        api.release("activity")
        await first.value
        guard case let .loaded(events, _) = board.activity[Fixture.cardA] else { return XCTFail("loaded") }
        XCTAssertEqual(events.map(\.id), [Self.eventNew])
    }

    // MARK: P2-6 paging

    func testABoardThatChangesBetweenPagesIsReadAgainFromTheStart() async throws {
        let api = FakeBoardAPI()
        var second = Fixture.Card()
        second.id = Fixture.cardB
        api.pageSequence = [try Fixture.decodePage([Fixture.Card()], next: "n_1", revision: 9),
                            try Fixture.decodePage([second], revision: 10),
                            try Fixture.decodePage([Fixture.Card()], next: "n_1", revision: 10),
                            try Fixture.decodePage([second], revision: 10)]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(api.listCalls.map(\.cursor), [nil, "n_1", nil, "n_1"])
        XCTAssertEqual(board.cards.map(\.id), [Fixture.cardA, Fixture.cardB])
        XCTAssertEqual(board.phase, .loaded)
    }

    func testAMixedSnapshotIsNeverShown() async throws {
        let api = FakeBoardAPI()
        var second = Fixture.Card()
        second.id = Fixture.cardB
        let shifting = { (revision: Int) in
            [try Fixture.decodePage([Fixture.Card()], next: "n_1", revision: revision),
             try Fixture.decodePage([second], revision: revision + 1)]
        }
        api.pageSequence = try shifting(9) + shifting(11)
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.phase, .failed(.unavailable), "two drifting reads: nothing mixed is shown")
        XCTAssertTrue(board.cards.isEmpty)

        api.pageSequence = [try Fixture.decodePage([Fixture.Card()], next: "n_1"),
                            try Fixture.decodePage([Fixture.Card()]),
                            try Fixture.decodePage([Fixture.Card()], next: "n_1"),
                            try Fixture.decodePage([Fixture.Card()])]
        await board.load(ownerMemberRef: nil)
        XCTAssertTrue(board.cards.isEmpty, "a card on two pages is a board moving under the cursor")

        api.answerSequence = [.v1_1, .v1, .v1_1, .v1]
        api.pageSequence = [try Fixture.decodePage([Fixture.Card()], next: "n_1"), try Fixture.decodePage([second]),
                            try Fixture.decodePage([Fixture.Card()], next: "n_1"), try Fixture.decodePage([second])]
        await board.load(ownerMemberRef: nil)
        XCTAssertTrue(board.cards.isEmpty, "the profile may not change between pages")

        api.pageSequence = [try Fixture.decodePage([Fixture.Card()], next: "n_1"),
                            try Fixture.decodePage([second], next: "n_1")]
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.phase, .failed(.invalid), "a repeated cursor")
    }

    func testABoardPastThePageCapSaysSoAndContinues() async throws {
        let api = FakeBoardAPI()
        let total = CompanyBoardStore.maximumPages + 1
        for index in 0..<total {
            var card = Fixture.Card()
            card.id = String(format: "33333333-3333-4333-8333-%012d", 100 + index)
            api.pages[index == 0 ? nil : "p_\(index)"] =
                try Fixture.decodePage([card], next: index + 1 < total ? "p_\(index + 1)" : nil)
        }
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        XCTAssertEqual(board.cards.count, CompanyBoardStore.maximumPages)
        XCTAssertTrue(board.hasMore, "the rest is offered, not silently dropped")
        await board.loadMore()
        XCTAssertEqual(board.cards.count, total)
        XCTAssertFalse(board.hasMore)
        XCTAssertEqual(api.listCalls.last?.cursor, "p_\(total - 1)")
    }

    func testHistoryWithOlderEventsSaysSoAndReadsThem() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        api.activity = try Fixture.decodeActivity(eventID: Self.eventNew, at: "2026-12-01T10:00:00Z", next: "a_1")
        api.activityPages["a_1"] = try Fixture.decodeActivity(eventID: Self.eventOld)
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        await board.loadActivity(Fixture.cardA)
        XCTAssertEqual(board.activity[Fixture.cardA],
                       .loaded(try Fixture.decodeActivity(eventID: Self.eventNew, at: "2026-12-01T10:00:00Z").events,
                               more: true))
        await board.loadMoreActivity(Fixture.cardA)
        guard case let .loaded(events, more) = board.activity[Fixture.cardA] else { return XCTFail("loaded") }
        XCTAssertEqual(events.map(\.id), [Self.eventNew, Self.eventOld])
        XCTAssertFalse(more)
        XCTAssertEqual(api.activityCursors, [nil, "a_1"])
    }

    // MARK: P2-7 conflict and retry feedback

    func testAConflictWhoseReadFailsSaysTheCardIsNotUpToDateAndTryAgainReadsIt() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.outcome = .conflict(current: nil)
        api.cardFailure = .offline
        await board.move(Fixture.cardA, to: .inProgress, viewer: member)
        XCTAssertEqual(board.notice, .changedUnread, "not 'the latest version is shown'")
        XCTAssertEqual(board.card(Fixture.cardA)?.revision, 3)

        api.cardFailure = nil
        var current = Fixture.Card()
        current.revision = 11
        api.cards[Fixture.cardA] = try Fixture.decodeCard(current)
        await board.retryPending()
        XCTAssertEqual(board.notice, .changed)
        XCTAssertEqual(board.card(Fixture.cardA)?.revision, 11)
        XCTAssertEqual(api.commands.count, 1, "Try again read the card; it sent no edit")
    }

    func testAConflictOnARefusedCardSaysItIsGone() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.outcome = .conflict(current: nil)
        api.cardFailure = .denied
        await board.move(Fixture.cardA, to: .inProgress, viewer: member)
        XCTAssertEqual(board.notice, .failed(.missing))
        XCTAssertNil(board.card(Fixture.cardA))
    }

    func testAnAmbiguous503KeepsTheExactPendingEdit() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        api.commandFailure = .unavailable
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(board.notice, .offline)
        api.commandFailure = nil
        var after = Fixture.Card()
        after.status = "blocked"
        after.revision = 4
        api.outcome = .applied(try Fixture.decodeCard(after))
        await board.retryPending()
        XCTAssertEqual(api.commands.count, 2)
        XCTAssertEqual(api.commands[0].command, api.commands[1].command, "the same request id is replayed")
        XCTAssertNil(board.notice)
    }

    // MARK: Helpers

    private static let eventOld = "66666666-6666-4666-8666-000000000001"
    private static let eventNew = "66666666-6666-4666-8666-000000000002"

    /// Lets suspended tasks run until `condition` holds (bounded).
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "the call was not reached")
    }
}

/// A board client whose answers are set by the test. Each answer is decided when
/// the call is made; a held kind ("list", "card", "activity", "command") then
/// waits until the test releases it, so answers can finish out of order.
@MainActor
private final class FakeBoardAPI: CompanyBoardAPI {
    var pages = [String?: CompanyBoardListPage]()
    /// Answers taken in order before `pages` (a board that changes between reads).
    var pageSequence = [CompanyBoardListPage]()
    var cards = [String: CompanyBoardCard]()
    var activity: CompanyBoardActivityPage?
    var activityPages = [String: CompanyBoardActivityPage]()
    var outcome: CompanyBoardCommandOutcome?
    var failure: CompanyBoardFailure?
    var cardFailure: CompanyBoardFailure?
    var activityFailure: CompanyBoardFailure?
    var commandFailure: CompanyBoardFailure?
    var answerProfile = CompanyBoardProfile.v1_1
    /// Profiles taken in order before `answerProfile`.
    var answerSequence = [CompanyBoardProfile]()
    var held = Set<String>()

    private(set) var listCalls: [(cursor: String?, owner: String?)] = []
    private(set) var cardCalls: [String] = []
    private(set) var activityCalls: [String] = []
    private(set) var activityCursors: [String?] = []
    private(set) var commands: [(command: CompanyBoardCommand, profile: CompanyBoardProfile)] = []
    private var waiting = [String: [CheckedContinuation<Void, Never>]]()

    func release(_ kind: String) {
        held.remove(kind)
        let waiters = waiting.removeValue(forKey: kind) ?? []
        waiters.forEach { $0.resume() }
    }

    private func pass(_ kind: String) async {
        guard held.contains(kind) else { return }
        await withCheckedContinuation { waiting[kind, default: []].append($0) }
    }

    func companyBoardPage(companyID: String, cursor: String?, ownerMemberRef: String?,
                          profile: CompanyBoardProfile) async throws -> (CompanyBoardListPage, CompanyBoardProfile) {
        listCalls.append((cursor, ownerMemberRef))
        let used = answerSequence.isEmpty ? answerProfile : answerSequence.removeFirst()
        let answer: Result<(CompanyBoardListPage, CompanyBoardProfile), any Error>
        if let failure {
            answer = .failure(failure)
        } else if !pageSequence.isEmpty {
            answer = .success((pageSequence.removeFirst(), used))
        } else if let page = pages[cursor] {
            answer = .success((page, used))
        } else {
            answer = .failure(CompanyBoardFailure.unavailable)
        }
        await pass("list")
        return try answer.get()
    }

    func companyBoardCard(companyID: String, cardID: String,
                          profile: CompanyBoardProfile) async throws -> CompanyBoardCard {
        cardCalls.append(cardID)
        let answer: Result<CompanyBoardCard, any Error>
        if let cardFailure {
            answer = .failure(cardFailure)
        } else if let card = cards[cardID] {
            answer = .success(card)
        } else {
            answer = .failure(CompanyBoardFailure.missing)
        }
        await pass("card")
        return try answer.get()
    }

    func companyBoardActivity(companyID: String, cardID: String,
                              cursor: String?) async throws -> CompanyBoardActivityPage {
        activityCalls.append(cardID)
        activityCursors.append(cursor)
        let answer: Result<CompanyBoardActivityPage, any Error>
        let page = cursor.map { activityPages[$0] } ?? activity
        if let activityFailure {
            answer = .failure(activityFailure)
        } else if let page, page.cardID == cardID {
            answer = .success(page)
        } else {
            answer = .failure(CompanyBoardFailure.missing)
        }
        await pass("activity")
        return try answer.get()
    }

    func companyBoardCommand(companyID: String, command: CompanyBoardCommand,
                             profile: CompanyBoardProfile) async throws -> CompanyBoardCommandOutcome {
        commands.append((command, profile))
        let answer: Result<CompanyBoardCommandOutcome, any Error>
        if let commandFailure {
            answer = .failure(commandFailure)
        } else if let outcome {
            answer = .success(outcome)
        } else {
            answer = .failure(CompanyBoardFailure.unavailable)
        }
        await pass("command")
        return try answer.get()
    }
}
