import Foundation
import XCTest
@testable import AtumNativeAPI

// The company board's contract on the phone: strict decoding of cards, pages,
// history and command answers, the commands it sends, the board URLs the
// client may build, and the rules that decide what the board offers.

final class CompanyBoardWireTests: XCTestCase {
    private typealias Fixture = BoardFixture

    func testA11CardKeepsChecklistAndAttachmentsAndA1CardHasNone() throws {
        var card = Fixture.Card()
        card.checklist = "[" + Fixture.checklistItem(done: true, order: 0) + "," + Fixture.checklistItem(done: false, order: 1) + "]"
        card.attachments = "[" + Fixture.attachment() + "]"
        card.conversation = true
        card.due = #"{"kind":"date","date":"2026-12-05","timeZone":"Asia/Ho_Chi_Minh","originalText":"Friday"}"#
        let decoded = try Fixture.decodeCard(card)
        XCTAssertEqual(decoded.priority, .high)
        XCTAssertEqual(decoded.checklist?.map(\.done), [true, false])
        XCTAssertEqual(decoded.attachments?.first?.name, "Plan.pdf")
        XCTAssertEqual(decoded.conversation?.threadRootEventID, "$root:atum.example")
        XCTAssertEqual(decoded.due, .date("2026-12-05", timeZone: "Asia/Ho_Chi_Minh"))

        card.v11 = false
        let narrow = try Fixture.decodeCard(card)
        XCTAssertNil(narrow.priority)
        XCTAssertNil(narrow.checklist)
        XCTAssertNil(narrow.attachments)
    }

