@testable import AtumChat
import XCTest

/// R17 VN2 fix r2: `VoiceNotePlaybackCoordinator` and `VoiceNotePlayback` on
/// a fake player and session. One note at a time; none while anything holds
/// the shared microphone lease; a load that finishes after capture starts
/// never touches the session; a failed start runs the stop path; a playing
/// note outlives its row.
@available(macOS 14.0, *)
@MainActor
final class VoiceNotePlaybackTests: XCTestCase {
    private var output: FakeOutput!
    private var microphoneHeld = false
    private var coordinator: VoiceNotePlaybackCoordinator!

    override func setUp() async throws {
        output = FakeOutput()
        microphoneHeld = false
        coordinator = VoiceNotePlaybackCoordinator(output: output, microphoneBusy: { [unowned self] in
            self.microphoneHeld
        })
    }

    private func note(_ key: String? = "row", load: (@MainActor () async throws -> VoiceNotePlayable)? = nil)
        -> VoiceNotePlayback {
        let playback = coordinator.playback(key: key, durationMilliseconds: 4_000,
                                            load: load ?? { VoiceNotePlayable(url: URL(fileURLWithPath: "/n"), owner: nil) })
        playback.attach()
        return playback
    }

    func testOneNotePlaysAtATime() async {
        let first = note("a")
        let second = note("b")
        await first.toggle()
        XCTAssertTrue(first.playing)
        XCTAssertTrue(coordinator.current === first)
        await second.toggle()
        XCTAssertTrue(second.playing)
        XCTAssertFalse(first.playing, "starting another note pauses the first")
        XCTAssertTrue(coordinator.current === second)
        XCTAssertEqual(output.players.map(\.playing), [false, true])
        second.pause()
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(output.deactivations, 2, "each stop releases the session when nobody holds the microphone")
    }

    func testAHeldLeaseRefusesPlaybackAndKeepsTheSession() async {
        var loads = 0
        let playback = note { loads += 1; return VoiceNotePlayable(url: URL(fileURLWithPath: "/n"), owner: nil) }
        microphoneHeld = true // dictation or a recording holds the shared lease
        await playback.toggle()
        XCTAssertFalse(playback.playing)
        XCTAssertFalse(playback.busy)
        XCTAssertEqual(loads, 0, "nothing loads while the microphone is held")
        XCTAssertEqual(output.activations, 0)
        XCTAssertEqual(output.deactivations, 0, "the session under a lease holder is never deactivated")
    }

    func testStoppingUnderALeaseHolderNeverDeactivatesTheSession() async {
        let playback = note()
        await playback.toggle()
        XCTAssertTrue(playback.playing)
        microphoneHeld = true // dictation took the lease without going through stopAll
        playback.pause()
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(output.deactivations, 0)
    }

    func testALoadThatFinishesAfterRecordingStartsNeverPlays() async {
        let gate = Gate()
        let playback = note {
            await gate.wait()
            return VoiceNotePlayable(url: URL(fileURLWithPath: "/n"), owner: nil)
        }
        let tap = Task { await playback.toggle() }
        await gate.waitUntilWaiting()
        XCTAssertTrue(playback.busy)
        // Record (or dictation) starts: the composer calls stopAll, then the
        // engine takes the lease.
        coordinator.stopAll()
        microphoneHeld = true
        XCTAssertFalse(playback.busy, "the load is cancelled")
        gate.open()
        await tap.value
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(output.activations, 0, "the session is never switched mid-recording")
        XCTAssertNil(coordinator.current)
    }

    func testALeaseTakenDuringTheLoadIsCheckedBeforeTheSession() async {
        let gate = Gate()
        let playback = note {
            await gate.wait()
            return VoiceNotePlayable(url: URL(fileURLWithPath: "/n"), owner: nil)
        }
        let tap = Task { await playback.toggle() }
        await gate.waitUntilWaiting()
        microphoneHeld = true // no stopAll: the lease alone refuses it
        gate.open()
        await tap.value
        XCTAssertFalse(playback.playing)
        XCTAssertFalse(playback.busy)
        XCTAssertTrue(playback.loaded, "the file stays loaded for the next tap")
        XCTAssertEqual(output.activations, 0)
        microphoneHeld = false
        await playback.toggle()
        XCTAssertTrue(playback.playing)
    }

