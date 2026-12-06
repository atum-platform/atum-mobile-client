import AtumChat
import AtumNativeAPI
import CryptoKit
@testable import AtumMobile
import XCTest

@MainActor
final class CaptureLifecycleTests: XCTestCase {
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "WAVE5A-TEST")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testQueuedNotificationStopCallsCancelEndpointOnce() async throws {
        let id = UUID()
        let parsed = try XCTUnwrap(CaptureNotificationStop.captureID(
            category: "capture.queued", userInfo: ["capture_id": id.uuidString.lowercased()]))
        XCTAssertNil(CaptureNotificationStop.captureID(category: "message", userInfo: ["capture_id": id.uuidString]))
        XCTAssertNil(CaptureNotificationStop.captureID(category: "capture.queued", userInfo: ["capture_id": "not a UUID"]))

        var requests = [URLRequest]()
        let intake = CaptureIntakeClient(isCurrent: { true },
                                         binding: { .init(accountBearer: "synthetic", matrixBearer: "synthetic") },
                                         transport: { request in
            requests.append(request)
            await Task.yield()
            return (Data(#"{"state":"cancelled"}"#.utf8), 200)
        })
        let stop = CaptureNotificationStop()
        let cancel: @MainActor (UUID) async throws -> Void = { captureID in
            _ = try await intake.cancel(captureID: captureID)
        }
        let first = Task { try await stop.perform(parsed, cancel: cancel) }
        let duplicate = Task { try await stop.perform(parsed, cancel: cancel) }
        try await first.value
        try await duplicate.value
        try await stop.perform(parsed, cancel: cancel)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.httpMethod, "POST")
        XCTAssertEqual(requests.first?.url?.path, "/api/matrix/v1/captures/\(id.uuidString.lowercased())/cancel")
    }

    func testDeleteHeldRemovesUnrecoverableAndItsSidecars() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let staging = CaptureQueue(root: root)
        let source = try staging.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try Data("unreadable CAF".utf8).write(to: source)
        let queue = CaptureQueue(root: root)
        try await queue.recover()
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .unrecoverable)
        let paths = try queue.files(id: id, owner: owner)
        try Data().write(to: paths.directory.appendingPathComponent("delivery.json"))
        let scope = SHA256.hash(data: Data(owner.account.userID.utf8)).map { String(format: "%02x", $0) }.joined()
        let status = root.appendingPathComponent("Status/\(scope)/device-scope")
        try FileManager.default.createDirectory(at: status, withIntermediateDirectories: true)
        let record = status.appendingPathComponent(id.uuidString.lowercased() + ".json")
        let cursor = status.appendingPathComponent("status-cursor.json")
        try Data().write(to: record)
        try Data("42".utf8).write(to: cursor)
        try queue.deleteHeld(id: id, owner: owner)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.directory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
        XCTAssertEqual(try Data(contentsOf: cursor), Data("42".utf8))
    }

    func testDeleteHeldRemovesMediaTooLargeAndRoomChangedOnlyForItsOwner() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let other = CaptureQueue.Owner(account: .init(userID: owner.account.userID, generation: UUID()),
                                       deviceID: owner.deviceID)
        for (state, error) in [(CaptureQueue.State.uploading, "mediaTooLarge"), (.sent, "roomChanged")] {
            let id = try queued(in: queue)
            try queue.updateDelivery(id: id, owner: owner) { $0.state = state; $0.lastError = error }
            XCTAssertThrowsError(try queue.deleteHeld(id: id, owner: other))
            try queue.deleteHeld(id: id, owner: owner)
        }
        XCTAssertTrue(try queue.items(owner: owner).isEmpty)
    }

    func testDeleteHeldRejectsOrdinaryQueuedItem() async throws {
        let root = scratchRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = try queued(in: queue)
        XCTAssertThrowsError(try queue.deleteHeld(id: id, owner: owner))
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .queued)
    }

    func testActivityStaleDateUsesWarningThresholdOnlyForRecording() async {
        let id = UUID()
        let recording = CaptureActivityState(captureID: id, startedAt: start, endsAt: start + 600, phase: .recording)
        let saving = CaptureActivityState(captureID: id, startedAt: start, endsAt: start + 600, phase: .saving)
        XCTAssertEqual(recording.staleDate, start + 570)
        XCTAssertNil(saving.staleDate)
    }

    func testCompactStopURLAcceptsOnlyAnExactCaptureID() async {
        let id = UUID()
        let prefix = "atum-capture://stop?id="
        XCTAssertEqual(CaptureStopURL.captureID(from: URL(string: prefix + id.uuidString)!), id)
        for url in [prefix + id.uuidString + "&extra=1", prefix + id.uuidString + "#fragment", "atum-capture://stop"] {
            XCTAssertNil(CaptureStopURL.captureID(from: URL(string: url)!))
        }
    }

    private func scratchRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func queued(in queue: CaptureQueue) throws -> UUID {
        let id = UUID()
        let file = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .inApp)
        try Data([0]).write(to: file.deletingLastPathComponent().appendingPathComponent("capture.ogg"))
        try queue.markEncoding(id)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 600, waveform: [5]))
        try queue.enqueue(id, metadata: metadata)
        return id
    }
}
