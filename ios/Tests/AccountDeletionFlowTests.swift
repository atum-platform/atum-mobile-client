import XCTest
import Foundation
@testable import AtumNativeAPI
import AtumPrototype

/// REL-DEL: the live flow's tolerant readers and state machine, over the
/// frozen `atum.account-deletion/1` fixtures the strict decoders also pin.
@MainActor
final class AccountDeletionFlowTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data { try NativeDeletionFixtures().data(name) }
    private func edited(_ name: String, _ edit: (inout [String: Any]) -> Void) throws -> Data {
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
        edit(&value)
        return try JSONSerialization.data(withJSONObject: value)
    }
    private func reply(_ status: Int, _ name: String) throws -> AccountDeletionHTTPReply {
        AccountDeletionHTTPReply(status: status, body: try fixture(name))
    }
    private static let token = String(repeating: "A", count: 43)

    // MARK: Tolerant readers

    func testStatusReadsTheDisclosureBalanceAndNonce() throws {
        let overview = try XCTUnwrap(AccountDeletionWire.overview(fixture("status-none.response.json")))
        XCTAssertEqual(overview.state, .none)
        XCTAssertEqual(overview.blockers, [])
        XCTAssertEqual(overview.availableProtons, 42_000)
        XCTAssertTrue(overview.refundEligible)
        XCTAssertEqual(overview.reauthNonce.count, 43)
        let none = try XCTUnwrap(AccountDeletionWire.overview(fixture("status-without-protons.response.json")))
        XCTAssertNil(none.availableProtons)
        XCTAssertFalse(none.refundEligible)
    }

    func testStatusToleratesFieldsAndCodesThisBuildDoesNotKnow() throws {
        let data = try edited("status-none.response.json") {
            $0["futureField"] = ["nested": true]
            var disclosure = $0["disclosure"] as! [String: Any]
            disclosure["deleted"] = ["account_profile", "a_new_category"]
            disclosure["timelineDays"] = 14
            $0["disclosure"] = disclosure
            $0["blockers"] = [["code": "a_new_blocker"]]
        }
        let overview = try XCTUnwrap(AccountDeletionWire.overview(data))
        XCTAssertEqual(overview.state, .blocked, "a blocker always blocks, whatever the state says")
        XCTAssertEqual(overview.blockers, [.other])
        // The strict contract decoder refuses the same bytes; the flow does not.
        XCTAssertThrowsError(try AccountDeletion.status(data))
    }

    func testBlockedStatusKeepsTheBlockerAndItsHTTPSAction() throws {
        let overview = try XCTUnwrap(AccountDeletionWire.overview(fixture("status-blocked.response.json")))
        XCTAssertEqual(overview.state, .blocked)
        XCTAssertEqual(overview.blockers, [.companyOwnerWithMembers])
        XCTAssertEqual(overview.blockerActionURL?.host, "account.atumplatform.com")
        let insecure = try edited("status-blocked.response.json") {
            $0["blockers"] = [["code": "company_owner_with_members", "actionUrl": "http://example.com"]]
        }
        XCTAssertNil(AccountDeletionWire.overview(insecure)?.blockerActionURL)
    }

    func testStatusWithoutANonceIsUnusableUnlessAlreadyUnderWay() throws {
        XCTAssertNil(AccountDeletionWire.overview(try edited("status-none.response.json") { $0["reauthNonce"] = nil }))
        XCTAssertNil(AccountDeletionWire.overview(try edited("status-none.response.json") { $0["reauthNonce"] = "short" }))
        let underway = try edited("status-none.response.json") { $0["reauthNonce"] = nil; $0["state"] = "in_progress" }
        XCTAssertEqual(AccountDeletionWire.overview(underway)?.state, .inProgress)
        XCTAssertNil(AccountDeletionWire.overview(Data("<html>".utf8)))
        XCTAssertNil(AccountDeletionWire.overview(try edited("status-none.response.json") { $0["state"] = "deactivated" }))
    }

    func testAcceptedBodyBecomesAReceiptOnlyWhenComplete() throws {
        let receipt = try XCTUnwrap(AccountDeletionWire.receipt(fixture("accepted.response.json")))
        let source = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("accepted.response.json")) as? [String: Any])
        XCTAssertEqual(receipt.requestID, source["requestId"] as? String)
        XCTAssertEqual(receipt.completesBy, 1_791_286_400_000)
        XCTAssertFalse(String(describing: receipt).contains(receipt.statusToken))
        XCTAssertFalse(String(reflecting: receipt).contains(receipt.statusToken))
        XCTAssertNil(AccountDeletionWire.receipt(try edited("accepted.response.json") { $0["statusToken"] = "x" }))
        XCTAssertNil(AccountDeletionWire.receipt(try edited("accepted.response.json") { $0["requestId"] = "NOT-A-UUID" }))
        XCTAssertNil(AccountDeletionWire.receipt(try edited("accepted.response.json") { $0["state"] = "completed" }))
        XCTAssertNotNil(AccountDeletionWire.receipt(try edited("accepted.response.json") { $0["extra"] = 1 }))
    }

    func testRefusalsSayNothingChangedOnlyWhenTheServerRefusedFirst() throws {
        // The fixture keeps an old server's retired blocker code: it still decodes, as
        // the generic blocked state.
        XCTAssertEqual(AccountDeletionWire.refusal(try reply(409, "error-blocked.response.json")),
                       .blocked([.other]))
        // The strict contract decoder reads the same retired code as a validated token.
        let strict = try AccountDeletion.failure(fixture("error-blocked.response.json"))
        XCTAssertEqual(strict.details?.blockers?.count, 1)
        XCTAssertNotEqual(strict.details?.blockers?.first, .companyOwnerWithMembers)
        XCTAssertNotEqual(strict.details?.blockers?.first, .purchaseReconciliationPending)
        for bad in ["", "Upper_case", "9starts_with_digit", "has-dash", String(repeating: "a", count: 65)] {
            XCTAssertNil(DeletionBlockerCode(rawValue: bad), bad)
        }
        XCTAssertNotNil(DeletionBlockerCode(rawValue: String(repeating: "a", count: 64)))
        XCTAssertEqual(AccountDeletionWire.refusal(try reply(409, "error-already-requested.response.json")),
                       .alreadyRequested)
        XCTAssertEqual(AccountDeletionWire.refusal(try reply(409, "error-request-conflict.response.json")),
                       .alreadyRequested)
        func envelope(_ status: Int, _ reason: String?) -> AccountDeletionHTTPReply {
            var body: [String: Any] = ["error": "matrix_\(status)"]
            if let reason { body["details"] = ["reason": reason] }
            return AccountDeletionHTTPReply(status: status, body: try! JSONSerialization.data(withJSONObject: body))
        }
        XCTAssertEqual(AccountDeletionWire.refusal(envelope(400, "invalid")), .failed)
        XCTAssertEqual(AccountDeletionWire.refusal(envelope(401, "reauth_required")), .reauthRequired)
        XCTAssertEqual(AccountDeletionWire.refusal(envelope(401, nil)), .failed)
        XCTAssertEqual(AccountDeletionWire.refusal(envelope(403, "reauth_subject_mismatch")), .wrongAccount)
        XCTAssertEqual(AccountDeletionWire.refusal(envelope(429, nil)), .rateLimited)
        // 503 can follow an accepted commit whose fence didn't finish: ambiguous.
        XCTAssertNil(AccountDeletionWire.refusal(envelope(503, "deletion_unavailable")))
        XCTAssertNil(AccountDeletionWire.refusal(AccountDeletionHTTPReply(status: 502, body: Data("<html>".utf8))))
        XCTAssertNil(AccountDeletionWire.refusal(envelope(409, "something_new")))
    }

    func testProgressReadsTheSignedOutReceiptRoute() throws {
        let receipt = try XCTUnwrap(AccountDeletionReceipt(requestID: "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d",
                                                           statusToken: Self.token, completesBy: 1))
        let request = try XCTUnwrap(AccountDeletionProgressClient.request(for: receipt))
        XCTAssertEqual(request.url?.absoluteString,
                       "https://api.atumplatform.com/api/public/v1/account-deletion/1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Deletion-Status"), Self.token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(request.httpShouldHandleCookies)

        guard case let .progress(running) = AccountDeletionProgressClient.interpret(try reply(200, "progress-in-progress.response.json"))
        else { return XCTFail("in progress") }
        XCTAssertEqual(running.state, .inProgress)
        XCTAssertEqual(running.stepsDone, 3)
        XCTAssertEqual(running.stepsTotal, 10)
        guard case let .progress(done) = AccountDeletionProgressClient.interpret(try reply(200, "progress-completed.response.json"))
        else { return XCTFail("completed") }
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(AccountDeletionProgressClient.interpret(AccountDeletionHTTPReply(status: 404, body: Data())), .tokenLost)
        XCTAssertEqual(AccountDeletionProgressClient.interpret(AccountDeletionHTTPReply(status: 503, body: Data())), .unavailable)
        XCTAssertEqual(AccountDeletionProgressClient.interpret(AccountDeletionHTTPReply(status: 200, body: Data("{}".utf8))),
                       .unavailable)
    }

    // MARK: State machine

    func testHappyPathTakesAFreshNonceSignsInAgainAndKeepsTheReceipt() async throws {
        let service = FakeService(statuses: [try reply(200, "status-none.response.json"),
                                             try reply(200, "status-none.response.json")])
        service.replies = [.success(try reply(202, "accepted.response.json"))]
        let flow = AccountDeletionFlow(service: service, makeKey: { "key-1" })
        await flow.load()
        guard case .disclosure = flow.step else { return XCTFail("\(flow.step)") }
        flow.proceed()
        guard case .confirm = flow.step else { return XCTFail("\(flow.step)") }
        await flow.confirm()
        guard case let .accepted(receipt) = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertEqual(service.statusReads, 2, "a new nonce right before the sign-in")
        XCTAssertEqual(service.reauthNonces.count, 1)
        XCTAssertEqual(service.kept, [receipt])
        XCTAssertEqual(service.discarded, 1, "the extra grant is thrown away after sending")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(service.sent.first)) as? [String: String])
        XCTAssertEqual(body, ["confirmation": "delete_account", "reauthIdToken": FakeService.idToken,
                              "idempotencyKey": "key-1"])
        // The strict contract decoder accepts exactly what the flow sends.
        XCTAssertNoThrow(try AccountDeletion.request(XCTUnwrap(service.sent.first)))
    }

    func testServerSwitchedOffOrMissingFallsBackToEmail() async throws {
        for status in [503, 404] {
            let service = FakeService(statuses: [AccountDeletionHTTPReply(status: status, body: Data())])
            let flow = AccountDeletionFlow(service: service)
            await flow.load()
            XCTAssertEqual(flow.step, .unavailable, "\(status)")
        }
        let unreadable = FakeService(statuses: [AccountDeletionHTTPReply(status: 200, body: Data("[]".utf8))])
        let flow = AccountDeletionFlow(service: unreadable)
        await flow.load()
        XCTAssertEqual(flow.step, .unavailable)
    }

    func testStatusFailureOffersTryAgain() async throws {
        let service = FakeService(statuses: [AccountDeletionHTTPReply(status: 500, body: Data())])
        let flow = AccountDeletionFlow(service: service)
        await flow.load()
        XCTAssertEqual(flow.step, .loadFailed)
        service.statusError = true
        await flow.load()
        XCTAssertEqual(flow.step, .loadFailed)
    }

    func testAnUnderwayOrBlockedAccountNeverReachesConfirm() async throws {
        let underway = FakeService(statuses: [try AccountDeletionHTTPReply(status: 200, body: edited("status-none.response.json") {
            $0["state"] = "in_progress"
        })])
        let flow = AccountDeletionFlow(service: underway)
        await flow.load()
        XCTAssertEqual(flow.step, .alreadyRequested)
        flow.proceed()
        await flow.confirm()
        XCTAssertEqual(flow.step, .alreadyRequested)
        XCTAssertEqual(underway.reauthNonces, [])

        let blocked = FakeService(statuses: [try reply(200, "status-blocked.response.json")])
        let other = AccountDeletionFlow(service: blocked)
        await other.load()
        guard case .blocked = other.step else { return XCTFail("\(other.step)") }
    }

    func testAmbiguousAnswerReplaysTheSameBytesOnTheSameChannel() async throws {
        let service = FakeService(statuses: [try reply(200, "status-none.response.json"),
                                             try reply(200, "status-none.response.json")])
        service.replies = [.failure(URLError(.timedOut)),
                           .success(AccountDeletionHTTPReply(status: 503, body: Data())),
                           .success(try reply(202, "accepted.response.json"))]
        let flow = AccountDeletionFlow(service: service)
        await flow.load(); flow.proceed(); await flow.confirm()
        XCTAssertEqual(flow.step, .unconfirmed)
        XCTAssertTrue(flow.canReplay)
        await flow.retry()
        XCTAssertEqual(flow.step, .unconfirmed)
        await flow.retry()
        guard case .accepted = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertEqual(service.sent.count, 3)
        XCTAssertEqual(Set(service.sent).count, 1, "every replay is byte-identical")
        XCTAssertEqual(service.channelsOpened, 1, "the bearer is captured once")
        XCTAssertEqual(service.reauthNonces.count, 1, "no second sign-in for a replay")
    }

    func testCancelledSignInRequestsNothing() async throws {
        let service = FakeService(statuses: [try reply(200, "status-none.response.json"),
                                             try reply(200, "status-none.response.json")])
        service.reauthFailure = .cancelled
        let flow = AccountDeletionFlow(service: service)
        await flow.load(); flow.proceed(); await flow.confirm()
        XCTAssertEqual(flow.step, .reauthCancelled)
        XCTAssertEqual(service.channelsOpened, 0)
        XCTAssertEqual(service.sent, [])
    }

    func testExpiredSignInStartsOverWithANewNonceAndKey() async throws {
        let status = try reply(200, "status-none.response.json")
        let service = FakeService(statuses: [status, status, status])
        let expired = AccountDeletionHTTPReply(status: 401, body: try JSONSerialization.data(withJSONObject: [
            "error": "matrix_401", "details": ["reason": "reauth_required"]]))
        service.replies = [.success(expired), .success(try reply(202, "accepted.response.json"))]
        var keys = ["first", "second"]
        let flow = AccountDeletionFlow(service: service, makeKey: { keys.removeFirst() })
        await flow.load(); flow.proceed(); await flow.confirm()
        XCTAssertEqual(flow.step, .refused(.reauthRequired))
        XCTAssertFalse(flow.canReplay)
        await flow.confirm()
        guard case .accepted = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertEqual(service.statusReads, 3)
        XCTAssertEqual(service.reauthNonces.count, 2)
        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: service.sent[1]) as? [String: String])
        XCTAssertEqual(second["idempotencyKey"], "second")
    }

    func testRateLimitKeepsTheBodyForAReplay() async throws {
        let service = FakeService(statuses: [try reply(200, "status-none.response.json"),
                                             try reply(200, "status-none.response.json")])
        service.replies = [.success(AccountDeletionHTTPReply(status: 429, body: Data())),
                           .success(try reply(202, "accepted.response.json"))]
        let flow = AccountDeletionFlow(service: service)
        await flow.load(); flow.proceed(); await flow.confirm()
        XCTAssertEqual(flow.step, .refused(.rateLimited))
        XCTAssertTrue(flow.canReplay)
        await flow.retry()
        guard case .accepted = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertEqual(service.sent[0], service.sent[1])
    }

    func testAcceptedStandsEvenWhenTheKeychainRefusesTheReceipt() async throws {
        let service = FakeService(statuses: [try reply(200, "status-none.response.json"),
                                             try reply(200, "status-none.response.json")])
        service.replies = [.success(try reply(202, "accepted.response.json"))]
        service.keepFails = true
        let flow = AccountDeletionFlow(service: service)
        await flow.load(); flow.proceed(); await flow.confirm()
        guard case .accepted = flow.step else { return XCTFail("\(flow.step)") }
        XCTAssertFalse(flow.canReplay)
    }

    func testUnreadableAcceptanceIsUnconfirmedNotAFreshRequest() async throws {
        let service = FakeService(statuses: [try reply(200, "status-none.response.json"),
                                             try reply(200, "status-none.response.json")])
        service.replies = [.success(AccountDeletionHTTPReply(status: 202, body: Data("{}".utf8)))]
        let flow = AccountDeletionFlow(service: service)
        await flow.load(); flow.proceed(); await flow.confirm()
        XCTAssertEqual(flow.step, .unconfirmed)
        XCTAssertTrue(flow.canReplay)
    }

    // MARK: Copy

    func testApprovedWordingCoversEveryLocaleAndOnlyTheThreeKeys() {
        XCTAssertEqual(Set(AccountDeletionPendingCopy.Key.allCases.map(\.exportKey)), [
            "src.matrix.mobile-copy.mobilePhoneCopy.deletionHelp",
            "src.matrix.mobile-copy.mobilePhoneCopy.deletionConfirmBody",
            "src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows0Detail",
        ])
        XCTAssertEqual(AccountDeletionPendingCopy.approvedAsExported.count, 4)
        for locale in AccountDeletionPendingCopy.locales {
            for key in AccountDeletionPendingCopy.Key.allCases {
                let value = AccountDeletionPendingCopy.text(key, locale: locale)
                XCTAssertFalse(value.isEmpty)
                XCTAssertNotEqual(value, key.rawValue, "\(locale) \(key)")
                if locale != "en" {
                    XCTAssertNotEqual(value, AccountDeletionPendingCopy.text(key, locale: "en"), "\(locale) \(key)")
                }
                // No economic math: no rates, currencies or paid/bonus split.
                for banned in ["VND", "₫", "$", "bonus", "%"] { XCTAssertFalse(value.contains(banned), "\(locale) \(key)") }
            }
        }
        XCTAssertNil(AccountDeletionPendingCopy.override(exportKey: "src.matrix.mobile-copy.mobilePhoneCopy.deletionTitle",
                                                         locale: "en"))
        XCTAssertEqual(AccountDeletionPendingCopy.override(exportKey: "src.matrix.mobile-copy.mobilePhoneCopy.deletionHelp",
                                                           locale: "fr"),
                       AccountDeletionPendingCopy.text(.help, locale: "en"))
    }
}

