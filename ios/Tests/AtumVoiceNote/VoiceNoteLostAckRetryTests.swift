import AtumChat
@testable import AtumVoiceNote
import Foundation
import XCTest

/// REQ-VOICE-RETRY-LOST-ACK-01 (Platform Astra Reliability Audit P1 #6):
/// isolated synthetic regression suite. A fake homeserver, synthetic accounts
/// and rooms and a temporary journal directory; no network and no recordings
/// other than a generated tone.
@MainActor
@available(macOS 14.0, *)
final class VoiceNoteLostAckRetryTests: XCTestCase {
    private var directory: URL!
    private let account = "@owner:synthetic.test"
    private let room = "!assistant:synthetic.test"

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-note-lost-ack-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 1. Lost ack -> background -> relaunch -> retry (primary repro)

    func testLostAckThenBackgroundRelaunchRetryReconcilesOneEventAndOneTurn() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .dropResponse
        let recorder = StubRecorder()
        recorder.file = try makeCapture()
        let first = makeEngine(server: server, journal: VoiceNoteSendJournal(directory: directory), recorder: recorder)
        await first.start()
        await first.stop()
        guard case let .review(draft, consent: nil) = first.state else { return XCTFail("\(first.state)") }

        await first.send()
        guard case .error(.sendFailed, draft: _?) = first.state else { return XCTFail("\(first.state)") }
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.uploadCount, 1)
        XCTAssertTrue(server.completed.isEmpty)
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        guard case .unconfirmed(_, attempts: 1)? = try VoiceNoteSendJournal(directory: directory).record(key)?.submission
        else { return XCTFail("willSubmit must persist .unconfirmed before sendRaw") }

        // Background, process death, relaunch: nothing in memory survives.
        server.submitMode = .accept
        let reopened = VoiceNoteSendJournal(directory: directory)
        XCTAssertNil(try reopened.recover(accountID: account, roomID: room,
                                          scope: .init(installationID: UUID(), assistantID: nil)))
        let recovered = try XCTUnwrap(reopened.recover(accountID: account, roomID: room, scope: server.scope))
        XCTAssertEqual(recovered.draft.id, draft.id)
        XCTAssertEqual(recovered.draft.bytes, draft.bytes)
        XCTAssertEqual(recovered.protectedGeneration, 7)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovered.draft.preview.url.path))
        let relaunched = makeEngine(server: server, journal: reopened, recorder: StubRecorder())
        relaunched.restore(recovered.draft)
        let consentBefore = server.consentChecks
        await relaunched.send()

        guard case .idle = relaunched.state else { return XCTFail("\(relaunched.state)") }
        XCTAssertEqual(server.consentChecks, consentBefore + 1, "consent runs again on every retry")
        XCTAssertEqual(server.reconcileCount, 1)
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.uploadCount, 1)
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.completed, [server.acceptedEventIDs[0]])
        XCTAssertNil(try VoiceNoteSendJournal(directory: directory).record(key))
    }

    // MARK: 2. Lost ack -> same-session immediate retry

    func testLostAckImmediateRetryOnSameEngineReconcilesWithoutResubmitting() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .dropResponse
        let engine = makeEngine(server: server, journal: VoiceNoteSendJournal(directory: directory),
                                recorder: StubRecorder())
        let draft = try syntheticDraft()
        engine.restore(draft)
        await engine.send()
        guard case .error(.sendFailed, draft: let kept?) = engine.state else { return XCTFail() }
        XCTAssertEqual(kept.id, draft.id)

        await engine.send()
        guard case .idle = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.uploadCount, 1)
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.completed, server.acceptedEventIDs)
    }

    // MARK: 3. Lost ack -> .incomplete -> later .found

    func testLostAckIncompleteHistoryNeverResubmitsUntilTheEchoResolves() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .dropResponse
        server.undecryptable = true
        let engine = makeEngine(server: server, journal: VoiceNoteSendJournal(directory: directory),
                                recorder: StubRecorder())
        engine.restore(try syntheticDraft())
        await engine.send()

        await engine.send()
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.reconcileCount, 1)
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.serverEvents, 1)

        server.historyPageFails = true
        server.undecryptable = false
        await engine.send()
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail() }
        XCTAssertEqual(server.sendRawCalls, 1)

        server.historyPageFails = false
        await engine.send()
        guard case .idle = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.uploadCount, 1)
        XCTAssertEqual(server.completed, server.acceptedEventIDs)
    }

    // MARK: 4. Submitted but never accepted (.absent) -> one safe retry

    func testSubmittedButNotAcceptedReconcilesAbsentAndSubmitsOnceReusingTheUpload() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .rejectBeforeAccept
        let journal = VoiceNoteSendJournal(directory: directory)
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        engine.restore(draft)
        await engine.send()
        XCTAssertEqual(server.serverEvents, 0)
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        let uploaded = try XCTUnwrap(journal.record(key)?.uploadedMedia)

        server.now.addTimeInterval(121)
        server.submitMode = .accept
        let consentBefore = server.consentChecks
        await engine.send()
        guard case .idle = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.consentChecks, consentBefore + 1)
        XCTAssertEqual(server.encryptionChecks, 2, "encryption is re-verified before the second submission")
        XCTAssertEqual(server.reconcileCount, 1)
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.uploadCount, 1)
        XCTAssertEqual(server.submittedMedia, [uploaded, uploaded])
        XCTAssertEqual(server.completed, server.acceptedEventIDs)
    }

    func testSubmissionBudgetIsCappedAfterRepeatedAbsentEchoes() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .rejectBeforeAccept
        let engine = makeEngine(server: server, journal: VoiceNoteSendJournal(directory: directory),
                                recorder: StubRecorder())
        engine.restore(try syntheticDraft())
        await engine.send()
        await engine.send()
        XCTAssertEqual(server.sendRawCalls, 1, "the first request can still be in flight")
        server.now.addTimeInterval(121)
        await engine.send()
        XCTAssertEqual(server.sendRawCalls, 2)
        server.submitMode = .accept
        await engine.send()
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail() }
        XCTAssertEqual(server.sendRawCalls, VoiceNoteDeliveryCoordinator.maximumSubmissions)
        XCTAssertEqual(server.serverEvents, 0)
    }

    // MARK: 5. Pre-upload failure -> cleanly retryable

    func testPreUploadFailureStaysPendingAndTheRetryUploadsAndSubmitsOnce() async throws {
        let server = FakeHomeserver(sender: account)
        server.uploadFails = true
        let journal = VoiceNoteSendJournal(directory: directory)
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        engine.restore(draft)
        await engine.send()
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail() }
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        XCTAssertEqual(try journal.record(key)?.submission, .pending)
        XCTAssertNil(try journal.record(key)?.uploadedMedia)
        XCTAssertEqual(server.sendRawCalls, 0)

        server.uploadFails = false
        await engine.send()
        guard case .idle = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.consentChecks, 2)
        XCTAssertEqual(server.reconcileCount, 0, "nothing was submitted, so nothing to reconcile")
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.uploadCount, 1)
    }

    // MARK: 6. Consent revocation and account/room isolation

    func testConsentRevokedOnRetryAfterLostAckRefusesWithoutSendingOrTouchingTheJournal() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .dropResponse
        let journal = VoiceNoteSendJournal(directory: directory)
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        engine.restore(draft)
        await engine.send()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        let before = try XCTUnwrap(journal.record(key))

        server.admission = .transcriptionRequired(.openai)
        await engine.send()
        guard case .review(_, consent: .openai) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(try journal.record(key), before)

        server.admission = .transcriptionUnavailable
        await engine.send(confirming: .openai)
        guard case .error(.transcriptionUnavailable, draft: _?) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(try journal.record(key), before)

        server.admission = .admitted(provider: .groq, verifiedEncrypted: true)
        server.aiConsentDenied = true
        await engine.send()
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail() }
        XCTAssertEqual(try journal.record(key), before)
        XCTAssertEqual(server.reconcileCount, 0, "consent runs before any history read")
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.serverEvents, 1)

        server.aiConsentDenied = false
        await engine.send()
        guard case .idle = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.agentTurns, 1)
    }

    func testAnotherAccountOrRoomNeverReadsOrSettlesTheJournalEntry() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .dropResponse
        let journal = VoiceNoteSendJournal(directory: directory)
        let draft = try syntheticDraft()
        let ownerKey = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        _ = try? await VoiceNoteDeliveryCoordinator(journal: journal)
            .deliver(draft, key: ownerKey, operations: server.operations())
        let pending = try XCTUnwrap(journal.record(ownerKey))

        for key in [VoiceNoteSendKey(accountID: "@other:synthetic.test", roomID: room, draftID: draft.id),
                    VoiceNoteSendKey(accountID: account, roomID: "!other:synthetic.test", draftID: draft.id)] {
            XCTAssertNil(try journal.record(key))
            let other = FakeHomeserver(sender: key.accountID)
            let outcome = try await VoiceNoteDeliveryCoordinator(journal: journal)
                .deliver(draft, key: key, operations: other.operations())
            guard case .sent = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(other.reconcileCount, 0, "a fresh scope never reconciles another scope's send")
        }
        XCTAssertEqual(try journal.record(ownerKey), pending)

        try journal.removeAccount("@other:synthetic.test")
        XCTAssertEqual(try journal.record(ownerKey), pending)
        try journal.removeAccount(account)
        XCTAssertNil(try journal.record(ownerKey))
    }

    // MARK: 7. Encryption downgrade fence

    func testRoomProvenEncryptedRefusesARetryThatReportsUnencrypted() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .rejectBeforeAccept
        let journal = VoiceNoteSendJournal(directory: directory)
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        engine.restore(draft)
        await engine.send()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        XCTAssertEqual(try journal.record(key)?.requiresEncryption, true)

        server.submitMode = .accept
        server.now.addTimeInterval(121)
        server.roomEncrypted = false
        server.admission = .admitted(provider: .groq, verifiedEncrypted: false)
        await engine.send()
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.serverEvents, 0)
        XCTAssertEqual(try journal.record(key)?.requiresEncryption, true)
    }

    // MARK: 8. Correlation marker contract

    func testCorrelationMarkerMatchesEncryptedAndPlaintextAudioOnly() throws {
        let id = UUID()
        let marker = VoiceNoteSendMarker.extra(for: id)
        func content(_ msgtype: String, _ extra: [String: Any]) throws -> Data {
            var fields: [String: Any] = ["msgtype": msgtype, "body": "Voice note.ogg"]
            fields.merge(extra) { existing, _ in existing }
            return try JSONSerialization.data(withJSONObject: fields)
        }
        let body = try content("m.audio", marker)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let wire = try XCTUnwrap(json[VoiceNoteSendMarker.key] as? [String: Any])
        XCTAssertEqual(wire["v"] as? Int, 1)
        XCTAssertEqual(wire["id"] as? String, id.uuidString.lowercased())

        // Decrypted `m.room.encrypted` content: the whole message content.
        XCTAssertTrue(try VoiceNoteSendMarker.matches(messageContent: body, id: id))
        // Plaintext `m.room.message`: the history entry's decoded content fields.
        let plaintext = try JSONDecoder().decode(PlaintextContent.self, from: body)
        XCTAssertTrue(VoiceNoteSendMarker.matches(msgtype: plaintext.msgtype, marker: plaintext.voiceNote, id: id))

        let wrongID = try content("m.audio", VoiceNoteSendMarker.extra(for: UUID()))
        let wrongVersion = try content("m.audio", [VoiceNoteSendMarker.key: ["v": 2, "id": id.uuidString.lowercased()]])
        let upperCase = try content("m.audio", [VoiceNoteSendMarker.key: ["v": 1, "id": id.uuidString]])
        let notAudio = try content("m.text", marker)
        let noMarker = try content("m.audio", [:])
        let malformed = try content("m.audio", [VoiceNoteSendMarker.key: "nope"])
        for data in [wrongID, wrongVersion, upperCase, notAudio, noMarker, malformed] {
            XCTAssertFalse(try VoiceNoteSendMarker.matches(messageContent: data, id: id))
            let decoded = try JSONDecoder().decode(PlaintextContent.self, from: data)
            XCTAssertFalse(VoiceNoteSendMarker.matches(msgtype: decoded.msgtype, marker: decoded.voiceNote, id: id))
        }
    }

    // MARK: Journal lifecycle

    func testPostedEntryReturnsAlreadySentWithoutUploadOrSubmit() async throws {
        let server = FakeHomeserver(sender: account)
        let journal = VoiceNoteSendJournal(directory: directory)
        let draft = try syntheticDraft()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        var record = VoiceNoteSendRecord(key: key, digest: VoiceNoteSendJournal.digest(draft.bytes), now: Date())
        record.submission = .posted(eventID: "$earlier")
        try journal.save(record)

        let outcome = try await VoiceNoteDeliveryCoordinator(journal: journal)
            .deliver(draft, key: key, operations: server.operations())
        XCTAssertEqual(outcome, .alreadySent(eventID: "$earlier"))
        XCTAssertEqual(server.consentChecks, 1)
        XCTAssertEqual(server.uploadCount, 0)
        XCTAssertEqual(server.sendRawCalls, 0)
        XCTAssertNil(try journal.record(key))
    }

    func testJournalEntryForDifferentBytesIsNeverSettled() async throws {
        let server = FakeHomeserver(sender: account)
        let journal = VoiceNoteSendJournal(directory: directory)
        let draft = try syntheticDraft()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        var record = VoiceNoteSendRecord(key: key, digest: "not-these-bytes", now: Date())
        record.submission = .unconfirmed(attemptAt: Date(), attempts: 1)
        try journal.save(record)
        do {
            _ = try await VoiceNoteDeliveryCoordinator(journal: journal)
                .deliver(draft, key: key, operations: server.operations())
            XCTFail("Expected invalidState")
        } catch VoiceNoteDeliveryError.invalidState {}
        XCTAssertEqual(server.sendRawCalls, 0)
        XCTAssertEqual(server.reconcileCount, 0)
    }

    func testDiscardRemovesTheEntryAndPruneDropsExpiredOnes() async throws {
        let server = FakeHomeserver(sender: account)
        server.submitMode = .dropResponse
        let journal = VoiceNoteSendJournal(directory: directory)
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        engine.restore(draft)
        await engine.send()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        XCTAssertNotNil(try journal.record(key))
        engine.cancel()
        guard case .idle = engine.state else { return XCTFail() }
        XCTAssertNil(try journal.record(key))

        let stale = VoiceNoteSendKey(accountID: account, roomID: room, draftID: UUID())
        try journal.save(VoiceNoteSendRecord(key: stale, digest: "x", now: Date(timeIntervalSince1970: 0)))
        let fresh = VoiceNoteSendKey(accountID: account, roomID: room, draftID: UUID())
        try journal.save(VoiceNoteSendRecord(key: fresh, digest: "y", now: Date()))
        journal.pruneExpired(now: Date())
        XCTAssertNil(try journal.record(stale))
        XCTAssertNotNil(try journal.record(fresh))
    }

    func testScopeChangeDuringUploadReconcileOrRawSendCannotResurrectOrComplete() async throws {
        for stage in ["upload", "reconcile", "send"] {
            let server = FakeHomeserver(sender: account)
            let journal = VoiceNoteSendJournal(directory: directory)
            let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
            let draft = try syntheticDraft()
            let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
            engine.restore(draft)
            let invalidate = { [weak server, account] in
                server?.current = false
                try journal.removeAccount(account)
            }
            switch stage {
            case "upload": server.afterUpload = invalidate
            case "reconcile":
                server.submitMode = .dropResponse
                await engine.send()
                server.afterReconcile = invalidate
            default: server.afterAccept = invalidate
            }
            await engine.send()
            XCTAssertFalse(server.current)
            XCTAssertNil(try journal.record(key))
            XCTAssertTrue(server.completed.isEmpty)
            XCTAssertEqual(server.sendRawCalls, stage == "upload" ? 0 : 1)
        }
    }

    func testFinalEncryptionUpgradeAndFailedResubmitKeepOriginalAmbiguity() async throws {
        let server = FakeHomeserver(sender: account)
        server.admission = .admitted(provider: .groq, verifiedEncrypted: false)
        server.submitMode = .rejectBeforeAccept
        let journal = VoiceNoteSendJournal(directory: directory)
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        engine.restore(draft)
        await engine.send()
        XCTAssertEqual(try journal.record(key)?.requiresEncryption, true)
        server.now.addTimeInterval(121)
        server.roomEncrypted = false
        await engine.send()
        XCTAssertEqual(server.sendRawCalls, 1)
        guard case .unconfirmed(_, 1)? = try journal.record(key)?.submission else { return XCTFail() }
        server.roomEncrypted = true
        server.admission = .admitted(provider: .groq, verifiedEncrypted: true)
        server.submitMode = .accept
        await engine.send()
        XCTAssertEqual(server.reconcileCount, 2)
        XCTAssertEqual(server.serverEvents, 1)
        XCTAssertEqual(server.uploadCount, 1)
    }

    func testUpgradeBeforeSDKRefusalAndAtomicSubmissionBeforeCancellation() async throws {
        let journal = VoiceNoteSendJournal(directory: directory)
        let server = FakeHomeserver(sender: account)
        server.admission = .admitted(provider: .groq, verifiedEncrypted: false)
        server.sdkCacheMismatch = true
        let engine = makeEngine(server: server, journal: journal, recorder: StubRecorder())
        let draft = try syntheticDraft()
        let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
        engine.restore(draft)
        await engine.send()
        XCTAssertEqual(try journal.record(key)?.submission, .pending)
        XCTAssertEqual(try journal.record(key)?.requiresEncryption, true)
        XCTAssertEqual(server.sendRawCalls, 0)
        server.sdkCacheMismatch = false
        server.admission = .admitted(provider: .groq, verifiedEncrypted: true)
        server.beforeSendRaw = { [weak engine] in
            engine?.cancel()
            guard case .unconfirmed(_, 1)? = try journal.record(key)?.submission else { return XCTFail() }
        }
        server.submitMode = .dropResponse
        await engine.send()
        XCTAssertEqual(server.sendRawCalls, 1)
        guard case .error(.sendFailed, draft: _?) = engine.state else { return XCTFail() }
        await engine.send()
        XCTAssertEqual(server.sendRawCalls, 1)
        XCTAssertEqual(server.agentTurns, 1)
        XCTAssertEqual(server.completed, server.acceptedEventIDs)
    }

    // MARK: Helpers

    private func syntheticDraft() throws -> VoiceNoteDraft {
        VoiceNoteDraft(preview: try VoiceNoteFile(extension: "ogg"), bytes: Data("OggS synthetic \(UUID())".utf8),
                       metadata: try XCTUnwrap(VoiceNoteMetadata(duration: 600, waveform: [4, 8, 16])))
    }

    /// Mirrors `LiveAppModel.voiceNoteEngine(for:)`: the engine's send runs
    /// the coordinator, and an event ID (sent or reconciled) drives the
    /// conversation's handoff, Apple bridge hint and typing stop.
    private func makeEngine(server: FakeHomeserver, journal: VoiceNoteSendJournal,
                            recorder: StubRecorder) -> VoiceNoteEngine {
        let account = account, room = room
        let engine = VoiceNoteEngine(recorder: recorder, microphone: MicrophoneLease()) { draft, _ in
            let key = VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id)
            let outcome = try await VoiceNoteDeliveryCoordinator(journal: journal, now: { server.now })
                .deliver(draft, key: key, operations: server.operations())
            if let eventID = outcome.eventID { server.completed.append(eventID) }
            return outcome.sendResult
        }
        engine.onDiscard = { draft in
            VoiceNoteDeliveryCoordinator(journal: journal)
                .discard(VoiceNoteSendKey(accountID: account, roomID: room, draftID: draft.id))
        }
        return engine
    }
}

