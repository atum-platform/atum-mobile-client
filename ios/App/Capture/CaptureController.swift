import AtumChat
import AtumVoiceNote
import AVFoundation
import Foundation
import Observation
import OSLog
import UIKit

@MainActor
@Observable
final class CaptureController {
    private static let logger = Logger(subsystem: "com.atum.mobile", category: "capture")

    enum Access: Equatable {
        case ready(CaptureQueue.Owner)
        case signedOut
        case needsSetup
    }

    enum StartUnavailable {
        case signedOut, needsSetup, microphoneDenied, liveActivitiesDisabled
    }

    enum StopTrigger: String {
        case actionButton, lockScreenCard, islandExpanded, islandCompactTap, inAppOverlay, timeout, audioInterruption
    }

    struct Capture: Equatable {
        let id: UUID
        let owner: CaptureQueue.Owner
        let startedAt: Date

        var endsAt: Date {
            startedAt + Double(VoiceCaptureFormat.maximumMilliseconds) / 1000
        }

        func activity(_ phase: CaptureActivityState.Phase) -> CaptureActivityState {
            CaptureActivityState(captureID: id, startedAt: startedAt, endsAt: endsAt, phase: phase)
        }
    }

    enum State: Equatable {
        case idle
        case starting(Capture)
        case recording(Capture)
        case saving(Capture)
        case completed(Capture, CaptureActivityState.Phase)
    }

    private(set) var state: State = .idle
    var recordingID: UUID? {
        guard case let .recording(capture) = state else { return nil }
        return capture.id
    }

    typealias MakeRecording = @MainActor (URL, @escaping @MainActor () -> Bool,
                                           @escaping @MainActor (StopTrigger) -> Void) -> any CaptureRecording

    private let queue: CaptureQueue
    private let activity: any CaptureActivityDriving
    private let access: @MainActor () -> Access
    private let onUnavailable: @MainActor (StartUnavailable) -> Void
    private let onQueued: @MainActor (UUID, CaptureQueue.Owner) -> Void
    private let makeRecording: MakeRecording
    private let microphoneAllowed: @MainActor () -> Bool
    private let sleep: @Sendable (Duration) async throws -> Void
    private var recorder: (any CaptureRecording)?
    private var pendingSystemStop: StopTrigger?
    private var cutoff: Task<Void, Never>?
    private var feedback: Task<Void, Never>?
    private var intakeDeadline: ContinuousClock.Instant?
    private var backgroundWork: CaptureBackgroundWork?

    init(queue: CaptureQueue, activity: any CaptureActivityDriving,
         access: @escaping @MainActor () -> Access,
         onUnavailable: @escaping @MainActor (StartUnavailable) -> Void = { _ in },
         onQueued: @escaping @MainActor (UUID, CaptureQueue.Owner) -> Void = { _, _ in },
         microphoneAllowed: @escaping @MainActor () -> Bool = {
             AVAudioApplication.shared.recordPermission == .granted
         },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         makeRecording: @escaping MakeRecording = { url, current, stop in
             EngineCaptureRecording(url: url, isCurrent: current, stop: stop)
         }) {
        self.queue = queue
        self.activity = activity
        self.access = access
        self.onUnavailable = onUnavailable
        self.onQueued = onQueued
        self.microphoneAllowed = microphoneAllowed
        self.sleep = sleep
        self.makeRecording = makeRecording
    }

    func toggle(source: CaptureQueue.Source) async {
        switch state {
        case .idle, .completed: await start(source: source)
        case let .recording(capture): await stopAndSend(captureID: capture.id, trigger: .actionButton)
        case .starting, .saving: break
        }
    }

    func stopAndSend(captureID: UUID, trigger: StopTrigger) async {
        guard case let .recording(capture) = state, capture.id == captureID, let recorder else { return }
        // Win the stop before awaiting ActivityKit, encoding, or delivery.
        state = .saving(capture)
        self.recorder = nil
        cutoff?.cancel()
        cutoff = nil
        Self.logger.debug("Stopped capture via \(trigger.rawValue, privacy: .public)")
        let deadline = ContinuousClock.now + .seconds(8)
        backgroundWork = CaptureBackgroundWork()
        try? queue.markEncoding(capture.id)
        let saving = Task { await activity.update(capture.activity(.saving)) }
        let result = await recorder.stop()
        await saving.value

        switch result {
        case let .encoded(metadata):
            do {
                try queue.enqueue(capture.id, metadata: metadata)
            } catch {
                guard await queue.retryEncoding(capture.id) else {
                    await complete(capture, phase: .failed)
                    return
                }
            }
        case .tooShort:
            try? queue.discardLive(capture.id)
            await complete(capture, phase: .tooShort)
            return
        case .failed:
            guard await queue.retryEncoding(capture.id) else {
                await complete(capture, phase: .failed)
                return
            }
        }

        intakeDeadline = deadline
        feedback = Task { [weak self, sleep] in
            do { try await sleep(max(.zero, ContinuousClock.now.duration(to: deadline))) }
            catch { return }
            guard !Task.isCancelled, let self, self.intakeDeadline == deadline else { return }
            self.feedback = nil
            await self.complete(capture, phase: .savedOnPhone)
        }
        if access() == .ready(capture.owner) {
            onQueued(capture.id, capture.owner)
        }
    }

