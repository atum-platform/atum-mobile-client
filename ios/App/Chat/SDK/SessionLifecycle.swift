import AtumChat
import Foundation
import MatrixRustSDK
import SwiftUI

enum SendQueueWakeScope: Equatable {
    case all
    case rooms(Set<String>)
}

@MainActor
protocol SessionLifecycleControlling: AnyObject {
    var showsConnectionGlyph: Bool { get }
    var syncState: SessionLifecyclePolicy.SyncState { get }
}

extension EnvironmentValues {
    @Entry var showsConnectionGlyph = false
}

/// Sync, send-queue consent wake fence, and foreground/background lifecycle for one Matrix runtime.
@MainActor
@Observable
final class SessionLifecycle: SessionLifecycleControlling {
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
    @ObservationIgnored private let retryAt: @MainActor () -> Date
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var recentRefresh = Date.distantPast
    @ObservationIgnored private var retryAfter = Date.distantPast
    @ObservationIgnored private var queueFailure: Date?
    @ObservationIgnored private let refreshDomainReads: @MainActor () -> Void
    @ObservationIgnored private let transportChanged: @MainActor (SessionLifecyclePolicy.SyncState) -> Void
    @ObservationIgnored private let sendQueueWakeScope: @MainActor (_ readsServer: Bool) async -> SendQueueWakeScope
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
    @ObservationIgnored private var backgroundTrip: UInt64 = 0
    @ObservationIgnored private var sdkTail: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var wakeGeneration: UInt64 = 0
    @ObservationIgnored private var pendingWakeReason: String?
    @ObservationIgnored private var lastWake: SendQueueWakeScope?
    @ObservationIgnored private var registeredQueueRoomIDs = Set<String>()
    @ObservationIgnored private var reevaluationQueued = false
    @ObservationIgnored private var roomScopeNeedsRefresh = false

    init(client: Client, syncService: SyncService, scenePhases: LiveScenePhaseRelay = .shared,
         sessionIsCurrent: @escaping @MainActor () -> Bool,
         retryAt: @escaping @MainActor () -> Date = { .distantPast },
         refreshDomainReads: @escaping @MainActor () -> Void,
         transportChanged: @escaping @MainActor (SessionLifecyclePolicy.SyncState) -> Void,
         sendQueueWakeScope: @escaping @MainActor (_ readsServer: Bool) async -> SendQueueWakeScope = { _ in .all }) {
        self.client = client
        self.syncService = syncService
        self.scenePhases = scenePhases
        self.sessionIsCurrent = sessionIsCurrent
        self.retryAt = retryAt
        self.refreshDomainReads = refreshDomainReads
        self.transportChanged = transportChanged
        self.sendQueueWakeScope = sendQueueWakeScope
    }

    func start() {
        guard !started else { return }
        started = true
        let observer = SessionSyncStateObserver { [weak self] sequence, state in
            Task { @MainActor in self?.syncStateChanged(state, sequence: sequence) }
        }
        stateObserver = observer
        stateHandle = syncService.state(listener: observer)
        let logger = SessionSendQueueLogger { [weak self] in
            Task { @MainActor [weak self] in self?.queueFailed() }
        }
        queueLogger = logger
        queueHandle = client.subscribeToSendQueueStatus(listener: logger)
        scenePhaseToken = scenePhases.observe { [weak self] in self?.scenePhaseChanged($0) }
        willEnterForegroundToken = scenePhases.observeWillEnterForeground { [weak self] in self?.willEnterForeground() }
    }

    func wakeSyncNow() {
        guard started else { return }
        willEnterForeground()
    }

    func stop() async {
        guard started else { return }
        started = false
        recovery?.cancel(); recovery = nil
        wakeGeneration &+= 1
        pendingWakeReason = nil
        lastWake = nil
        registeredQueueRoomIDs = []
        roomScopeNeedsRefresh = false
        if let token = scenePhaseToken { scenePhases.remove(token); scenePhaseToken = nil }
        if let token = willEnterForegroundToken { scenePhases.remove(token); willEnterForegroundToken = nil }
        stateHandle?.cancel(); stateHandle = nil; stateObserver = nil
        queueHandle?.cancel(); queueHandle = nil; queueLogger = nil
        backgroundStop?.cancel(); backgroundStop = nil
        await waitForScheduledSDKActions()
        await syncService.stop()
        backgroundTask?.end(); backgroundTask = nil
    }

    func waitForScheduledSDKActions() async { await sdkTail?.value }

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

    func reevaluateSendQueues(answerChanged: Bool) {
        guard started else { return }
        if answerChanged { wakeGeneration &+= 1 }
        reevaluateSendQueues(generation: wakeGeneration, answerChanged: answerChanged)
    }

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

