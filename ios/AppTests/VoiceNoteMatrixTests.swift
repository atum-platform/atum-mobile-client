import AtumChat
import AtumVoiceNote
@testable import AtumMobile
import MatrixRustSDK
import XCTest

final class VoiceNoteMatrixTests: XCTestCase {
    @MainActor
    func testConfirmedAssistantVoiceNoteChecksB2BeforeWritingTranscriptionConsent() async throws {
        var admitted = false
        var events = [String]()
        let provider = try XCTUnwrap(VoiceNoteProvider.allCases.first)
        func consent() async throws -> VoiceNoteTranscription.Decision {
            try await LiveAppModel.assistantVoiceNoteConsent(admitsDispatch: {
                events.append("B2")
                return admitted
            }, isCurrent: { true }, load: { _ in
                try await VoiceNoteTranscription.decide(
                    assistantID: "@assistant:test", currentProvider: provider, confirmed: provider,
                    read: { _ in XCTFail("Confirmation should not look up a previous grant"); return nil },
                    writeGrant: { _ in events.append("write") })
            })
        }
        do {
            _ = try await consent()
            XCTFail("The voice note should fail before writing consent")
        } catch VoiceNoteMatrixError.unavailable {}
        XCTAssertEqual(events, ["B2"])

        admitted = true
        let decision = try await consent()
        XCTAssertEqual(decision, .allowed(provider))
        XCTAssertEqual(events, ["B2", "B2", "write"])
    }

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

    @MainActor
    func testFailedCaptureAttemptAndRetryAfterEncryptionBothUploadCiphertext() async throws {
        let room = VoiceNoteUploadRoom(.notEncrypted)
        let note = try voiceNote()
        var serverEncrypted = false
        var uploads = [Data]()
        let firstPrepared = try VoiceNoteMatrixSend.prepare(note)
        uploads.append(firstPrepared.ciphertext)
        XCTAssertEqual(uploads.count, 1)
        XCTAssertEqual(room.sends, 0)

        serverEncrypted = true
        let secondPrepared = try VoiceNoteMatrixSend.prepare(note)
        uploads.append(secondPrepared.ciphertext)
        do {
            _ = try await VoiceNoteMatrixSend.send(
                prepared: secondPrepared.descriptor, metadata: note.metadata, filename: note.filename,
                provider: nil, url: "mxc://example.test/retry", room: room,
                verifiedEncrypted: serverEncrypted, isCurrent: { true }, readEncryption: { serverEncrypted }
            )
            XCTFail("The new encryption event disagrees with the stale SDK cache")
        } catch VoiceNoteMatrixError.unavailable {
            XCTAssertEqual(room.sends, 0, "The encrypted file key must stay local on disagreement")
        }

        XCTAssertEqual(room.encryptionState(), .notEncrypted)
        XCTAssertEqual(uploads.count, 2)
        for body in uploads {
            XCTAssertEqual(body.count, note.bytes.count)
            XCTAssertNotEqual(body, note.bytes)
        }
        XCTAssertNotEqual(uploads.first, uploads.last, "Each attempt uses a new key and IV")
    }

    @MainActor
    func testLate404AfterSyncCannotDowngradeCaptureDescriptorSend() async throws {
        let room = VoiceNoteUploadRoom(.unknown)
        let note = try voiceNote()
        let (started, startSignal) = AsyncStream<Void>.makeStream()
        let (responses, respond) = AsyncStream<EncryptionState>.makeStream()
        defer { respond.finish() }
        let lookup = Task {
            XCTAssertEqual(room.encryptionState(), .unknown)
            startSignal.yield()
            for await response in responses {
                room.cached = response
                break
            }
        }
        var starts = started.makeAsyncIterator()
        await starts.next()
        room.cached = .encrypted

        let prepared = try VoiceNoteMatrixSend.prepare(note)
        respond.yield(.notEncrypted)
        await lookup.value
        XCTAssertEqual(room.encryptionState(), .notEncrypted)
        do {
            _ = try await VoiceNoteMatrixSend.send(
                prepared: prepared.descriptor, metadata: note.metadata, filename: note.filename,
                provider: nil, url: "mxc://example.test/stale", room: room,
                verifiedEncrypted: true, isCurrent: { true }, readEncryption: { true }
            )
            XCTFail("The stale 404 must prevent sending the descriptor")
        } catch VoiceNoteMatrixError.unavailable {
            XCTAssertEqual(room.sends, 0)
        }
        XCTAssertEqual(prepared.ciphertext.count, note.bytes.count)
        XCTAssertNotEqual(prepared.ciphertext, note.bytes)
    }

    func testComposerVoiceExtraContentJSONMatchesPlainAndEncryptedWire() throws {
        XCTAssertNil(try OutgoingChatAttachment.voiceExtraContentJSON(
            provider: nil, encrypted: true, filename: "Voice note.ogg"
        ))
        XCTAssertEqual(
            try OutgoingChatAttachment.voiceExtraContentJSON(
                provider: .groq, encrypted: true, filename: "Voice note.ogg"
            ),
            #"{"io.atum.voice_transcription_provider":"groq"}"#
        )
        XCTAssertEqual(
            try OutgoingChatAttachment.voiceExtraContentJSON(
                provider: .groq, encrypted: false, filename: "Voice note.ogg"
            ),
            #"{"filename":"Voice note.ogg","io.atum.voice_transcription_provider":"groq"}"#
        )
    }

    func testVoiceNoteMatrixSendDelegatesToUnifiedEncryptedAttachmentCore() throws {
        let note = try voiceNote()
        let prepared = try VoiceNoteMatrixSend.prepare(note)
        let json = try VoiceNoteMatrixSend.content(
            prepared: prepared.descriptor,
            metadata: note.metadata,
            filename: note.filename,
            provider: nil,
            url: "mxc://test/unified_1"
        )
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(fields["msgtype"] as? String, "m.audio")
        XCTAssertEqual((fields["file"] as? [String: Any])?["url"] as? String, "mxc://test/unified_1")
        XCTAssertEqual(
            VoiceNoteAssistantRoomVerifier.localHint(
                roomType: "io.atum.assistant",
                hasCreateState: true,
                memberStateKeys: ["@owner:test", "@other-assistant:test"],
                owner: "@owner:test",
                assistant: "@assistant:test"
            ),
            .excluded
        )
    }

    private func voiceNote() throws -> OutgoingVoiceNote {
        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [20, 240, 35]))
        return try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: "Voice note.ogg"))
    }
}

private final class VoiceNoteUploadRoom: Room, @unchecked Sendable {
    var cached: EncryptionState
    private(set) var sends = 0

    init(_ cached: EncryptionState) {
        self.cached = cached
        super.init(noHandle: Room.NoHandle())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Fixture has no Rust handle") }
    override func membership() -> Membership { .joined }
    override func encryptionState() -> EncryptionState { cached }
    override func sendRaw(eventType: String, content: String,
                          requestConfigOverride: RequestConfigOverride? = nil) async throws -> String {
        sends += 1
        return "$voice"
    }
}
