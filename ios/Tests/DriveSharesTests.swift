import AtumChat
@testable import AtumNativeAPI
import Foundation
import XCTest

/// `atum.identity-forward/1` on the phone, against the platform's own
/// fixtures (`Fixtures/identity-forward-v1`, a verbatim copy of the pack).
@MainActor
final class DriveSharesTests: XCTestCase {
    private let grant = "91000000-0000-4000-8000-000000000001"
    private let request = "91000000-0000-4000-8000-0000000000a1"
    private let room = "!dmab0001:atum.test"
    private let userB = "@user-b1b2c3d4:atum.test"
    private let item = "a-space-id!8c1f4b7e-0000-4000-8000-000000000001"

    private func fixture(_ name: String) throws -> Data {
        let root = try XCTUnwrap(Bundle.module.url(forResource: "identity-forward-v1", withExtension: nil))
        return try Data(contentsOf: root.appendingPathComponent(name))
    }

    private func json(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func vectorMessage(_ name: String) throws -> NSDictionary {
        let vector = try json(fixture("vectors/forward-share.vector.json"))
        let messages = try XCTUnwrap(vector["messages"] as? NSDictionary)
        return try XCTUnwrap(messages[name] as? NSDictionary)
    }

    // MARK: Gate

    func testTheCapabilityIsOnOnlyWhenMeAdvertisesExactlyOne() {
        XCTAssertTrue(DriveShareWire.isAdvertised(["Atum-Identity-Forward": "1"]))
        XCTAssertTrue(DriveShareWire.isAdvertised(["atum-identity-forward": " 1 "]))
        XCTAssertFalse(DriveShareWire.isAdvertised([:]), "off in prod today: nothing shows")
        XCTAssertFalse(DriveShareWire.isAdvertised(["Atum-Identity-Forward": "0"]))
        XCTAssertFalse(DriveShareWire.isAdvertised(["Atum-Identity-Forward": "2"]))
        XCTAssertFalse(DriveShareWire.isAdvertised(["Atum-Identity-Forward": "1",
                                                    "atum-identity-forward": "1"]))
    }

    func testOnlyTheContractRoutesAreApproved() {
        let root = DriveShareWire.routeRoot
        XCTAssertTrue(DriveShareWire.isRoute(root + "/prepare", method: "POST"))
        XCTAssertTrue(DriveShareWire.isRoute(root + "/" + grant, method: "GET"))
        for action in ["confirm", "open", "revoke"] {
            XCTAssertTrue(DriveShareWire.isRoute(root + "/\(grant)/\(action)", method: "POST"))
            XCTAssertFalse(DriveShareWire.isRoute(root + "/\(grant)/\(action)", method: "GET"))
        }
        XCTAssertFalse(DriveShareWire.isRoute(root + "/prepare", method: "GET"))
        XCTAssertFalse(DriveShareWire.isRoute(root + "/\(grant)/content", method: "POST"))
        XCTAssertFalse(DriveShareWire.isRoute(root + "/NOT-A-UUID/open", method: "POST"))
        XCTAssertFalse(DriveShareWire.isRoute(root + "/\(grant)/open/x", method: "POST"))
        XCTAssertFalse(DriveShareWire.isRoute("/api/matrix/v1/drive-sharesX/prepare", method: "POST"))
    }

    // MARK: Requests

    func testRequestsEncodeToTheFixtures() throws {
        let requestID = try NativeID(request)
        let grantID = try NativeID(grant)
        let prepare = try DriveSharePrepareRequest(requestID: requestID, roomID: room, recipient: userB, itemID: item)
        XCTAssertEqual(try json(DriveShareWire.encode(prepare)), try json(fixture("fixtures/prepare.request.json")))
        XCTAssertEqual(try json(DriveShareWire.encode(prepare)), try vectorMessage("share.prepare.request"))

        let transaction = DriveShareWire.transactionID(for: requestID)
        XCTAssertEqual(transaction, "atum-ds-" + request)
        let confirm = try DriveShareConfirmRequest(grantID: grantID, roomID: room, eventID: "$confirmedEvent0001",
                                                   transactionID: transaction)
        XCTAssertEqual(try json(DriveShareWire.encode(confirm)), try json(fixture("fixtures/confirm.request.json")))

        XCTAssertEqual(try json(DriveShareWire.encode(DriveShareOpenRequest(grantID: grantID))),
                       try json(fixture("fixtures/open.request.json")))
        let revoke = DriveShareRevokeRequest(grantID: grantID,
                                             requestID: try NativeID("91000000-0000-4000-8000-0000000000a2"))
        XCTAssertEqual(try json(DriveShareWire.encode(revoke)), try json(fixture("fixtures/revoke.request.json")))
    }

    func testRequestsRefuseValuesOutsideTheContract() throws {
        let requestID = try NativeID(request)
        XCTAssertThrowsError(try DriveSharePrepareRequest(requestID: requestID, roomID: "dmab0001",
                                                          recipient: userB, itemID: item))
        XCTAssertThrowsError(try DriveSharePrepareRequest(requestID: requestID, roomID: room,
                                                          recipient: "user-b", itemID: item))
        XCTAssertThrowsError(try DriveSharePrepareRequest(requestID: requestID, roomID: room,
                                                          recipient: userB, itemID: "has space"))
        XCTAssertThrowsError(try DriveShareConfirmRequest(grantID: NativeID(grant), roomID: room,
                                                          eventID: "$e", transactionID: "atum-ds-short"))
    }

    func testEncodedRequestsNeverNameAForbiddenClientField() throws {
        let forbidden: Set<String> = ["owner", "principal", "grantor", "recipient", "recipientPrincipal", "payer",
                                      "spaceId", "space", "storage", "path", "url", "webDavUrl", "permissionId",
                                      "role", "rights", "opencloudUserId"]
        let prepare = try DriveSharePrepareRequest(requestID: NativeID(request), roomID: room,
                                                   recipient: userB, itemID: item)
        let keys = Set((try json(DriveShareWire.encode(prepare)).allKeys as? [String]) ?? [])
        XCTAssertTrue(keys.isDisjoint(with: forbidden))
        XCTAssertFalse(keys.contains { $0.lowercased().contains("token") || $0.lowercased().contains("secret") })
    }

    // MARK: Responses

    func testAcceptedResponsesDecode() throws {
        let prepared = try DriveSharePrepareResponse.decode(fixture("fixtures/prepare.response.json"))
        XCTAssertEqual(prepared.state, .prepared)
        XCTAssertEqual(prepared.grantID.rawValue, grant)
        XCTAssertEqual(prepared.transactionID, "atum-ds-" + request)
        XCTAssertFalse(prepared.replayed)
        // The event to send is the platform's, byte for byte in meaning.
        XCTAssertEqual(try json(prepared.eventContent), try json(fixture("fixtures/event.content.json")))

        let confirmed = try DriveShareConfirmResponse.decode(fixture("fixtures/confirm.response.json"))
        XCTAssertEqual(confirmed.revision, 2)

        let opened = try DriveShareOpenResponse.decode(fixture("fixtures/open.response.json"))
        XCTAssertEqual(opened.name, "Q4 budget.pdf")
        XCTAssertEqual(opened.size, 482_113)
        XCTAssertEqual(opened.contentType, "application/pdf")
        XCTAssertEqual(opened.expiresAtMilliseconds - opened.issuedAtMilliseconds, 120_000)

        let revoked = try DriveShareRevokeResponse.decode(fixture("fixtures/revoke.response.json"))
        XCTAssertEqual(revoked.state, .revoked)
        XCTAssertEqual(revoked.revision, 3)

        let recipient = try DriveShareReceipt.decode(fixture("fixtures/receipt.recipient.json"))
        XCTAssertEqual(recipient.role, .recipient)
        XCTAssertEqual(recipient.name, "Q4 budget.pdf")
        let grantor = try DriveShareReceipt.decode(fixture("fixtures/receipt.grantor.json"))
        XCTAssertEqual(grantor.state, .revoked)
        XCTAssertEqual(grantor.endedAtMilliseconds, 1_764_547_205_000)

        let list = try DriveShareList.decode(fixture("fixtures/list.response.json"))
        XCTAssertEqual(list.items, [grantor])
        XCTAssertNil(list.nextCursor)
    }

    func testRejectedResponsesAreRefused() throws {
        XCTAssertThrowsError(try DriveSharePrepareResponse.decode(fixture("fixtures/prepare-bad-transaction.response.json")))
        XCTAssertThrowsError(try DriveSharePrepareResponse.decode(
            fixture("fixtures/prepare-event-other-grant.response.json"))) {
            XCTAssertEqual($0 as? ContractViolation, .invariant)
        }
        XCTAssertThrowsError(try DriveShareOpenResponse.decode(fixture("fixtures/open-leaks-webdav.response.json"))) {
            XCTAssertEqual($0 as? ContractViolation, .forbiddenField)
        }
        XCTAssertThrowsError(try DriveShareOpenResponse.decode(fixture("fixtures/open-long-stream-grant.response.json"))) {
            XCTAssertEqual($0 as? ContractViolation, .invariant)
        }
        XCTAssertThrowsError(try DriveShareReceipt.decode(fixture("fixtures/receipt-unknown-state.json")))
    }

    func testRefusalsReadTheEnvelopeAgainstTheStatus() throws {
        let unavailable = DriveShareRefusal.decode(status: 404, body: try fixture("fixtures/error.share-unavailable.response.json"))
        XCTAssertEqual(unavailable.reason, .shareUnavailable)
        let exists = DriveShareRefusal.decode(status: 409, body: try fixture("fixtures/error.grant-exists.response.json"))
        XCTAssertEqual(exists.reason, .grantExists)
        XCTAssertEqual(exists.grantID?.rawValue, grant)
        // A status that disagrees with the body keeps the status alone (§8).
        let mismatch = DriveShareRefusal.decode(status: 403, body: try fixture("fixtures/error.share-unavailable.response.json"))
        XCTAssertNil(mismatch.reason)
        XCTAssertEqual(mismatch.status, 403)
        XCTAssertNil(DriveShareRefusal.decode(status: 503, body: Data("not json".utf8)).reason)
    }

    // MARK: Room event

    func testTheRoomEventCarriesOnlyTheGrant() throws {
        let marker = try XCTUnwrap(ChatDriveShare.parse(json: String(decoding: fixture("fixtures/event.content.json"),
                                                                    as: UTF8.self)))
        XCTAssertEqual(marker.grantID, grant)
        XCTAssertEqual(marker.kind, .file)
        for rejected in ["event-with-url", "event-with-name", "event-with-extra-key", "event-with-token"] {
            let text = String(decoding: try fixture("fixtures/\(rejected).content.json"), as: UTF8.self)
            XCTAssertNil(ChatDriveShare.parse(json: text), rejected)
        }
        // The full event shape (content inside) reads the same.
        let event = "{\"type\":\"m.room.message\",\"content\":"
            + String(decoding: try fixture("fixtures/event.content.json"), as: UTF8.self) + "}"
        XCTAssertEqual(ChatDriveShare.parse(json: event), marker)
    }

    func testAShareEventIsNeverForwarded() throws {
        let content = String(decoding: try fixture("fixtures/event.content.json"), as: UTF8.self)
        let event = "{\"type\":\"m.room.message\",\"sender\":\"@user-a1b2c3d4:atum.test\",\"content\":\(content)}"
        XCTAssertThrowsError(try ForwardContent(originalEvent: event, latestEvent: event))
    }

    // MARK: Card states

    func testCardStatesComeFromTheReceiptOrItsRefusal() throws {
        let recipient = try DriveShareReceipt.decode(fixture("fixtures/receipt.recipient.json"))
        let active = DriveShareCardState.from(recipient)
        XCTAssertEqual(active, .active(name: "Q4 budget.pdf", role: .recipient))
        XCTAssertTrue(active.allowsOpen)
        XCTAssertFalse(active.allowsStopSharing)

        let grantor = try DriveShareReceipt.decode(fixture("fixtures/receipt.grantor.json"))
        XCTAssertEqual(DriveShareCardState.from(grantor), .revoked(name: "Q4 budget.pdf"))
        XCTAssertFalse(DriveShareCardState.from(grantor).allowsStopSharing)
        XCTAssertTrue(DriveShareCardState.active(name: nil, role: .grantor).allowsStopSharing)
        XCTAssertTrue(DriveShareCardState.pending(name: nil).allowsStopSharing)

        // C with a copied event, or B after A revoked (vector scenarios).
        let c = DriveShareFailure.refused(DriveShareRefusal(status: 404, reason: .shareUnavailable))
        XCTAssertEqual(DriveShareCardState.from(c), .unavailable)
        let revoked = DriveShareFailure.refused(DriveShareRefusal(status: 410, reason: .shareRevoked))
        XCTAssertEqual(DriveShareCardState.from(revoked), .revoked(name: nil))
        let gone = DriveShareFailure.refused(DriveShareRefusal(status: 404, reason: .itemUnavailable))
        XCTAssertEqual(DriveShareCardState.from(gone), .unavailable)
        let down = DriveShareFailure.refused(DriveShareRefusal(status: 503, reason: .providerUnavailable))
        XCTAssertEqual(DriveShareCardState.from(down), .failed)
        XCTAssertEqual(DriveShareCardState.from(DriveShareFailure.unavailable), .failed)
    }

    // MARK: Send: idempotency and the outbox

    private final class Recorder {
        var prepares = [DriveSharePrepareRequest]()
        var sends = [(room: String, transaction: String, content: Data)]()
        var confirms = [DriveShareConfirmRequest]()
        var prepareFailures = [Error]()
        var sendFailures = [Error]()
        var confirmFailures = [Error]()
    }

    private func steps(_ recorder: Recorder, prepared: DriveSharePrepareResponse) -> DriveShareSendSteps {
        DriveShareSendSteps(
            prepare: { request in
                recorder.prepares.append(request)
                if !recorder.prepareFailures.isEmpty { throw recorder.prepareFailures.removeFirst() }
                return prepared
            },
            sendEvent: { room, transaction, content in
                recorder.sends.append((room, transaction, content))
                if !recorder.sendFailures.isEmpty { throw recorder.sendFailures.removeFirst() }
                return "$confirmedEvent0001"
            },
            confirm: { request in
                recorder.confirms.append(request)
                if !recorder.confirmFailures.isEmpty { throw recorder.confirmFailures.removeFirst() }
                return try DriveShareConfirmResponse.decode(self.fixture("fixtures/confirm.response.json"))
            })
    }

    private func defaults() -> UserDefaults {
        let name = "DriveSharesTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testRetriesCreateOneShareWithOneTransaction() async throws {
        let store = defaults()
        let outbox = DriveShareOutbox(defaults: store)
        outbox.beginAccountScope("@user-a1b2c3d4:atum.test")
        let recorder = Recorder()
        let prepared = try DriveSharePrepareResponse.decode(fixture("fixtures/prepare.response.json"))
        var minted = 0
        let sender = DriveShareSender(outbox: outbox, steps: steps(recorder, prepared: prepared), newRequestID: {
            minted += 1
            return try! NativeID(minted == 1 ? self.request : "91000000-0000-4000-8000-0000000000ff")
        })

        // 1. The prepare's reply is lost: kept, nothing sent.
        recorder.prepareFailures = [DriveShareFailure.unavailable]
        var outcome = await sender.share(itemID: item, roomID: room, recipient: userB)
        XCTAssertEqual(outcome, .retryLater)
        XCTAssertEqual(outbox.entries.count, 1)
        XCTAssertTrue(recorder.sends.isEmpty)

        // 2. A repeat tap is the same request; the Matrix send's reply is lost.
        recorder.sendFailures = [DriveShareFailure.unavailable]
        outcome = await sender.share(itemID: item, roomID: room, recipient: userB)
        XCTAssertEqual(outcome, .retryLater)

        // 3. A restart: a fresh outbox reads the same entry and resumes it.
        let reopened = DriveShareOutbox(defaults: store)
        reopened.beginAccountScope("@user-a1b2c3d4:atum.test")
        XCTAssertEqual(reopened.entries.first?.grantID, grant)
        let resumed = DriveShareSender(outbox: reopened, steps: steps(recorder, prepared: prepared))
        await resumed.resume()
        XCTAssertTrue(reopened.entries.isEmpty)

        XCTAssertEqual(minted, 1, "one request ID for the whole share")
        XCTAssertEqual(Set(recorder.prepares.map(\.requestId.rawValue)), [request])
        XCTAssertEqual(recorder.prepares.count, 2, "the second prepare replays; it is not a new grant")
        XCTAssertEqual(Set(recorder.sends.map(\.transaction)), ["atum-ds-" + request])
        XCTAssertEqual(recorder.sends.count, 2, "the resend reuses the transaction, so Matrix returns one event")
        XCTAssertEqual(try json(recorder.sends[0].content), try json(fixture("fixtures/event.content.json")))
        XCTAssertEqual(recorder.confirms.count, 1)
        XCTAssertEqual(try json(DriveShareWire.encode(recorder.confirms[0])),
                       try json(fixture("fixtures/confirm.request.json")))
    }

    func testAnExistingGrantSendsNothing() async throws {
        let outbox = DriveShareOutbox(defaults: defaults())
        outbox.beginAccountScope("@user-a1b2c3d4:atum.test")
        let recorder = Recorder()
        let exists = DriveShareRefusal.decode(status: 409, body: try fixture("fixtures/error.grant-exists.response.json"))
        recorder.prepareFailures = [DriveShareFailure.refused(exists)]
        let sender = DriveShareSender(outbox: outbox, steps: steps(recorder, prepared: try DriveSharePrepareResponse.decode(
            fixture("fixtures/prepare.response.json"))))
        let outcome = await sender.share(itemID: item, roomID: room, recipient: userB)
        XCTAssertEqual(outcome, .alreadyShared(grantID: try NativeID(grant)))
        XCTAssertTrue(recorder.sends.isEmpty)
        XCTAssertTrue(outbox.entries.isEmpty)
    }

    func testAnUnconfirmedDeliveryResendsTheSameTransaction() async throws {
        let outbox = DriveShareOutbox(defaults: defaults())
        outbox.beginAccountScope("@user-a1b2c3d4:atum.test")
        let recorder = Recorder()
        recorder.confirmFailures = [DriveShareFailure.refused(DriveShareRefusal(status: 409, reason: .deliveryUnconfirmed))]
        let sender = DriveShareSender(outbox: outbox, steps: steps(recorder, prepared: try DriveSharePrepareResponse.decode(
            fixture("fixtures/prepare.response.json"))), newRequestID: { try! NativeID(self.request) })
        let first = await sender.share(itemID: item, roomID: room, recipient: userB)
        XCTAssertEqual(first, .retryLater)
        XCTAssertNil(outbox.entries.first?.eventID)
        let second = await sender.share(itemID: item, roomID: room, recipient: userB)
        XCTAssertEqual(second, .shared(grantID: try NativeID(grant)))
        XCTAssertEqual(recorder.sends.map(\.transaction), ["atum-ds-" + request, "atum-ds-" + request])
        XCTAssertEqual(recorder.prepares.count, 1)
    }

    func testADefinitiveRefusalClearsTheEntry() async throws {
        let outbox = DriveShareOutbox(defaults: defaults())
        outbox.beginAccountScope("@user-a1b2c3d4:atum.test")
        let recorder = Recorder()
        recorder.prepareFailures = [DriveShareFailure.refused(DriveShareRefusal(status: 403, reason: .roomNotDirect))]
        let sender = DriveShareSender(outbox: outbox, steps: steps(recorder, prepared: try DriveSharePrepareResponse.decode(
            fixture("fixtures/prepare.response.json"))))
        let outcome = await sender.share(itemID: item, roomID: room, recipient: userB)
        XCTAssertEqual(outcome, .refused(.roomNotDirect))
        XCTAssertTrue(outbox.entries.isEmpty)
    }

    func testTheOutboxIsAccountScoped() {
        let store = defaults()
        let outbox = DriveShareOutbox(defaults: store)
        outbox.beginAccountScope("@a:atum.test")
        outbox.upsert(DriveShareOutboxEntry(requestID: try! NativeID(request), roomID: room, recipient: userB,
                                            itemID: item))
        outbox.beginAccountScope("@b:atum.test")
        XCTAssertTrue(outbox.entries.isEmpty)
        outbox.beginAccountScope("@a:atum.test")
        XCTAssertEqual(outbox.entries.count, 1)
        outbox.endAccountScope()
        XCTAssertTrue(outbox.entries.isEmpty)
    }

    // MARK: Open: ranged download inside the grant

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("drive-share-test-" + UUID().uuidString)
    }

