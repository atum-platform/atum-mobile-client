import AtumChat
@testable import AtumMobile
import Foundation
import XCTest

enum CaptureContractFixture {
    static func payload(_ name: String) throws -> Data {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/capture-v1/fixtures.json")
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: base)) as? [String: Any])
        let examples = try XCTUnwrap(fixture["examples"] as? [String: [String: Any]])
        return try JSONSerialization.data(withJSONObject: XCTUnwrap(examples[name]?["payload"]))
    }

    static func job(_ name: String) throws -> CaptureJob {
        try JSONDecoder().decode(CaptureJob.self, from: payload(name))
    }

    static var id: UUID { UUID(uuidString: "0b5e2c1a-5f49-4e91-b7c8-272d08125aa0")! }

    static var oggHeader: Data {
        Data("OggS".utf8) + Data(repeating: 0, count: 22) + Data([1, 0])
            + Data("OpusHead".utf8) + Data(repeating: 0, count: 12)
    }
}

final class CaptureEventContentTests: XCTestCase {
    func testVoiceContentKeepsEncryptedDescriptorAndMergesCaptureMarker() throws {
        let intake = try JSONDecoder().decode(CaptureIntake.self, from: CaptureContractFixture.payload("intake"))
        let descriptor = VoiceNoteMatrixSend.Descriptor(key: intake.media.key, iv: intake.media.iv,
                                                        sha256: intake.media.sha256, bytes: intake.media.bytes)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 1_800_000, waveform: [0, 1024],
                                                       maximumMilliseconds: 1_800_000))
        let json = try VoiceNoteMatrixSend.content(prepared: descriptor, metadata: metadata, filename: "capture.ogg",
                                                   url: intake.media.mxc,
                                                   extra: [CaptureEventContent.key: ["v": 1, "id": intake.captureId],
                                                           "msgtype": "m.text"])
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(fields["msgtype"] as? String, "m.audio")
        XCTAssertEqual(fields["filename"] as? String, "capture.ogg")
        XCTAssertEqual((fields["info"] as? [String: Any])?["duration"] as? Int, 1_800_000)
        XCTAssertEqual((fields["file"] as? [String: Any])?["url"] as? String, intake.media.mxc)
        XCTAssertNotNil(fields["org.matrix.msc3245.voice"])
        XCTAssertNil(fields["url"])
        XCTAssertTrue(try CaptureReconcile.Match.capture(CaptureContractFixture.id)
            .matches(JSONSerialization.data(withJSONObject: fields)))
    }

    func testIntakeRoundTripsExactP1KeysAndCaptureFilenameUsesRecordingZone() throws {
        let fixture = try CaptureContractFixture.payload("intake")
        let payload = try JSONDecoder().decode(CaptureIntake.self, from: fixture)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload))
        XCTAssertEqual(encoded as? NSDictionary, try JSONSerialization.jsonObject(with: fixture) as? NSDictionary)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: payload.recordedAt))
        XCTAssertEqual(CaptureEventContent.filename(recordedAt: date, timeZoneID: payload.tz),
                       "capture-20261201-143205.ogg")
    }

    func testRoomProofIgnoresUnrelatedStateFieldTypesAndRequiresValidProofFields() throws {
        let state = """
            [
                {"type":"io.atum.capture_room","state_key":"","content":{"v":1}},
                {"type":"m.room.encryption","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}},
                {"type":"m.room.join_rules","state_key":"","content":{"join_rule":"invite"}},
                {"type":"m.room.member","state_key":"@owner:test","content":{"membership":"join"}},
                {"type":"io.atum.unrelated","state_key":"","content":{"v":{},"algorithm":42,"join_rule":[],"membership":false}}
            ]
            """
        XCTAssertTrue(try CaptureRoomProof.isValid(Data(state.utf8), owner: "@owner:test"))
        let invalidProof = state.replacingOccurrences(of: #""v":1"#, with: #""v":"1""#)
        XCTAssertFalse(try CaptureRoomProof.isValid(Data(invalidProof.utf8), owner: "@owner:test"))
    }

    func testDriveReceiptFillsCatalogPlaceholdersAndSupportsLegacyPathTemplate() throws {
        let job = try CaptureContractFixture.job("status_R2")
        let drive = try XCTUnwrap(job.roomReceipt)
        let receipt = CaptureStatusStore.Receipt(content: drive.content, terminal: drive.terminal, code: drive.code,
                                                 title: nil, mentionedAgent: nil)
        let bundleURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? FileManager.default.removeItem(at: bundleURL) }
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        let translations = #""receipt.drive" = "Drive · Voice notes/{month}/{file}";"#
        try translations.write(to: bundleURL.appendingPathComponent("CaptureLocalizable.strings"),
                               atomically: true, encoding: .utf8)
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let path = try XCTUnwrap(drive.content.path)
        XCTAssertEqual(receipt.localizedBody(bundle: bundle), "Drive · \(path)")
        XCTAssertEqual(receipt.localizedBody(bundle: Bundle(for: Self.self)), "Saved to Drive · \(path)")
    }
}
