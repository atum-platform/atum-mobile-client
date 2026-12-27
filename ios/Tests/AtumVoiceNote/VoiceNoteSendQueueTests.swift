import AtumChat
@testable import AtumVoiceNote
import Foundation
import XCTest

@MainActor
@available(macOS 14.0, *)
final class VoiceNoteSendQueueTests: XCTestCase {
    func testVoiceExtraContentJSONMatchesPlainAndEncryptedWireParity() throws {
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
                provider: nil, encrypted: false, filename: "Voice note.ogg"
            ),
            #"{"filename":"Voice note.ogg"}"#
        )
        XCTAssertEqual(
            try OutgoingChatAttachment.voiceExtraContentJSON(
                provider: .openrouter, encrypted: false, filename: "Voice note.ogg"
            ),
            #"{"filename":"Voice note.ogg","io.atum.voice_transcription_provider":"openrouter"}"#
        )
    }

    func testVoiceAttachmentWakesDisabledSendQueueBeforeEnqueueAndRestoresDraftOnJoinFailure() async throws {
        let recorder = StubVoiceNoteRecorder()
        recorder.file = try makeCapture()
        let source = VoiceSendQueueStubSource()
        await source.setQueueEnabled(false)
        await source.setThrowOnNextSend(true)

        var wakes: [SendQueueRules.Wake] = []
        let engine = VoiceNoteEngine(recorder: recorder) { draft, _ in
            guard let note = draft.outgoing(filename: "Voice note.ogg") else {
                throw VoiceSendQueueStubError.invalidDraft
            }
            let extra = try OutgoingChatAttachment.voiceExtraContentJSON(
                provider: .groq, encrypted: true, filename: note.filename
            )
            let attachment = OutgoingChatAttachment(
                id: UUID().uuidString.lowercased(),
                kind: .voice(durationMilliseconds: note.metadata.duration,
                             waveform: note.metadata.waveform,
                             extraContentJSON: extra),
                filePath: draft.preview.url.path,
                filename: note.filename,
                mimetype: VoiceNoteFormat.mimeType,
                byteSize: UInt64(note.bytes.count)
            )
            try await SendQueueRules.send(attachment: attachment, caption: nil, replyTo: nil, on: source) { wake in
                Task { @MainActor in wakes.append(wake) }
            }
            return .sent
        }

        await engine.start()
        await engine.stop()
        guard case let .review(draft, consent: nil) = engine.state else {
            return XCTFail("Expected review state, got \(engine.state)")
        }

        // First attempt throws during handle.join(): queue woke before send,
        // and the engine retains the exact draft so the user can retry.
        await engine.send()
        guard case let .error(.sendFailed, draft: retained?) = engine.state else {
            return XCTFail("Expected .error(.sendFailed) with retained draft, got \(engine.state)")
        }
        XCTAssertTrue(retained.preview === draft.preview)
        let firstSent = await source.sentAttachments
        XCTAssertTrue(firstSent.isEmpty)

        // Second attempt succeeds: SendQueue ingests the voice attachment once.
        await engine.send()
        guard case .idle = engine.state else {
            return XCTFail("Expected .idle after successful enqueue, got \(engine.state)")
        }
        let sent = await source.sentAttachments
        XCTAssertEqual(sent.count, 1)
        guard case let .voice(duration, waveform, extra)? = sent.first?.kind else {
            return XCTFail("Expected .voice attachment kind")
        }
        XCTAssertEqual(duration, draft.metadata.duration)
        XCTAssertEqual(waveform, draft.metadata.waveform)
        XCTAssertEqual(extra, #"{"io.atum.voice_transcription_provider":"groq"}"#)
        XCTAssertEqual(sent.first?.filename, "Voice note.ogg")
        XCTAssertEqual(sent.first?.mimetype, "audio/ogg")
        let enabledAfter = await source.isSendQueueEnabled()
        XCTAssertTrue(enabledAfter)
    }

    func testConsentFenceRefusalBlocksEnqueueBeforeTouchingTimelineSource() async throws {
        let recorder = StubVoiceNoteRecorder()
        recorder.file = try makeCapture()
        let source = VoiceSendQueueStubSource()
        var allowDispatch = false
        var allowEncryptionMatch = true

        let engine = VoiceNoteEngine(recorder: recorder) { draft, _ in
            guard allowDispatch, allowEncryptionMatch,
                  let note = draft.outgoing(filename: "Voice note.ogg") else {
                throw VoiceSendQueueStubError.blocked
            }
            let attachment = OutgoingChatAttachment(
                id: UUID().uuidString.lowercased(),
                kind: .voice(durationMilliseconds: note.metadata.duration,
                             waveform: note.metadata.waveform,
                             extraContentJSON: nil),
                filePath: draft.preview.url.path,
                filename: note.filename,
                mimetype: VoiceNoteFormat.mimeType,
                byteSize: UInt64(note.bytes.count)
            )
            try await SendQueueRules.send(attachment: attachment, caption: nil, replyTo: nil, on: source)
            return .sent
        }

        await engine.start()
        await engine.stop()
        await engine.send()
        guard case .error(.sendFailed, draft: .some) = engine.state else {
            return XCTFail("Expected blocked send to keep draft")
        }
        var sentCount = await source.sentAttachments.count
        XCTAssertEqual(sentCount, 0)

        allowDispatch = true
        allowEncryptionMatch = false
        await engine.send()
        guard case .error(.sendFailed, draft: .some) = engine.state else {
            return XCTFail("Expected encryption mismatch to keep draft")
        }
        sentCount = await source.sentAttachments.count
        XCTAssertEqual(sentCount, 0)

        allowEncryptionMatch = true
        await engine.send()
        guard case .idle = engine.state else {
            return XCTFail("Expected admitted voice note to enqueue")
        }
        sentCount = await source.sentAttachments.count
        XCTAssertEqual(sentCount, 1)
    }

    func testAbortVoiceEchoUnderConsentHoldLeavesDisabledQueueAsleep() async throws {
        let source = VoiceSendQueueStubSource()
        await source.setQueueEnabled(false)
        try await SendQueueRules.abort(.transaction("txn-voice-1"), on: source, wakesQueue: false)
        let enabledWhileHeld = await source.isSendQueueEnabled()
        XCTAssertFalse(enabledWhileHeld)
        let aborted = await source.aborted
        XCTAssertEqual(aborted, [.transaction("txn-voice-1")])

        try await SendQueueRules.abort(.transaction("txn-voice-2"), on: source, wakesQueue: true)
        let enabledAfterAdmittedAbort = await source.isSendQueueEnabled()
        XCTAssertTrue(enabledAfterAdmittedAbort)
    }
}

