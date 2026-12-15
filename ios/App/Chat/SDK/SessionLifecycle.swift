import AtumChat
import Foundation
import MatrixRustSDK
import SwiftUI

// Sync, send queues and the app's lifecycle for one Matrix runtime (plan
// B9, B30, §2.6, §2.8). The rules are AtumChat's `SessionLifecyclePolicy`;
// this file performs its actions on the SDK. A runtime renewal builds a new
// client, so the app builds a new `SessionLifecycle` with it and stops the
// old one; the scene phase comes from `LiveScenePhaseRelay`, which
// `AtumMobileApp` feeds.
//
// Kept from the hotfix (do not regress): every send queue is woken on
// session start, on foreground and when sync comes back after a network
// failure, and never while the session is not current (an expired 300 s
// token would only park the request again; the keep-alive renews first).

/// R19 consent round 2 (F2): which room queues a wake may resume. `all`
/// only on an Allow a server read confirmed just now; otherwise the rooms
/// proven to reach no assistant (`AIProviderConsentPolicy.wakesSendQueue`).
enum SendQueueWakeScope: Equatable {
    case all
    case rooms(Set<String>)
}

/// What the chat UI reads.
@MainActor
protocol SessionLifecycleControlling: AnyObject {
    /// B30: the quiet `wifi.slash` glyph in the navigation bar while sync is
    /// offline or in error (accessibility label "Đang kết nối", exported
    /// copy). Never words in the transcript.
    var showsConnectionGlyph: Bool { get }
    var syncState: SessionLifecyclePolicy.SyncState { get }
}

extension EnvironmentValues {
    /// B30: whether the chat screen shows the quiet `wifi.slash` glyph in its
    /// navigation bar. The app root sets it from the current runtime's
    /// `SessionLifecycleControlling.showsConnectionGlyph`; the chat screen
    /// reads it, so the store stays out of it (contract amendment, S1 day 1).
    @Entry var showsConnectionGlyph = false
}

@MainActor
@Observable
final class SessionLifecycle: SessionLifecycleControlling {
    /// §2.8: the sync service with offline mode, so sync recovers on its own
    /// when the network returns (B30). Until this object owns the service,
    /// `LiveMatrixSession.establishSession` takes the same builder: the one
    /// line WS3 hands WS1 is `.withOfflineMode()` before `.finish()`.
    static func makeSyncService(client: Client) async throws -> SyncService {
        try await client.syncService()
            .withOfflineMode()
            .withSharePos(enable: true)
            .withRoomListTimelineLimit(limit: RosterPreview.timelineLimit)
            .finish()
    }

    private(set) var syncState: SessionLifecyclePolicy.SyncState = .idle
    private(set) var showsConnectionGlyph = false

    @ObservationIgnored private let client: Client
    @ObservationIgnored private let syncService: SyncService
    @ObservationIgnored private let scenePhases: LiveScenePhaseRelay
    @ObservationIgnored private let sessionIsCurrent: @MainActor () -> Bool
    @ObservationIgnored private let refreshDomainReads: @MainActor () -> Void
    @ObservationIgnored private let transportChanged: @MainActor (SessionLifecyclePolicy.SyncState) -> Void
    @ObservationIgnored private var policy = SessionLifecyclePolicy()
    @ObservationIgnored private var stateObserver: SessionSyncStateObserver?
    @ObservationIgnored private var stateHandle: TaskHandle?
    @ObservationIgnored private var lastStateSequence: UInt64 = 0
    @ObservationIgnored private var queueLogger: SessionSendQueueLogger?
    @ObservationIgnored private var queueHandle: TaskHandle?
    @ObservationIgnored private var scenePhaseToken: LiveScenePhaseRelay.Token?
    @ObservationIgnored private var willEnterForegroundToken: LiveScenePhaseRelay.Token?
    @ObservationIgnored private var backgroundStop: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask: LiveBackgroundAssertion?
    /// Bumped on every trip to the background, so an end queued for an
    /// earlier trip never ends the task a later trip relies on.
    @ObservationIgnored private var backgroundTrip: UInt64 = 0
    @ObservationIgnored private var sdkTail: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// F2: the app's consent fence for queue wakes. `readsServer` asks for a
    /// fresh read of the account's answer for a wake. Consent, member and
    /// roster changes reevaluate using the inputs already on the device.
    @ObservationIgnored private let sendQueueWakeScope: @MainActor (_ readsServer: Bool) async -> SendQueueWakeScope
    @ObservationIgnored private var wakeGeneration: UInt64 = 0
    /// A consent answer may supersede the wake's scope while its server read
    /// is in flight. It must still perform the requested SDK wake.
    @ObservationIgnored private var pendingWakeReason: String?
    /// The last fully applied scope, if the SDK baseline is known.
    @ObservationIgnored private var lastWake: SendQueueWakeScope?
    /// Rooms whose SDK queue the last admitted-only wake registered (a
    /// room's synchronous queue call must never meet a cold queue).
    @ObservationIgnored private var registeredQueueRoomIDs = Set<String>()
    @ObservationIgnored private var reevaluationQueued = false

