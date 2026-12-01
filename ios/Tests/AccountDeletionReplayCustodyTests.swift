import XCTest
import Foundation
@testable import AtumNativeAPI
import AtumPrototype

/// Fix round r19 (Sol review of `dadc7f85`, finding 2): a sent deletion
/// request whose answer was lost keeps its replay (the original bearer and
/// bytes) in custody, across closing the sheet and relaunching, until a
/// definite answer; the sheet for the same account resumes it, and the
/// signed-out welcome screen can replay it without a session.
@MainActor
final class AccountDeletionReplayCustodyTests: XCTestCase {
    private static let account = "@ana:atumplatform.com"
    private static let bearer = "mas_at_original-bearer"

    private func fixture(_ name: String) throws -> Data { try NativeDeletionFixtures().data(name) }
    private func reply(_ status: Int, _ name: String) throws -> AccountDeletionHTTPReply {
        AccountDeletionHTTPReply(status: status, body: try fixture(name))
    }
    private func makeService(custody: MemoryCustody? = nil) throws -> ReplayFakeService {
        let service = ReplayFakeService(status: try reply(200, "status-none.response.json"), bearer: Self.bearer)
        service.custody = custody
        return service
    }

    /// Confirm → lost answer: custody holds the bearer and the exact bytes
    /// that were sent, before the answer is known.
    func testLostAnswerLeavesTheBearerAndBytesInCustody() async throws {
        let custody = MemoryCustody()
        let service = try makeService(custody: custody)
        service.replies = [.failure(URLError(.timedOut))]
        let flow = AccountDeletionFlow(service: service, custody: custody, accountID: Self.account)
        await flow.load(); flow.proceed(); await flow.confirm()
        XCTAssertEqual(flow.step, .unconfirmed)
        let stored = try XCTUnwrap(custody.stored)
        XCTAssertEqual(stored.bearer, Self.bearer)
        XCTAssertEqual(stored.body, service.sent.first)
        XCTAssertEqual(stored.accountID, Self.account)
        XCTAssertEqual(service.custodyHeldAtFirstSend, true, "custody is taken before the first byte leaves")
        XCTAssertFalse(String(describing: stored).contains(Self.bearer))
        XCTAssertFalse(String(reflecting: stored).contains(Self.bearer))
    }

    /// Close the sheet (the flow is gone), reopen Account › Delete account…:
    /// the new flow resumes at `unconfirmed` without a status read, and Try
    /// again replays the same bytes on the same bearer through the replay
    /// client, not a newly opened channel.
    func testReopeningTheSheetResumesTheReplayAndSettlesIt() async throws {
        let custody = MemoryCustody()
        let first = try makeService()
        first.replies = [.success(AccountDeletionHTTPReply(status: 503, body: Data()))]
        let lost = AccountDeletionFlow(service: first, custody: custody, accountID: Self.account)
        await lost.load(); lost.proceed(); await lost.confirm()
        XCTAssertEqual(lost.step, .unconfirmed)
        let sentBytes = try XCTUnwrap(first.sent.first)

        let second = try makeService()
        var replayed: [AccountDeletionPendingRequest] = []
        let accepted = try reply(202, "accepted.response.json")
        let resumed = AccountDeletionFlow(service: second, custody: custody, accountID: Self.account,
                                          replay: { replayed.append($0); return accepted })
        await resumed.load()
        XCTAssertEqual(resumed.step, .unconfirmed)
        XCTAssertTrue(resumed.canReplay)
        XCTAssertEqual(second.statusReads, 0, "a fenced bearer can't read the status; custody comes first")
        await resumed.retry()
        guard case let .accepted(receipt) = resumed.step else { return XCTFail("\(resumed.step)") }
        XCTAssertEqual(replayed.map(\.body), [sentBytes])
        XCTAssertEqual(replayed.map(\.bearer), [Self.bearer])
        XCTAssertEqual(second.channelsOpened, 0)
        XCTAssertEqual(second.kept, [receipt])
        XCTAssertNil(custody.stored, "a receipt settles custody")
    }

