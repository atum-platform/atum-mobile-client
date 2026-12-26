import AtumChat
import AtumVoiceNote
import AVFoundation
import Foundation
import Observation
import OSLog
import UIKit

@MainActor
@Observable
final class CaptureController: VoiceCaptureControlling {
    private static let logger = Logger(subsystem: "com.atum.mobile", category: "capture")

    enum Access: Equatable {
        case ready(CaptureQueue.Owner)
        case signedOut
        case needsSetup
        case roomUnavailable
    }

    enum MicrophoneStatus: Equatable, Sendable {
        case allowed
        case undetermined
        case denied
    }

    enum StartUnavailable: Equatable, Sendable {
        case signedOut
        case needsSetup
        case microphoneUndetermined
        case microphoneDenied
        case roomUnavailable
        case liveActivitiesDisabled
        case activityStartFailed
    }

    struct Attention: Equatable, Identifiable, Sendable {
        let id: UUID
        let reason: StartUnavailable
        let source: CaptureSource

        init(id: UUID = UUID(), reason: StartUnavailable, source: CaptureSource) {
            self.id = id
            self.reason = reason
            self.source = source
        }
    }

    enum HapticEvent: Equatable, Sendable {
        case started, stopped, cancelled
        case completed(CaptureActivityState.Phase)
    }

    /// User-initiated in-app stops are disarmed for this long after recording
    /// actually starts so an accidental double-tap never sends a clip.
    static let userStopArmDelay: Duration = .milliseconds(600)

    struct Capture: Equatable {
        let id: UUID
        let owner: CaptureQueue.Owner
        let startedAt: Date
        var destination: CaptureDestination? = nil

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
    private(set) var attention: Attention?
    private(set) var revealToken: UInt64 = 0
    private(set) var lastCaptureSource: CaptureSource = .control
    private(set) var completedHasLocalCopy = false
    private(set) var audioLevel: Double = 0
    var recordingID: UUID? {
        guard case let .recording(capture) = state else { return nil }
        return capture.id
    }
    var activeCapture: Capture? {
        switch state {
        case let .starting(capture), let .recording(capture): capture
        default: nil
        }
    }
    var intentPrecheck: VoiceCaptureIntentPrecheck {
        switch state {
        case .idle, .completed:
            .start
        case .recording:
            .stop
        case .starting, .saving:
            .ignore
        }
    }
    var inFlightCaptureOwner: CaptureQueue.Owner? {
        switch state {
        case let .starting(capture), let .recording(capture), let .saving(capture): capture.owner
        case .idle, .completed: nil
        }
    }
    /// The exact destination committed to the active, saving, or just-completed capture.
    var displayedDestination: CaptureDestination? {
        switch state {
        case let .starting(capture), let .recording(capture), let .saving(capture), let .completed(capture, _):
            capture.destination
        case .idle:
            nil
        }
    }
    var activeCaptureID: UUID? { activeCapture?.id }
    var canUserStop: Bool {
        guard case .recording = state, let started = recordingStartedMonotonic else { return false }
        return started.duration(to: nowMonotonic()) >= Self.userStopArmDelay
    }

    typealias MakeRecording = @MainActor (URL, @escaping @MainActor () -> Bool,
                                           @escaping @MainActor (StopTrigger) -> Void) -> any CaptureRecording

    private let queue: CaptureQueue
    private let activity: any CaptureActivityDriving
    private let access: @MainActor () -> Access
    private let initialTarget: @MainActor () -> CaptureDestination?
    private let onUnavailable: @MainActor (StartUnavailable) -> Void
    private let onQueued: @MainActor (UUID, CaptureQueue.Owner) -> Void
    private let makeRecording: MakeRecording
    private let microphoneStatus: @MainActor () -> MicrophoneStatus
    private let nowMonotonic: @MainActor () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async throws -> Void
    private let haptic: @MainActor (HapticEvent) -> Void
    private var recorder: (any CaptureRecording)?
    private var liveActivityID: UUID?
    private var recordingStartedMonotonic: ContinuousClock.Instant?
    private var pendingSystemStop: StopTrigger?
    private var cutoff: Task<Void, Never>?
    private var backgroundWork: CaptureBackgroundWork?
    /// A capture whose Live Activity stays open after Stop so a late
    /// acknowledgement or hold can still settle it.
    private var unsettledActivity: Capture?

