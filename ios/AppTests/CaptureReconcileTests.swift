@testable import AtumMobile
import Foundation
import XCTest

@MainActor
final class CaptureReconcileTests: XCTestCase {
    private let sender = "@owner:test"

    func testScanMatchesOnlyOwnerCaptureAndRevisionAcrossPages() async throws {
        let id = CaptureContractFixture.id
        let marker = "{\"msgtype\":\"m.text\",\"io.atum.capture_receipt\":{\"v\":1,\"capture_id\":\"\(id.uuidString.lowercased())\",\"revision\":7}}"
        var tokens: [String?] = []
        let result = try await CaptureReconcile.scan(sender: sender, match: .receipt(id, revision: 7), boundary: "$original",
            read: { token in
                tokens.append(token)
                if token == nil {
                    return .init(chunk: [self.entry("$wrongSender", sender: "@other:test"), self.entry("$old")], end: "page-2")
                }
                return .init(chunk: [self.entry("$expected"), self.entry("$original")], end: nil)
            },
            decrypt: { id in
                XCTAssertNotEqual(id, "$wrongSender")
                return .message(Data((id == "$old" ? marker.replacingOccurrences(of: ":7", with: ":6") : marker).utf8))
            })
        XCTAssertEqual(result, .found("$expected"))
        XCTAssertEqual(tokens, [nil, "page-2"])
    }

    func testIncompleteHistoryMissingBoundaryAndUnknownDecryptionCannotAuthorizeResend() async throws {
        let match = CaptureReconcile.Match.capture(CaptureContractFixture.id)
        let unresolved = try await CaptureReconcile.scan(sender: sender, match: match, boundary: "$anchor",
            read: { _ in .init(chunk: [self.entry("$unknown"), self.entry("$anchor")], end: nil) },
            decrypt: { _ in try .init(json: #"{"type":"m.room.encrypted","content":{}}"#) })
        XCTAssertEqual(unresolved, .incomplete)
        let missingEvent = try await CaptureReconcile.scan(sender: sender, match: match, boundary: "$anchor",
            read: { _ in .init(chunk: [self.entry("$missing"), self.entry("$anchor")], end: nil) },
            decrypt: { _ in nil })
        XCTAssertEqual(missingEvent, .incomplete)
        let missing = try await CaptureReconcile.scan(sender: sender, match: match, boundary: "$anchor",
            read: { _ in .init(chunk: [], end: nil) }, decrypt: { _ in nil })
        XCTAssertEqual(missing, .incomplete)
        let absent = try await CaptureReconcile.scan(sender: sender, match: match, boundary: "$anchor",
            read: { _ in .init(chunk: [self.entry("$anchor")], end: nil) }, decrypt: { _ in nil })
        XCTAssertEqual(absent, .absent)
    }

    func testAmbiguousSendNeedsFreshSyncAndOneCompleteAbsenceAllowsOnlyOneResend() throws {
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        var send = CaptureEventSend()
        try send.submitting(at: started)
        XCTAssertEqual(send.state, .unconfirmed)
        XCTAssertFalse(send.canReconcile(syncObservedAt: started + 119))
        XCTAssertTrue(send.canReconcile(syncObservedAt: started + 120))
        try send.reconcile(.incomplete)
        XCTAssertEqual(send.state, .unconfirmed)
        try send.reconcile(.absent)
        XCTAssertEqual(send.state, .pending)
        try send.submitting(at: started + 121)
        try send.reconcile(.absent)
        XCTAssertEqual(send.state, .unconfirmed)
        try send.reconcile(.found("$posted"))
        XCTAssertEqual(send.eventID, "$posted")
        XCTAssertEqual(send.state, .posted)
    }

    private func entry(_ id: String, sender: String? = nil) -> CaptureReconcile.Entry {
        .init(event_id: id, sender: sender ?? self.sender, type: "m.room.encrypted")
    }
}
