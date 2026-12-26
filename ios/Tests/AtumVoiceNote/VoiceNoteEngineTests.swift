import AtumChat
@testable import AtumVoiceNote
import AVFoundation
import XCTest

@MainActor
@available(macOS 14.0, *)
final class VoiceNoteEngineTests: XCTestCase {
    func testRecorderStartThrowReleasesMicrophoneLeaseAndReportsRecordFailed() async {
        let microphone = MicrophoneLease()
        let recorder = TestRecorder()
        recorder.startError = TestError.refused
        let engine = VoiceNoteEngine(recorder: recorder, microphone: microphone) { _, _ in
            XCTFail("Unexpected send")
            return .sent
        }

        await engine.start()
        guard case .error(.recordFailed, draft: nil) = engine.state else {
            return XCTFail("Expected .error(.recordFailed), got \(engine.state)")
        }
        XCTAssertEqual(recorder.startCount, 1)
        XCTAssertEqual(recorder.cancelCount, 1)
        XCTAssertNotNil(microphone.acquire())
    }

    func testOverlappingPermissionAndStaleTeardownDoNotTouchAnotherOwner() async throws {
        let microphone = MicrophoneLease()
        let recorder = TestRecorder()
        var permission: CheckedContinuation<Void, Never>?
        let (entered, signal) = AsyncStream<Void>.makeStream()
        recorder.onPermission = {
            await withCheckedContinuation {
                permission = $0
                signal.yield()
            }
        }
        let otherRecorder = TestRecorder()
        let engine = VoiceNoteEngine(recorder: recorder, microphone: microphone) { _, _ in .sent }
        let other = VoiceNoteEngine(recorder: otherRecorder, microphone: microphone) { _, _ in .sent }
        let start = Task { await engine.start() }
        var entries = entered.makeAsyncIterator()
        await entries.next()

        await other.start()
        guard case .error(.recordFailed, draft: nil) = other.state else { return XCTFail() }
        XCTAssertEqual(otherRecorder.permissionCount, 0)
        other.cancel()
        XCTAssertEqual(otherRecorder.cancelCount, 0)
        XCTAssertNil(microphone.acquire())

        engine.cancel()
        await other.start()
        permission?.resume()
        await start.value
        engine.cancel()
        guard case .recording = other.state else { return XCTFail() }
        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertEqual(recorder.cancelCount, 1)
        XCTAssertEqual(otherRecorder.cancelCount, 0)
        XCTAssertNil(microphone.acquire())

        other.cancel()
        XCTAssertEqual(otherRecorder.cancelCount, 1)
        XCTAssertNotNil(microphone.acquire())
    }

    func testPermissionDenialAndCancelDuringPermissionPrompt() async {
        let recorder = TestRecorder()
        recorder.allowed = false
        let engine = VoiceNoteEngine(recorder: recorder) { _, _ in XCTFail("Unexpected send"); return .sent }
        await engine.start()
        guard case .error(.microphoneDenied, draft: nil) = engine.state else { return XCTFail() }
        XCTAssertEqual(recorder.startCount, 0)

        recorder.onPermission = { engine.cancel() }
        recorder.allowed = true
        await engine.start()
        guard case .idle = engine.state else { return XCTFail() }
        XCTAssertEqual(recorder.startCount, 0)
    }

