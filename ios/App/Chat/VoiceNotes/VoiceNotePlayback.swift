import AtumChat
import AtumVoiceNote
import AVFoundation
import Foundation
import Observation

/// The open chat's voice-note engine, from `LiveAppModel.voiceNoteEngine(for:)`.
/// Nil means the room does not take voice notes now; the composer then hides
/// its record control and disables Send in an open ledge.
struct ChatVoiceNotes {
    let engine: @MainActor (LiveConversationStore) -> VoiceNoteEngine?
}

/// A playable local file and whatever owns it (an SDK media handle, a
/// staged conversion, the review's capture file). The owner lives as long as
/// the player.
struct VoiceNotePlayable {
    let url: URL
    let owner: AnyObject?
}

enum VoiceNotePlaybackError: Error { case unavailable }

/// Desktop `MatrixVoicePlayer` on AVFoundation: loads on the first tap, then
/// plays, pauses and seeks one `AVAudioPlayer`. The audio session takes
/// `.playback` while playing (as Element X's `AudioPlayer` does) so a note is
/// heard with the ring switch on, and is released after.
@MainActor
@Observable
final class VoiceNotePlayback {
    private(set) var playing = false
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var failed = false
    private(set) var position: TimeInterval = 0
    private(set) var length: TimeInterval

    @ObservationIgnored private let load: @MainActor () async throws -> VoiceNotePlayable
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playable: VoiceNotePlayable?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(durationMilliseconds: Int?, load: @escaping @MainActor () async throws -> VoiceNotePlayable) {
        length = Double(durationMilliseconds ?? 0) / 1000
        self.load = load
    }

    var progress: Double { length > 0 ? min(1, position / length) : 0 }
    var canSeek: Bool { loaded && length > 0 }

    func toggle() async {
        guard !busy else { return }
        if playing {
            pause()
            return
        }
        guard VoiceNotePlaybackCoordinator.shared.mayPlay else { return }
        busy = true
        failed = false
        generation += 1
        let current = generation
        do {
            if player == nil {
                let file = try await load()
                guard current == generation else {
                    busy = false
                    return
                }
                let next = try AVAudioPlayer(contentsOf: file.url)
                next.prepareToPlay()
                playable = file
                player = next
                loaded = true
                if next.duration.isFinite, next.duration > 0 { length = next.duration }
            }
            guard let player else { throw VoiceNotePlaybackError.unavailable }
            VoiceNotePlaybackCoordinator.shared.willPlay(self)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            guard player.play() else { throw VoiceNotePlaybackError.unavailable }
            playing = true
            busy = false
            tick()
        } catch {
            guard current == generation else { return }
            release()
            busy = false
            failed = true
        }
    }

    func pause() {
        player?.pause()
        if let player { position = player.currentTime }
        stopped()
    }

    func seek(toFraction fraction: Double) {
        guard canSeek, let player else { return }
        player.currentTime = max(0, min(1, fraction)) * length
        position = player.currentTime
    }

    func seek(by seconds: TimeInterval) {
        guard canSeek else { return }
        seek(toFraction: (position + seconds) / length)
    }

    /// The view went away: stop and let go of the file.
    func close() {
        generation += 1
        busy = false
        release()
    }

    private func release() {
        player?.stop()
        stopped()
        player = nil
        playable = nil
        loaded = false
        position = 0
    }

    private func stopped() {
        ticker?.cancel()
        ticker = nil
        guard playing else { return }
        playing = false
        VoiceNotePlaybackCoordinator.shared.didStop(self)
    }

    /// Follows the player at 20 Hz; an end or an interruption stops it.
    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, let player = self.player else { return }
                if player.isPlaying {
                    self.position = player.currentTime
                } else {
                    self.position = player.currentTime == 0 ? self.length : player.currentTime
                    self.stopped()
                    return
                }
            }
        }
    }
}

/// One note plays at a time, and none while the microphone records one.
@MainActor
final class VoiceNotePlaybackCoordinator {
    static let shared = VoiceNotePlaybackCoordinator()

    private weak var current: VoiceNotePlayback?
    private(set) var captureActive = false

    var mayPlay: Bool { !captureActive }

    func willPlay(_ playback: VoiceNotePlayback) {
        if let current, current !== playback { current.pause() }
        current = playback
    }

    func didStop(_ playback: VoiceNotePlayback) {
        guard current === playback else { return }
        current = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Before the microphone opens (a voice note or dictation).
    func stopAll() {
        current?.pause()
    }

    func setCaptureActive(_ active: Bool) {
        if active { stopAll() }
        captureActive = active
    }
}

extension VoiceNotePlayable {
    /// A received or sent note from the SDK: Ogg Opus is validated and staged
    /// for AVFoundation (`VoiceNoteAudio.playbackFile(ogg:)`) off the main
    /// actor; any other audio plays as it is.
    static func media(_ file: LiveMediaFile) async throws -> VoiceNotePlayable {
        let url = file.url
        let isOgg = await Task.detached(priority: .userInitiated) { voiceNoteStartsWithOggPage(url) }.value
        guard isOgg else { return VoiceNotePlayable(url: url, owner: file) }
        let staged = try await Task.detached(priority: .userInitiated) {
            try VoiceNoteAudio.playbackFile(ogg: url)
        }.value
        return VoiceNotePlayable(url: staged.url, owner: [file, staged] as NSArray)
    }
}

private func voiceNoteStartsWithOggPage(_ url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? handle.close() }
    return (try? handle.read(upToCount: 4)) == Data("OggS".utf8)
}

extension VoiceNoteEngine.State {
    /// The engine's state without its payloads, for `VoiceNotePresentation`.
    var phase: VoiceNotePresentation.Phase {
        switch self {
        case .idle: .idle
        case .starting: .starting
        case .recording: .recording
        case .finishing: .finishing
        case let .review(_, consent): .review(consent: consent)
        case .sending: .sending
        case let .error(failure, draft):
            .failed(VoiceNotePresentation.Failure(rawValue: failure.rawValue) ?? .recordFailed,
                    hasDraft: draft != nil)
        }
    }

    /// The captured note under review, sending, or kept after an error.
    var draft: VoiceNoteDraft? {
        switch self {
        case let .review(draft, _), let .sending(draft): draft
        case let .error(_, draft): draft
        case .idle, .starting, .recording, .finishing: nil
        }
    }
}