    init(queue: CaptureQueue, activity: any CaptureActivityDriving,
         access: @escaping @MainActor () -> Access,
         initialTarget: @escaping @MainActor () -> CaptureDestination? = { nil },
         onUnavailable: @escaping @MainActor (StartUnavailable) -> Void = { _ in },
         onQueued: @escaping @MainActor (UUID, CaptureQueue.Owner) -> Void = { _, _ in },
         microphoneStatus: @escaping @MainActor () -> MicrophoneStatus = {
             switch AVAudioApplication.shared.recordPermission {
             case .granted: .allowed
             case .denied: .denied
             default: .undetermined
             }
         },
         nowMonotonic: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         haptic: @escaping @MainActor (HapticEvent) -> Void = CaptureHaptics.play,
         makeRecording: @escaping MakeRecording = { url, current, stop in
             EngineCaptureRecording(url: url, isCurrent: current, stop: stop)
         }) {
        self.queue = queue
        self.activity = activity
        self.access = access
        self.initialTarget = initialTarget
        self.onUnavailable = onUnavailable
        self.onQueued = onQueued
        self.microphoneStatus = microphoneStatus
        self.nowMonotonic = nowMonotonic
        self.sleep = sleep
        self.haptic = haptic
        self.makeRecording = makeRecording
    }

    @discardableResult
    func toggle(source: CaptureSource) async -> VoiceCaptureToggleOutcome {
        switch state {
        case .idle, .completed:
            return await start(source: source, requiresLiveActivity: source != .inApp)
        case let .recording(capture):
            await stopAndSend(captureID: capture.id, trigger: .actionButton)
            return .stopped
        case .starting, .saving:
            return .ignored
        }
    }

    /// Explicit in-app hero entry point: reveals an active capture without
    /// toggling it off, or starts a foreground recording without requiring a
    /// Live Activity.
    @discardableResult
    func startOrRevealFromApp() async -> VoiceCaptureToggleOutcome {
        switch state {
        case .starting, .recording, .saving:
            attention = nil
            revealToken &+= 1
            return .started
        case .idle, .completed:
            return await start(source: .inApp, requiresLiveActivity: false)
        }
    }

    func dismissAttention() {
        attention = nil
    }

    func dismissCompleted() {
        guard case .completed = state else { return }
        state = .idle
        completedHasLocalCopy = false
    }

    /// Re-evaluates setup after an in-place step completes; starts recording
    /// only if the same attention request is still current and setup is ready.
    func resumeAfterSetup(attentionID: UUID, canStart: @escaping @MainActor () -> Bool = { true }) async {
        guard attention?.id == attentionID, canStart() else { return }
        _ = await start(source: .inApp, requiresLiveActivity: false, canStart: canStart)
    }

    /// Persists a new destination for the active capture before updating the
    /// controller's displayed destination so the chip and queue never diverge.
    @discardableResult
    func selectDestination(_ destination: CaptureDestination) -> Bool {
        switch state {
        case var .starting(capture):
            do {
                try queue.setTarget(id: capture.id, owner: capture.owner,
                                    assistantUserID: destination.assistantUserID,
                                    roomID: destination.roomID)
            } catch {
                return false
            }
            capture.destination = destination
            state = .starting(capture)
            return true
        case var .recording(capture):
            do {
                try queue.setTarget(id: capture.id, owner: capture.owner,
                                    assistantUserID: destination.assistantUserID,
                                    roomID: destination.roomID)
            } catch {
                return false
            }
            capture.destination = destination
            state = .recording(capture)
            return true
        default:
            return false
        }
    }