    func testDefiniteAnswersClearCustodyAndRateLimitsKeepIt() async throws {
        let refused = AccountDeletionHTTPReply(status: 401, body: try JSONSerialization.data(withJSONObject: [
            "error": "matrix_401", "details": ["reason": "reauth_required"]]))
        for (answer, kept) in [(refused, false),
                               (AccountDeletionHTTPReply(status: 429, body: Data()), true),
                               (try reply(409, "error-already-requested.response.json"), false),
                               (try reply(202, "accepted.response.json"), false),
                               (AccountDeletionHTTPReply(status: 502, body: Data("<html>".utf8)), true)] {
            let custody = MemoryCustody()
            let service = try makeService()
            service.replies = [.success(answer)]
            let flow = AccountDeletionFlow(service: service, custody: custody, accountID: Self.account)
            await flow.load(); flow.proceed(); await flow.confirm()
            XCTAssertEqual(custody.stored != nil, kept, "HTTP \(answer.status)")
        }
    }

    /// Another account on this phone never sees (or replays) the request.
    func testAnotherAccountsSheetDoesNotResumeIt() async throws {
        let custody = MemoryCustody()
        custody.stored = AccountDeletionPendingRequest(bearer: Self.bearer, body: Data("{}".utf8),
                                                       accountID: "@other:atumplatform.com", savedAt: Date())
        let service = try makeService()
        let flow = AccountDeletionFlow(service: service, custody: custody, accountID: Self.account)
        await flow.load()
        guard case .disclosure = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertNotNil(custody.stored, "kept for the welcome screen")
        // Without an account ID (or custody) the flow behaves as before.
        let plain = AccountDeletionFlow(service: try makeService(), custody: custody)
        await plain.load()
        guard case .disclosure = plain.step else { return XCTFail("\(plain.step)") }
    }

    func testExpiredCustodyIsDropped() async throws {
        let custody = MemoryCustody()
        let saved = Date(timeIntervalSince1970: 1_000_000)
        custody.stored = AccountDeletionPendingRequest(bearer: Self.bearer, body: Data("{}".utf8),
                                                       accountID: Self.account, savedAt: saved)
        let flow = AccountDeletionFlow(service: try makeService(), custody: custody, accountID: Self.account,
                                       now: { saved.addingTimeInterval(AccountDeletionPendingRequest.maximumAge + 1) })
        await flow.load()
        guard case .disclosure = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertNil(custody.stored)
    }

    /// The welcome screen's replay, signed out: receipt kept and custody
    /// cleared on 202; a refusal clears it; an ambiguous answer keeps it.
    func testSignedOutReplaySettlesCustodyByTheAnswer() async throws {
        let request = try XCTUnwrap(AccountDeletionPendingRequest(bearer: Self.bearer, body: Data("{\"a\":1}".utf8),
                                                                  accountID: Self.account, savedAt: Date()))
        let accepted = try reply(202, "accepted.response.json")
        var receipts: [AccountDeletionReceipt] = []
        for (answer, expectKept) in [(Result<AccountDeletionHTTPReply, Error>.success(accepted), false),
                                     (.failure(URLError(.notConnectedToInternet)), true),
                                     (.success(AccountDeletionHTTPReply(status: 503, body: Data())), true),
                                     (.success(AccountDeletionHTTPReply(status: 429, body: Data())), true),
                                     (.success(try reply(409, "error-already-requested.response.json")), false)] {
            let custody = MemoryCustody()
            custody.stored = request
            let replay = AccountDeletionPendingReplay(custody: custody, keepReceipt: { receipts.append($0) },
                                                      send: { sent in
                XCTAssertEqual(sent, request)
                return try answer.get()
            })
            let outcome = await replay.replay(request)
            XCTAssertEqual(custody.stored != nil, expectKept, "\(outcome)")
        }
        XCTAssertEqual(receipts.count, 1)
    }