    // MARK: Private

    private func willEnterForeground() {
        run(policy.handle(.willEnterForeground(sessionIsCurrent: sessionIsCurrent())))
    }

    private func scenePhaseChanged(_ phase: ScenePhase) {
        let value: SessionLifecyclePolicy.Phase = phase == .active ? .active : (phase == .background ? .background : .inactive)
        run(policy.handle(.scenePhase(value, sessionIsCurrent: sessionIsCurrent())))
    }

    private func syncStateChanged(_ state: SyncServiceState, sequence: UInt64) {
        guard started, sequence > lastStateSequence else { return }
        lastStateSequence = sequence
        let value: SessionLifecyclePolicy.SyncState = switch state {
        case .idle: .idle
        case .running: .running
        case .terminated: .terminated
        case .error: .error
        case .offline: .offline
        }
        guard value != syncState else { return }
        AtumDiagnostics.syncState(value)
        run(policy.handle(.syncState(value, sessionIsCurrent: sessionIsCurrent())))
        syncState = policy.syncState
        if showsConnectionGlyph != policy.showsConnectionGlyph { showsConnectionGlyph = policy.showsConnectionGlyph }
        transportChanged(value)
        if value == .error { scheduleRecovery() }
    }

    // A recoverable send can disable just its own queue while sync remains
    // healthy. Correlate both event orders without treating generic errors
    // as proof of an authentication failure.
    func refreshSettled(recovered: Bool) {
        recentRefresh = Date()
        if recovered {
            retryAfter = .distantPast
            recovery?.cancel()
            recovery = nil
        }
        if let queueFailure, Date().timeIntervalSince(queueFailure) > 35 { self.queueFailure = nil }
        if queueFailure != nil || syncState == .error { scheduleRecovery() }
    }

    private func queueFailed() {
        guard started else { return }
        queueFailure = Date()
        if Date().timeIntervalSince(recentRefresh) < 35 { scheduleRecovery() }
    }