    /// Stops any active recorder, finalizes retained audio under its original
    /// owner, and immediately clears overlay/attention state so an invalidated
    /// session can never keep recording or cover recovery UI.
    func clearForAccountChange() {
        attention = nil
        pendingSystemStop = nil
        recordingStartedMonotonic = nil
        audioLevel = 0
        cutoff?.cancel()
        cutoff = nil
        completedHasLocalCopy = false

        let priorState = state
        let activeRecorder = recorder
        recorder = nil
        activeRecorder?.onLevel = nil
        let activeActivityID = liveActivityID
        liveActivityID = nil
        let work = backgroundWork
        backgroundWork = nil
        state = .idle
        if let unsettled = unsettledActivity {
            unsettledActivity = nil
            Task { [activity] in await activity.cancel(unsettled.id) }
        }

        switch priorState {
        case let .recording(capture):
            let finalizeWork = work ?? CaptureBackgroundWork()
            try? queue.markEncoding(capture.id)
            Task { [queue, activity] in
                if let activeRecorder {
                    let result = await activeRecorder.stop()
                    switch result {
                    case let .encoded(metadata):
                        if metadata.duration < CaptureQueue.minimumDurationMilliseconds {
                            try? queue.discardLive(capture.id)
                        } else if (try? queue.enqueue(capture.id, metadata: metadata)) == nil {
                            _ = await queue.retryEncoding(capture.id)
                        }
                    case .tooShort:
                        try? queue.discardLive(capture.id)
                    case .failed:
                        _ = await queue.retryEncoding(capture.id)
                    }
                }
                if activeActivityID == capture.id {
                    await activity.cancel(capture.id)
                }
                finalizeWork.end()
            }
        case let .starting(capture):
            activeRecorder?.cancel()
            try? queue.discardLive(capture.id)
            if activeActivityID == capture.id {
                Task { [activity] in
                    await activity.cancel(capture.id)
                    work?.end()
                }
            } else {
                work?.end()
            }
        case let .saving(capture):
            if activeActivityID == capture.id {
                Task { [activity] in
                    await activity.cancel(capture.id)
                    work?.end()
                }
            } else {
                work?.end()
            }
        case .completed, .idle:
            work?.end()
        }
    }

    /// User-initiated stop from the full-screen overlay (Stop pill, backdrop
    /// tap, VoiceOver Stop). Guarded by `userStopArmDelay` so an accidental
    /// double-tap immediately after start cannot send a clip.
    @discardableResult
    func stopFromUser(captureID: UUID, trigger: StopTrigger) async -> Bool {
        guard case let .recording(capture) = state, capture.id == captureID, canUserStop else {
            return false
        }
        await stopAndSend(captureID: captureID, trigger: trigger)
        return true
    }

