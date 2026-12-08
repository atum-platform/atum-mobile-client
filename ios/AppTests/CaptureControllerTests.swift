import AtumChat
import AtumNativeAPI
import AtumVoiceNote
@testable import AtumMobile
import XCTest

@MainActor
final class CaptureControllerTests: XCTestCase {
    func testConcurrentStopsAndStaleIDQueueExactlyOnce() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: UUID(), trigger: .islandCompactTap)
        XCTAssertEqual(controller.recordingID, id)
        XCTAssertEqual(fixture.recorder?.stops, 0)

        async let button: Void = controller.stopAndSend(captureID: id, trigger: .actionButton)
        async let overlay: Void = controller.stopAndSend(captureID: id, trigger: .inAppOverlay)
        _ = await (button, overlay)
        await controller.intakeAccepted(captureID: id)
        XCTAssertEqual(fixture.recorder?.stops, 1)
        XCTAssertEqual(fixture.queued, [id])
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sent])
        XCTAssertEqual(try fixture.queue.items(owner: fixture.owner).map(\.state), [.queued])

        await controller.toggle(source: .inApp)
        let next = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .lockScreenCard)
        XCTAssertEqual(controller.recordingID, next)
        await controller.toggle(source: .control)
        await controller.intakeAccepted(captureID: next)
        XCTAssertEqual(fixture.queued, [id, next])
    }

    func testTimerStopsAt600SecondsAndUsesTheSameQueuePath() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let clock = CutoffClock()
        let queued = expectation(description: "Timeout queues the recording")
        let controller = fixture.controller(sleep: { try await clock.sleep($0) }, didQueue: { queued.fulfill() })
        await controller.toggle(source: .control)
        guard case let .recording(capture) = controller.state else { return XCTFail("No recording") }
        XCTAssertEqual(capture.endsAt.timeIntervalSince(capture.startedAt), 600)
        let delay = await clock.fireWhenScheduled()
        XCTAssertEqual(delay, .milliseconds(600_000))
        await fulfillment(of: [queued], timeout: 5)
        await controller.intakeAccepted(captureID: capture.id)
        XCTAssertEqual(fixture.recorder?.stops, 1)
        XCTAssertEqual(fixture.queued, [capture.id])
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .sent])
    }

    func testInterruptionQueuesAudioForOriginalAccountAfterSwitch() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let completed = expectation(description: "Capture is saved on this phone")
        fixture.activity.didEnd = { completed.fulfill() }
        let controller = fixture.controller(sleep: { duration in
            if duration > .seconds(8) { try await Task.sleep(for: duration) }
        })
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        fixture.access = .ready(.init(account: ShareAccount(userID: "@other:test", generation: UUID()),
                                      deviceID: "OTHER-DEVICE"))
        fixture.systemStop?(.audioInterruption)
        await fulfillment(of: [completed], timeout: 5)
        let saved = try XCTUnwrap(fixture.queue.items(owner: fixture.owner).first)
        XCTAssertEqual(saved.id, id)
        XCTAssertEqual(saved.state, .queued)
        XCTAssertEqual(saved.owner, fixture.owner)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .savedOnPhone])
    }

    func testTooShortIsDiscardedAndNeverQueued() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        fixture.frames = 12_000
        let controller = fixture.controller()
        await controller.toggle(source: .inApp)
        let id = try XCTUnwrap(controller.recordingID)
        await controller.stopAndSend(captureID: id, trigger: .inAppOverlay)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.phases, [.recording, .saving, .tooShort])
    }

    func testDismissingLiveActivityStopsAndStagesCurrentCapture() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let queued = expectation(description: "Dismissal queues the recording")
        let controller = fixture.controller(didQueue: { queued.fulfill() })
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        fixture.activity.onDismissed?()
        await fulfillment(of: [queued], timeout: 5)
        await controller.intakeAccepted(captureID: id)
        XCTAssertEqual(fixture.recorder?.stops, 1)
        XCTAssertEqual(fixture.queued, [id])
    }

    func testForegroundRecordingProceedsWhenLiveActivitiesDisabledOrStartThrows() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        fixture.activity.isEnabled = false
        let controller = fixture.controller()
        await controller.toggle(source: .control)
        let firstID = try XCTUnwrap(controller.recordingID)
        XCTAssertTrue(fixture.unavailable.isEmpty)
        XCTAssertTrue(fixture.activity.phases.isEmpty)
        await controller.stopAndSend(captureID: firstID, trigger: .inAppOverlay)
        await controller.intakeAccepted(captureID: firstID)
        XCTAssertEqual(fixture.queued, [firstID])
        XCTAssertTrue(fixture.activity.phases.isEmpty)

        // When Live Activities are enabled but Activity.request throws, foreground capture still succeeds.
        fixture.activity.isEnabled = true
        fixture.activity.failStart = true
        await controller.toggle(source: .control)
        let secondID = try XCTUnwrap(controller.recordingID)
        XCTAssertTrue(fixture.unavailable.isEmpty)
        await controller.stopAndSend(captureID: secondID, trigger: .inAppOverlay)
        await controller.intakeAccepted(captureID: secondID)
        XCTAssertEqual(fixture.queued, [firstID, secondID])
        XCTAssertTrue(fixture.activity.phases.isEmpty)
    }

    func testCancelDuringRecordingDiscardsLiveFileAndNeverQueues() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()
        await controller.toggle(source: .control)
        let id = try XCTUnwrap(controller.recordingID)
        fixture.recorder?.onLevel?(0.65)
        XCTAssertEqual(controller.audioLevel, 0.65, accuracy: 0.001)

        await controller.cancel(captureID: id)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(controller.audioLevel, 0)
        XCTAssertEqual(fixture.recorder?.cancels, 1)
        XCTAssertEqual(fixture.recorder?.stops, 0)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.cancelled, [id])
        XCTAssertEqual(fixture.haptics, [.started, .cancelled])
    }

    func testCancelDuringStartingAbortsBeforeRecording() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        let gate = StartGate()
        fixture.startGate = gate
        let controller = fixture.controller()
        let toggleTask = Task { await controller.toggle(source: .control) }
        await gate.waitUntilEntered()
        let id = try XCTUnwrap(controller.activeCaptureID)
        XCTAssertNil(controller.recordingID)

        await controller.cancel(captureID: id)
        await gate.release()
        await toggleTask.value

        XCTAssertEqual(controller.state, .idle)
        XCTAssertGreaterThanOrEqual(fixture.recorder?.cancels ?? 0, 1)
        XCTAssertTrue(try fixture.queue.items(owner: fixture.owner).isEmpty)
        XCTAssertTrue(fixture.queued.isEmpty)
        XCTAssertEqual(fixture.activity.cancelled, [id])
    }

    func testUnavailableAccessReportsExactReason() async {
        let fixture = Fixture()
        defer { fixture.clean() }
        let controller = fixture.controller()

        fixture.access = .signedOut
        await controller.toggle(source: .control)
        fixture.access = .needsSetup
        await controller.toggle(source: .control)
        fixture.access = .roomUnavailable
        await controller.toggle(source: .control)
        fixture.access = .ready(fixture.owner)
        fixture.microphoneAllowed = false
        await controller.toggle(source: .control)

        XCTAssertEqual(fixture.unavailable, [.signedOut, .needsSetup, .roomUnavailable, .microphoneDenied])
        XCTAssertEqual(controller.state, .idle)
    }

    @MainActor
    private final class Fixture {
        let root = captureTestDirectory()
        let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                       deviceID: "TEST-DEVICE")
        let activity = FakeActivity()
        lazy var queue = CaptureQueue(root: root)
        lazy var access = CaptureController.Access.ready(owner)
        var microphoneAllowed = true
        var frames = 48_000
        var queued: [UUID] = []
        var unavailable: [CaptureController.StartUnavailable] = []
        var haptics: [CaptureController.HapticEvent] = []
        var recorder: FakeRecorder?
        var systemStop: (@MainActor (StopTrigger) -> Void)?
        var startGate: StartGate?

        func controller(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                        didQueue: @escaping () -> Void = {}) -> CaptureController {
            CaptureController(queue: queue, activity: activity, access: { [unowned self] in self.access },
                              onUnavailable: { [unowned self] in self.unavailable.append($0) },
                              onQueued: { [unowned self] id, _ in self.queued.append(id); didQueue() },
                              microphoneAllowed: { [unowned self] in self.microphoneAllowed },
                              sleep: sleep,
                              haptic: { [unowned self] in self.haptics.append($0) },
                              makeRecording: { [unowned self] url, _, stop in
                self.systemStop = stop
                let recorder = FakeRecorder(url: url, frames: self.frames, startGate: self.startGate)
                self.recorder = recorder
                return recorder
            })
        }

        func clean() { try? FileManager.default.removeItem(at: root) }
    }
}

