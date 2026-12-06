import AtumChat
import AtumNativeAPI
@testable import AtumMobile
import Foundation
import XCTest

@MainActor
final class CaptureDeliveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "FIXTUREDEVICE")
    private let roomID = "!voiceCapture:matrix.example"

    func testRelaunchReusesCiphertextAndReconcileFindsOriginalBeforeIntakeCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = CaptureContractFixture.id
        let queue = CaptureQueue(root: root)
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try Data([1]).write(to: caf)
        let files = try queue.files(id: id, owner: owner)
        try CaptureContractFixture.oggHeader.write(to: files.ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [12])))
        var date = start
        var uploads: [Data] = []
        var submitted = 0
        var scans = 0
        var intakes = 0
        let operations = CaptureDelivery.Operations(
            ensureRoom: { self.roomID },
            upload: { data, _ in
                uploads.append(data)
                if uploads.count == 1 { throw URLError(.networkConnectionLost) }
                return "mxc://matrix.example/ciphertextId"
            },
            latestEvent: { _ in "$anchor" },
            sendCapture: { _, _, _, _, _, willSubmit in
                try willSubmit()
                submitted += 1
                throw URLError(.networkConnectionLost)
            },
            sendReceipt: { _, _, willSubmit in
                try willSubmit()
                return "$terminalReceipt"
            },
            reconcile: { _, match, boundary in
                XCTAssertEqual(match, .capture(id))
                XCTAssertEqual(boundary, "$anchor")
                scans += 1
                return .found("$recordedEvent")
            },
            intake: { input in
                intakes += 1
                XCTAssertEqual(input.eventId, "$recordedEvent")
                XCTAssertEqual(input.startDeviceId, self.owner.deviceID)
                return try CaptureContractFixture.job("status_R1")
            },
            status: { _ in [] }
        )
        func delivery(_ queue: CaptureQueue) -> CaptureDelivery {
            .init(queue: queue, root: root, owner: owner, operations: operations, isCurrent: { true }, now: { date })
        }
        try await delivery(queue).deliver(consentVersion: 1, locale: "vi", syncObservedAt: nil)
        let originalDescriptor = try Data(contentsOf: files.descriptor)
        XCTAssertEqual(uploads.count, 1)

        let relaunched = CaptureQueue(root: root, now: { date })
        let resumed = delivery(relaunched)
        date = start + 6
        try await resumed.deliver(consentVersion: 1, locale: "en", syncObservedAt: nil)
        XCTAssertEqual(uploads.count, 2)
        XCTAssertEqual(uploads[0], uploads[1])
        XCTAssertEqual(try Data(contentsOf: files.descriptor), originalDescriptor)
        XCTAssertEqual(submitted, 1)
        XCTAssertEqual(intakes, 0)

        date += 119
        try await resumed.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(scans, 0)
        XCTAssertEqual(submitted, 1)
        date += 1
        try await resumed.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(scans, 1)
        XCTAssertEqual(submitted, 1)
        XCTAssertEqual(intakes, 1)
        XCTAssertEqual(try relaunched.items(owner: owner).first?.state, .intakeAccepted)
        for url in [files.caf, files.ogg, files.encrypted, files.descriptor] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }

        try await resumed.postReceipts(syncObservedAt: date, body: { _ in "Saved to Inbox" })
        XCTAssertEqual(try relaunched.items(owner: owner).first?.receiptPosted, true)
        date += 7 * 24 * 60 * 60 - 1
        try await relaunched.recover()
        XCTAssertEqual(try relaunched.items(owner: owner).first?.state, .intakeAccepted)
        date += 1
        try await relaunched.recover()
        XCTAssertTrue(try relaunched.items(owner: owner).isEmpty)
    }

    func testEveryShellOperationCarriesBothBearerHeadersAndUsesP1RouteShape() async throws {
        let fixture = try JSONDecoder().decode(CaptureIntake.self, from: CaptureContractFixture.payload("intake"))
        let accepted = try CaptureContractFixture.job("status_received")
        let envelope = try JSONSerialization.data(withJSONObject: [
            "job": JSONSerialization.jsonObject(with: JSONEncoder().encode(accepted))
        ])
        var requests: [URLRequest] = []
        let api = CaptureIntakeClient(isCurrent: { true },
                                      binding: { .init(accountBearer: "account-bearer", matrixBearer: "matrix-bearer") },
                                      transport: { request in
            requests.append(request)
            if request.httpMethod == "GET" { return (Data("{\"jobs\":[]}".utf8), 200) }
            switch request.url?.lastPathComponent {
            case "captures", "decision": return (envelope, 200)
            case "cancel": return (try CaptureContractFixture.payload("command_stop_requested_response"), 202)
            default: return (Data(), 204)
            }
        })
        try await api.register(roomID: accepted.roomId)
        _ = try await api.intake(fixture)
        _ = try await api.status(since: 3)
        _ = try await api.decide(captureID: CaptureContractFixture.id,
                                 .init(action: .inbox, agentUserId: nil, transcriptSha256: String(repeating: "a", count: 64)))
        let outcome = try await api.cancel(captureID: CaptureContractFixture.id)
        XCTAssertEqual(outcome, .stopRequested)
        try await api.revokeGrant(captureID: CaptureContractFixture.id)
        try await api.setAliases(agentUserID: "@raymond:matrix.example", aliases: ["ray"])
        XCTAssertEqual(requests.compactMap(\.httpMethod), ["PUT", "POST", "GET", "POST", "POST", "DELETE", "PUT"])
        XCTAssertEqual(requests[2].url?.query, "since=3")
        XCTAssertNil(requests[5].httpBody)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-bearer")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Matrix-Authorization"), "Bearer matrix-bearer")
            XCTAssertEqual(request.url?.host, "api.atumplatform.com")
            XCTAssertTrue(request.url?.path.hasPrefix("/api/matrix/v1/captures") == true)
        }
        let body = try XCTUnwrap(requests[1].httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(object["authenticated"])
        XCTAssertEqual(object["startDeviceId"] as? String, "FIXTUREDEVICE")
    }
}