    /// The delivery lane calls this only after the server acknowledges intake.
    func intakeAccepted(captureID: UUID) async {
        guard let intakeDeadline, ContinuousClock.now <= intakeDeadline, case let .saving(capture) = state,
              capture.id == captureID else { return }
        await complete(capture, phase: .sent)
    }

    private func start(source: CaptureQueue.Source) async {
        let owner: CaptureQueue.Owner
        switch access() {
        case let .ready(value): owner = value
        case .signedOut: onUnavailable(.signedOut); return
        case .needsSetup: onUnavailable(.needsSetup); return
        }
        guard microphoneAllowed() else { onUnavailable(.microphoneDenied); return }
        guard activity.isEnabled else { onUnavailable(.liveActivitiesDisabled); return }
        let capture = Capture(id: UUID(), owner: owner, startedAt: .now)
        state = .starting(capture)
        let url: URL
        do {
            url = try queue.begin(id: capture.id, owner: owner, recordedAt: capture.startedAt,
                                  timeZone: .current, source: source)
        } catch {
            await complete(capture, phase: .failed)
            return
        }
        do {
            try activity.start(capture.activity(.recording)) { [weak self] in
                self?.systemStop(capture.id, trigger: .audioInterruption)
            }
        } catch {
            try? queue.discardLive(capture.id)
            await complete(capture, phase: .failed)
            return
        }

        let recorder = makeRecording(url, { [weak self] in self?.access() == .ready(owner) },
                                     { [weak self] trigger in self?.systemStop(capture.id, trigger: trigger) })
        switch await recorder.start() {
        case .recording:
            self.recorder = recorder
            state = .recording(capture)
            if let trigger = pendingSystemStop {
                pendingSystemStop = nil
                await stopAndSend(captureID: capture.id, trigger: trigger)
            } else {
                cutoff = Task { [weak self, sleep] in
                    do { try await sleep(.milliseconds(VoiceCaptureFormat.maximumMilliseconds)) }
                    catch { return }
                    guard !Task.isCancelled, let self, self.recordingID == capture.id else { return }
                    self.cutoff = nil
                    await self.stopAndSend(captureID: capture.id, trigger: .timeout)
                }
            }
        case .microphoneBusy:
            try? queue.discardLive(capture.id)
            await complete(capture, phase: .micBusy)
        case .microphoneDenied:
            try? queue.discardLive(capture.id)
            onUnavailable(.microphoneDenied)
            await complete(capture, phase: .failed)
        case .cancelled, .failed:
            try? queue.discardLive(capture.id)
            await complete(capture, phase: .failed)
        }
    }

    private func systemStop(_ id: UUID, trigger: StopTrigger) {
        if case let .starting(capture) = state, capture.id == id {
            if pendingSystemStop == nil { pendingSystemStop = trigger }
            return
        }
        Task { await stopAndSend(captureID: id, trigger: trigger) }
    }

    private func complete(_ capture: Capture, phase: CaptureActivityState.Phase) async {
        pendingSystemStop = nil
        intakeDeadline = nil
        feedback?.cancel()
        feedback = nil
        let work = backgroundWork
        backgroundWork = nil
        state = .completed(capture, phase)
        await activity.end(capture.activity(phase))
        work?.end()
    }

}

@MainActor
protocol CaptureRecording: AnyObject {
    func start() async -> CaptureRecordingStart
    func stop() async -> CaptureRecordingResult
}

enum CaptureRecordingStart {
    case recording, microphoneBusy, microphoneDenied, cancelled, failed
}

enum CaptureRecordingResult {
    case encoded(VoiceNoteMetadata)
    case tooShort, failed
}

@MainActor
private final class EngineCaptureRecording: CaptureRecording {
    private let engine: VoiceNoteEngine

    init(url: URL, isCurrent: @escaping @MainActor () -> Bool,
         stop: @escaping @MainActor (CaptureController.StopTrigger) -> Void) {
        engine = VoiceNoteEngine(policy: .capture(url: url), canStart: isCurrent, onCaptureStop: { reason in
            switch reason {
            case .timeout: stop(.timeout)
            case .audioInterruption: stop(.audioInterruption)
            }
        }) { _, _ in
            // The capture queue owns delivery.
            throw VoiceNoteAudioError.encodingFailed
        }
    }

    func start() async -> CaptureRecordingStart {
        // The engine takes this same lease before it first suspends.
        guard !MicrophoneLease.shared.isHeld else { return .microphoneBusy }
        await engine.start()
        switch engine.state {
        case .recording: return .recording
        case .idle: return .cancelled
        case .error(.microphoneDenied, _): return .microphoneDenied
        default: return .failed
        }
    }

    func stop() async -> CaptureRecordingResult {
        await engine.stop()
        defer { engine.cancel() }
        switch engine.state {
        case let .review(draft, _): return .encoded(draft.metadata)
        case .error(.tooShort, _): return .tooShort
        default: return .failed
        }
    }
}

@MainActor
private final class CaptureBackgroundWork {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Voice capture save") { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
