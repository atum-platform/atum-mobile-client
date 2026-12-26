import Foundation
import XCTest
@testable import AtumNativeAPI

/// Team Space › Board 1.1: strict decode of the frozen `atum.company-board/1.1`
/// fixtures, the exact command bodies, the client's three fixed routes and
/// header, the per-company, per-account store (scope and race tests mirror
/// Slice T and P-4b), conflict reconciliation, and the locked copy.
@available(macOS 14.0, *)
final class CompanyBoardTests: XCTestCase {
    /// The frozen fixtures' company, board and card.
    private static let companyA = "77000000-0000-4000-8000-000000000001"
    private static let boardA = "77000000-0000-4000-8000-000000000002"
    private static let cardA = "77000000-0000-4000-8000-000000000010"
    private static let companyB = "0b0b0b0b-0000-4000-8000-00000000000b"
    private static let owner = String(repeating: "A", count: 43)
    private static let teammate = String(repeating: "B", count: 43)

    override func tearDown() {
        BoardURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Fixture helpers

    private static func fixtureDirectory() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "company-board-v1.1", withExtension: nil))
    }

    private func fixtureData(_ name: String) throws -> Data {
        try Data(contentsOf: Self.fixtureDirectory().appendingPathComponent(name))
    }

    private func object(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: fixtureData(name)) as? [String: Any])
    }

    private func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    /// The frozen card with one edit applied.
    private func cardObject(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        var card = try object("card.response.json")
        edit(&card)
        return card
    }

    private func cardObject(id: String, company: String = companyA, title: String = "Send launch draft",
                            status: String = "to_do", revision: Int = 5, owners: [String] = [owner],
                            archived: Bool = false) throws -> [String: Any] {
        try cardObject { card in
            card["cardId"] = id
            card["companyId"] = company
            card["title"] = title
            card["status"] = status
            card["accepted"] = status != "suggested"
            card["revision"] = revision
            card["owners"] = owners
            card["primaryOwner"] = owners.first.map { $0 as Any } ?? NSNull()
            card["archived"] = archived
            card["canAccept"] = status == "suggested"
        }
    }

    private func pageObject(company: String = companyA, cards: [[String: Any]],
                            nextCursor: String? = nil) throws -> [String: Any] {
        var page = try object("page.response.json")
        var board = page["board"] as! [String: Any]
        board["companyId"] = company
        page["board"] = board
        page["cards"] = cards
        page["nextCursor"] = nextCursor.map { $0 as Any } ?? NSNull()
        return page
    }

    private func page(company: String = companyA, cards: [[String: Any]],
                      nextCursor: String? = nil) throws -> CompanyBoardPage {
        try CompanyBoardPage.decode(data(pageObject(company: company, cards: cards, nextCursor: nextCursor)))
    }

    private func card(_ object: [String: Any]) throws -> CompanyBoardCard {
        try CompanyBoardCard.decode(data(object))
    }

    private func appliedObject(_ card: [String: Any]) -> [String: Any] {
        ["schemaVersion": 1, "state": "applied", "duplicate": false,
         "eventId": "77000000-0000-4000-8000-000000000140", "card": card]
    }

    private static func id(_ value: String) throws -> NativeID { try NativeID(value) }

    // MARK: - Decode

    func testFrozenCardDecodesEveryDrawnField() throws {
        let card = try CompanyBoardCard.decode(fixtureData("card.response.json"))
        XCTAssertEqual(card.companyID.rawValue, Self.companyA)
        XCTAssertEqual(card.boardID.rawValue, Self.boardA)
        XCTAssertEqual(card.id, Self.cardA)
        XCTAssertEqual(card.displayKey, "tsk_LAUNCH8A")
        XCTAssertEqual(card.revision, 5)
        XCTAssertEqual(card.title, "Send launch draft")
        XCTAssertEqual(card.description, "Review the launch checklist with Mai.")
        XCTAssertEqual(card.status, .toDo)
        XCTAssertTrue(card.accepted)
        XCTAssertEqual(card.owners, [Self.owner])
        XCTAssertEqual(card.primaryOwner, Self.owner)
        XCTAssertEqual(card.due?.kind, .date)
        XCTAssertEqual(card.due?.value, "2026-10-30")
        XCTAssertEqual(card.due?.originalText, "Friday")
        XCTAssertEqual(card.priority, .high)
        XCTAssertEqual(card.checklist.map(\.text), ["Confirm launch audience", "Send final draft"])
        XCTAssertEqual(card.checklist.map(\.done), [true, false])
        XCTAssertEqual(card.checklistProgress.done, 1)
        XCTAssertEqual(card.checklistProgress.total, 2)
        XCTAssertEqual(card.attachments.map(\.file.name), ["launch-plan.pdf"])
        XCTAssertEqual(card.attachments.first?.file.size, 4_096)
        XCTAssertEqual(card.attachments.first?.file.version, 2)
        XCTAssertTrue(card.canEdit)
        XCTAssertFalse(card.canAccept)
        XCTAssertTrue(card.canArchive)
        XCTAssertFalse(card.archived)
        XCTAssertTrue(card.isOwned(by: Self.owner))
        XCTAssertFalse(card.isOwned(by: Self.teammate))
    }

    func testFrozenPageAndStaleConflictDecode() throws {
        let page = try CompanyBoardPage.decode(fixtureData("page.response.json"))
        XCTAssertEqual(page.board.companyID.rawValue, Self.companyA)
        XCTAssertEqual(page.board.revision, 12)
        XCTAssertTrue(page.cards.isEmpty)
        XCTAssertNil(page.nextCursor)

        let conflict = try CompanyBoardCommandResult.decode(fixtureData("stale-conflict.response.json"))
        guard case let .conflict(current, expected, currentRevision) = conflict else {
            return XCTFail("expected a conflict")
        }
        XCTAssertEqual(expected, 5)
        XCTAssertEqual(currentRevision, 6)
        XCTAssertEqual(current.revision, 6)
        XCTAssertEqual(current.priority, .normal)
        XCTAssertNil(current.description)
        XCTAssertEqual(conflict.card, current)
        XCTAssertThrowsError(try CompanyBoardCommandResult.decode(fixtureData("stale-conflict-invalid.response.json")))
    }

    func testPageWithCardsAndAppliedAnswerDecode() throws {
        let suggested = try cardObject(id: "77000000-0000-4000-8000-000000000011", status: "suggested",
                                       revision: 1, owners: [])
        let decoded = try page(cards: [cardObject(), suggested], nextCursor: "Y2FyZHM6MTAw")
        XCTAssertEqual(decoded.cards.map(\.status), [.toDo, .suggested])
        XCTAssertEqual(decoded.nextCursor, "Y2FyZHM6MTAw")
        let applied = try CompanyBoardCommandResult.decode(data(appliedObject(cardObject())))
        guard case let .applied(card, duplicate) = applied else { return XCTFail("expected applied") }
        XCTAssertFalse(duplicate)
        XCTAssertEqual(card.revision, 5)
    }

    func testMalformedCardsAreRejected() throws {
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("unknown status", { $0["status"] = "doing" }),
            ("unknown priority", { $0["priority"] = "critical" }),
            ("missing priority", { $0["priority"] = nil }),
            ("missing checklist", { $0["checklist"] = nil }),
            ("unknown key", { $0["position"] = 3 }),
            ("forbidden token", { $0["token"] = "x" }),
            ("forbidden nested lease", { card in
                var due = card["due"] as! [String: Any]
                due["leaseToken"] = String(repeating: "a", count: 40)
                card["due"] = due
            }),
            ("accepted while suggested", { $0["status"] = "suggested" }),
            ("not accepted while to do", { $0["accepted"] = false }),
            ("duplicate owner", { $0["owners"] = [Self.owner, Self.owner] }),
            ("primary owner not an owner", { $0["primaryOwner"] = Self.teammate }),
            ("short member ref", { $0["owners"] = ["AAAA"]; $0["primaryOwner"] = NSNull() }),
            ("bad display key", { $0["displayKey"] = "card_LAUNCH8A" }),
            ("blank title", { $0["title"] = "" }),
            ("long title", { $0["title"] = String(repeating: "t", count: 161) }),
            ("empty description", { $0["description"] = "" }),
            ("revision zero", { $0["revision"] = 0 }),
            ("fractional revision", { $0["revision"] = 5.5 }),
            ("upper-case id", { $0["cardId"] = "77000000-0000-4000-8000-00000000001A" }),
            ("impossible date", { $0["updatedAt"] = "2026-02-30T02:02:00Z" }),
            ("non-UTC time", { $0["updatedAt"] = "2026-10-29T02:02:00+07:00" }),
            ("company card with a conversation", {
                $0["conversation"] = ["channelId": "77000000-0000-4000-8000-000000000013",
                                      "threadRootEventId": "$root"]
            }),
            ("missing field provenance", { card in
                var provenance = card["fieldProvenance"] as! [String: Any]
                provenance["status"] = nil
                card["fieldProvenance"] = provenance
            }),
            ("origin mismatch", { $0["origin"] = "cos" }),
            ("checklist order gap", { card in
                var items = card["checklist"] as! [[String: Any]]
                items[1]["order"] = 2
                card["checklist"] = items
            }),
            ("done without completion", { card in
                var items = card["checklist"] as! [[String: Any]]
                items[1]["done"] = true
                card["checklist"] = items
            }),
            ("duplicate checklist item", { card in
                var items = card["checklist"] as! [[String: Any]]
                items[1]["itemId"] = items[0]["itemId"]
                card["checklist"] = items
            }),
            ("duplicate attachment", { card in
                var items = card["attachments"] as! [[String: Any]]
                items.append(items[0])
                card["attachments"] = items
            }),
            ("attachment file v3", { card in
                var items = card["attachments"] as! [[String: Any]]
                var file = items[0]["file"] as! [String: Any]
                file["v"] = 3
                items[0]["file"] = file
                card["attachments"] = items
            }),
            ("oversized attachment", { card in
                var items = card["attachments"] as! [[String: Any]]
                var file = items[0]["file"] as! [String: Any]
                file["size"] = 20 * 1_024 * 1_024 + 1
                items[0]["file"] = file
                card["attachments"] = items
            }),
            ("invalid time zone", {
                $0["due"] = ["kind": "date", "date": "2026-12-18", "timeZone": "Unknown/Nowhere", "originalText": "soon"]
            }),
            ("unknown due kind", { $0["due"] = ["kind": "week", "timeZone": "UTC", "originalText": "soon"] }),
        ]
        for (name, edit) in edits {
            XCTAssertThrowsError(try card(cardObject(edit)), name)
        }
        // The frozen card itself still decodes after the copies above.
        XCTAssertNoThrow(try card(cardObject()))
    }

    func testMalformedPagesAndAnswersAreRejected() throws {
        let card = try cardObject()
        var columns = try pageObject(cards: [])
        var board = columns["board"] as! [String: Any]
        board["columns"] = ["to_do", "suggested", "in_progress", "blocked", "done"]
        columns["board"] = board
        let cases: [(String, Any)] = [
            ("duplicate cards", try pageObject(cards: [card, card])),
            ("columns out of order", columns),
            ("bad cursor", try pageObject(cards: [], nextCursor: "a b")),
            ("unknown page key", try pageObject(cards: []).merging(["total": 1]) { $1 }),
            ("v1 page without schema", try pageObject(cards: []).merging(["schemaVersion": 2]) { $1 }),
        ]
        for (name, value) in cases {
            XCTAssertThrowsError(try CompanyBoardPage.decode(data(value)), name)
        }
        var tooMany = try pageObject(cards: [])
        tooMany["cards"] = try (0...100).map { index in
            try cardObject(id: String(format: "77000000-0000-4000-8000-%012d", 1_000 + index))
        }
        XCTAssertThrowsError(try CompanyBoardPage.decode(data(tooMany)), "over a page")
        XCTAssertThrowsError(try CompanyBoardCommandResult.decode(
            data(appliedObject(card).merging(["state": "accepted"]) { $1 })))
        XCTAssertThrowsError(try CompanyBoardCommandResult.decode(
            data(appliedObject(card).merging(["extra": true]) { $1 })))
        var wrongReason = try object("stale-conflict.response.json")
        wrongReason["reason"] = "stale_board_revision"
        XCTAssertThrowsError(try CompanyBoardCommandResult.decode(data(wrongReason)))
    }

    // MARK: - Commands

    private func encoded(_ command: CompanyBoardCommand) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: command.body()) as? NSDictionary)
    }

    private func fixtureCommand(_ name: String, dropping keys: [String] = []) throws -> NSDictionary {
        var value = try object(name)
        for key in keys { value[key] = nil }
        return value as NSDictionary
    }

    func testEveryCommandEncodesExactlyAsTheFrozenRequests() throws {
        let card10 = try Self.id(Self.cardA)
        let create = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000030"),
                                             cardID: card10, operation: .create(title: "Send launch draft"))
        XCTAssertEqual(try encoded(create), try fixtureCommand("v1-create.request.json", dropping: ["projectId"]))

        let patch = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000031"),
                                            cardID: card10,
                                            operation: .patch(expectedRevision: 3,
                                                              CompanyBoardPatch(status: .inProgress)))
        XCTAssertEqual(try encoded(patch), try fixtureCommand("v1-patch.request.json"))

        let priority = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000133"),
                                               cardID: card10,
                                               operation: .patch(expectedRevision: 5,
                                                                 CompanyBoardPatch(priority: .urgent)))
        XCTAssertEqual(try encoded(priority), try fixtureCommand("patch-priority.request.json"))

        let accept = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000032"),
                                             cardID: Self.id("77000000-0000-4000-8000-000000000011"),
                                             operation: .accept(expectedRevision: 1, status: .toDo))
        XCTAssertEqual(try encoded(accept), try fixtureCommand("v1-accept.request.json"))

        let add = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000130"),
                                          cardID: card10,
                                          operation: .checklist(expectedRevision: 5, .add(
                                              itemID: Self.id("77000000-0000-4000-8000-000000000103"),
                                              text: "Check legal copy", order: 0)))
        XCTAssertEqual(try encoded(add), try fixtureCommand("checklist.request.json"))

        let archive = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000033"),
                                              cardID: card10, operation: .archive(expectedRevision: 3))
        XCTAssertEqual(try encoded(archive), try fixtureCommand("v1-archive.request.json"))

        // A tick is the protocol's checklist `update` with only `done`.
        let toggle = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000131"),
                                             cardID: card10,
                                             operation: .checklist(expectedRevision: 5, .setDone(
                                                 itemID: Self.id("77000000-0000-4000-8000-000000000102"),
                                                 done: true)))
        let expected: NSDictionary = [
            "schemaVersion": 1, "requestId": "77000000-0000-4000-8000-000000000131", "operation": "checklist",
            "cardId": Self.cardA, "expectedCardRevision": 5,
            "mutation": ["action": "update", "itemId": "77000000-0000-4000-8000-000000000102",
                         "patch": ["done": true]],
        ]
        XCTAssertEqual(try encoded(toggle), expected)

        // Title, description (cleared as null) and status in one patch.
        let edit = try CompanyBoardCommand(requestID: Self.id("77000000-0000-4000-8000-000000000132"),
                                           cardID: card10,
                                           operation: .patch(expectedRevision: 5, CompanyBoardPatch(
                                               title: "Ship it", description: .some(nil), status: .done)))
        let editBody = try encoded(edit)
        let editPatch = try XCTUnwrap(editBody["patch"] as? NSDictionary)
        XCTAssertEqual(editPatch, ["title": "Ship it", "description": NSNull(), "status": "done"] as NSDictionary)
    }

    func testCommandsTheServerWouldRefuseAreNeverBuilt() throws {
        let card = try Self.id(Self.cardA)
        let refused: [CompanyBoardCommand.Operation] = [
            .create(title: ""),
            .create(title: String(repeating: "t", count: 161)),
            .patch(expectedRevision: 5, CompanyBoardPatch()),
            .patch(expectedRevision: 0, CompanyBoardPatch(priority: .low)),
            .patch(expectedRevision: 5, CompanyBoardPatch(description: .some(""))),
            .accept(expectedRevision: 1, status: .done),
            .accept(expectedRevision: 1, status: .suggested),
            .checklist(expectedRevision: 5, .add(itemID: card, text: "", order: 0)),
            .checklist(expectedRevision: 5, .add(itemID: card, text: "x", order: 50)),
            .archive(expectedRevision: 0),
            .archive(expectedRevision: NativeAPI.maximumInteger + 1),
        ]
        for operation in refused {
            XCTAssertThrowsError(try CompanyBoardCommand(cardID: card, operation: operation), "\(operation)")
        }
        // Titles count UTF-16 units, as the server does: 80 emoji are 160 units.
        XCTAssertNoThrow(try CompanyBoardCommand(cardID: card, operation: .create(title: String(repeating: "😀", count: 80))))
        XCTAssertThrowsError(try CompanyBoardCommand(cardID: card, operation: .create(title: String(repeating: "😀", count: 81))))
        // Fresh request IDs are lowercase UUIDs and never repeat.
        let first = CompanyBoardCommand.newID(), second = CompanyBoardCommand.newID()
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.rawValue, first.rawValue.lowercased())
    }

    // MARK: - Client

    @MainActor
    private func makeClient() -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in "bearer-token-1" },
                           protocolClasses: [BoardURLProtocol.self],
                           onAuthenticationFailure: { _ in })
    }

    @MainActor
    func testClientSpeaksOnlyTheThreeRoutesWithTheBoardHeader() async throws {
        let companyID = try Self.id(Self.companyA)
        let cardID = try Self.id(Self.cardA)
        let pageBody = try data(pageObject(cards: [cardObject()], nextCursor: "Y2FyZHM6MTAw"))
        let cardBody = try fixtureData("card.response.json")
        let applied = try data(appliedObject(cardObject()))
        BoardURLProtocol.state.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Company-Board"), "1.1")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Company-Invites"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
            let base = "/api/matrix/v1/companies/\(Self.companyA)/board"
            switch (request.httpMethod, request.url?.path) {
            case ("GET", base):
                XCTAssertTrue(["includeArchived=false&limit=100",
                               "includeArchived=false&limit=100&cursor=Y2FyZHM6MTAw"].contains(request.url?.query))
                return (200, ["Content-Type": "application/json"], pageBody)
            case ("GET", base + "/cards/" + Self.cardA):
                XCTAssertNil(request.url?.query)
                return (200, ["Content-Type": "application/json"], cardBody)
            case ("POST", base + "/commands"):
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try? JSONSerialization.jsonObject(with: BoardURLProtocol.body(of: request)) as? [String: Any]
                XCTAssertEqual(body?["operation"] as? String, "patch")
                XCTAssertEqual(body?["expectedCardRevision"] as? Int, 5)
                return (200, ["Content-Type": "application/json"], applied)
            default:
                XCTFail("unexpected \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")
                return (500, [:], Data())
            }
        }
        let client = makeClient()
        let first = try await client.companyBoardPage(companyID: companyID, cursor: nil, isCurrent: { true })
        XCTAssertEqual(first.cards.map(\.id), [Self.cardA])
        _ = try await client.companyBoardPage(companyID: companyID, cursor: "Y2FyZHM6MTAw", isCurrent: { true })
        let card = try await client.companyBoardCard(companyID: companyID, cardID: cardID, isCurrent: { true })
        XCTAssertEqual(card.revision, 5)
        let command = try CompanyBoardCommand(cardID: cardID,
                                              operation: .patch(expectedRevision: 5, CompanyBoardPatch(priority: .low)))
        let answer = try await client.companyBoardCommand(companyID: companyID, command: command, isCurrent: { true })
        XCTAssertEqual(answer.card.id, Self.cardA)
        XCTAssertEqual(BoardURLProtocol.state.requestCount, 4)

        // Refusals: 403/404 at the headers (even with an unusable body), 400, a malformed
        // or foreign answer. An outage is a transport failure instead.
        let foreignPage = try data(pageObject(company: Self.companyB, cards: []))
        let foreignCard = try data(cardObject { $0["cardId"] = "77000000-0000-4000-8000-000000000099" })
        for (status, body) in [(403, Data()), (404, Data("{}".utf8)), (400, Data("{}".utf8)),
                               (200, Data("{}".utf8)), (200, foreignPage), (200, foreignCard)] {
            BoardURLProtocol.state.handler = { _ in
                (status, status == 403 ? ["Content-Length": "9999999"] : ["Content-Type": "application/json"], body)
            }
            do {
                _ = try await client.companyBoardPage(companyID: companyID, cursor: nil, isCurrent: { true })
                XCTFail("page \(status) must be refused")
            } catch { XCTAssertTrue(error is CompanyBoardRefused, "page \(status): \(error)") }
            do {
                _ = try await client.companyBoardCard(companyID: companyID, cardID: cardID, isCurrent: { true })
                XCTFail("card \(status) must be refused")
            } catch { XCTAssertTrue(error is CompanyBoardRefused, "card \(status): \(error)") }
            do {
                _ = try await client.companyBoardCommand(companyID: companyID, command: command, isCurrent: { true })
                XCTFail("command \(status) must be refused")
            } catch { XCTAssertTrue(error is CompanyBoardRefused, "command \(status): \(error)") }
        }
        BoardURLProtocol.state.handler = { _ in (503, [:], Data()) }
        do {
            _ = try await client.companyBoardPage(companyID: companyID, cursor: nil, isCurrent: { true })
            XCTFail("503 is an outage")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .transportUnavailable)
        }

        // The gate is honoured before anything is sent, and a bad cursor is never sent.
        let sent = BoardURLProtocol.state.requestCount
        do {
            _ = try await client.companyBoardPage(companyID: companyID, cursor: nil, isCurrent: { false })
            XCTFail("A closed gate must not dispatch")
        } catch {}
        do {
            _ = try await client.companyBoardPage(companyID: companyID, cursor: "a/b", isCurrent: { true })
            XCTFail("A bad cursor must not dispatch")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest)
        }
        // A read never carries a body and a command always does.
        do {
            _ = try await client.companyBoardHTTP(companyID: companyID, route: .page(cursor: nil),
                                                  body: Data("{}".utf8), isCurrent: { true })
            XCTFail("A read with a body must be refused")
        } catch { XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest) }
        do {
            _ = try await client.companyBoardHTTP(companyID: companyID, route: .commands, body: nil,
                                                  isCurrent: { true })
            XCTFail("A command without a body must be refused")
        } catch { XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest) }
        XCTAssertEqual(BoardURLProtocol.state.requestCount, sent)
    }

    @MainActor
    func testGenericCompanyTransportCannotReachBoardOrItsOtherRoutes() async throws {
        let client = makeClient()
        let company = try Self.id(Self.companyA)
        // Board's own routes need the Board header and no company wire; the
        // routes the phone never speaks are not company paths at all.
        for suffix in ["board", "board/commands", "board/cards/\(Self.cardA)", "board/revision", "board/search",
                       "board/execution-capability", "board/cards/\(Self.cardA)/activity",
                       "board/cards/\(Self.cardA)/executions", "board/cards/not-a-card", "board/x/y"] {
            let url = try client.companyURL(company, suffix: suffix)
            for method in ["GET", "POST", "PATCH", "DELETE"] {
                do {
                    _ = try await client.companyData(url: url, method: method,
                                                     body: method == "GET" ? nil : Data("{}".utf8))
                    XCTFail("Unexpected \(method) to \(suffix)")
                } catch {}
                do {
                    _ = try await client.companyData(url: url, method: method,
                                                     body: method == "GET" ? nil : Data("{}".utf8),
                                                     extraHeaders: ["X-Atum-Company-Board": "1.1"])
                    XCTFail("Unexpected \(method) to \(suffix) with the header")
                } catch {}
            }
        }
        XCTAssertEqual(BoardURLProtocol.state.requestCount, 0)

        // The page query is fixed: open cards, a full page, an optional cursor, in order.
        let valid = [URLQueryItem(name: "includeArchived", value: "false"), URLQueryItem(name: "limit", value: "100")]
        XCTAssertTrue(NativeDomainClient.isCompanyBoardPageQuery(valid, raw: "includeArchived=false&limit=100"))
        XCTAssertTrue(NativeDomainClient.isCompanyBoardPageQuery(
            valid + [URLQueryItem(name: "cursor", value: "Y2FyZHM6MTAw")],
            raw: "includeArchived=false&limit=100&cursor=Y2FyZHM6MTAw"))
        for (items, raw) in [
            ([URLQueryItem(name: "includeArchived", value: "true"), valid[1]], "includeArchived=true&limit=100"),
            ([valid[1], valid[0]], "limit=100&includeArchived=false"),
            (valid + [URLQueryItem(name: "ownerMemberRef", value: Self.owner)],
             "includeArchived=false&limit=100&ownerMemberRef=\(Self.owner)"),
            (valid + [URLQueryItem(name: "cursor", value: "a b")], "includeArchived=false&limit=100&cursor=a%20b"),
            ([valid[0]], "includeArchived=false"),
        ] {
            XCTAssertFalse(NativeDomainClient.isCompanyBoardPageQuery(items, raw: raw), raw)
        }
    }

    // MARK: - Store scope & races

    @MainActor
    func testCompanyAThenPersonalThenBWithDelayedAnswerNeverLeaks() async throws {
        let a = try Self.id(Self.companyA), b = try Self.id(Self.companyB)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)

        store.select(companyID: a)
        let aRead = try XCTUnwrap(store.scheduleRefresh())
        XCTAssertEqual(store.state(for: Self.companyA), .loading)
        await api.waitForPageCalls(1)

        store.select(companyID: nil) // Personal
        XCTAssertNil(store.active)
        XCTAssertEqual(store.state(for: Self.companyA), .unavailable)
        XCTAssertEqual(store.state(for: nil), .unavailable)

        store.select(companyID: b)
        let bRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForPageCalls(2)
        try api.answerPage(b, with: .success(page(company: Self.companyB, cards: [
            cardObject(id: "0b0b0b0b-0000-4000-8000-000000000101", company: Self.companyB, title: "B task"),
        ])))
        await bRead.value
        XCTAssertEqual(store.snapshot(for: Self.companyB)?.cards.map(\.title), ["B task"])

        // A's late answer lands only under A's key.
        try api.answerPage(a, with: .success(page(cards: [cardObject()])))
        await aRead.value
        XCTAssertEqual(store.activeCompanyID, b)
        XCTAssertEqual(store.snapshot(for: Self.companyB)?.cards.map(\.title), ["B task"])
        XCTAssertNil(store.snapshot(for: Self.companyA))

        store.select(companyID: nil)
        XCTAssertNil(store.active)
        store.select(companyID: a)
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards.map(\.id), [Self.cardA])
        XCTAssertEqual(store.state(for: Self.companyB), .unavailable, "only the open company is ever shown")
    }

    @MainActor
    func testAccountSwitchAndSignOutWipeCacheAndDropInFlightReads() async throws {
        let a = try Self.id(Self.companyA)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let first = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForPageCalls(1)
        try api.answerPage(a, with: .success(page(cards: [cardObject()])))
        await first.value
        XCTAssertNotNil(store.snapshot(for: Self.companyA))

        // Account switch wipes at once; the prior account's in-flight answer is dropped.
        let stale = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForPageCalls(2)
        let generation = store.generation
        let api2 = DeferredBoardAPI()
        store.bind(accountID: "account-2", api: api2)
        XCTAssertTrue(stale.isCancelled)
        XCTAssertGreaterThan(store.generation, generation)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertNil(store.active)
        store.select(companyID: a)
        XCTAssertEqual(store.state(for: Self.companyA), .unavailable, "the prior account's cache is gone")
        try api.answerPage(a, with: .success(page(cards: [cardObject()])))
        await stale.value
        XCTAssertNil(store.active, "a prior account's answer must not land")

        // A command in flight across a sign-out is dropped, not reconciled.
        let next = try XCTUnwrap(store.scheduleRefresh())
        await api2.waitForPageCalls(1)
        try api2.answerPage(a, with: .success(page(cards: [cardObject()])))
        await next.value
        let card = try XCTUnwrap(store.snapshot(for: Self.companyA)?.cards.first)
        api2.holdCommands = true
        let pending = Task { await store.patchCard(card, CompanyBoardPatch(priority: .low)) }
        await api2.waitForCommandCalls(1)
        store.signOut()
        try api2.answerCommand(with: .success(.applied(self.card(cardObject { $0["priority"] = "low"; $0["revision"] = 6 }),
                                                       duplicate: false)))
        let outcome = await pending.value
        XCTAssertEqual(outcome, .dropped)
        XCTAssertNil(store.accountID)
        store.select(companyID: a)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertNil(store.active)
        XCTAssertNil(store.scheduleRefresh())
        let afterSignOut = await store.createCard(title: "Late")
        XCTAssertEqual(afterSignOut, .failed)
    }

    @MainActor
    func testQueuedReadCannotBorrowReplacementAccountOrClient() async throws {
        let a = try Self.id(Self.companyA)
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: makeClient())
        for account in ["account-2", "account-2"] {
            store.select(companyID: a)
            let read = try XCTUnwrap(store.scheduleRefresh())
            store.bind(accountID: account, api: makeClient())
            store.select(companyID: a)
            await read.value
            XCTAssertTrue(read.isCancelled)
            XCTAssertEqual(BoardURLProtocol.state.requestCount, 0)
            XCTAssertNil(store.active)
        }
    }

    @MainActor
    func testRefusalShowsUnavailableAndOutageKeepsTheLastGoodBoard() async throws {
        let a = try Self.id(Self.companyA)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)

        // A first read that fails, either way, is the honest unavailable state.
        for failure in [CompanyBoardRefused(), URLError(.notConnectedToInternet)] as [any Error] {
            let read = try XCTUnwrap(store.scheduleRefresh())
            try api.answerPageWhenAsked(a, with: .failure(failure))
            await read.value
            XCTAssertEqual(store.state(for: Self.companyA), .unavailable, "\(failure)")
        }

        // A good read, then an outage: the board stays with a warning.
        var read = try XCTUnwrap(store.scheduleRefresh())
        XCTAssertEqual(store.state(for: Self.companyA), .unavailable, "a retry keeps the unavailable page, no flicker")
        try await api.answer(a, page(cards: [cardObject()]))
        await read.value
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.refreshFailed, false)
        read = try XCTUnwrap(store.scheduleRefresh())
        try api.answerPageWhenAsked(a, with: .failure(NativeDomainClientFailure.transportUnavailable))
        await read.value
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards.map(\.id), [Self.cardA])
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.refreshFailed, true)

        // A refusal after that (access removed) hides it.
        read = try XCTUnwrap(store.scheduleRefresh())
        try api.answerPageWhenAsked(a, with: .failure(CompanyBoardRefused()))
        await read.value
        XCTAssertEqual(store.state(for: Self.companyA), .unavailable)
    }

    @MainActor
    func testRefreshFollowsCursorsAndKeepsOnePageOfEachCard() async throws {
        let a = try Self.id(Self.companyA)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let second = "77000000-0000-4000-8000-000000000012"
        api.pageHandler = { _, cursor in
            if cursor == nil {
                return try self.page(cards: [self.cardObject()], nextCursor: "cGFnZTI")
            }
            XCTAssertEqual(cursor, "cGFnZTI")
            return try self.page(cards: [self.cardObject(), self.cardObject(id: second, title: "Second")])
        }
        await store.refreshNow()
        XCTAssertEqual(api.cursors, [nil, "cGFnZTI"])
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards.map(\.id), [Self.cardA, second])
    }

    @MainActor
    func testConflictReconcilesTheCardInPlaceAndAppliedCommandsUpdateTheBoard() async throws {
        let a = try Self.id(Self.companyA)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let other = "77000000-0000-4000-8000-000000000012"
        api.pageHandler = { _, _ in
            try self.page(cards: [self.cardObject(id: other, title: "Other"), self.cardObject()])
        }
        await store.refreshNow()
        let card = try XCTUnwrap(store.snapshot(for: Self.companyA)?.card(id: Self.cardA))

        // Stale revision: the frozen conflict's current card replaces ours in place.
        api.commandHandler = { _, command in
            XCTAssertEqual(command.expectedRevision, 5)
            return try CompanyBoardCommandResult.decode(self.fixtureData("stale-conflict.response.json"))
        }
        let conflict = await store.patchCard(card, CompanyBoardPatch(priority: .urgent))
        guard case let .conflict(current) = conflict else { return XCTFail("expected a conflict") }
        XCTAssertEqual(current.revision, 6)
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards.map(\.id), [other, Self.cardA])
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.card(id: Self.cardA)?.revision, 6)
        XCTAssertNil(store.snapshot(for: Self.companyA)?.card(id: Self.cardA)?.description)

        // The next command sends the reconciled revision, even from the old card value.
        api.commandHandler = { _, command in
            XCTAssertEqual(command.expectedRevision, 6)
            return .applied(try self.card(self.cardObject { $0["revision"] = 7; $0["status"] = "blocked" }),
                            duplicate: false)
        }
        let moved = await store.patchCard(card, CompanyBoardPatch(status: .blocked))
        XCTAssertEqual(moved, .applied(try self.card(cardObject { $0["revision"] = 7; $0["status"] = "blocked" })))
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards(in: .blocked, owner: nil).map(\.id), [Self.cardA])

        // Create lands on top with the fresh card ID the command carried.
        var createdID: NativeID?
        api.commandHandler = { _, command in
            guard case let .create(title) = command.operation else { throw CompanyBoardRefused() }
            XCTAssertEqual(title, "Draft the brief")
            XCTAssertNil(command.expectedRevision)
            createdID = command.cardID
            return .applied(try self.card(self.cardObject(id: command.cardID.rawValue, title: title, revision: 1)),
                            duplicate: false)
        }
        let created = await store.createCard(title: "  Draft the brief \n")
        guard case let .applied(newCard) = created else { return XCTFail("expected applied") }
        XCTAssertEqual(newCard.cardID, createdID)
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards.first?.title, "Draft the brief")

        // Archive removes it, and an older page cannot bring it back.
        api.commandHandler = { _, command in
            XCTAssertEqual(command.expectedRevision, 7)
            return .applied(try self.card(self.cardObject { $0["revision"] = 8; $0["archived"] = true }),
                            duplicate: false)
        }
        let latest = try XCTUnwrap(store.snapshot(for: Self.companyA)?.card(id: Self.cardA))
        _ = await store.archiveCard(latest)
        XCTAssertNil(store.snapshot(for: Self.companyA)?.card(id: Self.cardA))
        await store.refreshNow()
        XCTAssertNil(store.snapshot(for: Self.companyA)?.card(id: Self.cardA), "a stale page resurrected it")
        XCTAssertNotNil(store.snapshot(for: Self.companyA)?.card(id: other))

        // A refusal changes nothing; a checklist tick flips the item it names.
        api.commandHandler = { _, _ in throw CompanyBoardRefused() }
        let otherCard = try XCTUnwrap(store.snapshot(for: Self.companyA)?.card(id: other))
        let failed = await store.toggleChecklistItem(otherCard, item: otherCard.checklist[1])
        XCTAssertEqual(failed, .failed)
        api.commandHandler = { _, command in
            guard case let .checklist(_, .setDone(itemID, done)) = command.operation else { throw CompanyBoardRefused() }
            XCTAssertEqual(itemID, otherCard.checklist[1].itemID)
            XCTAssertTrue(done)
            return .applied(otherCard, duplicate: true)
        }
        _ = await store.toggleChecklistItem(otherCard, item: otherCard.checklist[1])
        XCTAssertEqual(api.commands.count, 6)
    }

    @MainActor
    func testAnswerForAnotherCompanyLandsOnlyUnderItsOwnKey() async throws {
        let a = try Self.id(Self.companyA), b = try Self.id(Self.companyB)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        api.pageHandler = { companyID, _ in
            companyID == a ? try self.page(cards: [self.cardObject()])
                : try self.page(company: Self.companyB, cards: [])
        }
        await store.refreshNow()
        let card = try XCTUnwrap(store.snapshot(for: Self.companyA)?.cards.first)
        api.holdCommands = true
        let pending = Task { await store.patchCard(card, CompanyBoardPatch(title: "Renamed")) }
        await api.waitForCommandCalls(1)
        store.select(companyID: nil)
        XCTAssertFalse(try XCTUnwrap(api.lastCommandGate)())
        store.select(companyID: b)
        await store.refreshNow()
        try api.answerCommand(with: .success(.applied(self.card(cardObject { $0["title"] = "Renamed"; $0["revision"] = 6 }),
                                                      duplicate: false)))
        let staleOutcome = await pending.value
        XCTAssertEqual(staleOutcome, .dropped)
        XCTAssertEqual(store.snapshot(for: Self.companyB)?.cards, [])
        store.select(companyID: a)
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards.first?.title, "Renamed")
        // A card from another company is never sent for the open one.
        let foreign = await store.patchCard(try self.card(cardObject { $0["companyId"] = Self.companyB }),
                                            CompanyBoardPatch(priority: .low))
        XCTAssertEqual(foreign, .failed)
    }

    @MainActor
    func testLoadCardForABoardLinkAddsItWithoutAPageRead() async throws {
        let a = try Self.id(Self.companyA)
        let api = DeferredBoardAPI()
        let store = CompanyBoardStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        api.pageHandler = { _, _ in try self.page(cards: []) }
        await store.refreshNow()
        let linked = "77000000-0000-4000-8000-000000000044"
        api.cardHandler = { _, cardID in try self.card(self.cardObject(id: cardID.rawValue, title: "Linked")) }
        let card = await store.loadCard(companyID: a, cardID: try Self.id(linked))
        XCTAssertEqual(card?.title, "Linked")
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.card(id: linked)?.title, "Linked")
        api.cardHandler = { _, _ in throw CompanyBoardRefused() }
        let missing = await store.loadCard(companyID: a, cardID: try Self.id("77000000-0000-4000-8000-000000000045"))
        XCTAssertNil(missing)
        let elsewhere = await store.loadCard(companyID: try Self.id(Self.companyB), cardID: try Self.id(linked))
        XCTAssertNil(elsewhere, "only the open company's links are read")
    }

    func testChannelCardWithBothFileVersionsAndCitedProvenance() throws {
        var value = try cardObject()
        let channel = "77000000-0000-4000-8000-000000000013"
        let instant = "2026-10-29T02:02:00.123456789Z"
        value["due"] = ["kind": "instant", "at": instant, "timeZone": "Asia/Ho_Chi_Minh", "originalText": "Now"]
        value["conversation"] = ["channelId": channel, "threadRootEventId": "$root"]
        value["publicationScope"] = ["kind": "channel", "channelId": channel, "historyScope": "shared",
                                     "admissionGeneration": 1, "scopeDigest": String(repeating: "a", count: 64)] as [String: Any]
        let modern = try XCTUnwrap((value["attachments"] as? [[String: Any]])?.first)
        var legacy = modern
        var file = try XCTUnwrap(legacy["file"] as? [String: Any])
        file["v"] = 1
        file["channel_id"] = channel
        file["audience"] = nil
        legacy["file"] = file
        legacy["attachmentId"] = "77000000-0000-4000-8000-000000000113"
        value["attachments"] = [modern, legacy]
        let citations: [[String: Any]] = [
            ["kind": "channel", "sourceId": Self.boardA, "channelId": channel,
             "eventId": "$original", "revisionEventId": "$edit", "at": instant],
            ["kind": "company_file", "sourceId": Self.cardA, "channelId": channel, "file": file],
            ["kind": "company_file", "sourceId": Self.companyA, "channelId": channel,
             "file": try XCTUnwrap(modern["file"])],
        ]
        value["citations"] = citations
        for (key, field) in [("fieldProvenance", "title"), ("extensionProvenance", "attachments")] {
            var fields = try XCTUnwrap(value[key] as? [String: Any])
            var source = try XCTUnwrap(fields[field] as? [String: Any])
            source["references"] = citations
            fields[field] = source
            value[key] = fields
        }
        let decoded = try XCTUnwrap(page(cards: [value]).cards.first)
        XCTAssertEqual(decoded.due?.kind, .instant)
        XCTAssertEqual(decoded.due?.value, instant)
        XCTAssertEqual(decoded.attachments.map(\.file.version), [2, 1])
        XCTAssertEqual(try CompanyBoardCommandResult.decode(data(appliedObject(value))).card, decoded)
    }

    @MainActor
    func testOnlyMatchingStaleProjectionIsAcceptedOnHTTPConflict() async throws {
        let client = makeClient()
        let company = try Self.id(Self.companyA)
        let command = try CompanyBoardCommand(cardID: Self.id(Self.cardA),
                                               operation: .archive(expectedRevision: 5))
        let conflict = try fixtureData("stale-conflict.response.json")
        for status in [200, 409] {
            BoardURLProtocol.state.handler = { _ in (status, ["Content-Type": "application/json"], conflict) }
            let result = try await client.companyBoardCommand(companyID: company, command: command, isCurrent: { true })
            guard case .conflict(_, 5, 6) = result else { return XCTFail("Missing current card") }
        }
        var mismatched = try object("stale-conflict.response.json")
        mismatched["expectedCardRevision"] = 4
        for invalid in [try data(appliedObject(cardObject())), try data(mismatched),
                        Data(#"{"schemaVersion":1,"error":{"code":"conflict"}}"#.utf8)] {
            BoardURLProtocol.state.handler = { _ in (409, ["Content-Type": "application/json"], invalid) }
            do {
                _ = try await client.companyBoardCommand(companyID: company, command: command, isCurrent: { true })
                XCTFail("409 without a matching stale projection")
            } catch { XCTAssertTrue(error is CompanyBoardRefused) }
        }
    }

    @MainActor
    func testDeniedCardAndCommandInvalidateEvenDuringRefresh() async throws {
        let api = DeferredBoardAPI(), store = CompanyBoardStore()
        let a = try Self.id(Self.companyA)
        store.bind(accountID: "a", api: api)
        store.select(companyID: a)
        let original = try page(cards: [cardObject()])
        let item = try XCTUnwrap(original.cards.first)
        for command in [true, false] {
            api.pageHandler = { _, _ in original }
            await store.refreshNow()
            api.pageHandler = nil
            let count = api.pageCalls
            let read = try XCTUnwrap(store.scheduleRefresh())
            await api.waitForPageCalls(count + 1)
            if command {
                api.commandHandler = { _, _ in throw CompanyBoardRefused(accessDenied: true) }
                _ = await store.archiveCard(item)
            } else {
                api.cardHandler = { _, _ in throw CompanyBoardRefused(accessDenied: true) }
                _ = await store.loadCard(companyID: a, cardID: item.cardID)
            }
            XCTAssertEqual(store.state(for: Self.companyA), .unavailable)
            try api.answerPage(a, with: .success(original))
            await read.value
            XCTAssertEqual(store.state(for: Self.companyA), .unavailable)
        }
    }

    @MainActor
    func testStaleRefreshCannotLoseCreateOrResurrectArchiveThroughLink() async throws {
        let api = DeferredBoardAPI(), store = CompanyBoardStore()
        let a = try Self.id(Self.companyA)
        store.bind(accountID: "a", api: api)
        store.select(companyID: a)
        let empty = try page(cards: [])
        api.pageHandler = { _, _ in empty }
        await store.refreshNow()
        api.pageHandler = nil
        let read = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForPageCalls(2)
        api.commandHandler = { _, command in
            .applied(try self.card(self.cardObject(id: command.cardID.rawValue)), duplicate: false)
        }
        guard case let .applied(created) = await store.createCard(title: "Draft") else { return XCTFail() }
        try api.answerPage(a, with: .success(empty))
        await read.value
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards, [created])
        api.commandHandler = { _, command in
            guard case let .checklist(5, .add(_, text, order)) = command.operation else { throw CompanyBoardRefused() }
            XCTAssertEqual(text, "Next")
            XCTAssertEqual(order, created.checklist.count)
            return .applied(created, duplicate: false)
        }
        let added = await store.addChecklistItem(created, text: " Next ")
        XCTAssertEqual(added, .applied(created))
        api.commandHandler = { _, _ in
            .applied(try self.card(self.cardObject(id: created.id, revision: 6, archived: true)), duplicate: false)
        }
        _ = await store.archiveCard(created)
        api.cardHandler = { _, _ in created }
        let stale = await store.loadCard(companyID: a, cardID: created.cardID)
        XCTAssertNil(stale)
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.cards, [])
    }

    @MainActor
    func testCancelledReadAndReplacedPageCannotDispatchOrOverwriteRefreshedText() async throws {
        let api = DeferredBoardAPI(), store = CompanyBoardStore()
        let a = try Self.id(Self.companyA)
        store.bind(accountID: "a", api: api)
        store.select(companyID: a)
        let read = try XCTUnwrap(store.scheduleRefresh())
        read.cancel()
        await read.value
        XCTAssertFalse(store.activeLoading)
        XCTAssertEqual(api.pageCalls, 0)
        let generation = store.generation
        let original = try card(cardObject())
        let edited = try page(cards: [cardObject(id: Self.cardA, title: "New", revision: 6)])
        api.pageHandler = { _, _ in edited }
        await store.refreshNow()
        let stale = await store.patchCard(original, CompanyBoardPatch(title: "Older draft"))
        XCTAssertEqual(stale, .conflict(try XCTUnwrap(edited.cards.first)))
        XCTAssertTrue(api.commands.isEmpty)
        store.select(companyID: try Self.id(Self.companyB))
        XCTAssertFalse(store.isCurrent(companyID: Self.companyA, generation: generation))
        store.bind(accountID: "a", api: DeferredBoardAPI())
        store.select(companyID: a)
        XCTAssertFalse(store.isCurrent(companyID: Self.companyA, generation: generation))
        await store.refreshNow(for: Self.companyA, generation: generation)
        XCTAssertNil(store.active)
    }

    @MainActor
    func testLinkedCardCannotLandAfterSameCompanyClientReplacement() async throws {
        let api = DeferredBoardAPI(), store = CompanyBoardStore()
        let a = try Self.id(Self.companyA)
        store.bind(accountID: "a", api: api)
        store.select(companyID: a)
        let empty = try page(cards: [])
        api.pageHandler = { _, _ in empty }
        await store.refreshNow()
        let oldCard = try card(cardObject())
        api.cardHandler = { [weak api] _, _ in
            store.bind(accountID: "a", api: DeferredBoardAPI())
            store.select(companyID: a)
            XCTAssertFalse(try XCTUnwrap(api?.lastCardGate)())
            return oldCard
        }
        let result = await store.loadCard(companyID: a, cardID: oldCard.cardID)
        XCTAssertNil(result)
        XCTAssertNil(store.active)
    }

    // MARK: - Snapshot

    func testColumnsMineAndArchivedCards() throws {
        let page = try page(cards: [
            cardObject(),
            cardObject(id: "77000000-0000-4000-8000-000000000012", status: "done", owners: [Self.teammate]),
            cardObject(id: "77000000-0000-4000-8000-000000000013", status: "suggested", owners: []),
            cardObject(id: "77000000-0000-4000-8000-000000000014", status: "blocked", archived: true),
        ])
        let snapshot = CompanyBoardSnapshot(board: page.board, cards: page.cards)
        XCTAssertEqual(snapshot.cards.count, 3, "archived cards are never drawn")
        XCTAssertEqual(snapshot.columns(owner: nil), CompanyBoardColumn.allCases)
        XCTAssertEqual(snapshot.columns(owner: Self.owner), [.toDo, .inProgress, .blocked, .done],
                       "Suggested shows only while it holds a card")
        XCTAssertEqual(snapshot.cards(owner: Self.owner).map(\.id), [Self.cardA])
        XCTAssertEqual(snapshot.cards(in: .done, owner: Self.teammate).count, 1)
        XCTAssertEqual(snapshot.cards(in: .done, owner: Self.owner).count, 0)
        XCTAssertEqual(CompanyBoardColumn.accepted, [.toDo, .inProgress, .blocked, .done])
        XCTAssertEqual(CompanyBoardPriority.allCases, [.urgent, .high, .normal, .low])
    }

    // MARK: - Copy & App Review terms

    func testCopyTableIsCompleteInEveryLocaleAndVerbatim() {
        for key in CompanyBoardCopy.Key.allCases {
            let row = CompanyBoardCopy.tables[key]
            XCTAssertEqual(Set(row?.keys ?? [:].keys), Set(CompanyBoardCopy.locales), key.rawValue)
            for locale in CompanyBoardCopy.locales {
                let value = CompanyBoardCopy.text(key, locale: locale)
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale) \(key)")
                XCTAssertNotEqual(value, key.rawValue, "\(locale) \(key)")
                XCTAssertFalse(value.contains("!") || value.contains("'") || value.contains("..."), "\(locale) \(key)")
            }
        }
        XCTAssertEqual(CompanyBoardCopy.Key.allCases.count, 28)
        XCTAssertEqual(CompanyBoardCopy.text(.columnToDo, locale: "zh"), "待办")
        XCTAssertEqual(CompanyBoardCopy.text(.columnToDo, locale: "zh-Hant"), "待辦")
        XCTAssertEqual(CompanyBoardCopy.text(.columnToDo, locale: "vi"), "Cần làm")
        XCTAssertEqual(CompanyBoardCopy.text(.columnToDo, locale: "fr"), "To do")
        XCTAssertEqual(CompanyBoardCopy.text(.acceptToDo, locale: "en"), "Accept to To do")
        XCTAssertEqual(CompanyBoardCopy.text(.actionFailed, locale: "en"), "Couldn\u{2019}t save changes.")
        XCTAssertEqual(CompanyBoardCopy.text(.loadingBoard, locale: "ja"), "ボードを読み込み中\u{2026}")
        XCTAssertEqual(CompanyBoardCopy.text(.conflictRefreshed, locale: "vi"),
                       "Thẻ vừa được người khác cập nhật. Đang hiển thị bản mới nhất.")
        XCTAssertEqual(CompanyBoardCopy.column(.inProgress, locale: "ja"), "進行中")
        XCTAssertEqual(CompanyBoardCopy.priority(.normal, locale: "vi"), "Bình thường")
        XCTAssertEqual(CompanyBoardCopy.priority(.urgent, locale: "zh-Hans"), "紧急")
    }

    /// The upload gate's own HARD_BANNED and WATCH lists, read from
    /// `scripts/verify-app-review-bundle.py` so this test never drifts from it.
    private static func reviewTerms() throws -> [String] {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/verify-app-review-bundle.py")
        let source = try String(contentsOf: script, encoding: .utf8)
        var terms: [String] = []
        for name in ["HARD_BANNED", "WATCH"] {
            let start = try XCTUnwrap(source.range(of: "\n\(name) = [")?.upperBound, name)
            let end = try XCTUnwrap(source[start...].range(of: "]")?.lowerBound, name)
            let list = source[start..<end]
            let found = list.split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                .filter { $0.offset % 2 == 1 }.map { String($0.element) }
            XCTAssertGreaterThan(found.count, 10, name)
            XCTAssertFalse(found.contains { $0.contains(",") || $0.trimmingCharacters(in: .whitespaces).isEmpty }, name)
            terms += found
        }
        return terms.map { $0.lowercased() }
    }

    func testCopyFixturesAndSourcesCarryNoAppReviewTerms() throws {
        let reviewTerms = try Self.reviewTerms()
        for key in CompanyBoardCopy.Key.allCases {
            for locale in CompanyBoardCopy.locales {
                let value = CompanyBoardCopy.text(key, locale: locale).lowercased()
                for term in reviewTerms {
                    XCTAssertFalse(value.contains(term), "\(locale) \(key) contains \(term)")
                }
            }
        }
        let directory = try Self.fixtureDirectory()
        let fixtures = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(fixtures.count, 14)
        var texts = try fixtures.map {
            ($0, try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8))
        }
        // The new Swift sources, models, store, copy, views and this test file.
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        for path in ["Sources/AtumNativeAPI/CompanyBoard.swift", "Sources/AtumNativeAPI/CompanyBoardStore.swift",
                     "Sources/AtumNativeAPI/CompanyBoardCopy.swift", "App/Company/CompanyBoardViews.swift"] {
            texts.append((path, try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)))
        }
        for (name, text) in texts {
            let lowered = text.lowercased()
            for term in reviewTerms {
                XCTAssertFalse(lowered.contains(term), "\(name) contains \(term)")
            }
        }
    }
}

