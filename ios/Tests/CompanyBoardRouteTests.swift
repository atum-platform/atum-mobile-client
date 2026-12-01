import Foundation
import XCTest
@testable import AtumNativeAPI

// The company board's client module through the real `NativeDomainClient`
// transport and approved-URL check, with a stub protocol: routes, the 1.1
// header and its fallback to 1, request/answer binding and refusals.

@MainActor final class CompanyBoardRouteTests: XCTestCase {
    private typealias Fixture = BoardFixture

    override func tearDown() {
        BoardRouteProtocol.reset()
        super.tearDown()
    }

    private func client() -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in "token" }, protocolClasses: [BoardRouteProtocol.self])
    }

    private func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testTheListIsReadIn11AtTheDesktopsRoute() async throws {
        BoardRouteProtocol.reply = { _ in (200, Data(Fixture.pageJSON([Fixture.Card()]).utf8)) }
        let (page, profile) = try await client().companyBoardPage(companyID: Fixture.company, cursor: nil,
                                                                  ownerMemberRef: Fixture.me, profile: .v1_1)
        XCTAssertEqual(page.cards.count, 1)
        XCTAssertEqual(profile, .v1_1)
        let request = try XCTUnwrap(BoardRouteProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/" + Fixture.company + "/board")
        XCTAssertEqual(query(request), ["due": "all", "includeArchived": "false", "limit": "100",
                                        "ownerMemberRef": Fixture.me])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Company-Board"), "1.1")
        XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "the board has its own negotiation")
    }

    func testAShellWithout11IsAskedAgainIn1() async throws {
        BoardRouteProtocol.reply = { request in
            request.value(forHTTPHeaderField: "X-Atum-Company-Board") == "1.1"
                ? (400, Data(#"{"schemaVersion":1,"error":{"code":"invalid"}}"#.utf8))
                : (200, Data(Fixture.pageJSON([{ var card = Fixture.Card(); card.v11 = false; return card }()]).utf8))
        }
        let (page, profile) = try await client().companyBoardPage(companyID: Fixture.company, cursor: nil,
                                                                  ownerMemberRef: nil, profile: .v1_1)
        XCTAssertEqual(profile, .v1)
        XCTAssertNil(page.cards.first?.priority)
        XCTAssertEqual(BoardRouteProtocol.requests.count, 2)
        let retry = try XCTUnwrap(BoardRouteProtocol.requests.last)
        XCTAssertNil(retry.value(forHTTPHeaderField: "X-Atum-Company-Board"))
        XCTAssertNil(query(retry)["limit"], "the 1 list takes no limit")
    }

    func testAPageForAnotherCompanyIsRefused() async throws {
        BoardRouteProtocol.reply = { _ in (200, Data(Fixture.pageJSON([Fixture.Card()], company: Fixture.otherCompany).utf8)) }
        do {
            _ = try await client().companyBoardPage(companyID: Fixture.company, cursor: nil, ownerMemberRef: nil,
                                                    profile: .v1_1)
            XCTFail("a board for another company is not adopted")
        } catch let failure as CompanyBoardFailure {
            XCTAssertEqual(failure, .invalid)
        }
    }

    func testRefusalsAreTypedByStatus() async throws {
        for (status, expected) in [(403, CompanyBoardFailure.denied), (404, .missing), (503, .unavailable),
                                   (429, .limited)] {
            BoardRouteProtocol.reset()
            BoardRouteProtocol.reply = { _ in (status, Data(#"{"schemaVersion":1,"error":{"code":"x"}}"#.utf8)) }
            do {
                _ = try await client().companyBoardCard(companyID: Fixture.company, cardID: Fixture.cardA,
                                                        profile: .v1_1)
                XCTFail("status \(status) is a refusal")
            } catch let failure as CompanyBoardFailure {
                XCTAssertEqual(failure, expected, "status \(status)")
            }
            XCTAssertEqual(BoardRouteProtocol.requests.count, 1, "only 400/406/426 fall back")
        }
    }

    func testACardAndItsHistoryAreReadForTheCardAsked() async throws {
        BoardRouteProtocol.reply = { request in
            request.url!.path.hasSuffix("/activity")
                ? (200, Data(Fixture.activityJSON().utf8))
                : (200, Data(Fixture.cardJSON(Fixture.Card()).utf8))
        }
        let card = try await client().companyBoardCard(companyID: Fixture.company, cardID: Fixture.cardA, profile: .v1_1)
        XCTAssertEqual(card.id, Fixture.cardA)
        XCTAssertEqual(BoardRouteProtocol.requests.last?.url?.path,
                       "/api/matrix/v1/companies/" + Fixture.company + "/board/cards/" + Fixture.cardA)
        let history = try await client().companyBoardActivity(companyID: Fixture.company, cardID: Fixture.cardA, cursor: nil)
        XCTAssertEqual(history.events.count, 1)
        let request = try XCTUnwrap(BoardRouteProtocol.requests.last)
        XCTAssertEqual(request.url?.path,
                       "/api/matrix/v1/companies/" + Fixture.company + "/board/cards/" + Fixture.cardA + "/activity")
        XCTAssertEqual(query(request), ["limit": "100"])
        do {
            _ = try await client().companyBoardCard(companyID: Fixture.company, cardID: Fixture.cardB, profile: .v1_1)
            XCTFail("an answer for another card is refused")
        } catch let failure as CompanyBoardFailure {
            XCTAssertEqual(failure, .invalid)
        }
    }

    func testACommandPostsTheExpectedRevisionAndAdoptsTheAnswer() async throws {
        var after = Fixture.Card()
        after.status = "done"
        after.revision = 4
        BoardRouteProtocol.reply = { _ in (200, Data(Fixture.appliedJSON(after).utf8)) }
        let command = CompanyBoardCommand(requestID: Fixture.request, cardID: Fixture.cardA, expectedRevision: 3,
                                          change: .status(.done))
        let outcome = try await client().companyBoardCommand(companyID: Fixture.company, command: command,
                                                             profile: .v1_1)
        guard case let .applied(card) = outcome else { return XCTFail("applied") }
        XCTAssertEqual(card.status, .done)
        let request = try XCTUnwrap(BoardRouteProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/" + Fixture.company + "/board/commands")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body(of: request))) as? [String: Any])
        XCTAssertEqual(sent["requestId"] as? String, Fixture.request)
        XCTAssertEqual(sent["expectedCardRevision"] as? Int, 3)
    }

    func testAStaleCommandComesBackAsAConflict() async throws {
        var current = Fixture.Card()
        current.revision = 7
        BoardRouteProtocol.reply = { _ in (200, Data(Fixture.conflictJSON(current, expected: 3).utf8)) }
        let command = CompanyBoardCommand(requestID: Fixture.request, cardID: Fixture.cardA, expectedRevision: 3,
                                          change: .status(.blocked))
        guard case let .conflict(card) = try await client().companyBoardCommand(companyID: Fixture.company,
                                                                                 command: command, profile: .v1_1)
        else { return XCTFail("conflict") }
        XCTAssertEqual(card?.revision, 7)

        BoardRouteProtocol.reset()
        BoardRouteProtocol.reply = { _ in (409, Data(#"{"schemaVersion":1,"error":{"code":"conflict"}}"#.utf8)) }
        guard case .conflict(nil) = try await client().companyBoardCommand(companyID: Fixture.company,
                                                                           command: command, profile: .v1)
        else { return XCTFail("a 1 conflict asks for a fresh read") }
    }

    func testAnAppliedAnswerForAnotherCardIsRefused() async throws {
        var wrong = Fixture.Card()
        wrong.id = Fixture.cardB
        BoardRouteProtocol.reply = { _ in (200, Data(Fixture.appliedJSON(wrong).utf8)) }
        let command = CompanyBoardCommand(requestID: Fixture.request, cardID: Fixture.cardA, expectedRevision: 3,
                                          change: .status(.blocked))
        do {
            _ = try await client().companyBoardCommand(companyID: Fixture.company, command: command, profile: .v1_1)
            XCTFail("refused")
        } catch let failure as CompanyBoardFailure {
            XCTAssertEqual(failure, .invalid)
        }
    }

    func testNoConnectionIsOffline() async throws {
        BoardRouteProtocol.reply = nil
        do {
            _ = try await client().companyBoardCard(companyID: Fixture.company, cardID: Fixture.cardA, profile: .v1_1)
            XCTFail("offline")
        } catch let failure as CompanyBoardFailure {
            XCTAssertEqual(failure, .offline)
        }
    }
}

private final class BoardRouteProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) private static var observed: [URLRequest] = []

    static var reply: ((URLRequest) -> (Int, Data))? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }
    static var requests: [URLRequest] { lock.withLock { observed } }
    static func reset() { lock.withLock { handler = nil; observed = [] } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.atumplatform.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let action = Self.lock.withLock { () -> ((URLRequest) -> (Int, Data))? in
            Self.observed.append(request)
            return Self.handler
        }
        guard let action else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let (status, data) = action(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
