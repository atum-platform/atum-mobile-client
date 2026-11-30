import AtumChat
@testable import AtumMobile
import MatrixRustSDK
import XCTest

final class VoiceNoteMatrixTests: XCTestCase {
    func testAssistantTurnAdmissionMatchesDesktopSelection() throws {
        let legacy = try XCTUnwrap(assistantRoom("!legacy:test"))
        let earlier = try XCTUnwrap(assistantRoom("!earlier:test", role: "earlier", main: "!a:test"))
        let a = try XCTUnwrap(assistantRoom("!a:test", role: "main", at: 10))
        let b = try XCTUnwrap(assistantRoom("!b:test", role: "main", at: 10))
        let newer = try XCTUnwrap(assistantRoom("!new:test", role: "main", at: 11, encrypted: true))
        XCTAssertTrue(legacy.admitsTurn(otherRooms: [earlier]))
        XCTAssertFalse(earlier.admitsTurn(otherRooms: []))
        XCTAssertFalse(legacy.admitsTurn(otherRooms: [a]))
        XCTAssertTrue(a.admitsTurn(otherRooms: [legacy, b]))
        XCTAssertFalse(b.admitsTurn(otherRooms: [a]))
        XCTAssertFalse(a.admitsTurn(otherRooms: [newer]))
        XCTAssertTrue(newer.admitsTurn(otherRooms: [a, b]))
        XCTAssertTrue(newer.encrypted)
        XCTAssertFalse(a.encrypted)
    }

    func testSelectionUsesOnlyValidOwnerMarkersInPrivateRooms() throws {
        let legacy = try XCTUnwrap(assistantRoom("!legacy:test"))
        let nonOwner = try XCTUnwrap(assistantRoom("!a:test", role: "main", sender: "@assistant:test"))
        let badPointer = try XCTUnwrap(assistantRoom("!a:test", role: "main", main: "!other:test"))
        let badTimestamp = try XCTUnwrap(assistantRoom("!a:test", role: "main", at: -1))
        XCTAssertTrue(legacy.admitsTurn(otherRooms: [nonOwner, badPointer, badTimestamp]))
        XCTAssertNil(try assistantRoom("!a:test", role: "main", formerMember: true))
        XCTAssertNil(try assistantRoom("!a:test", role: "main", assistantMembership: "invite"))
        let pending = try XCTUnwrap(assistantRoom("!a:test", role: "main", assistantMembership: "invite",
                                                 allowAssistantInvite: true))
        XCTAssertFalse(legacy.admitsTurn(otherRooms: [pending]))
    }

    private func assistantRoom(_ id: String, role: String? = nil, main: String? = nil, at: Int = 1,
                               sender: String = "@owner:test", encrypted: Bool = false, formerMember: Bool = false,
                               assistantMembership: String = "join", allowAssistantInvite: Bool = false) throws -> VoiceNoteAssistantRoom? {
        func event(_ type: String, key: String = "", content: [String: Any]) -> [String: Any] {
            ["type": type, "state_key": key, "content": content, "sender": sender]
        }
        var state = [
            event("m.room.create", content: ["type": "io.atum.assistant"]),
            event("m.room.history_visibility", content: ["history_visibility": "joined"]),
            event("m.room.member", key: "@owner:test", content: ["membership": "join"]),
            event("m.room.member", key: "@assistant:test", content: ["membership": assistantMembership])
        ]
        if let role {
            state.append(event("io.atum.conversation", content: ["v": 1, "role": role, "main": main ?? id, "at": at]))
        }
        if encrypted { state.append(event("m.room.encryption", content: ["algorithm": "m.megolm.v1.aes-sha2"])) }
        if formerMember { state.append(event("m.room.member", key: "@former:test", content: ["membership": "leave"])) }
        return try VoiceNoteAssistantRoom(roomID: id, owner: "@owner:test", assistant: "@assistant:test",
                                          state: JSONSerialization.data(withJSONObject: state),
                                          allowAssistantInvite: allowAssistantInvite)
    }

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