@MainActor
private final class FakeActivity: CaptureActivityDriving {
    struct StartFailure: Error {}

    var isEnabled = true
    var failStart = false
    var phases: [CaptureActivityState.Phase] = []
    var cancelled: [UUID] = []
    var didEnd: (() -> Void)?
    var onDismissed: (@MainActor () -> Void)?
    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws {
        if failStart { throw StartFailure() }
        self.onDismissed = onDismissed
        phases.append(state.phase)
    }
    func update(_ state: CaptureActivityState) async { phases.append(state.phase) }
    func end(_ state: CaptureActivityState) async {
        phases.append(state.phase)
        didEnd?()
    }
    func cancel(_ captureID: UUID) async {
        cancelled.append(captureID)
    }
}

@MainActor
private final class FakeRecorder: CaptureRecording {
    let url: URL
    let frames: Int
    let startGate: StartGate?
    var stops = 0
    var cancels = 0
    var onLevel: (@MainActor (Double) -> Void)?

    init(url: URL, frames: Int, startGate: StartGate? = nil) {
        self.url = url
        self.frames = frames
        self.startGate = startGate
    }

    func start() async -> CaptureRecordingStart {
        if let startGate { await startGate.enterAndWait() }
        do {
            try writeCaptureCAF(to: url, frames: frames)
            return .recording
        } catch { return .failed }
    }