    private func range(_ answer: Range<Int64>, size: Int64, fill: UInt8 = 7) -> DriveShareRangeAnswer {
        DriveShareRangeAnswer(status: 206,
                              headers: ["Content-Range": "bytes \(answer.lowerBound)-\(answer.upperBound - 1)/\(size)"],
                              body: Data(repeating: fill, count: answer.count))
    }

    func testOpenDownloadsEveryRangeAndChecksTheSize() async throws {
        let opened = try DriveShareOpenResponse.decode(fixture("fixtures/open.response.json"))
        var ranges = [Range<Int64>]()
        let download = DriveShareDownload(
            open: { opened },
            fetch: { grantValue, range in
                XCTAssertEqual(grantValue, opened.streamGrant)
                ranges.append(range)
                return self.range(range, size: opened.size)
            },
            now: { Date(timeIntervalSince1970: TimeInterval(opened.issuedAtMilliseconds) / 1000) },
            chunk: 200_000)
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await download.run(to: file)
        XCTAssertEqual(result.name, "Q4 budget.pdf")
        XCTAssertEqual(ranges, [0..<200_000, 200_000..<400_000, 400_000..<482_113])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber, 482_113)
    }

    func testARevokeBetweenRangesStopsTheNextOneAndKeepsNothing() async throws {
        let opened = try DriveShareOpenResponse.decode(fixture("fixtures/open.response.json"))
        var opens = 0
        var fetches = 0
        let download = DriveShareDownload(
            open: {
                opens += 1
                if opens == 1 { return opened }
                throw DriveShareFailure.refused(DriveShareRefusal(status: 410, reason: .shareRevoked))
            },
            fetch: { _, range in
                fetches += 1
                if fetches == 1 { return self.range(range, size: opened.size) }
                return DriveShareRangeAnswer(status: 403, headers: [:], body: Data(
                    "{\"schemaVersion\":1,\"error\":\"matrix_403\",\"reason\":\"revision_stale\"}".utf8))
            },
            now: { Date(timeIntervalSince1970: TimeInterval(opened.issuedAtMilliseconds) / 1000) },
            chunk: 200_000)
        let file = temporaryFile()
        do {
            _ = try await download.run(to: file)
            XCTFail("a revoked share must not finish")
        } catch {
            XCTAssertEqual(DriveShareCardState.from(error), .revoked(name: nil))
        }
        XCTAssertEqual(opens, 2, "the stale grant opens again, which says why")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "no partial copy stays behind")
    }

    func testALapsingGrantOpensAgainBeforeTheNextRange() async throws {
        let opened = try DriveShareOpenResponse.decode(fixture("fixtures/open.response.json"))
        var clock = opened.issuedAtMilliseconds
        var opens = 0
        let download = DriveShareDownload(
            open: { opens += 1; return opened },
            fetch: { _, range in
                clock += 119_000  // each range takes most of the window
                return self.range(range, size: opened.size)
            },
            now: { Date(timeIntervalSince1970: TimeInterval(clock) / 1000) },
            chunk: 300_000)
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await download.run(to: file)
        XCTAssertEqual(opens, 2)
    }

    func testAWholeBodyAnswerIsAcceptedOnlyWhole() async throws {
        let opened = try DriveShareOpenResponse.decode(fixture("fixtures/open.response.json"))
        let whole = DriveShareDownload(
            open: { opened },
            fetch: { _, _ in DriveShareRangeAnswer(status: 200, headers: [:], body: Data(count: Int(opened.size))) },
            now: { Date(timeIntervalSince1970: TimeInterval(opened.issuedAtMilliseconds) / 1000) })
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await whole.run(to: file)

        let short = DriveShareDownload(
            open: { opened },
            fetch: { _, _ in DriveShareRangeAnswer(status: 200, headers: [:], body: Data(count: 10)) },
            now: { Date(timeIntervalSince1970: TimeInterval(opened.issuedAtMilliseconds) / 1000) })
        do {
            _ = try await short.run(to: file)
            XCTFail("a short body must fail")
        } catch {
            XCTAssertEqual(error as? DriveShareFailure, .invalidResponse)
        }
    }

    func testTheIngressRequestCarriesOnlyTheStreamGrant() throws {
        let opened = try DriveShareOpenResponse.decode(fixture("fixtures/open.response.json"))
        let request = try DriveShareIngress.request(grantID: opened.grantID, streamGrant: opened.streamGrant,
                                                    range: 0..<1_024)
        XCTAssertEqual(request.url?.absoluteString,
                       "https://drive.atumplatform.com/atum/drive-shares/\(grant)/content")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Drive-Share-Grant"), opened.streamGrant)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-1023")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertThrowsError(try DriveShareIngress.request(grantID: opened.grantID, streamGrant: "short",
                                                           range: 0..<1))
    }

    func testTheEventGoesOutWithTheDeterministicTransaction() throws {
        let content = try DriveSharePrepareResponse.decode(fixture("fixtures/prepare.response.json")).eventContent
        let put = try DriveShareMatrixSend.request(homeserver: "https://chat.atum.test", accessToken: "abc",
                                                   roomID: room, transactionID: "atum-ds-" + request, content: content)
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.url?.absoluteString,
                       "https://chat.atum.test/_matrix/client/v3/rooms/%21dmab0001%3Aatum.test/send/m.room.message/atum-ds-"
                       + request)
        XCTAssertEqual(try json(XCTUnwrap(put.httpBody)), try json(fixture("fixtures/event.content.json")))
        // Only the platform's exact event, never a hand-made one.
        XCTAssertThrowsError(try DriveShareMatrixSend.request(
            homeserver: "https://chat.atum.test", accessToken: "abc", roomID: room, transactionID: "atum-ds-" + request,
            content: try fixture("fixtures/event-with-name.content.json")))
        XCTAssertThrowsError(try DriveShareMatrixSend.request(
            homeserver: "http://chat.atum.test", accessToken: "abc", roomID: room, transactionID: "atum-ds-" + request,
            content: content))
        XCTAssertEqual(DriveShareMatrixSend.eventID(status: 200, body: Data("{\"event_id\":\"$confirmedEvent0001\"}".utf8)),
                       "$confirmedEvent0001")
        XCTAssertNil(DriveShareMatrixSend.eventID(status: 500, body: Data("{\"event_id\":\"$x\"}".utf8)))
    }
}