    func stopAndSend(captureID: UUID, trigger: StopTrigger) async {
        guard case let .recording(capture) = state, capture.id == captureID, let recorder else { return }
        // Win the stop before awaiting ActivityKit, encoding, or delivery.
        state = .saving(capture)
        recordingStartedMonotonic = nil
        audioLevel = 0
        recorder.onLevel = nil
        self.recorder = nil
        cutoff?.cancel()
        cutoff = nil
        haptic(.stopped)
        Self.logger.debug("Stopped capture via \(trigger.rawValue, privacy: .public)")
        let stopWork = CaptureBackgroundWork()
        backgroundWork = stopWork
        try? queue.markEncoding(capture.id)
        let hasActivity = liveActivityID == capture.id
        let saving = Task {
            if hasActivity { await activity.update(capture.activity(.saving)) }
        }
        let result = await recorder.stop()
        var earlyPhase: CaptureActivityState.Phase?
        switch result {
        case let .encoded(metadata):
            if metadata.duration < CaptureQueue.minimumDurationMilliseconds {
                try? queue.discardLive(capture.id)
                earlyPhase = .tooShort
            } else {
                do {
                    try queue.enqueue(capture.id, metadata: metadata)
                } catch {
                    switch await queue.retryEncoding(capture.id) {
                    case .queued:
                        break
                    case .tooShort:
                        earlyPhase = .tooShort
                    case .failed:
                        earlyPhase = .failed
                    }
                }
            }
        case .tooShort:
            try? queue.discardLive(capture.id)
            earlyPhase = .tooShort
        case .failed:
            switch await queue.retryEncoding(capture.id) {
            case .queued:
                break
            case .tooShort:
                earlyPhase = .tooShort
            case .failed:
                earlyPhase = .failed
            }
        }

        // Commit the recording before waiting on ActivityKit. No delivery
        // callback may release the controller while the recorder is stopping.
        await saving.value
        guard case let .saving(current) = state, current.id == capture.id else {
            if liveActivityID == capture.id {
                liveActivityID = nil
                await activity.cancel(capture.id)
            }
            if backgroundWork === stopWork {
                backgroundWork = nil
            }
            stopWork.end()
            return
        }

        if let earlyPhase {
            await complete(current, phase: earlyPhase)
            return
        }

        // Instant-release Stop UX (`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V2a):
        // The local `.ogg`/Opus clip is finalized, durably queued on disk, and
        // the audio session is already released. Transition immediately to calm
        // delivering/saved completion instead of holding the overlay hostage on
        // network RTTs; `settle(_:phase:)` upgrades `.sending` -> `.sent` or
        // `.needsAction` live in place when the background outbox finishes.
        let canSchedule = access() == .ready(current.owner)
        if canSchedule {
            onQueued(current.id, current.owner)
            // If delivery already settled or held synchronously (e.g. in tests),
            // surface that exact outcome immediately; otherwise release into `.sending`.
            if case let .saving(stillSaving) = state, stillSaving.id == current.id {
                if let item = queue.item(id: current.id, owner: current.owner) {
                    if item.state == .intakeAccepted {
                        await complete(current, phase: .sent)
                    } else if item.isHeld {
                        await complete(current, phase: .needsAction)
                    } else {
                        await complete(current, phase: .sending, keepsActivity: true)
                    }
                } else {
                    await complete(current, phase: .failed)
                }
            }
        } else {
            // Another account (or signed out) owns the app now; keep the clip
            // saved under its original owner without scheduling delivery.
            await complete(current, phase: .savedOnPhone)
        }
    }

    /// The controller outlives a cold-launch delivery session. Re-read the
    /// retained manifest after each pass, including the first pass after attach.
    func refreshDeliveryFeedback(owner: CaptureQueue.Owner) async {
        let capture: Capture?
        switch state {
        case let .saving(current), let .completed(current, _): capture = current
        default: capture = unsettledActivity
        }
        guard let capture, capture.owner == owner,
              let item = queue.item(id: capture.id, owner: owner) else { return }
        if item.state == .intakeAccepted {
            await intakeAccepted(captureID: item.id)
        } else if item.isHeld {
            await deliveryHeld(captureID: item.id)
        }
    }

    /// The delivery lane calls this once the homeserver acknowledged the
    /// capture's event, however late. Idempotent per capture.
    func intakeAccepted(captureID: UUID) async {
        await settle(captureID, phase: .sent)
    }

    /// The delivery lane calls this when it holds the capture for the owner.
    func deliveryHeld(captureID: UUID) async {
        await settle(captureID, phase: .needsAction)
    }

    private func settle(_ captureID: UUID, phase: CaptureActivityState.Phase) async {
        // Stop owns .saving and reads the committed manifest before completing.
        // Late: upgrade the visible completion and the still-open activity in place.
        if case let .completed(capture, shown) = state, capture.id == captureID,
           shown == .sending || shown == .savedOnPhone || (shown == .needsAction && phase == .sent) {
            completedHasLocalCopy = phase == .needsAction && queue.hasStoredItem(id: capture.id, owner: capture.owner)
            state = .completed(capture, phase)
        }
        if let unsettled = unsettledActivity, unsettled.id == captureID {
            unsettledActivity = nil
            await activity.end(unsettled.activity(phase))
        }
    }

