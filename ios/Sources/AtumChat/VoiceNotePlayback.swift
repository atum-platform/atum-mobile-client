import Foundation
import Observation

/// A playable local file and whatever owns it (an SDK media handle, a
/// staged conversion, the review's capture file). The owner lives as long as
/// the player.
public struct VoiceNotePlayable {
    public let url: URL
    public let owner: AnyObject?

    public init(url: URL, owner: AnyObject?) {
        self.url = url
        self.owner = owner
    }
}

public enum VoiceNotePlaybackError: Error { case unavailable }

/// One loaded note on the device's player (the app wraps `AVAudioPlayer`).
@MainActor
public protocol VoiceNoteAudioPlayer: AnyObject {
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get set }
    var isPlaying: Bool { get }
    func play() -> Bool
    func pause()
    func stop()
}

/// The device's audio output: it makes players and owns the one shared audio
/// session (the app: `AVAudioSession` in `.playback` while a note plays).
@MainActor
public protocol VoiceNoteAudioOutput: AnyObject {
    func player(contentsOf url: URL) throws -> any VoiceNoteAudioPlayer
    func activate() throws
    func deactivate()
}

/// Desktop `MatrixVoicePlayer` without the view: loads on the first tap,
/// then plays, pauses and seeks one player. Every start goes through the
/// coordinator, which refuses it while anything holds the microphone.
@available(macOS 14.0, *)
@MainActor
@Observable
public final class VoiceNotePlayback {
    public private(set) var playing = false
    public private(set) var loaded = false
    public private(set) var busy = false
    public private(set) var failed = false
    public private(set) var position: TimeInterval = 0
    public private(set) var length: TimeInterval

    /// The timeline row this note belongs to (its event or transaction ID,
    /// which the remote copy keeps); nil for the review's own preview.
    public let key: String?

    @ObservationIgnored private let load: @MainActor () async throws -> VoiceNotePlayable
    @ObservationIgnored private let coordinator: VoiceNotePlaybackCoordinator
    @ObservationIgnored private var player: (any VoiceNoteAudioPlayer)?
    @ObservationIgnored private var playable: VoiceNotePlayable?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// How many views draw this note now. A playing note with none keeps
    /// playing (desktop keeps a scrolled-away note playing) and is let go
    /// when it stops.
    @ObservationIgnored private var views = 0

    init(key: String?, durationMilliseconds: Int?, coordinator: VoiceNotePlaybackCoordinator,
         load: @escaping @MainActor () async throws -> VoiceNotePlayable) {
        self.key = key
        self.coordinator = coordinator
        length = Double(durationMilliseconds ?? 0) / 1000
        self.load = load
    }

    public var progress: Double { length > 0 ? min(1, position / length) : 0 }
    public var canSeek: Bool { loaded && length > 0 }
    /// No view draws this note; the coordinator keeps it while it plays.
    public var isDetached: Bool { views == 0 }

    public func toggle() async {
        guard !busy else { return }
        if playing {
            pause()
            return
        }
        guard coordinator.mayPlay else { return }
        busy = true
        failed = false
        generation += 1
        let current = generation
        coordinator.beganLoading(self)
        defer { if current == generation { coordinator.endedLoading(self) } }
        do {
            if player == nil {
                let file = try await load()
                // A capture start or the view going away cancelled the load.
                guard current == generation else { return }
                let next = try coordinator.output.player(contentsOf: file.url)
                playable = file
                player = next
                loaded = true
                if next.duration.isFinite, next.duration > 0 { length = next.duration }
            }
            // Recording or dictation may have taken the microphone while the
            // note loaded: keep the file, leave the session alone.
            guard coordinator.mayPlay else {
                busy = false
                return
            }
            guard let player else { throw VoiceNotePlaybackError.unavailable }
            coordinator.willPlay(self)
            try coordinator.output.activate()
            guard player.play() else { throw VoiceNotePlaybackError.unavailable }
            playing = true
            busy = false
            tick()
        } catch {
            guard current == generation else { return }
            busy = false
            failed = true
            release()
            coordinator.didStop(self)
        }
    }