    /// - `sessionIsCurrent`: the custody ticket is current and not about to
    ///   expire (the model's `MobileMatrixSessionKeepAlivePolicy` check).
    /// - `refreshDomainReads`: agents, apps, store and wallet, on every return
    ///   to the foreground (B30).
    init(client: Client, syncService: SyncService, scenePhases: LiveScenePhaseRelay = .shared,
         sessionIsCurrent: @escaping @MainActor () -> Bool,
         refreshDomainReads: @escaping @MainActor () -> Void,
         transportChanged: @escaping @MainActor (SessionLifecyclePolicy.SyncState) -> Void,
         sendQueueWakeScope: @escaping @MainActor (_ readsServer: Bool) async -> SendQueueWakeScope = { _ in .all }) {
        self.sendQueueWakeScope = sendQueueWakeScope
        self.client = client
        self.syncService = syncService
        self.scenePhases = scenePhases
        self.sessionIsCurrent = sessionIsCurrent
        self.refreshDomainReads = refreshDomainReads
        self.transportChanged = transportChanged
    }

    /// Observes the sync state, logs each room whose send queue the SDK
    /// disables, and follows the scene phase; the current phase applies at
    /// once, so an active app starts sync and wakes every queue (the hotfix's
    /// `session_started` wake).
    func start() {
        guard !started else { return }
        started = true
        let observer = SessionSyncStateObserver { [weak self] sequence, state in
            Task { @MainActor in self?.syncStateChanged(state, sequence: sequence) }
        }
        stateObserver = observer
        stateHandle = syncService.state(listener: observer)
        let logger = SessionSendQueueLogger()
        queueLogger = logger
        queueHandle = client.subscribeToSendQueueStatus(listener: logger)
        scenePhaseToken = scenePhases.observe { [weak self] phase in
            self?.scenePhaseChanged(phase)
        }
        willEnterForegroundToken = scenePhases.observeWillEnterForeground { [weak self] in
            self?.willEnterForeground()
        }
    }

    /// Wakes sync immediately on foreground entry or a push notification tap
    /// without waiting for SwiftUI's `scenePhase` to reach `.active`.
    func wakeSyncNow() {
        guard started else { return }
        willEnterForeground()
    }

    /// Sign-out or runtime replacement: stop following, stop sync.
    func stop() async {
        guard started else { return }
        started = false
        wakeGeneration &+= 1
        pendingWakeReason = nil
        lastWake = nil
        if let scenePhaseToken { scenePhases.remove(scenePhaseToken) }
        scenePhaseToken = nil
        if let willEnterForegroundToken { scenePhases.remove(willEnterForegroundToken) }
        willEnterForegroundToken = nil
        stateHandle?.cancel()
        stateHandle = nil
        stateObserver = nil
        queueHandle?.cancel()
        queueHandle = nil
        queueLogger = nil
        backgroundStop?.cancel()
        backgroundStop = nil
        await waitForScheduledSDKActions()
        await syncService.stop()
        backgroundTask?.end()
        backgroundTask = nil
    }

    // MARK: Events

    private func willEnterForeground() {
        run(policy.handle(.willEnterForeground(sessionIsCurrent: sessionIsCurrent())))
    }

    private func scenePhaseChanged(_ phase: ScenePhase) {
        let value: SessionLifecyclePolicy.Phase
        if phase == .active {
            value = .active
        } else if phase == .background {
            value = .background
        } else {
            value = .inactive
        }
        run(policy.handle(.scenePhase(value, sessionIsCurrent: sessionIsCurrent())))
    }

    private func syncStateChanged(_ state: SyncServiceState, sequence: UInt64) {
        guard started, sequence > lastStateSequence else { return }
        lastStateSequence = sequence
        let value: SessionLifecyclePolicy.SyncState
        switch state {
        case .idle: value = .idle
        case .running: value = .running
        case .terminated: value = .terminated
        case .error: value = .error
        case .offline: value = .offline
        }
        guard value != syncState else { return }
        AtumDiagnostics.syncState(value)
        run(policy.handle(.syncState(value, sessionIsCurrent: sessionIsCurrent())))
        syncState = policy.syncState
        if showsConnectionGlyph != policy.showsConnectionGlyph { showsConnectionGlyph = policy.showsConnectionGlyph }
        transportChanged(value)
    }