private enum VoiceSendQueueStubError: Error {
    case invalidDraft
    case blocked
    case joinFailed
}

private actor VoiceSendQueueStubSource: ChatTimelineSource {
    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    private let continuation: AsyncStream<ChatTimelineOutput>.Continuation
    private var queueEnabled = true
    private var throwOnNextSend = false
    private(set) var sentAttachments = [OutgoingChatAttachment]()
    private(set) var aborted = [ChatEventRef]()

    init() {
        (outputs, continuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
    }

    func setQueueEnabled(_ enabled: Bool) { queueEnabled = enabled }
    func setThrowOnNextSend(_ shouldThrow: Bool) { throwOnNextSend = shouldThrow }

    func start() async {}
    func stop() async { continuation.finish() }
    func send(text: String, replyTo eventID: String?) async throws {}
    func send(attachment: OutgoingChatAttachment, caption: String?, replyTo eventID: String?) async throws {
        if throwOnNextSend {
            throwOnNextSend = false
            throw VoiceSendQueueStubError.joinFailed
        }
        sentAttachments.append(attachment)
    }
    func edit(_ item: ChatEventRef, text: String) async throws {}
    func redact(_ item: ChatEventRef) async throws {}
    func toggleReaction(_ item: ChatEventRef, key: String) async throws {}
    func isSendQueueEnabled() async -> Bool { queueEnabled }
    func enableSendQueue() async { queueEnabled = true }
    func retrySend(_ item: ChatEventRef) async throws {}
    func abortSend(_ item: ChatEventRef) async throws { aborted.append(item) }
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { true }
    func sendReceipt(_ receipt: ChatReceipt) async throws {}
    func fetchReplyDetails(eventID: String) async {}
}