    public func pause() {
        player?.pause()
        if let player { position = player.currentTime }
        stopped()
    }

    public func seek(toFraction fraction: Double) {
        guard canSeek, let player else { return }
        player.currentTime = max(0, min(1, fraction)) * length
        position = player.currentTime
    }

    public func seek(by seconds: TimeInterval) {
        guard canSeek else { return }
        seek(toFraction: (position + seconds) / length)
    }

    /// A view started drawing this note.
    public func attach() { views += 1 }

    /// A view stopped drawing this note. The last one lets it go unless it is
    /// a timeline note that is playing; that one goes when it stops. The
    /// review's preview (no key) always stops with the ledge.
    public func detach() {
        views = max(0, views - 1)
        guard views == 0, !(playing && key != nil) else { return }
        close()
    }

    /// Stop, cancel a load, and let go of the file.
    public func close() {
        cancelLoad()
        release()
    }

    /// A capture is starting: drop an unfinished load before it plays.
    func cancelLoad() {
        guard busy else { return }
        generation += 1
        busy = false
        coordinator.endedLoading(self)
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
        coordinator.didStop(self)
    }

    /// Follows the player at 20 Hz; an end, an interruption or another
    /// microphone holder stops it.
    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, let player = self.player else { return }
                if !self.coordinator.mayPlay {
                    self.pause()
                    return
                }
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

/// One note plays at a time, and none while anything (a voice note,
/// dictation) holds the shared microphone lease. The playing note lives here,
/// keyed by its row, so scrolling it away or the local echo turning into the
/// remote copy keeps it playing.
@available(macOS 14.0, *)
@MainActor
public final class VoiceNotePlaybackCoordinator {
    public let output: any VoiceNoteAudioOutput
    private let microphoneBusy: @MainActor () -> Bool
    /// Strong: a playing note outlives the row that started it.
    public private(set) var current: VoiceNotePlayback?
    private var loading = [ObjectIdentifier: Weak]()

    public init(output: any VoiceNoteAudioOutput, microphoneBusy: @escaping @MainActor () -> Bool) {
        self.output = output
        self.microphoneBusy = microphoneBusy
    }

    public var mayPlay: Bool { !microphoneBusy() }

    /// The row's note: the playing one when this row's note is playing,
    /// otherwise a new player for it.
    public func playback(key: String?, durationMilliseconds: Int?,
                         load: @escaping @MainActor () async throws -> VoiceNotePlayable) -> VoiceNotePlayback {
        if let key, let current, current.key == key { return current }
        return VoiceNotePlayback(key: key, durationMilliseconds: durationMilliseconds, coordinator: self, load: load)
    }

    /// Before the microphone opens (a voice note or dictation): stop the
    /// playing note and drop every unfinished load.
    public func stopAll() {
        for box in loading.values { box.value?.cancelLoad() }
        loading.removeAll()
        current?.pause()
    }

    func beganLoading(_ playback: VoiceNotePlayback) {
        loading[ObjectIdentifier(playback)] = Weak(playback)
    }

    func endedLoading(_ playback: VoiceNotePlayback) {
        loading[ObjectIdentifier(playback)] = nil
    }

    func willPlay(_ playback: VoiceNotePlayback) {
        if let current, current !== playback { current.pause() }
        current = playback
    }

    /// The session is released only when nobody holds the microphone: a
    /// recorder or dictation owns it then.
    func didStop(_ playback: VoiceNotePlayback) {
        guard current === playback else { return }
        current = nil
        if !microphoneBusy() { output.deactivate() }
        if playback.isDetached { playback.close() }
    }

    private struct Weak {
        weak var value: VoiceNotePlayback?
        init(_ value: VoiceNotePlayback) { self.value = value }
    }
}