    func testACardOutsideTheContractIsRefused() {
        var unknown = Fixture.Card()
        unknown.extraField = #""surprise":true"#
        XCTAssertThrowsError(try Fixture.decodeCard(unknown), "an unknown field is a refusal")

        var partial = Fixture.Card()
        partial.dropChecklist = true
        XCTAssertThrowsError(try Fixture.decodeCard(partial), "1.1 fields come together or not at all")

        var primary = Fixture.Card()
        primary.owners = [Fixture.me]
        primary.primary = Fixture.other
        XCTAssertThrowsError(try Fixture.decodeCard(primary), "the primary owner is one of the owners")

        var foreignFile = Fixture.Card()
        foreignFile.attachments = "[" + Fixture.attachment(company: Fixture.otherCompany) + "]"
        XCTAssertThrowsError(try Fixture.decodeCard(foreignFile), "an attachment stays in its company")

        var order = Fixture.Card()
        order.checklist = "[" + Fixture.checklistItem(done: false, order: 1) + "]"
        XCTAssertThrowsError(try Fixture.decodeCard(order), "checklist order is contiguous from zero")

        let accepted = Fixture.cardJSON(Fixture.Card()).replacingOccurrences(of: #""accepted":true"#,
                                                                           with: #""accepted":false"#)
        XCTAssertThrowsError(try NativeAPI.decode(CompanyBoardCard.self, from: Data(accepted.utf8)),
                             "only Suggested is unaccepted")
    }

    func testInstantsTakeAnyFractionTheContractAllows() throws {
        let whole = try CompanyBoardTime.instant("2026-12-01T08:30:00Z")
        XCTAssertEqual(try CompanyBoardTime.instant("2026-12-01T08:30:00.5Z").timeIntervalSince(whole), 0.5, accuracy: 1e-6)
        XCTAssertEqual(try CompanyBoardTime.instant("2026-12-01T08:30:00.123456Z").timeIntervalSince(whole), 0.123456,
                       accuracy: 1e-6, "Postgres microseconds")
        XCTAssertNoThrow(try CompanyBoardTime.instant("2026-12-01T08:30:00.123456789Z"))
        for bad in ["2026-12-01T08:30:00", "2026-12-01T08:30:00.Z", "2026-12-01T08:30:00.1234567890Z",
                    "2026-12-01T08:30:00+07:00", "2026-12-01T08:30:00.12aZ"] {
            XCTAssertThrowsError(try CompanyBoardTime.instant(bad), bad)
        }
    }

    func testAPageNeedsTheFixedColumnsAndUniqueCards() throws {
        let page = try Fixture.decodePage([Fixture.Card()], next: "abc_1")
        XCTAssertEqual(page.boardID, Fixture.board)
        XCTAssertEqual(page.nextCursor, "abc_1")
        let shuffled = Fixture.pageJSON([Fixture.Card()], columns: #"["to_do","suggested","in_progress","blocked","done"]"#)
        XCTAssertThrowsError(try NativeAPI.decode(CompanyBoardListPage.self, from: Data(shuffled.utf8)))
        let twice = Fixture.pageJSON([Fixture.Card(), Fixture.Card()])
        XCTAssertThrowsError(try NativeAPI.decode(CompanyBoardListPage.self, from: Data(twice.utf8)))
    }

    func testHistoryKeepsTheChangedFieldsAndRefusesAnotherCard() throws {
        let page = try NativeAPI.decode(CompanyBoardActivityPage.self, from: Data(Fixture.activityJSON().utf8))
        XCTAssertEqual(page.events.first?.fields, ["status"])
        XCTAssertEqual(page.events.first?.actor, .human(memberRef: Fixture.me))
        XCTAssertTrue(page.belongs(toCompany: Fixture.company, card: Fixture.cardA))
        XCTAssertFalse(page.belongs(toCompany: Fixture.otherCompany, card: Fixture.cardA))
        let mixed = Fixture.activityJSON().replacingOccurrences(of: #""cardId":"\#(Fixture.cardA)","cardRevision""#,
                                                                with: #""cardId":"\#(Fixture.cardB)","cardRevision""#)
        XCTAssertThrowsError(try NativeAPI.decode(CompanyBoardActivityPage.self, from: Data(mixed.utf8)))
    }

    func testCommandsCarryTheRevisionAndTheWholeOwnership() throws {
        func json(_ change: CompanyBoardCommand.Change) throws -> [String: Any] {
            let command = CompanyBoardCommand(requestID: Fixture.request, cardID: Fixture.cardA, expectedRevision: 3,
                                              change: change)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        }
        let status = try json(.status(.done))
        XCTAssertEqual(status["operation"] as? String, "patch")
        XCTAssertEqual(status["expectedCardRevision"] as? Int, 3)
        XCTAssertEqual(status["schemaVersion"] as? Int, 1)
        XCTAssertEqual((status["patch"] as? [String: String]), ["status": "done"])

        let accept = try json(.accept(.inProgress))
        XCTAssertEqual(accept["operation"] as? String, "accept")
        XCTAssertEqual(accept["status"] as? String, "in_progress")
        XCTAssertNil(accept["patch"])

        let owners = try json(.owners(owners: [Fixture.me], primaryOwner: nil, participants: [Fixture.other]))
        let patch = try XCTUnwrap(owners["patch"] as? [String: Any])
        XCTAssertEqual(Set(patch.keys), ["owners", "primaryOwner", "participants"], "all three go together")
        XCTAssertTrue(patch["primaryOwner"] is NSNull, "a missing primary owner is an explicit null")
        XCTAssertEqual(patch["participants"] as? [String], [Fixture.other])
    }

    func testCommandAnswersInBothProfiles() throws {
        let applied = try NativeAPI.decode(CompanyBoardCommandAnswer.self,
                                           from: Data(Fixture.appliedJSON(Fixture.Card()).utf8))
        guard case .applied = applied.outcome else { return XCTFail("applied") }

        let v1 = #"{"schemaVersion":1,"duplicate":true,"card":\#(Fixture.cardJSON(Fixture.Card()))}"#
        guard case .applied = try NativeAPI.decode(CompanyBoardCommandAnswer.self, from: Data(v1.utf8)).outcome else {
            return XCTFail("1 applied")
        }

        var current = Fixture.Card()
        current.revision = 5
        let conflict = try NativeAPI.decode(CompanyBoardCommandAnswer.self,
                                            from: Data(Fixture.conflictJSON(current, expected: 3).utf8))
        guard case let .conflict(card) = conflict.outcome else { return XCTFail("conflict") }
        XCTAssertEqual(card?.revision, 5)
        XCTAssertThrowsError(try NativeAPI.decode(CompanyBoardCommandAnswer.self,
                                                  from: Data(Fixture.conflictJSON(current, expected: 5).utf8)),
                             "a conflict names a different current revision")
    }

    func testOnlyTheBoardURLsThePhoneBuildsAreAdmitted() {
        let root = "/api/matrix/v1/companies"
        let base = root + "/" + Fixture.company + "/board"
        func admits(_ path: String, _ query: String?) -> Bool {
            CompanyBoardRoute.admits(path: path, query: query, companiesPath: root)
        }
        XCTAssertTrue(admits(base, "due=all&includeArchived=false&limit=100"))
        XCTAssertTrue(admits(base, "due=all&includeArchived=false"), "the 1 list has no limit")
        XCTAssertTrue(admits(base, "due=all&includeArchived=false&limit=100&cursor=abc_1&ownerMemberRef=" + Fixture.me))
        XCTAssertFalse(admits(base, nil))
        XCTAssertFalse(admits(base, "due=overdue&includeArchived=false"))
        XCTAssertFalse(admits(base, "due=all&includeArchived=true"))
        XCTAssertFalse(admits(base, "due=all&includeArchived=false&priority=high"))
        XCTAssertFalse(admits(base, "due=all&due=all&includeArchived=false"))
        XCTAssertTrue(admits(base + "/cards/" + Fixture.cardA, nil))
        XCTAssertFalse(admits(base + "/cards/" + Fixture.cardA, "x=1"))
        XCTAssertFalse(admits(base + "/cards/not-a-card", nil))
        XCTAssertTrue(admits(base + "/cards/" + Fixture.cardA + "/activity", "limit=100"))
        XCTAssertFalse(admits(base + "/cards/" + Fixture.cardA + "/activity", nil))
        XCTAssertTrue(admits(base + "/commands", nil))
        XCTAssertFalse(admits(base + "/commands", "x=1"))
        XCTAssertFalse(admits(base + "/search", "query=x"), "search is not in this slice")
        XCTAssertFalse(admits(base + "/revision", nil))
        XCTAssertFalse(admits(root + "/not-a-company/board", "due=all&includeArchived=false"))
    }

    func testRoutesBuildTheDesktopsQueries() {
        let list = CompanyBoardRoute.list(cursor: "c1", ownerMemberRef: Fixture.me).suffix(profile: .v1_1)
        XCTAssertEqual(list.path, "board")
        XCTAssertEqual(list.query.map(\.name), ["due", "includeArchived", "limit", "cursor", "ownerMemberRef"])
        XCTAssertFalse(CompanyBoardRoute.list(cursor: nil, ownerMemberRef: nil).suffix(profile: .v1).query
            .contains(where: { $0.name == "limit" }))
        XCTAssertEqual(CompanyBoardRoute.activity(cardID: Fixture.cardA, cursor: nil).suffix(profile: .v1_1).path,
                       "board/cards/" + Fixture.cardA + "/activity")
        XCTAssertEqual(CompanyBoardRoute.command.method, "POST")
        XCTAssertEqual(CompanyBoardRoute.card(cardID: Fixture.cardA).method, "GET")
    }
}

final class CompanyBoardPolicyTests: XCTestCase {
    private typealias Fixture = BoardFixture
    private let member = CompanyBoardViewer(memberRef: BoardFixture.me, manages: false)
    private let admin = CompanyBoardViewer(memberRef: BoardFixture.me, manages: true)

    func testASuggestedCardIsOnlyAcceptedAndOnlyWhenThePlatformSaysSo() throws {
        var card = Fixture.Card()
        card.status = "suggested"
        card.origin = "cos"
        card.canAccept = true
        let suggested = try Fixture.decodeCard(card)
        XCTAssertEqual(CompanyBoardPolicy.statusChoices(for: suggested, viewer: member), [.toDo, .inProgress, .blocked])
        XCTAssertEqual(CompanyBoardPolicy.change(moving: suggested, to: .inProgress), .accept(.inProgress))
        card.canAccept = false
        XCTAssertEqual(CompanyBoardPolicy.statusChoices(for: try Fixture.decodeCard(card), viewer: admin), [])
    }

    func testDoneIsForTheCardsOwnersAndCompanyManagers() throws {
        let unowned = try Fixture.decodeCard()
        XCTAssertEqual(CompanyBoardPolicy.statusChoices(for: unowned, viewer: member), [.inProgress, .blocked])
        XCTAssertEqual(CompanyBoardPolicy.statusChoices(for: unowned, viewer: admin), [.inProgress, .blocked, .done])
        let unknown = CompanyBoardViewer(memberRef: Fixture.me, manages: nil)
        XCTAssertEqual(CompanyBoardPolicy.statusChoices(for: unowned, viewer: unknown), [.inProgress, .blocked],
                       "an unknown role is not owner/admin authority: Done waits for the member snapshot")
        var owned = Fixture.Card()
        owned.owners = [Fixture.me]
        owned.primary = Fixture.me
        XCTAssertTrue(CompanyBoardPolicy.statusChoices(for: try Fixture.decodeCard(owned), viewer: member).contains(.done))
        XCTAssertTrue(CompanyBoardPolicy.statusChoices(for: try Fixture.decodeCard(owned), viewer: unknown).contains(.done),
                      "the card itself confirms its assignee")
        XCTAssertEqual(CompanyBoardPolicy.change(moving: unowned, to: .done), .status(.done))
        var readOnly = Fixture.Card()
        readOnly.canEdit = false
        XCTAssertEqual(CompanyBoardPolicy.statusChoices(for: try Fixture.decodeCard(readOnly), viewer: admin), [])
    }

    func testAssignToMeFollowsThePlatformsOwnerRule() throws {
        let unowned = try Fixture.decodeCard()
        XCTAssertTrue(CompanyBoardPolicy.canAssignSelf(unowned, viewer: member))
        XCTAssertEqual(CompanyBoardPolicy.assigningSelf(unowned, viewer: member),
                       .owners(owners: [Fixture.me], primaryOwner: Fixture.me, participants: []))

        var theirs = Fixture.Card()
        theirs.owners = [Fixture.other]
        theirs.primary = Fixture.other
        theirs.participants = [Fixture.third]
        let card = try Fixture.decodeCard(theirs)
        XCTAssertFalse(CompanyBoardPolicy.canAssignSelf(card, viewer: member), "a member may not join another owner")
        XCTAssertEqual(CompanyBoardPolicy.assigningSelf(card, viewer: admin),
                       .owners(owners: [Fixture.other, Fixture.me], primaryOwner: Fixture.other,
                               participants: [Fixture.third]))

        var mine = Fixture.Card()
        mine.owners = [Fixture.me]
        XCTAssertFalse(CompanyBoardPolicy.canAssignSelf(try Fixture.decodeCard(mine), viewer: admin))
        var readOnly = Fixture.Card()
        readOnly.canEdit = false
        XCTAssertFalse(CompanyBoardPolicy.canAssignSelf(try Fixture.decodeCard(readOnly), viewer: admin))
        var full = Fixture.Card()
        full.owners = (0..<20).map { String(format: "%043d", $0) }
        XCTAssertFalse(CompanyBoardPolicy.canAssignSelf(try Fixture.decodeCard(full), viewer: admin))
        XCTAssertFalse(CompanyBoardPolicy.canAssignSelf(unowned, viewer: CompanyBoardViewer(memberRef: nil, manages: true)))

        let unknown = CompanyBoardViewer(memberRef: Fixture.me, manages: nil)
        XCTAssertFalse(CompanyBoardPolicy.canAssignSelf(card, viewer: unknown),
                       "joining another owner is the confirmed manager override only")
        XCTAssertTrue(CompanyBoardPolicy.canAssignSelf(unowned, viewer: unknown), "claiming an unowned card is any member's")
    }

    func testAttachmentMetadataStaysHiddenUntilThePlatformSaysItIsAudienceSafe() throws {
        var card = Fixture.Card()
        card.attachments = "[" + Fixture.attachment() + "]"
        let decoded = try Fixture.decodeCard(card)
        XCTAssertEqual(decoded.attachments?.count, 1, "the wire still decodes them")
        XCTAssertEqual(CompanyBoardPolicy.visibleAttachments(decoded, features: .current), [])
        XCTAssertEqual(CompanyBoardPolicy.visibleAttachments(decoded, features: CompanyBoardFeatures(attachmentMetadata: true))
            .map(\.name), ["Plan.pdf"])
    }

    func testColumnsKeepBoardOrderAndHideAnEmptySuggested() throws {
        var doing = Fixture.Card()
        doing.id = Fixture.cardB
        doing.status = "in_progress"
        let cards = [try Fixture.decodeCard(), try Fixture.decodeCard(doing)]
        XCTAssertEqual(CompanyBoardPolicy.columns(cards).map(\.status), [.toDo, .inProgress, .blocked, .done])
        var suggested = Fixture.Card()
        suggested.id = Fixture.cardC
        suggested.status = "suggested"
        suggested.origin = "cos"
        XCTAssertEqual(CompanyBoardPolicy.columns(cards + [try Fixture.decodeCard(suggested)]).first?.status, .suggested)
    }

    func testADateIsDueThroughItsWholeDayAndDoneIsNeverOverdue() throws {
        var card = Fixture.Card()
        card.due = #"{"kind":"date","date":"2026-12-05","timeZone":"UTC","originalText":"Friday"}"#
        let decoded = try Fixture.decodeCard(card)
        let noon = try CompanyBoardTime.instant("2026-12-05T12:00:00Z")
        let after = try CompanyBoardTime.instant("2026-12-06T00:00:01Z")
        XCTAssertFalse(CompanyBoardPolicy.isOverdue(decoded, now: noon))
        XCTAssertTrue(CompanyBoardPolicy.isOverdue(decoded, now: after))
        card.status = "done"
        XCTAssertFalse(CompanyBoardPolicy.isOverdue(try Fixture.decodeCard(card), now: after))
        card.status = "blocked"
        card.due = #"{"kind":"instant","at":"2026-12-05T08:00:00Z","timeZone":"UTC","originalText":"8am"}"#
        XCTAssertTrue(CompanyBoardPolicy.isOverdue(try Fixture.decodeCard(card), now: noon))
    }
}
