import AtumChat
import AtumVoiceNote
import AVFoundation
import Foundation

/// The open chat's voice-note admission and engine. `available` is read once
/// per composer render and has no side effects; `engine` creates and keeps
/// the room's engine and is called only from an action (Record), never while
/// a view body is evaluated. Not available means the room does not take voice
/// notes now: the composer hides Record and disables Send in an open ledge.
struct ChatVoiceNotes {
    let available: @MainActor (LiveConversationStore) -> Bool
    let engine: @MainActor (LiveConversationStore) -> VoiceNoteEngine?
}

extension VoiceNotePlaybackCoordinator {
    /// The app's one coordinator: `AVAudioPlayer` on the shared session, and
    /// the shared `MicrophoneLease` (voice notes take it; Action Button capture checks it).
    static let shared = VoiceNotePlaybackCoordinator(output: AVVoiceNoteAudioOutput(),
                                                     microphoneBusy: { MicrophoneLease.shared.isHeld })
}

extension MicrophoneLease {
    /// Someone holds the microphone. The lease has no query of its own (VN1
    /// engine, not edited here); a free lease is taken and handed straight
    /// back on the main actor, so no other holder can see the probe.
    var isHeld: Bool {
        guard let token = acquire() else { return true }
        release(token)
        return false
    }
}

/// `AVAudioSession` in `.playback` while a note plays (as Element X's
/// `AudioPlayer` does) so a note is heard with the ring switch on, released
/// with `notifyOthersOnDeactivation` after.
@MainActor
final class AVVoiceNoteAudioOutput: VoiceNoteAudioOutput {
    func player(contentsOf url: URL) throws -> any VoiceNoteAudioPlayer {
        let player = try AVAudioPlayer(contentsOf: url)
        player.prepareToPlay()
        return AVVoiceNotePlayer(player)
    }

    func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor
private final class AVVoiceNotePlayer: VoiceNoteAudioPlayer {
    private let player: AVAudioPlayer

    init(_ player: AVAudioPlayer) { self.player = player }

    var duration: TimeInterval { player.duration }
    var currentTime: TimeInterval {
        get { player.currentTime }
        set { player.currentTime = newValue }
    }
    var isPlaying: Bool { player.isPlaying }
    func play() -> Bool { player.play() }
    func pause() { player.pause() }
    func stop() { player.stop() }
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