    func testAFailedPlayRunsTheStopPath() async {
        output.playSucceeds = false
        let playback = note()
        await playback.toggle()
        XCTAssertFalse(playback.playing)
        XCTAssertTrue(playback.failed)
        XCTAssertFalse(playback.busy)
        XCTAssertNil(coordinator.current, "the coordinator no longer points at the failed note")
        XCTAssertEqual(output.activations, 1)
        XCTAssertEqual(output.deactivations, 1, "the session is released")
    }

    func testAFailedSessionActivationRunsTheStopPath() async {
        output.activationFails = true
        let playback = note()
        await playback.toggle()
        XCTAssertTrue(playback.failed)
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(output.deactivations, 1)
    }

    func testAFailedLoadReportsAndTouchesNothing() async {
        let playback = note { throw VoiceNotePlaybackError.unavailable }
        await playback.toggle()
        XCTAssertTrue(playback.failed)
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(output.activations, 0)
    }

    func testAPlayingNoteOutlivesItsRowAndTheEchoSwap() async {
        let playback = note("$event")
        await playback.toggle()
        playback.detach() // scrolled out of view
        XCTAssertTrue(playback.playing, "desktop keeps a scrolled-away note playing")
        XCTAssertTrue(coordinator.current === playback)

        // The row comes back (or the remote copy replaces the local echo
        // under the same row ID): the same player.
        let again = coordinator.playback(key: "$event", durationMilliseconds: 4_000) {
            XCTFail("a playing note is not loaded again")
            throw VoiceNotePlaybackError.unavailable
        }
        XCTAssertTrue(again === playback)
        XCTAssertFalse(coordinator.playback(key: "$other", durationMilliseconds: nil) {
            throw VoiceNotePlaybackError.unavailable
        } === playback)

        // Once it stops with no view, it lets go of the file.
        playback.pause()
        XCTAssertFalse(playback.loaded)
        XCTAssertNil(coordinator.current)
    }

    func testLeavingTheChatStopsADetachedNote() async {
        let playback = note("$event")
        await playback.toggle()
        playback.detach()
        coordinator.stopAll()
        XCTAssertFalse(playback.playing)
        XCTAssertFalse(playback.loaded)
        XCTAssertNil(coordinator.current)
    }

    func testTheReviewPreviewStopsWithTheLedge() async {
        let preview = note(nil)
        await preview.toggle()
        XCTAssertTrue(preview.playing)
        preview.detach() // Send or Discard closed the ledge
        XCTAssertFalse(preview.playing)
        XCTAssertNil(coordinator.current)
        XCTAssertEqual(output.deactivations, 1)
    }
}

// MARK: Fakes

@MainActor
private final class FakePlayer: VoiceNoteAudioPlayer {
    var duration: TimeInterval = 4
    var currentTime: TimeInterval = 0
    var playing = false
    var playSucceeds: Bool
    var isPlaying: Bool { playing }

    init(playSucceeds: Bool) { self.playSucceeds = playSucceeds }

    func play() -> Bool {
        playing = playSucceeds
        return playSucceeds
    }

    func pause() { playing = false }
    func stop() { playing = false }
}

@MainActor
private final class FakeOutput: VoiceNoteAudioOutput {
    var players = [FakePlayer]()
    var activations = 0
    var deactivations = 0
    var playSucceeds = true
    var activationFails = false

    func player(contentsOf url: URL) throws -> any VoiceNoteAudioPlayer {
        let player = FakePlayer(playSucceeds: playSucceeds)
        players.append(player)
        return player
    }

    func activate() throws {
        activations += 1
        if activationFails { throw VoiceNotePlaybackError.unavailable }
    }

    func deactivate() { deactivations += 1 }
}

/// Holds a load open until the test lets it finish.
@MainActor
private final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilWaiting() async {
        while continuation == nil { await Task.yield() }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