    func cancel(captureID: UUID) async {
        let capture: Capture
        switch state {
        case let .starting(current) where current.id == captureID:
            capture = current
        case let .recording(current) where current.id == captureID:
            capture = current
        default:
            return
        }
        // Stop recording and attempt durable discard before acknowledging cancel.
        recordingStartedMonotonic = nil
        audioLevel = 0
        pendingSystemStop = nil
        cutoff?.cancel()
        cutoff = nil
        let activeRecorder = recorder
        recorder = nil
        activeRecorder?.onLevel = nil
        activeRecorder?.cancel()
        try? queue.discardLive(capture.id)
        guard queue.isDurablyDiscarded(capture.id) else {
            // Both tombstone write and deletion failed: never falsely dismiss
            // while live audio remains recoverable on disk.
            await complete(capture, phase: .failed)
            return
        }
        state = .idle
        completedHasLocalCopy = false
        haptic(.cancelled)
        Self.logger.debug("Cancelled capture")
        if liveActivityID == capture.id {
            liveActivityID = nil
            await activity.cancel(capture.id)
        }
        let work = backgroundWork
        backgroundWork = nil
        work?.end()
    }

    private func start(source: CaptureSource, requiresLiveActivity: Bool,
                       canStart: @escaping @MainActor () -> Bool = { true }) async -> VoiceCaptureToggleOutcome {
        let owner: CaptureQueue.Owner
        switch access() {
        case .signedOut:
            return reportUnavailable(.signedOut, source: source)
        case .roomUnavailable:
            return reportUnavailable(.roomUnavailable, source: source)
        case .needsSetup:
            switch microphoneStatus() {
            case .denied: return reportUnavailable(.microphoneDenied, source: source)
            case .undetermined: return reportUnavailable(.microphoneUndetermined, source: source)
            case .allowed: return reportUnavailable(.needsSetup, source: source)
            }
        case let .ready(value):
            switch microphoneStatus() {
            case .denied: return reportUnavailable(.microphoneDenied, source: source)
            case .undetermined: return reportUnavailable(.microphoneUndetermined, source: source)
            case .allowed: owner = value
            }
        }

        if requiresLiveActivity && !activity.isEnabled {
            return reportUnavailable(.liveActivitiesDisabled, source: source)
        }

        attention = nil
        completedHasLocalCopy = false
        lastCaptureSource = source
        let target = initialTarget()
        let capture = Capture(id: UUID(), owner: owner, startedAt: .now, destination: target)
        state = .starting(capture)
        if let unsettled = unsettledActivity {
            unsettledActivity = nil
            await activity.end(unsettled.activity(.sending))
            guard case let .starting(reserved) = state, reserved.id == capture.id else { return .ignored }
            guard canStart(), access() == .ready(owner) else {
                state = .idle
                return .needsAttention
            }
        }
        recordingStartedMonotonic = nil
        audioLevel = 0
        liveActivityID = nil
        let url: URL
        do {
            url = try queue.begin(id: capture.id, owner: owner, recordedAt: capture.startedAt,
                                  timeZone: .current, source: source,
                                  targetAssistantUserID: target?.assistantUserID,
                                  targetRoomID: target?.roomID)
        } catch {
            let nsError = error as NSError
            Self.logger.error(
                "CaptureController.start queue.begin failed source=\(source.rawValue, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) appState=\(UIApplication.shared.applicationState.rawValue, privacy: .public) protectedData=\(UIApplication.shared.isProtectedDataAvailable, privacy: .public)"
            )
            await complete(capture, phase: .failed)
            return .needsAttention
        }

        if requiresLiveActivity {
            do {
                try activity.start(capture.activity(.recording)) { [weak self] in
                    self?.systemStop(capture.id, trigger: .activityDismissed)
                }
                liveActivityID = capture.id
            } catch {
                let nsError = error as NSError
                Self.logger.error(
                    "CaptureController.start LiveActivity failed source=\(source.rawValue, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) appState=\(UIApplication.shared.applicationState.rawValue, privacy: .public) protectedData=\(UIApplication.shared.isProtectedDataAvailable, privacy: .public)"
                )
                try? queue.discardLive(capture.id)
                state = .idle
                return reportUnavailable(.activityStartFailed, source: source)
            }
        } else if activity.isEnabled {
            // In-app foreground capture treats Live Activities as a best-effort
            // background companion so disabling them never blocks recording.
            do {
                try activity.start(capture.activity(.recording)) { [weak self] in
                    self?.systemStop(capture.id, trigger: .activityDismissed)
                }
                liveActivityID = capture.id
            } catch {
                let nsError = error as NSError
                Self.logger.debug(
                    "Live Activity start skipped for in-app capture domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
            }
        }

        let recorder = makeRecording(url, { [weak self] in canStart() && self?.access() == .ready(owner) },
                                     { [weak self] trigger in self?.systemStop(capture.id, trigger: trigger) })
        recorder.onLevel = { [weak self] level in
            guard let self, case let .recording(current) = self.state, current.id == capture.id else { return }
            self.audioLevel = min(1, max(0, level))
        }
        self.recorder = recorder
        let startResult = await recorder.start()
        guard case let .starting(current) = state, current.id == capture.id else {
            recorder.onLevel = nil
            recorder.cancel()
            return .ignored
        }
        guard canStart() else {
            await cancel(captureID: capture.id)
            return .ignored
        }
        switch startResult {
        case .recording:
            state = .recording(current)
            recordingStartedMonotonic = nowMonotonic()
            haptic(.started)
            if let trigger = pendingSystemStop {
                pendingSystemStop = nil
                await stopAndSend(captureID: current.id, trigger: trigger)
            } else {
                cutoff = Task { [weak self, sleep] in
                    do { try await sleep(.milliseconds(VoiceCaptureFormat.maximumMilliseconds)) }
                    catch { return }
                    guard !Task.isCancelled, let self, self.recordingID == current.id else { return }
                    self.cutoff = nil
                    await self.stopAndSend(captureID: current.id, trigger: .timeout)
                }
            }
            return .started
        case .microphoneBusy:
            Self.logger.error(
                "CaptureController.start failed outcome=microphoneBusy source=\(source.rawValue, privacy: .public) appState=\(UIApplication.shared.applicationState.rawValue, privacy: .public) protectedData=\(UIApplication.shared.isProtectedDataAvailable, privacy: .public)"
            )
            self.recorder = nil
            recorder.onLevel = nil
            try? queue.discardLive(current.id)
            await complete(current, phase: .micBusy)
            return .needsAttention
        case .microphoneDenied:
            Self.logger.error(
                "CaptureController.start failed outcome=microphoneDenied source=\(source.rawValue, privacy: .public) appState=\(UIApplication.shared.applicationState.rawValue, privacy: .public) protectedData=\(UIApplication.shared.isProtectedDataAvailable, privacy: .public)"
            )
            self.recorder = nil
            recorder.onLevel = nil
            try? queue.discardLive(current.id)
            state = .idle
            if liveActivityID == current.id {
                liveActivityID = nil
                await activity.cancel(current.id)
            }
            return reportUnavailable(.microphoneDenied, source: source)
        case .cancelled, .failed:
            let outcomeLabel = startResult == .cancelled ? "cancelled" : "failed"
            Self.logger.error(
                "CaptureController.start failed outcome=\(outcomeLabel, privacy: .public) source=\(source.rawValue, privacy: .public) appState=\(UIApplication.shared.applicationState.rawValue, privacy: .public) protectedData=\(UIApplication.shared.isProtectedDataAvailable, privacy: .public)"
            )
            self.recorder = nil
            recorder.onLevel = nil
            try? queue.discardLive(current.id)
            await complete(current, phase: .failed)
            return .needsAttention
        }
    }

    private func reportUnavailable(_ reason: StartUnavailable, source: CaptureSource) -> VoiceCaptureToggleOutcome {
        Self.logger.error(
            "CaptureController unavailable reason=\(String(describing: reason), privacy: .public) source=\(source.rawValue, privacy: .public) appState=\(UIApplication.shared.applicationState.rawValue, privacy: .public) protectedData=\(UIApplication.shared.isProtectedDataAvailable, privacy: .public)"
        )
        lastCaptureSource = source
        attention = Attention(reason: reason, source: source)
        onUnavailable(reason)
        return .needsAttention
    }

    private func systemStop(_ id: UUID, trigger: StopTrigger) {
        if case let .starting(capture) = state, capture.id == id {
            if pendingSystemStop == nil { pendingSystemStop = trigger }
            return
        }
        Task { await stopAndSend(captureID: id, trigger: trigger) }
    }

    private func complete(_ capture: Capture, phase: CaptureActivityState.Phase,
                          keepsActivity: Bool = false) async {
        pendingSystemStop = nil
        recordingStartedMonotonic = nil
        audioLevel = 0
        let work = backgroundWork
        backgroundWork = nil
        completedHasLocalCopy = (phase == .failed && queue.hasRetainedItem(id: capture.id, owner: capture.owner))
            || ([.savedOnPhone, .sending, .needsAction].contains(phase)
                && queue.hasStoredItem(id: capture.id, owner: capture.owner))
        state = .completed(capture, phase)
        haptic(.completed(phase))
        if liveActivityID == capture.id {
            liveActivityID = nil
            if keepsActivity {
                if let previous = unsettledActivity, previous.id != capture.id {
                    await activity.end(previous.activity(.sending))
                }
                unsettledActivity = capture
                await activity.update(capture.activity(phase))
            } else {
                await activity.end(capture.activity(phase))
            }
        }
        work?.end()
    }

}

@MainActor
private enum CaptureHaptics {
    static func play(_ event: CaptureController.HapticEvent) {
        switch event {
        case .started:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .stopped:
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .cancelled:
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case let .completed(phase):
            let generator = UINotificationFeedbackGenerator()
            switch phase {
            case .sent, .savedOnPhone, .sending: generator.notificationOccurred(.success)
            case .tooShort, .needsAction: generator.notificationOccurred(.warning)
            case .micBusy, .failed: generator.notificationOccurred(.error)
            case .recording, .saving: break
            }
        }
    }
}

@MainActor
protocol CaptureRecording: AnyObject {
    func start() async -> CaptureRecordingStart
    func stop() async -> CaptureRecordingResult
    func cancel()
    var onLevel: (@MainActor (Double) -> Void)? { get set }
}

extension CaptureRecording {
    func cancel() {}
    var onLevel: (@MainActor (Double) -> Void)? {
        get { nil }
        set {}
    }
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
    private var observingLevels = false
    var onLevel: (@MainActor (Double) -> Void)?