    private func scheduleRecovery() {
        guard started, scenePhases.phase == .active, recovery == nil else { return }
        let delay = max(1, max(retryAfter, retryAt()).timeIntervalSinceNow)
        recovery = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.recovery = nil
            guard self.started, self.scenePhases.phase == .active else { return }
            self.retryAfter = Date().addingTimeInterval(30)
            guard self.sessionIsCurrent() else { return }
            if self.retryAt() > Date() {
                self.scheduleRecovery()
                return
            }
            if self.syncState == .error {
                self.enqueueWhileCurrent { [weak self] in
                    guard let self, self.scenePhases.phase == .active, self.syncState == .error else { return }
                    await self.syncService.start()
                }
            }
            if self.queueFailure != nil {
                self.queueFailure = nil
                self.wakeSendQueues(reason: "auth_recovered")
            }
        }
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
                let trip = backgroundTrip
                enqueue { [weak self] in
                    guard let self, trip == self.backgroundTrip else { return }
                    self.backgroundTask?.end()
                    self.backgroundTask = nil
                }
            case let .scheduleBackgroundStop(after):
                backgroundStop?.cancel()
                backgroundStop = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(after))
                    guard !Task.isCancelled, let self else { return }
                    self.backgroundStop = nil
                    self.run(self.policy.handle(.backgroundGraceElapsed))
                }
            case .cancelBackgroundStop:
                backgroundStop?.cancel(); backgroundStop = nil
            case .refreshDomainReads:
                refreshDomainReads()
            }
        }
    }

    private func isCurrentWake(_ generation: UInt64) -> Bool {
        started && wakeGeneration == generation && sessionIsCurrent()
    }

    private func apply(_ scope: SendQueueWakeScope, reason: String, generation: UInt64) async {
        guard isCurrentWake(generation) else { return }
        lastWake = nil
        switch scope {
        case .all:
            await client.enableAllSendQueues(enable: true)
            guard isCurrentWake(generation) else { return }
            registeredQueueRoomIDs = []
            roomScopeNeedsRefresh = false
            lastWake = .all
            LiveFlowLog.sendQueue(.allEnabled, outcome: reason, roomID: nil)
        case .rooms:
            await client.enableAllSendQueues(enable: false)
            guard isCurrentWake(generation) else { return }
            let pending = await registerPendingSendQueues()
            guard isCurrentWake(generation) else { return }
            registeredQueueRoomIDs.formUnion(pending)
            // Membership changes during the SDK awaits cannot schedule a normal
            // transition while lastWake is nil. Recheck before waking any room.
            var current = scope
            while roomScopeNeedsRefresh {
                roomScopeNeedsRefresh = false
                current = await sendQueueWakeScope(false)
                guard isCurrentWake(generation) else { return }
            }
            guard case let .rooms(admitted) = current else { return }
            enableRegisteredQueues(in: admitted)
            lastWake = current
            LiveFlowLog.sendQueue(.allEnabled, outcome: reason + "_admitted_only", roomID: nil)
        }
        pendingWakeReason = nil
    }

    private func enableRegisteredQueues(in admitted: Set<String>) {
        for id in registeredQueueRoomIDs where admitted.contains(id) {
            (try? client.getRoom(roomId: id))?.enableSendQueue(enable: true)
        }
    }

    /// Discovers rooms that currently have unsent requests in storage so
    /// consent-scoped wakes only enable queues with pending work and leave
    /// idle rooms cold. (`MatrixRustSDK 26.12.17-atum.2` enters the Tokio
    /// runtime inside `Room::enable_send_queue`, superseding the earlier
    /// `ATUM-MOBILE-IOS-4` panic workaround while preserving the `f2dbba4a`
    /// consent-fence invariant.)
    private func registerPendingSendQueues() async -> Set<String> {
        let recorder = PendingSendQueueRoomRecorder()
        guard let handle = try? await client.subscribeToSendQueueUpdates(listener: recorder) else { return [] }
        handle.cancel()
        return recorder.roomIDs
    }

    private func reevaluateSendQueues(generation: UInt64, answerChanged: Bool) {
        if !answerChanged {
            roomScopeNeedsRefresh = true
            guard pendingWakeReason == nil, let lastWake, lastWake != .all, !reevaluationQueued else { return }
            reevaluationQueued = true
        }
        // Read local membership when the transition runs so a queued stale
        // scope cannot undo a newer decision. Server reads stay outside sdkTail.
        enqueue { [weak self] in
            guard let self else { return }
            if !answerChanged { self.reevaluationQueued = false }
            guard self.isCurrentWake(generation) else { return }
            self.roomScopeNeedsRefresh = false
            let scope = await self.sendQueueWakeScope(false)
            await self.transition(to: scope, generation: generation)
        }
    }

    private func transition(to scope: SendQueueWakeScope, generation: UInt64) async {
        guard isCurrentWake(generation) else { return }
        if let reason = pendingWakeReason { await apply(scope, reason: reason, generation: generation); return }
        guard scope != lastWake else { return }
        switch (lastWake, scope) {
        // A timeline can independently enable an empty queue that never
        // reported a local echo. Any removal must disable all SDK queues
        // before selectively waking the remaining admitted rooms.
        case let (.some(.rooms(old)), .rooms(new)) where old.isSubset(of: new):
            let pending = await registerPendingSendQueues()
            // A membership change during registration queued a fresh transition.
            guard isCurrentWake(generation), !roomScopeNeedsRefresh else { return }
            registeredQueueRoomIDs.formUnion(pending)
            enableRegisteredQueues(in: new.subtracting(old))
            lastWake = scope
            LiveFlowLog.sendQueue(.roomEnabled, outcome: "consent_reevaluated", roomID: nil)
        default:
            await apply(scope, reason: "consent_changed", generation: generation)
        }
    }

    private func enqueueWhileCurrent(_ work: @escaping @MainActor @Sendable () async -> Void) {
        enqueue { [weak self] in
            guard let self, self.started, self.sessionIsCurrent() else { return }
            await work()
        }
    }

    private func enqueue(_ work: @escaping @MainActor @Sendable () async -> Void) {
        let previous = sdkTail
        sdkTail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }
}

private final class SessionSyncStateObserver: SyncServiceStateObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var sequence: UInt64 = 0
    private let deliver: @Sendable (UInt64, SyncServiceState) -> Void
    init(deliver: @escaping @Sendable (UInt64, SyncServiceState) -> Void) { self.deliver = deliver }
    func onUpdate(state: SyncServiceState) {
        lock.lock(); sequence &+= 1; let current = sequence; lock.unlock()
        deliver(current, state)
    }
}

private final class PendingSendQueueRoomRecorder: SendQueueRoomUpdateListener, @unchecked Sendable {
    private let lock = NSLock()
    private var rooms = Set<String>()
    var roomIDs: Set<String> { lock.withLock { rooms } }

    func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
        lock.withLock { _ = rooms.insert(roomId) }
    }
}

private final class SessionSendQueueLogger: SendQueueRoomErrorListener, @unchecked Sendable {
    private let failed: @Sendable () -> Void
    init(failed: @escaping @Sendable () -> Void) { self.failed = failed }
    func onError(roomId: String, error: ClientError) {
        failed()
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
