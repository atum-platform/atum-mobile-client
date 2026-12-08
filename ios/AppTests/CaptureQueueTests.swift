import AtumChat
import AtumNativeAPI
import AtumVoiceNote
@testable import AtumMobile
import AVFoundation
import XCTest

@MainActor
final class CaptureQueueTests: XCTestCase {
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "TEST-DEVICE")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testRelaunchRecoversUnfinalizedCAFAndKeepsTheOriginal() async throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let original = CaptureQueue(root: root)
        let url = try original.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt,
                                     source: .control)
        let manifest = url.deletingLastPathComponent().appendingPathComponent("meta.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        legacy["v"] = 1
        legacy["deviceID"] = legacy.removeValue(forKey: "startDeviceId")
        try JSONSerialization.data(withJSONObject: legacy).write(to: manifest)
        try writeCaptureCAF(to: url)
        try makeOpenEndedCAF(url)
        let raw = try Data(contentsOf: url)
        let relaunched = CaptureQueue(root: root, now: { self.start + 60 })
        try await relaunched.recover()
        let item = try XCTUnwrap(relaunched.items(owner: owner).first)
        XCTAssertEqual(item.state, .queued)
        XCTAssertEqual(item.source, .control)
        XCTAssertEqual(item.recordedAt, start)
        XCTAssertEqual(item.owner, owner)
        XCTAssertEqual(item.v, 2)
        XCTAssertEqual(item.startDeviceId, owner.deviceID)
        let migrated = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        XCTAssertEqual(migrated["v"] as? Int, 2)
        XCTAssertEqual(migrated["startDeviceId"] as? String, owner.deviceID)
        XCTAssertNil(migrated["deviceID"])
        XCTAssertTrue(item.recovered)
        XCTAssertEqual(item.recoveredAt, start + 60)
        XCTAssertEqual(item.durationMs, 1_000)
        let files = try relaunched.files(id: id, owner: owner)
        XCTAssertEqual(try Data(contentsOf: files.caf), raw)
        XCTAssertTrue(VoiceNoteFormat.isOggOpus(try Data(contentsOf: files.ogg)))
        try await relaunched.recover()
        XCTAssertEqual(try relaunched.items(owner: owner).count, 1)
    }

    func testRecoverySkipsLiveCaptureAndNeverPublishesToAnotherGeneration() async throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let live = CaptureQueue(root: root)
        let url = try live.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt,
                                 source: .inApp)
        try writeCaptureCAF(to: url)
        try await live.recover()
        XCTAssertEqual(try live.items(owner: owner).first?.state, .recording)

        let relaunched = CaptureQueue(root: root, now: { self.start + 60 })
        try await relaunched.recover()
        let newer = CaptureQueue.Owner(account: ShareAccount(userID: owner.account.userID, generation: UUID()),
                                       deviceID: owner.deviceID)
        let other = CaptureQueue.Owner(account: ShareAccount(userID: "@someone-else:test", generation: owner.account.generation),
                                       deviceID: owner.deviceID)
        let otherDevice = CaptureQueue.Owner(account: owner.account, deviceID: "OTHER-DEVICE")
        for differentOwner in [newer, other, otherDevice] {
            XCTAssertTrue(try relaunched.items(owner: differentOwner).isEmpty)
            XCTAssertThrowsError(try relaunched.files(id: id, owner: differentOwner))
            XCTAssertThrowsError(try relaunched.updateDelivery(id: id, owner: differentOwner) { $0.state = .sent })
        }
        XCTAssertThrowsError(try relaunched.removeAfterReceipt(id: id, owner: owner))
        let files = try relaunched.files(id: id, owner: owner)
        for file in [files.encrypted, files.descriptor] { try Data([0]).write(to: file) }
        try relaunched.updateDelivery(id: id, owner: owner) { $0.state = .intakeAccepted }
        for file in [files.caf, files.ogg, files.encrypted, files.descriptor] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        XCTAssertEqual(try relaunched.items(owner: owner).first?.state, .intakeAccepted)
        XCTAssertThrowsError(try relaunched.removeAfterReceipt(id: id, owner: owner))
        try relaunched.updateDelivery(id: id, owner: owner) { $0.receiptPosted = true }
        try relaunched.removeAfterReceipt(id: id, owner: owner)
        XCTAssertEqual(try relaunched.items(owner: owner).first?.terminalReceiptAt, start + 60)
        let justBefore = CaptureQueue(root: root, now: { self.start + 60 + 7 * 86_400 - 1 })
        try await justBefore.recover()
        XCTAssertEqual(try justBefore.items(owner: owner).count, 1)
        let expired = CaptureQueue(root: root, now: { self.start + 60 + 7 * 86_400 })
        try await expired.recover()
        XCTAssertTrue(try expired.items(owner: owner).isEmpty)
    }

    func testUnreadableCAFRetainedForSevenDaysWhileQueuedOriginalSurvives() async throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let queuedID = UUID()
        let queue = CaptureQueue(root: root)
        let url = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt,
                                  source: .control)
        let unreadable = Data("invalid audio".utf8)
        try unreadable.write(to: url)
        let queuedURL = try queue.begin(id: queuedID, owner: owner, recordedAt: start, timeZone: .gmt,
                                        source: .control)
        try writeCaptureCAF(to: queuedURL)
        try queue.markEncoding(queuedID)

        let relaunched = CaptureQueue(root: root, now: { self.start })
        try await relaunched.recover()
        XCTAssertEqual(try relaunched.items(owner: owner).first { $0.id == id }?.state, .unrecoverable)
        XCTAssertEqual(try relaunched.items(owner: owner).first { $0.id == queuedID }?.state, .queued)
        XCTAssertEqual(try Data(contentsOf: url), unreadable)
        let justBefore = CaptureQueue(root: root, now: { self.start + 7 * 86_400 - 1 })
        try await justBefore.recover()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let expired = CaptureQueue(root: root, now: { self.start + 7 * 86_400 })
        try await expired.recover()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: queuedURL.path))
    }

    func testTenMinuteReceivedCapturePlaysThroughItsTail() async throws {
        let root = captureTestDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let caf = root.appendingPathComponent("capture.caf")
        let ogg = root.appendingPathComponent("capture.ogg")
        try writeCaptureCAF(to: caf, frames: 600 * 48_000, finalToneOnly: true)
        _ = try await Task.detached {
            try VoiceNoteAudio.finishStreaming(source: caf, maximumMilliseconds: 600_000, output: ogg)
        }.value

        let received = try await VoiceNotePlayable.media(LiveMediaFile(scriptedURL: ogg))
        let player = try AVVoiceNoteAudioOutput().player(contentsOf: received.url)
        XCTAssertEqual(player.duration, 600, accuracy: 0.03)
        player.currentTime = 599.7
        XCTAssertEqual(player.currentTime, 599.7, accuracy: 0.03)

        let file = try AVAudioFile(forReading: received.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        file.framePosition = file.length - 4_800
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_800))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertEqual(buffer.frameLength, 4_800)
        let peak = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)).map(abs).max() ?? 0
        XCTAssertGreaterThan(peak, 0.1)
    }

    func testDiscardLiveDeletionFailureNeverResurrectsOnRelaunch() async throws {
        struct SimulatedDeleteError: Error {}
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let failingQueue = CaptureQueue(root: root, removeItem: { _ in throw SimulatedDeleteError() })
        let cafURL = try failingQueue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try writeCaptureCAF(to: cafURL, frames: 96_000)

        XCTAssertThrowsError(try failingQueue.discardLive(id))
        // The CAF survived the failed directory removal, but the tombstone is persisted.
        XCTAssertTrue(FileManager.default.fileExists(atPath: cafURL.path))
        XCTAssertTrue(try failingQueue.items(owner: owner).isEmpty)

        // Relaunch with normal file removal: recovery must NEVER encode or enqueue
        // the discarded capture, and must clean up the leftover directory.
        let relaunched = CaptureQueue(root: root, now: { self.start + 60 })
        try await relaunched.recover()
        XCTAssertTrue(try relaunched.items(owner: owner).isEmpty)
        XCTAssertFalse(relaunched.hasStoredItem(id: id, owner: owner))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cafURL.deletingLastPathComponent().path))
    }

    func testDiscardLiveFallsBackToDirectoryDeleteWhenTombstoneWriteFails() throws {
        struct SimulatedFullDiskError: Error {}
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        var failMetaWrites = false
        let queue = CaptureQueue(root: root, writeMetadata: { data, url in
            if failMetaWrites { throw SimulatedFullDiskError() }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        })
        let cafURL = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try writeCaptureCAF(to: cafURL, frames: 48_000)

        failMetaWrites = true
        XCTAssertNoThrow(try queue.discardLive(id))
        XCTAssertTrue(queue.isDurablyDiscarded(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cafURL.deletingLastPathComponent().path))
    }

    func testIsDurablyDiscardedFalseWhenBothTombstoneAndDeleteFail() throws {
        struct SimulatedFullDiskError: Error {}
        struct SimulatedDeleteError: Error {}
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        var failMetaWrites = false
        let queue = CaptureQueue(root: root, removeItem: { _ in throw SimulatedDeleteError() }, writeMetadata: { data, url in
            if failMetaWrites { throw SimulatedFullDiskError() }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        })
        let cafURL = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try writeCaptureCAF(to: cafURL, frames: 48_000)

        failMetaWrites = true
        XCTAssertThrowsError(try queue.discardLive(id))
        XCTAssertFalse(queue.isDurablyDiscarded(id))
        XCTAssertTrue(queue.hasRetainedItem(id: id, owner: owner))
    }

    func testRecoveryDiscardsSubOneSecondCaptureCleanly() async throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let original = CaptureQueue(root: root)
        let cafURL = try original.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        // 750 ms at 48 kHz: above VoiceNoteAudio's 500 ms threshold, below the 1000 ms capture minimum.
        try writeCaptureCAF(to: cafURL, frames: 36_000)

        let relaunched = CaptureQueue(root: root, now: { self.start + 60 })
        try await relaunched.recover()
        XCTAssertTrue(try relaunched.items(owner: owner).isEmpty)
        XCTAssertFalse(relaunched.hasStoredItem(id: id, owner: owner))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cafURL.deletingLastPathComponent().path))
    }

    private func makeOpenEndedCAF(_ url: URL) throws {
        var bytes = try Data(contentsOf: url)
        var cursor = 8
        while cursor + 12 <= bytes.count {
            let length = bytes[(cursor + 4)..<(cursor + 12)].reduce(0) { ($0 << 8) | UInt64($1) }
            if bytes[cursor..<(cursor + 4)].elementsEqual("data".utf8) {
                // Simulate a crash without updating the data chunk size and losing one PCM frame.
                bytes.replaceSubrange((cursor + 4)..<(cursor + 12), with: Array(repeating: UInt8.max, count: 8))
                bytes = Data(bytes.prefix(cursor + 12 + Int(length) - 2))
                try bytes.write(to: url)
                return
            }
            cursor += 12 + Int(length)
        }
        XCTFail("CAF fixture missing its audio data chunk")
    }
}

func captureTestDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

func writeCaptureCAF(to url: URL, frames: Int = 48_000, finalToneOnly: Bool = false) throws {
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    for offset in stride(from: 0, to: frames, by: 48_000) {
        let count = min(48_000, frames - offset)
        channel.update(repeating: finalToneOnly ? 0 : 0.2, count: count)
        if finalToneOnly, offset + count > frames - 24_000 {
            let toneStart = max(offset, frames - 24_000)
            for frame in toneStart..<(offset + count) {
                channel[frame - offset] = 0.35 * sin(2 * .pi * Float(frame % 100) / 100)
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        try file.write(from: buffer)
    }
}
