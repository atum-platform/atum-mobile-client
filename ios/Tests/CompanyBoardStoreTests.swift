import Foundation
import XCTest
@testable import AtumNativeAPI

// The board view model with a fake client: reading the board, the open card's
// history, and the two edits (status, Assign to me) with their conflict,
// offline replay and refusal paths.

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
        await board.move(Fixture.cardA, to: .blocked, viewer: member)
        XCTAssertEqual(board.notice, .failed(.denied))
        XCTAssertNotNil(board.card(Fixture.cardA))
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
        let found = await board.refreshCard(Fixture.cardC)
        XCTAssertTrue(found)
        XCTAssertEqual(board.card(Fixture.cardC)?.id, Fixture.cardC)
        XCTAssertFalse(board.cards.contains(where: { $0.id == Fixture.cardC }))

        api.cardFailure = .missing
        let gone = await board.refreshCard(Fixture.cardC)
        XCTAssertFalse(gone)
        XCTAssertNil(board.card(Fixture.cardC))
    }

    func testHistoryIsNewestFirstAndAFailedReadIsSaid() async throws {
        let api = FakeBoardAPI()
        api.pages = [nil: try Fixture.decodePage([Fixture.Card()])]
        api.activity = try NativeAPI.decode(CompanyBoardActivityPage.self, from: Data(Fixture.activityJSON().utf8))
        let board = store(api)
        await board.load(ownerMemberRef: nil)
        await board.loadActivity(Fixture.cardA)
        guard case let .loaded(events) = board.activity[Fixture.cardA] else { return XCTFail("loaded") }
        XCTAssertEqual(events.count, 1)
        api.activityFailure = .unavailable
        await board.loadActivity(Fixture.cardB)
        XCTAssertEqual(board.activity[Fixture.cardB], .failed)
    }
}

@MainActor
private final class FakeBoardAPI: CompanyBoardAPI {
    var pages = [String?: CompanyBoardListPage]()
    var cards = [String: CompanyBoardCard]()
    var activity: CompanyBoardActivityPage?
    var outcome: CompanyBoardCommandOutcome?
    var failure: CompanyBoardFailure?
    var cardFailure: CompanyBoardFailure?
    var activityFailure: CompanyBoardFailure?
    var commandFailure: CompanyBoardFailure?
    var answerProfile = CompanyBoardProfile.v1_1

    private(set) var listCalls: [(cursor: String?, owner: String?)] = []
    private(set) var cardCalls: [String] = []
    private(set) var activityCalls: [String] = []
    private(set) var commands: [(command: CompanyBoardCommand, profile: CompanyBoardProfile)] = []

    func companyBoardPage(companyID: String, cursor: String?, ownerMemberRef: String?,
                          profile: CompanyBoardProfile) async throws -> (CompanyBoardListPage, CompanyBoardProfile) {
        listCalls.append((cursor, ownerMemberRef))
        if let failure { throw failure }
        guard let page = pages[cursor] else { throw CompanyBoardFailure.unavailable }
        return (page, answerProfile)
    }

    func companyBoardCard(companyID: String, cardID: String,
                          profile: CompanyBoardProfile) async throws -> CompanyBoardCard {
        cardCalls.append(cardID)
        if let cardFailure { throw cardFailure }
        guard let card = cards[cardID] else { throw CompanyBoardFailure.missing }
        return card
    }

    func companyBoardActivity(companyID: String, cardID: String) async throws -> CompanyBoardActivityPage {
        activityCalls.append(cardID)
        if let activityFailure { throw activityFailure }
        guard let activity, activity.cardID == cardID else { throw CompanyBoardFailure.missing }
        return activity
    }

    func companyBoardCommand(companyID: String, command: CompanyBoardCommand,
                             profile: CompanyBoardProfile) async throws -> CompanyBoardCommandOutcome {
        commands.append((command, profile))
        if let commandFailure { throw commandFailure }
        guard let outcome else { throw CompanyBoardFailure.unavailable }
        return outcome
    }
}