    private func endBackgroundTask(trip: UInt64) {
        guard trip == backgroundTrip else { return }
        backgroundTask?.end()
        backgroundTask = nil
    }

    private func backgroundGraceElapsed() {
        backgroundStop = nil
        run(policy.handle(.backgroundGraceElapsed))
    }

    // MARK: Actions

    func waitForScheduledSDKActions() async {
        await sdkTail?.value
    }

    private func run(_ actions: [SessionLifecyclePolicy.Action]) {
        for action in actions {
            switch action {
            case .startSync:
                let service = syncService
                enqueueWhileCurrent { await service.start() }
            case .stopSync:
                let service = syncService
                enqueue { await service.stop() }
            case let .wakeSendQueues(reason):
                wakeSendQueues(reason: reason.rawValue)
            case .beginBackgroundTask:
                backgroundTrip &+= 1
                if backgroundTask == nil { backgroundTask = LiveBackgroundAssertion(name: "atum.sync-grace") }
            case .endBackgroundTask:
                // Ends after the SDK calls queued before it (a stop must finish
                // before the app may be suspended), and only for this trip.
                let trip = backgroundTrip
                enqueue { [weak self] in self?.endBackgroundTask(trip: trip) }
            case let .scheduleBackgroundStop(after):
                backgroundStop?.cancel()
                backgroundStop = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(after))
                    guard !Task.isCancelled else { return }
                    self?.backgroundGraceElapsed()
                }
            case .cancelBackgroundStop:
                backgroundStop?.cancel()
                backgroundStop = nil
            case .refreshDomainReads:
                refreshDomainReads()
            }
        }
    }

    /// F2: wakes only what the consent fence admits. A current Allow wakes
    /// every queue, as before. Otherwise every known room's queue is
    /// registered and put to sleep (`enableAllSendQueues(false)`, which runs
    /// in the SDK's runtime), then only rooms proven to reach no assistant
    /// wake; a message queued in an assistant room before an Off stays
    /// queued. New sends still wake their room after the fence
    /// (`SendQueueRules.send`). The consent read runs outside the SDK call
    /// queue, so `stop()` (sign-out) never waits for it.
    @discardableResult
    func wakeSendQueues(reason: String) -> Task<Void, Never> {
        wakeGeneration &+= 1
        let generation = wakeGeneration
        pendingWakeReason = reason
        return Task { @MainActor [weak self] in
            guard let self, self.isCurrentWake(generation) else { return }
            let scope = await self.sendQueueWakeScope(true)
            guard self.isCurrentWake(generation) else { return }
            self.enqueueWhileCurrent { [weak self] in
                await self?.apply(scope, reason: reason, generation: generation)
            }
        }
    }

    private func isCurrentWake(_ generation: UInt64) -> Bool {
        started && wakeGeneration == generation && sessionIsCurrent()
    }

    private func apply(_ scope: SendQueueWakeScope, reason: String, generation: UInt64) async {
        guard isCurrentWake(generation) else { return }
        // If a new answer arrives during the SDK call, it must apply its
        // scope in full because the previous baseline has been disturbed.
        lastWake = nil
        switch scope {
        case .all:
            await client.enableAllSendQueues(enable: true)
            guard isCurrentWake(generation) else { return }
            registeredQueueRoomIDs = []
            LiveFlowLog.sendQueue(.allEnabled, outcome: reason, roomID: nil)
        case let .rooms(admitted):
            await client.enableAllSendQueues(enable: false)
            guard isCurrentWake(generation) else { return }
            let rooms = client.rooms()
            registeredQueueRoomIDs = Set(rooms.map { $0.id() })
            for room in rooms where admitted.contains(room.id()) { room.enableSendQueue(enable: true) }
            LiveFlowLog.sendQueue(.allEnabled, outcome: reason + "_admitted_only", roomID: nil)
        }
        lastWake = scope
        pendingWakeReason = nil
    }

    /// F2: the consent inputs changed, judged without a server read (the
    /// app reads on its own and reports through `consentAnswerRead`). A
    /// members or roster change wakes rooms now proven free of assistants;
    /// `answerChanged` (an Off given here or adopted) also takes an `all`
    /// back to admitted rooms only. A room that now reaches an assistant
    /// without Allow goes back to sleep.
    func reevaluateSendQueues(answerChanged: Bool) {
        guard started else { return }
        if answerChanged { wakeGeneration &+= 1 }
        reevaluateSendQueues(generation: wakeGeneration, answerChanged: answerChanged)
    }

    private func reevaluateSendQueues(generation: UInt64, answerChanged: Bool) {
        // Without a fresh read nothing can reach `all`; an `all` stays until
        // the answer changes or the next wake reads again.
        if !answerChanged {
            guard pendingWakeReason == nil, let lastWake, lastWake != .all, !reevaluationQueued else { return }
            reevaluationQueued = true
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !answerChanged { self.reevaluationQueued = false } }
            guard self.isCurrentWake(generation) else { return }
            let scope = await self.sendQueueWakeScope(false)
            guard self.isCurrentWake(generation) else { return }
            self.enqueueWhileCurrent { [weak self] in await self?.transition(to: scope, generation: generation) }
        }
    }

    /// F2: the app just read the account's server copy. A current Allow
    /// wakes every queue (the session-start wake may have run before the
    /// session could read it); anything else takes an `all` back to
    /// admitted rooms only.
    func consentAnswerRead(allowed: Bool) {
        guard started else { return }
        wakeGeneration &+= 1
        let generation = wakeGeneration
        if allowed {
            enqueueWhileCurrent { [weak self] in await self?.transition(to: .all, generation: generation) }
        } else {
            reevaluateSendQueues(generation: generation, answerChanged: true)
        }
    }

    private func transition(to scope: SendQueueWakeScope, generation: UInt64) async {
        guard isCurrentWake(generation) else { return }
        if let reason = pendingWakeReason {
            await apply(scope, reason: reason, generation: generation)
            return
        }
        guard scope != lastWake else { return }
        switch (lastWake, scope) {
        case let (.some(.rooms(old)), .rooms(new)):
            for room in client.rooms() {
                let id = room.id()
                guard registeredQueueRoomIDs.contains(id) else { continue }
                if new.contains(id), !old.contains(id) {
                    room.enableSendQueue(enable: true)
                } else if old.contains(id), !new.contains(id) {
                    room.enableSendQueue(enable: false)
                }
            }
            lastWake = scope
            LiveFlowLog.sendQueue(.roomEnabled, outcome: "consent_reevaluated", roomID: nil)
        default:
            await apply(scope, reason: "consent_changed", generation: generation)
        }
    }

    /// A foreground or reconnect action can wait behind an earlier SDK call
    /// until after sign-out, token expiry or runtime replacement.
    private func enqueueWhileCurrent(_ work: @escaping @MainActor @Sendable () async -> Void) {
        enqueue { [weak self] in
            guard let self, self.started, self.sessionIsCurrent() else { return }
            await work()
        }
    }

    /// SDK calls run one at a time, in order: a stop never overtakes the start
    /// before it.
    private func enqueue(_ work: @escaping @MainActor @Sendable () async -> Void) {
        let previous = sdkTail
        sdkTail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }
}

