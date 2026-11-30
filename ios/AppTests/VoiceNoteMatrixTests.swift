import AtumChat
@testable import AtumMobile
import MatrixRustSDK
import XCTest

final class VoiceNoteMatrixTests: XCTestCase {
    /// Desktop sdk-plain-rooms.test.ts sends these fields in both plaintext
    /// and encrypted rooms. Rust supplies m.audio, MSC3245 and the media source
    /// for AttachmentKind.voice, so assert the exact inputs crossing the FFI.
    func testVoiceAttachmentMatchesDesktopMatrixFixture() throws {
        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let duration = 500
        let waveform: [UInt16] = [20, 240, 35]
        let name = "Voice note.ogg"
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: duration, waveform: waveform))
        let note = try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: name))
        let upload = try VoiceNoteSDKUpload(note: note, provider: .groq, encrypted: false)
        XCTAssertEqual(upload.parameters.source, .data(bytes: bytes, filename: name))
        XCTAssertNil(upload.parameters.caption)
        XCTAssertNil(upload.parameters.inReplyTo)
        guard case let .voice(info, samples) = upload.kind else { return XCTFail() }
        XCTAssertEqual(try XCTUnwrap(info.duration), 0.5, accuracy: 1e-9)
        XCTAssertEqual(info.size, 48)
        XCTAssertEqual(info.mimetype, "audio/ogg")
        XCTAssertEqual(samples.map { UInt16($0 * 1024) }, waveform)
        let extra = try XCTUnwrap(upload.parameters.extraContentJson)
        let decoded = try JSONDecoder().decode([String: String].self, from: Data(extra.utf8))
        XCTAssertEqual(decoded, ["filename": name, "io.atum.voice_transcription_provider": "groq"])
        XCTAssertNil(try VoiceNoteSDKUpload(note: note, provider: nil, encrypted: true).parameters.extraContentJson)
        let encrypted = try VoiceNoteSDKUpload(note: note, provider: .groq, encrypted: true)
        let encryptedExtra = try XCTUnwrap(encrypted.parameters.extraContentJson)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: Data(encryptedExtra.utf8)),
                       ["io.atum.voice_transcription_provider": "groq"])
    }
}