/// The plaintext history entry's content shape (`CaptureReconcile.Entry`).
private struct PlaintextContent: Decodable {
    let msgtype: String?
    let voiceNote: VoiceNoteSendMarker.Content?

    enum CodingKeys: String, CodingKey {
        case msgtype
        case voiceNote = "io.atum.voice_note"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        msgtype = try? fields.decodeIfPresent(String.self, forKey: .msgtype)
        voiceNote = try? fields.decodeIfPresent(VoiceNoteSendMarker.Content.self, forKey: .voiceNote)
    }
}

private enum FakeNetworkError: Error { case timedOut, forbidden, uploadFailed, historyUnavailable }

/// A synthetic homeserver plus agent: every accepted `m.audio` event starts
/// exactly one agent turn, as Hermes does.
@MainActor
private final class FakeHomeserver {
    enum SubmitMode { case accept, dropResponse, rejectBeforeAccept }
    private struct Event {
        let id: String
        let sender: String
        let content: Data
        let encrypted: Bool
    }

    let sender: String
    let scope = VoiceNoteRecoveryScope(installationID: UUID(), assistantID: "@assistant:synthetic.test")
    var now = Date()
    var current = true
    var sdkCacheMismatch = false
    var beforeSendRaw: (() throws -> Void)?
    var afterUpload: (() throws -> Void)?
    var afterReconcile: (() throws -> Void)?
    var afterAccept: (() throws -> Void)?
    var submitMode = SubmitMode.accept
    var admission = VoiceNoteDeliveryAdmission.admitted(provider: .groq, verifiedEncrypted: true)
    var aiConsentDenied = false
    var roomEncrypted = true
    var uploadFails = false
    var undecryptable = false
    var historyPageFails = false
    private var events: [Event]
    private var nextID = 0