/// Numbers each SDK callback so the main actor can drop one that arrives
/// after a newer state.
private final class SessionSyncStateObserver: SyncServiceStateObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var sequence: UInt64 = 0
    private let deliver: @Sendable (UInt64, SyncServiceState) -> Void

    init(deliver: @escaping @Sendable (UInt64, SyncServiceState) -> Void) {
        self.deliver = deliver
    }

    func onUpdate(state: SyncServiceState) {
        lock.lock()
        sequence &+= 1
        let current = sequence
        lock.unlock()
        deliver(current, state)
    }
}

/// Logs (failure class only) each room whose send queue the SDK disables.
/// Re-enabling is explicit: the next send, "Thử lại", foreground, regain.
/// Same line as the hotfix's listener in `LiveMatrixSession`, which goes when
/// this object owns the session's sync.
private final class SessionSendQueueLogger: SendQueueRoomErrorListener, @unchecked Sendable {
    func onError(roomId: String, error: ClientError) {
        LiveFlowLog.sendQueue(.roomDisabled, outcome: Self.failureClass(error), roomID: roomId)
    }

    private static func failureClass(_ error: ClientError) -> String {
        switch error {
        case .Generic: return "generic"
        case let .MatrixApi(kind, _, _, _):
            switch kind {
            case .unknownToken: return "token_rejected"
            case .limitExceeded: return "rate_limited"
            case .forbidden: return "forbidden"
            default: return "matrix_api"
            }
        case .ContentScanner: return "content_scanner"
        }
    }
}