    init(url: URL, isCurrent: @escaping @MainActor () -> Bool,
         stop: @escaping @MainActor (StopTrigger) -> Void) {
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

    private func observeLevels() {
        guard observingLevels else { return }
        let peaks = withObservationTracking {
            engine.livePeaks
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeLevels() }
        }
        guard let peak = peaks.last else { return }
        let normalized = min(1.0, max(0.0, Double(peak) / 1024.0))
        // Gentle perceptual curve so everyday speech visibly drives the halo.
        onLevel?(min(1.0, sqrt(normalized) * 1.15))
    }

    func start() async -> CaptureRecordingStart {
        // The engine takes this same lease before it first suspends.
        guard !MicrophoneLease.shared.isHeld else { return .microphoneBusy }
        observingLevels = true
        observeLevels()
        await engine.start()
        switch engine.state {
        case .recording: return .recording
        case .idle:
            observingLevels = false
            return .cancelled
        case .error(.microphoneDenied, _):
            observingLevels = false
            return .microphoneDenied
        default:
            observingLevels = false
            return .failed
        }
    }

    func stop() async -> CaptureRecordingResult {
        observingLevels = false
        await engine.stop()
        defer { engine.cancel() }
        switch engine.state {
        case let .review(draft, _): return .encoded(draft.metadata)
        case .error(.tooShort, _): return .tooShort
        default: return .failed
        }
    }

    func cancel() {
        observingLevels = false
        engine.cancel()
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