// MARK: - Test doubles

/// Holds page reads until the test answers them (or answers at once with
/// `pageHandler`); commands answer from `commandHandler` or wait while held.
@MainActor
private final class DeferredBoardAPI: CompanyBoardAPI {
    private var pages = [(companyID: NativeID, continuation: CheckedContinuation<CompanyBoardPage, any Error>?)]()
    private var queued = [NativeID: Result<CompanyBoardPage, any Error>]()
    private var heldCommand: CheckedContinuation<CompanyBoardCommandResult, any Error>?
    private(set) var pageCalls = 0
    private(set) var cursors = [String?]()
    private(set) var commands = [CompanyBoardCommand]()
    var pageHandler: ((NativeID, String?) throws -> CompanyBoardPage)?
    var cardHandler: ((NativeID, NativeID) throws -> CompanyBoardCard)?
    var commandHandler: ((NativeID, CompanyBoardCommand) throws -> CompanyBoardCommandResult)?
    var holdCommands = false
    var lastCommandGate: NativeDispatchGate?
    var lastCardGate: NativeDispatchGate?

    func companyBoardPage(companyID: NativeID, cursor: String?,
                          isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardPage {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        pageCalls += 1
        cursors.append(cursor)
        if let pageHandler { return try pageHandler(companyID, cursor) }
        if let answer = queued.removeValue(forKey: companyID) { return try answer.get() }
        return try await withCheckedThrowingContinuation { continuation in
            pages.append((companyID, continuation))
        }
    }

    func companyBoardCard(companyID: NativeID, cardID: NativeID,
                          isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardCard {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        lastCardGate = isCurrent
        guard let cardHandler else { throw CompanyBoardRefused() }
        return try cardHandler(companyID, cardID)
    }

    func companyBoardCommand(companyID: NativeID, command: CompanyBoardCommand,
                             isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardCommandResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        lastCommandGate = isCurrent
        commands.append(command)
        if holdCommands {
            return try await withCheckedThrowingContinuation { heldCommand = $0 }
        }
        guard let commandHandler else { throw CompanyBoardRefused() }
        return try commandHandler(companyID, command)
    }

    /// A read counts once it has parked its continuation (same main-actor turn).
    func waitForPageCalls(_ count: Int) async {
        while pageCalls < count { await Task.yield() }
    }

    func waitForCommandCalls(_ count: Int) async {
        while commands.count < count || (holdCommands && heldCommand == nil) { await Task.yield() }
    }

    func answerPage(_ companyID: NativeID, with outcome: Result<CompanyBoardPage, any Error>) throws {
        let slot = try XCTUnwrap(pages.indices.first {
            pages[$0].companyID == companyID && pages[$0].continuation != nil
        })
        let continuation = try XCTUnwrap(pages[slot].continuation)
        pages[slot].continuation = nil
        continuation.resume(with: outcome)
    }

    /// Answers the next read for `companyID`, whether it has been asked yet or not.
    func answerPageWhenAsked(_ companyID: NativeID, with outcome: Result<CompanyBoardPage, any Error>) throws {
        if pages.contains(where: { $0.companyID == companyID && $0.continuation != nil }) {
            try answerPage(companyID, with: outcome)
        } else {
            queued[companyID] = outcome
        }
    }

    func answer(_ companyID: NativeID, _ page: CompanyBoardPage) async throws {
        try answerPageWhenAsked(companyID, with: .success(page))
    }

    func answerCommand(with outcome: Result<CompanyBoardCommandResult, any Error>) throws {
        let continuation = try XCTUnwrap(heldCommand)
        heldCommand = nil
        continuation.resume(with: outcome)
    }
}

private final class BoardURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: ((URLRequest) -> (Int, [String: String], Data))?
    private var _requestCount = 0

    var handler: ((URLRequest) -> (Int, [String: String], Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requestCount: Int { lock.withLock { _requestCount } }

    func handle(_ request: URLRequest) -> (Int, [String: String], Data) {
        let handler = lock.withLock { () -> ((URLRequest) -> (Int, [String: String], Data))? in
            _requestCount += 1
            return _handler
        }
        return handler?(request) ?? (500, [:], Data())
    }

    func reset() {
        lock.withLock {
            _handler = nil
            _requestCount = 0
        }
    }
}

private final class BoardURLProtocol: URLProtocol {
    static let state = BoardURLProtocolState()

    /// URLSession hands a protocol the body as a stream.
    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, headers, body) = Self.state.handle(request)
        let url = request.url ?? URL(string: "https://api.atumplatform.com")!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