    func testRejectsOneFrameBelowHalfSecondAndClearsCaptureOnCancel() async throws {
        let recorder = TestRecorder()
        let engine = VoiceNoteEngine(recorder: recorder) { _, _ in XCTFail("Unexpected send"); return .sent }
        recorder.file = try makeCapture(frames: 23_999)
        await engine.start()
        guard case .recording = engine.state else { return XCTFail() }
        await engine.stop()
        guard case .error(.tooShort, draft: nil) = engine.state else { return XCTFail() }

        recorder.file = try makeCapture()
        await engine.start()
        let path = try XCTUnwrap(recorder.file?.url)
        engine.cancel()
        guard case .idle = engine.state else { return XCTFail() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
    }

    func testLivePeaksAndInterruption() async {
        let recorder = TestRecorder()
        let engine = VoiceNoteEngine(recorder: recorder) { _, _ in XCTFail("Unexpected send"); return .sent }
        await engine.start()
        for index in 1...35 { recorder.update?(.meter(milliseconds: index * 80, peak: UInt16(index * 8))) }
        XCTAssertEqual(engine.elapsedMilliseconds, 2800)
        XCTAssertEqual(engine.livePeaks.count, 30)
        XCTAssertEqual(engine.livePeaks.first, 48)

        let callback = recorder.update
        recorder.cancel()
        callback?(.failed)
        guard case .error(.recordFailed, draft: nil) = engine.state else { return XCTFail() }
        engine.cancel()
        XCTAssertTrue(engine.livePeaks.isEmpty)
    }

    func testReviewKeepsLocalPreviewAndAFailedSendCanRetryOnce() async throws {
        let recorder = TestRecorder()
        recorder.file = try makeCapture()
        var attempts = 0
        var sent: Data?
        let engine = VoiceNoteEngine(recorder: recorder) { draft, _ in
            attempts += 1
            if attempts == 1 { throw TestError.refused }
            sent = draft.bytes
            return .sent
        }

        await engine.start()
        await engine.stop()
        guard case let .review(draft, consent: nil) = engine.state else { return XCTFail() }
        XCTAssertEqual(draft.metadata.duration, 500)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draft.preview.url.path))
        XCTAssertEqual(attempts, 0)
        await engine.send()
        guard case let .error(.sendFailed, draft: retained?) = engine.state else { return XCTFail() }
        XCTAssertTrue(retained.preview === draft.preview)
        await engine.send()
        await engine.send()
        guard case .idle = engine.state else { return XCTFail() }
        XCTAssertEqual(sent, draft.bytes)
        XCTAssertEqual(attempts, 2)
    }

    func testConsentDismissalKeepsDraftAndProviderChangeRequiresAnotherConfirmation() async throws {
        let recorder = TestRecorder()
        recorder.file = try makeCapture()
        var provider: VoiceNoteProvider = .groq
        var attempts: [VoiceNoteProvider?] = []
        var accepted = false
        let engine = VoiceNoteEngine(recorder: recorder) { _, confirmed in
            attempts.append(confirmed)
            guard confirmed == provider else { return .transcriptionRequired(provider) }
            accepted = true
            return .sent
        }
        await engine.start()
        await engine.stop()
        await engine.send()
        guard case .review(_, consent: .groq) = engine.state else { return XCTFail() }
        engine.dismissConsent()
        guard case .review(_, consent: nil) = engine.state else { return XCTFail() }
        await engine.send()
        provider = .openai
        await engine.send(confirming: .groq)
        guard case .review(_, consent: .openai) = engine.state else { return XCTFail() }
        await engine.send(confirming: .groq)
        XCTAssertFalse(accepted)
        await engine.send(confirming: .openai)
        XCTAssertTrue(accepted)
        XCTAssertEqual(attempts, [nil, nil, .groq, .openai])
    }

    /// REQ-CAPTURE-DELIVERY-01: the composer's voice note to an assistant
    /// advertising `openrouter`, over the real consent decision. The older
    /// local grant does not cover it; only "OK" on OpenRouter writes its grant;
    /// an unfamiliar provider stays unavailable with the draft kept.
    func testComposerVoiceNoteAsksForOpenRouterAndNeverReusesAnotherProvidersGrant() async throws {
        let assistant = "@raymond:test"
        var providerRaw: String? = "openrouter"
        var grants = [try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .local):
                        VoiceNoteTranscription.grantJSON]
        var writes: [String] = []
        var sent = 0
        let recorder = TestRecorder()
        recorder.file = try makeCapture()
        let engine = VoiceNoteEngine(recorder: recorder) { _, confirmed in
            let decision = try await VoiceNoteTranscription.decide(
                assistantID: assistant, currentProvider: providerRaw.flatMap(VoiceNoteProvider.init(rawValue:)),
                confirmed: confirmed, read: { grants[$0] },
                writeGrant: { writes.append($0); grants[$0] = VoiceNoteTranscription.grantJSON })
            switch decision {
            case .allowed:
                sent += 1
                return .sent
            case let .required(provider): return .transcriptionRequired(provider)
            case .unavailable: return .transcriptionUnavailable
            }
        }
        await engine.start()
        await engine.stop()
        await engine.send()
        guard case .review(_, consent: .openrouter) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(writes, [])
        await engine.send(confirming: .local)
        guard case .review(_, consent: .openrouter) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(writes, [])
        XCTAssertEqual(sent, 0)
        await engine.send(confirming: .openrouter)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(writes, [try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .openrouter)])

        // A later note to an unfamiliar provider keeps its draft and grants nothing.
        providerRaw = "future-asr"
        recorder.file = try makeCapture()
        await engine.start()
        await engine.stop()
        await engine.send()
        guard case .error(.transcriptionUnavailable, draft: _?) = engine.state else { return XCTFail("\(engine.state)") }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(sent, 1)
    }

    func testConcurrentSendAttemptsAndCancelCannotDuplicateTheActiveSend() async throws {
        let recorder = TestRecorder()
        recorder.file = try makeCapture()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        var resume: CheckedContinuation<VoiceNoteSendResult, Never>?
        var attempts = 0
        let engine = VoiceNoteEngine(recorder: recorder) { _, _ in
            attempts += 1
            return await withCheckedContinuation {
                resume = $0
                signal.yield()
            }
        }
        await engine.start()
        await engine.stop()
        guard case .review = engine.state else { return XCTFail() }
        let send = Task { await engine.send() }
        var entries = entered.makeAsyncIterator()
        await entries.next()
        engine.cancel()
        await engine.send()
        resume?.resume(returning: .transcriptionUnavailable)
        await send.value
        guard case .error(.transcriptionUnavailable, draft: .some) = engine.state else { return XCTFail() }
        XCTAssertEqual(attempts, 1)
        engine.cancel()
        guard case .idle = engine.state else { return XCTFail() }
    }

    func testLockedOrBackgroundCaptureUsesMixablePlayAndRecordFirst() throws {
        var attempted: [CaptureAudioSessionStep] = []
        let chosen = try CaptureAudioSessionPolicy.activate(isBackground: true, apply: { step in
            attempted.append(step)
            // Simulate iOS rejecting non-mixable `.record` in background with `!int` (560557684).
            if !step.mixWithOthers {
                throw NSError(domain: NSOSStatusErrorDomain, code: 560_557_684)
            }
        })
        XCTAssertEqual(attempted.count, 1)
        XCTAssertEqual(chosen.category, .playAndRecord)
        XCTAssertTrue(chosen.mixWithOthers)
        XCTAssertTrue(chosen.allowBluetoothHFP)
    }

    func testBackgroundCaptureFallsBackFromBluetoothHFPToPlainMixablePlayAndRecord() throws {
        var failures: [String] = []
        let chosen = try CaptureAudioSessionPolicy.activate(
            isBackground: true,
            apply: { step in
                if step.allowBluetoothHFP { throw TestError.refused }
            },
            onFailure: { step, _ in failures.append(step.label) }
        )
        XCTAssertEqual(failures, ["audio_session_bg_play_and_record_hfp"])
        XCTAssertEqual(chosen.category, .playAndRecord)
        XCTAssertTrue(chosen.mixWithOthers)
        XCTAssertFalse(chosen.allowBluetoothHFP)
    }

    func testForegroundCapturePrefersRecordAndFallsBackToMixablePlayAndRecordOnCannotInterruptOthers() throws {
        var attempted: [CaptureAudioSessionStep] = []
        let chosen = try CaptureAudioSessionPolicy.activate(isBackground: false, apply: { step in
            attempted.append(step)
            if step.category == .record {
                throw NSError(domain: NSOSStatusErrorDomain, code: 560_557_684)
            }
        })
        XCTAssertEqual(attempted.map(\.category), [.record, .playAndRecord])
        XCTAssertTrue(chosen.mixWithOthers)
        XCTAssertTrue(chosen.allowBluetoothHFP)
    }
}

private enum TestError: Error { case refused }

@MainActor
private final class TestRecorder: VoiceNoteRecording {
    var allowed = true
    var startError: (any Error)?
    var onPermission: (() async -> Void)?
    var file: VoiceNoteFile?
    var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?
    private(set) var startCount = 0
    private(set) var cancelCount = 0
    private(set) var permissionCount = 0

    func requestPermission() async -> Bool {
        permissionCount += 1
        await onPermission?()
        return allowed
    }

    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws {
        startCount += 1
        if let startError { throw startError }
        self.update = update
    }

    func stop() {
        let callback = update
        let capture = file
        cancel()
        if let capture { callback?(.stopped(capture)) }
    }

    func cancel() {
        cancelCount += 1
        file = nil
        update = nil
    }
}

func makeCapture(frames: AVAudioFrameCount = 24_000, amplitude: Float = -0.25) throws -> VoiceNoteFile {
    let capture = try VoiceNoteFile(extension: "caf")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    buffer.frameLength = frames
    channel.initialize(repeating: amplitude, count: Int(frames))
    let output = try AVAudioFile(forWriting: capture.url, settings: VoiceNoteAudio.captureSettings)
    try output.write(from: buffer)
    return capture
}