    private(set) var consentChecks = 0
    private(set) var encryptionChecks = 0
    private(set) var uploadCount = 0
    private(set) var sendRawCalls = 0
    private(set) var reconcileCount = 0
    private(set) var submittedMedia: [VoiceNoteSendRecord.UploadedMedia] = []
    var completed: [String] = []

    init(sender: String) {
        self.sender = sender
        events = [Event(id: "$seed", sender: "@assistant:synthetic.test", content: Data("{}".utf8), encrypted: true)]
    }

    private var audioEvents: [Event] {
        events.filter { (try? JSONSerialization.jsonObject(with: $0.content) as? [String: Any])?["msgtype"] as? String == "m.audio" }
    }
    var serverEvents: Int { audioEvents.count }
    private(set) var agentTurns = 0
    var acceptedEventIDs: [String] { audioEvents.map(\.id) }

    func operations() -> VoiceNoteDeliveryOperations {
        VoiceNoteDeliveryOperations(
            admit: {
                self.consentChecks += 1
                if self.aiConsentDenied { throw FakeNetworkError.forbidden }
                return self.admission
            },
            prepare: { .init(ciphertext: Data("ciphertext".utf8), descriptorJSON: Data(#"{"iv":"x"}"#.utf8)) },
            upload: { _ in
                if self.uploadFails { throw FakeNetworkError.uploadFailed }
                self.uploadCount += 1
                try self.afterUpload?()
                return "mxc://synthetic.test/media\(self.uploadCount)"
            },
            latestEvent: { self.events.last?.id },
            reconcile: { boundary, id in
                self.reconcileCount += 1
                try self.afterReconcile?()
                if self.historyPageFails { throw FakeNetworkError.historyUnavailable }
                var unresolved = false
                for event in self.events.reversed() {
                    if event.id == boundary { return unresolved ? .incomplete : .absent }
                    guard event.sender == self.sender else { continue }
                    if event.encrypted, self.undecryptable { unresolved = true; continue }
                    if try VoiceNoteSendMarker.matches(messageContent: event.content, id: id) { return .found(event.id) }
                }
                return .incomplete
            },
            isCurrent: { self.current },
            recoveryScope: scope,
            protectedGeneration: { 7 },
            submit: { media, provider, verifiedEncrypted, extra, observeEncryption, willSubmit in
                // `VoiceNoteMatrixSend.sendMessage`: encryption is read again
                // right before `willSubmit`, then `sendRaw`.
                self.encryptionChecks += 1
                guard !verifiedEncrypted || self.roomEncrypted else { throw FakeNetworkError.forbidden }
                try observeEncryption(self.roomEncrypted)
                if self.sdkCacheMismatch { throw FakeNetworkError.forbidden }
                try willSubmit()
                try self.beforeSendRaw?()
                self.sendRawCalls += 1
                self.submittedMedia.append(media)
                switch self.submitMode {
                case .rejectBeforeAccept: throw FakeNetworkError.timedOut
                case .accept, .dropResponse: break
                }
                var content: [String: Any] = ["msgtype": "m.audio", "body": "Voice note.ogg",
                                              "file": ["url": media.url]]
                if let provider { content["io.atum.transcription_provider"] = provider.rawValue }
                content.merge(extra) { existing, _ in existing }
                self.nextID += 1
                let id = "$voice\(self.nextID)"
                self.events.append(Event(id: id, sender: self.sender,
                                         content: try JSONSerialization.data(withJSONObject: content),
                                         encrypted: self.roomEncrypted))
                self.agentTurns += 1
                try self.afterAccept?()
                if self.submitMode == .dropResponse { throw FakeNetworkError.timedOut }
                return id
            }
        )
    }
}

@MainActor
private final class StubRecorder: VoiceNoteRecording {
    var file: VoiceNoteFile?
    private var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?

    func requestPermission() async -> Bool { true }
    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws { self.update = update }
    func stop() {
        let callback = update, capture = file
        cancel()
        if let capture { callback?(.stopped(capture)) }
    }
    func cancel() {
        file = nil
        update = nil
    }
}