    func testReplayClientSendsOnlyTheStoredBearerAndBytes() throws {
        let body = Data(#"{"confirmation":"delete_account"}"#.utf8)
        let request = try XCTUnwrap(AccountDeletionPendingRequest(bearer: Self.bearer, body: body,
                                                                  accountID: Self.account, savedAt: Date()))
        let wire = AccountDeletionReplayClient.request(for: request)
        XCTAssertEqual(wire.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/account/deletion")
        XCTAssertEqual(wire.httpMethod, "POST")
        XCTAssertEqual(wire.httpBody, body)
        XCTAssertEqual(wire.value(forHTTPHeaderField: "Authorization"), "Bearer " + Self.bearer)
        XCTAssertFalse(wire.httpShouldHandleCookies)
    }

    func testKeychainEncodingRevalidatesOnRead() throws {
        let request = try XCTUnwrap(AccountDeletionPendingRequest(bearer: Self.bearer, body: Data("{}".utf8),
                                                                  accountID: Self.account,
                                                                  savedAt: Date(timeIntervalSince1970: 1_791_000_000)))
        let data = try AccountDeletionPendingKeychain.encode(request)
        XCTAssertEqual(AccountDeletionPendingKeychain.decode(data), request)
        XCTAssertNil(AccountDeletionPendingKeychain.decode(Data("{\"bearer\":\"\"}".utf8)))
        XCTAssertNil(AccountDeletionPendingKeychain.decode(Data(count: AccountDeletionPendingKeychain.maximumStoredBytes + 1)))
        let spaced = try JSONSerialization.data(withJSONObject: [
            "bearer": "a b", "body": Data("{}".utf8).base64EncodedString(), "accountID": Self.account, "savedAt": 1.0])
        XCTAssertNil(AccountDeletionPendingKeychain.decode(spaced))
        XCTAssertNil(AccountDeletionPendingRequest(bearer: Self.bearer, body: Data(), accountID: Self.account,
                                                   savedAt: Date()))
        XCTAssertNotEqual(AccountDeletionPendingKeychain.service, AccountDeletionReceiptKeychain.service)
    }
}

private final class MemoryCustody: AccountDeletionPendingCustody, @unchecked Sendable {
    var stored: AccountDeletionPendingRequest?
    func save(_ request: AccountDeletionPendingRequest) throws { stored = request }
    func load() -> AccountDeletionPendingRequest? { stored }
    func remove() { stored = nil }
}

@MainActor
private final class ReplayFakeService: AccountDeletionService {
    let statusReply: AccountDeletionHTTPReply
    let bearer: String
    var statusReads = 0
    var replies: [Result<AccountDeletionHTTPReply, Error>] = []
    var sent: [Data] = []
    var channelsOpened = 0
    var kept: [AccountDeletionReceipt] = []
    var custody: MemoryCustody?
    var custodyHeldAtFirstSend: Bool?

    init(status: AccountDeletionHTTPReply, bearer: String) { statusReply = status; self.bearer = bearer }

    func status() async throws -> AccountDeletionHTTPReply { statusReads += 1; return statusReply }
    func reauthenticate(nonce: String) async throws -> AccountDeletionReauthProof {
        AccountDeletionReauthProof(idToken: "header.payload.signature") {}
    }
    func openSubmission() async throws -> AccountDeletionSubmission {
        channelsOpened += 1
        return Channel(owner: self)
    }
    func keep(_ receipt: AccountDeletionReceipt) throws { kept.append(receipt) }

    @MainActor final class Channel: AccountDeletionSubmission {
        weak var owner: ReplayFakeService?
        init(owner: ReplayFakeService) { self.owner = owner }
        var replayBearer: String? { owner?.bearer }
        func send(_ body: Data) async throws -> AccountDeletionHTTPReply {
            guard let owner else { throw URLError(.cancelled) }
            if owner.sent.isEmpty { owner.custodyHeldAtFirstSend = owner.custody?.stored != nil }
            owner.sent.append(body)
            return try owner.replies.removeFirst().get()
        }
    }
}
