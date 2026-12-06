import AtumNativeAPI
@testable import AtumMobile
import Foundation
import XCTest

@MainActor
final class CaptureReceiptTests: XCTestCase {
    func testOnlyPostingDevicePersistsPendingReceiptAndOfferCreatesNewRevision() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let offer = try CaptureContractFixture.job("status_R1b")
        let dispatched = try CaptureContractFixture.job("status_command_dispatched")
        let id = CaptureContractFixture.id
        let posting = store(directory, device: offer.postingDeviceId)
        let other = store(directory, device: "OTHERDEVICE")
        try posting.persistPage([offer, dispatched])
        try other.persistPage([offer, dispatched])
        let record = try XCTUnwrap(posting.record(id))
        XCTAssertEqual(record.receipts.map(\.content.revision), [3, 7])
        XCTAssertEqual(record.receipts.map(\.send.state), [.pending, .pending])
        XCTAssertEqual(record.receipts.map(\.content.route), [.inbox, .command])
        XCTAssertEqual(try other.record(id)?.receipts, [])
        XCTAssertEqual(try other.cursor, 7)
    }

    func testCursorRemainsUntilAllJobsArePersistedAndPartialPageReplaysWithoutDuplicate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let offer = try CaptureContractFixture.job("status_R1b")
        let posting = store(directory, device: offer.postingDeviceId)
        XCTAssertThrowsError(try posting.persistPage([offer, offer]))
        XCTAssertEqual(try posting.cursor, 0)
        XCTAssertEqual(try posting.record(CaptureContractFixture.id)?.receipts.count, 1)
        try posting.persistPage([offer])
        XCTAssertEqual(try posting.cursor, 3)
        XCTAssertEqual(try posting.record(CaptureContractFixture.id)?.receipts.count, 1)
    }

    func testR6ReplyIsNonterminalAndMatchesP1() throws {
        let job = try CaptureContractFixture.job("status_confirmation")
        let receipt = try XCTUnwrap(job.roomReceipt)
        let fixture = try JSONDecoder().decode(CaptureReceiptContent.self,
                                                from: CaptureContractFixture.payload("room_receipt_confirmation"))
        XCTAssertEqual(receipt.content, fixture)
        XCTAssertFalse(receipt.terminal)
        XCTAssertNil(receipt.content.command)
        let message = try receipt.content.message(body: "Waiting for your OK", replyTo: job.eventId)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])
        let related = fields["m.relates_to"] as? [String: [String: String]]
        XCTAssertEqual(related?["m.in_reply_to"]?["event_id"], job.eventId)
    }

    private func store(_ directory: URL, device: String) -> CaptureStatusStore {
        .init(root: directory, owner: .init(account: ShareAccount(userID: "@owner:test", generation: UUID()), deviceID: device))
    }
}