@MainActor
private final class FakeService: AccountDeletionService {
    static let idToken = "header.payload.signature"
    var statuses: [AccountDeletionHTTPReply]
    var statusError = false
    var statusReads = 0
    var reauthNonces: [String] = []
    var reauthFailure: AccountDeletionReauthFailure?
    var replies: [Result<AccountDeletionHTTPReply, Error>] = []
    var sent: [Data] = []
    var channelsOpened = 0
    var kept: [AccountDeletionReceipt] = []
    var keepFails = false
    var discarded = 0

    init(statuses: [AccountDeletionHTTPReply]) { self.statuses = statuses }

    func status() async throws -> AccountDeletionHTTPReply {
        statusReads += 1
        if statusError { throw URLError(.notConnectedToInternet) }
        return statuses.count > 1 ? statuses.removeFirst() : statuses[0]
    }
    func reauthenticate(nonce: String) async throws -> AccountDeletionReauthProof {
        reauthNonces.append(nonce)
        if let reauthFailure { throw reauthFailure }
        return AccountDeletionReauthProof(idToken: Self.idToken) { [weak self] in self?.discarded += 1 }
    }
    func openSubmission() async throws -> AccountDeletionSubmission {
        channelsOpened += 1
        return Channel(owner: self)
    }
    func keep(_ receipt: AccountDeletionReceipt) throws {
        if keepFails { throw AccountDeletionReceiptKeychainFailure(status: -25308) }
        kept.append(receipt)
    }

    @MainActor final class Channel: AccountDeletionSubmission {
        weak var owner: FakeService?
        init(owner: FakeService) { self.owner = owner }
        func send(_ body: Data) async throws -> AccountDeletionHTTPReply {
            guard let owner else { throw URLError(.cancelled) }
            owner.sent.append(body)
            return try owner.replies.removeFirst().get()
        }
    }
}