    func stop() async -> CaptureRecordingResult {
        stops += 1
        await Task.yield()
        do {
            let metadata = try VoiceNoteAudio.finishStreaming(source: url,
                                                               maximumMilliseconds: VoiceCaptureFormat.maximumMilliseconds,
                                                               output: url.deletingPathExtension().appendingPathExtension("ogg"))
            return .encoded(metadata)
        } catch VoiceNoteAudioError.tooShort {
            return .tooShort
        } catch {
            return .failed
        }
    }

    func cancel() {
        cancels += 1
    }
}

private actor StartGate {
    private var entered = false
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var released = false

    func enterAndWait() async {
        entered = true
        entryWaiter?.resume()
        entryWaiter = nil
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private actor CutoffClock {
    private var sleeper: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Duration, Never>?
    private var delay: Duration?

    func sleep(_ duration: Duration) async throws {
        if duration <= .seconds(8) {
            try await Task.sleep(for: duration)
            return
        }
        await withCheckedContinuation { continuation in
            if let waiter {
                self.waiter = nil
                waiter.resume(returning: duration)
                continuation.resume()
            } else {
                delay = duration
                sleeper = continuation
            }
        }
    }

    func fireWhenScheduled() async -> Duration {
        if let delay, let sleeper {
            self.delay = nil
            self.sleeper = nil
            sleeper.resume()
            return delay
        }
        return await withCheckedContinuation { waiter = $0 }
    }
}
