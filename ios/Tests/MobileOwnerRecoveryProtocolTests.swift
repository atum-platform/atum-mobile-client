import XCTest
@testable import AtumNativeAPI

final class MobileOwnerRecoveryProtocolTests: XCTestCase {
    private let nonce = String(repeating: "A", count: 43)
    private let transactionID = "matrix-flow-1"

    func testRequestIsCanonicalAndBoundToNonceAndVerificationFlow() throws {
        XCTAssertEqual(
            try MobileOwnerRecoveryProtocol.requestContent(
                nonce: nonce,
                transactionID: transactionID
            ),
            "{\"nonce\":\"\(nonce)\",\"txn\":\"matrix-flow-1\",\"v\":1}"
        )
        let generated = try MobileOwnerRecoveryProtocol.makeNonce()
        XCTAssertEqual(generated.utf8.count, 43)
        XCTAssertNotNil(generated.range(of: "\\A[A-Za-z0-9_-]{43}\\z", options: .regularExpression))
    }

    func testGrantRequiresTheExactVersionedShape() throws {
        let recoveryKey = "EsTc Qm9Q private root"
        let content = """
        {"keyId":"PUBLIC_FIXTU","nonce":"\(nonce)","recoveryKey":"\(recoveryKey)","txn":"\(transactionID)","v":1}
        """
        let grant = try MobileOwnerRecoveryProtocol.grantContent(content)
        XCTAssertEqual(grant.nonce, nonce)
        XCTAssertEqual(grant.transactionID, transactionID)
        XCTAssertEqual(grant.recoveryKey, recoveryKey)
        XCTAssertEqual(grant.keyID, "PUBLIC_FIXTU")
        XCTAssertFalse(String(reflecting: grant).contains(recoveryKey))
    }

    func testMalformedOrExtendedMessagesFailClosed() throws {
        let valid: [String: Any] = [
            "v": 1,
            "nonce": nonce,
            "txn": transactionID,
            "recoveryKey": "recovery key",
            "keyId": "current-key",
        ]
        let invalid: [[String: Any]] = [
            valid.merging(["extra": "field"]) { _, new in new },
            valid.merging(["v": 2]) { _, new in new },
            valid.merging(["v": true]) { _, new in new },
            valid.merging(["nonce": String(repeating: "A", count: 42)]) { _, new in new },
            valid.merging(["txn": "contains a space"]) { _, new in new },
            valid.merging(["recoveryKey": "punctuation!"]) { _, new in new },
            valid.merging(["recoveryKey": String(repeating: "A", count: 129)]) { _, new in new },
            valid.merging(["keyId": "contains a space"]) { _, new in new },
        ]
        for value in invalid {
            let content = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
            XCTAssertThrowsError(try MobileOwnerRecoveryProtocol.grantContent(content))
        }
        XCTAssertThrowsError(
            try MobileOwnerRecoveryProtocol.requestContent(
                nonce: String(repeating: "x", count: 42),
                transactionID: transactionID
            )
        )
    }

    func testRecoveryOperationDeadlineOutlivesRequestAndReadinessWork() {
        let worstCase = MobileOwnerRecoveryTiming.requestWindowSeconds +
            MobileOwnerRecoveryTiming.sdkRequestTimeoutSeconds +
            MobileOwnerRecoveryTiming.readinessPollIntervalSeconds *
            Double(MobileOwnerRecoveryTiming.readinessPollCount)
        XCTAssertGreaterThan(MobileOwnerRecoveryTiming.operationTimeoutSeconds, worstCase)
        XCTAssertEqual(MobileOwnerRecoveryProtocol.maximumRecoveryKeyBytes, 128)
    }
}
