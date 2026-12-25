import AtumChat
import Foundation
import Observation
import OSLog

public struct VoiceNoteDraft: Sendable {
    /// Stable across retries (and a restore), so a send whose acknowledgement
    /// was lost is recognised instead of repeated (`VoiceNoteSendJournal`).
    public let id: UUID
    public let preview: VoiceNoteFile
    public let metadata: VoiceNoteMetadata
    let bytes: Data

    init(id: UUID = UUID(), preview: VoiceNoteFile, bytes: Data, metadata: VoiceNoteMetadata) {
        self.id = id
        self.preview = preview
        self.bytes = bytes
        self.metadata = metadata
    }

    public func outgoing(filename: String) -> OutgoingVoiceNote? {
        OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: filename)
    }
}

public enum VoiceNoteSendResult: Equatable, Sendable {
    case sent
    case transcriptionRequired(VoiceNoteProvider)
    case transcriptionUnavailable
}

@MainActor
protocol VoiceNoteRecording: AnyObject {
    func requestPermission() async -> Bool
    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws
    func stop()
    func cancel()
}

enum VoiceNoteCaptureUpdate {
    case meter(milliseconds: Int, peak: UInt16)
    case stopped(VoiceNoteFile)
    case failed
}

@available(macOS 14.0, *)
@MainActor
@Observable
public final class VoiceNoteEngine {
    private static let logger = Logger(subsystem: "com.atum.mobile", category: "capture")

    /// Raw values are the suffixes of the desktop design export's copy keys.
    public enum Failure: String, Equatable, Sendable {
        case microphoneDenied, tooShort, recordFailed, sendFailed, transcriptionUnavailable
    }

    public enum State {
        case idle
        case starting
        case recording
        case finishing
        case review(VoiceNoteDraft, consent: VoiceNoteProvider?)
        case sending(VoiceNoteDraft)
        case error(Failure, draft: VoiceNoteDraft?)
    }

    public private(set) var state: State = .idle
    public private(set) var elapsedMilliseconds = 0
    public private(set) var livePeaks: [UInt16] = []

    public typealias Send = @MainActor (VoiceNoteDraft, VoiceNoteProvider?) async throws -> VoiceNoteSendResult
    @ObservationIgnored private let recorder: any VoiceNoteRecording
    @ObservationIgnored private let microphone: MicrophoneLease
    @ObservationIgnored private let canStart: @MainActor () -> Bool
    @ObservationIgnored private let sendDraft: Send
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var microphoneToken: MicrophoneLease.Token?
    @ObservationIgnored private var finishing: Task<Void, Never>?
    /// Told when the user discards a draft, so its send journal goes too.
    @ObservationIgnored public var onDiscard: (@MainActor (VoiceNoteDraft) -> Void)?

    init(recorder: any VoiceNoteRecording, microphone: MicrophoneLease? = nil,
         canStart: @escaping @MainActor () -> Bool = { true },
         send: @escaping Send) {
        self.recorder = recorder
        self.microphone = microphone ?? .shared
        self.canStart = canStart
        self.sendDraft = send
    }

    public func start() async {
        switch state {
        case .idle, .error(_, draft: nil): break
        default: return
        }
        guard canStart() else { return }
        guard let token = microphone.acquire() else {
            Self.logger.error("VoiceNoteEngine.start failed reason=microphone_lease_held")
            state = .error(.recordFailed, draft: nil)
            return
        }
        microphoneToken = token
        generation += 1
        let current = generation
        elapsedMilliseconds = 0
        livePeaks = []
        state = .starting

        let allowed = await recorder.requestPermission()
        guard generation == current else { return }
        guard !Task.isCancelled, canStart() else {
            cancel()
            return
        }
        guard allowed else {
            Self.logger.error("VoiceNoteEngine.start failed reason=microphone_permission_denied")
            releaseMicrophone()
            state = .error(.microphoneDenied, draft: nil)
            return
        }

        do {
            try recorder.start { [weak self] update in
                guard let self, self.generation == current else { return }
                self.receive(update)
            }
            state = .recording
        } catch {
            let nsError = error as NSError
            Self.logger.error(
                "VoiceNoteEngine.start recorder threw domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
            )
            releaseMicrophone()
            state = .error(.recordFailed, draft: nil)
        }
    }

    public func stop() async {
        guard case .recording = state else { return }
        recorder.stop()
        await finishing?.value
    }

    /// A send already in flight keeps its draft until it succeeds or fails.
    public func cancel() {
        let discarded: VoiceNoteDraft?
        switch state {
        case .sending: return
        case let .review(draft, _), let .error(_, draft?): discarded = draft
        default: discarded = nil
        }
        generation += 1
        releaseMicrophone()
        finishing?.cancel()
        finishing = nil
        state = .idle
        elapsedMilliseconds = 0
        livePeaks = []
        if let discarded { onDiscard?(discarded) }
    }

    /// A draft retained across a relaunch returns as a failed send, so the
    /// next `send()` reconciles any earlier submission before it retries.
    public func restore(_ draft: VoiceNoteDraft) {
        guard case .idle = state else { return }
        state = .error(.sendFailed, draft: draft)
    }

    private func releaseMicrophone() {
        guard let token = microphoneToken else { return }
        microphoneToken = nil
        microphone.release(token) { recorder.cancel() }
    }

    public func dismissConsent() {
        guard case let .review(draft, _) = state else { return }
        state = .review(draft, consent: nil)
    }

    public func send(confirming provider: VoiceNoteProvider? = nil) async {
        let draft: VoiceNoteDraft
        switch state {
        case let .review(value, consent) where provider == consent:
            draft = value
        case let .error(_, draft: value?) where provider == nil:
            draft = value
        default:
            return
        }

        state = .sending(draft)
        do {
            switch try await sendDraft(draft, provider) {
            case .sent:
                state = .idle
                elapsedMilliseconds = 0
                livePeaks = []
            case let .transcriptionRequired(current):
                state = .review(draft, consent: current)
            case .transcriptionUnavailable:
                state = .error(.transcriptionUnavailable, draft: draft)
            }
        } catch {
            state = .error(.sendFailed, draft: draft)
        }
    }

    private func receive(_ update: VoiceNoteCaptureUpdate) {
        guard case .recording = state else { return }
        switch update {
        case let .meter(milliseconds, peak):
            elapsedMilliseconds = milliseconds
            livePeaks.append(peak)
            if livePeaks.count > 30 { livePeaks.removeFirst() }
        case .failed:
            releaseMicrophone()
            state = .error(.recordFailed, draft: nil)
        case let .stopped(file):
            releaseMicrophone()
            state = .finishing
            let current = generation
            finishing = Task { [weak self] in
                let work = Task.detached(priority: .userInitiated) {
                    switch file.policy {
                    case .temporary: try VoiceNoteAudio.finish(file)
                    case .durableCapture: try VoiceNoteAudio.finishCapture(file)
                    }
                }
                let result = await work.result
                guard let self, self.generation == current else { return }
                self.finishing = nil
                switch result {
                case let .success(draft):
                    self.elapsedMilliseconds = draft.metadata.duration
                    self.state = .review(draft, consent: nil)
                case .failure(VoiceNoteAudioError.tooShort):
                    self.state = .error(.tooShort, draft: nil)
                case .failure:
                    self.state = .error(.recordFailed, draft: nil)
                }
            }
        }
    }
}
