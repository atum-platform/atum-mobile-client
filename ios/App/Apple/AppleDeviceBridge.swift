import AtumChat
import Foundation
import MatrixRustSDK
import Observation
import os
import OSLog
import SwiftUI

// REQ-APPLE-INTEGRATIONS-01 Wave 3: the iPhone end of the encrypted Matrix
// to-device bridge (audit F4 §2.3 and §3.1, plan §7 Rev 2: P0-2, P0-3, P1-3,
// P1-4, P1-5, OD-2, OD-4).
//
// Default OFF. Release requires both the archive opt-in and the current
// account's beta entitlement. Debug can opt in with the F4 launch argument.
//
// Flow, all on the main actor:
//  1. Origin hint. The client send queue reports `sentEvent` (and the raw
//     voice-note send calls `recordOwnVoiceOrRawSend`). For an own-assistant
//     room the bridge records the turn in `OwnSendLog` with a fresh nonce and
//     sends `io.atum.origin` (Olm-encrypted, to the assistant user `"*"`),
//     including `apple: []` when every source is off or AI consent is off.
//  2. Request. `io.atum.device.request` runs `AppleDeviceGate.screen`
//     (cleartext, sender, device, shield, parse), then the room proof
//     (`requireVoiceNoteAssistantRoom`, encrypted only), then all nine checks
//     with AI consent, scene, session, switches and grants read fresh.
//  3. Not ready. `source_off` / `needs_permission` may show the contextual
//     card or the OS dialog when the turn was typed on this phone and the app
//     is in front (`io.atum.device.progress {waiting: "consent"}` first).
//     The service reads the request fence on its own executor immediately
//     before the OS permission call, so a request invalidated during the
//     actor hop never raises the dialog.
//  4. Reads release data only after a fresh re-check. An ambiguous Contacts
//     match (counted before any row limit) goes through the local picker;
//     only the chosen value leaves (`picked: true`).
//  5. Writes: ledger `pending` on disk first, OD-2, the exact-preview confirm
//     when required (`waiting: "confirm"`), a re-check, then the service
//     consults the lock-backed `AppleRequestFence` on its own executor right
//     before `save(commit: true)`, then `done`. A throwing save is
//     `outcome_unknown` and never retried. A refused repeat of a recorded
//     write answers `outcome_unknown` (spec `rules.recorded_write`).
//  6. The response goes only to the request's attested sender and device, at
//     most 64 KiB; a non-empty `failures` map is retried once, without
//     re-executing anything. Every attempt that carries Apple data is
//     re-authorized first; a refused one sends only a status. The receipt of
//     a committed save ignores Stop and cancel (spec §6: `ok`), and becomes
//     `outcome_unknown` only when consent, the switch, the grant or the
//     foreground ended. Result shapes are the frozen `spec/apple-device/v1`.
//  7. `io.atum.device.cancel` (bound to the pending request's sender and
//     device), a local Stop, the scene going to the background and sign-out
//     cancel prompts and mark the fence. Background invalidation is sticky
//     per in-flight request. Background also sends `io.atum.device.presence`.
//
// Logging: closed codes and counts only. No titles, names, numbers,
// addresses, queries or identifiers of Apple items.

/// The bridge's runtime feature gate.
/// - In Debug builds: `-AtumAppleSourcesBridge YES` enables it directly for F4
///   live proof and UI tests.
/// - In Release builds: strictly `false` by default (frozen public App Store
///   builds stay untouched); enabled only when BOTH Info.plist
///   `AtumAppleSourcesInternal == YES` AND live account `betaFeatures == true`.
enum AppleSourcesFeatureFlag {
    static let defaultsKey = "AtumAppleSourcesBridge"
    static let internalInfoPlistKey = "AtumAppleSourcesInternal"

    static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static var isInternalBuild: Bool {
        AppleSourcesGatePolicy.parseInternalBuildFlag(
            Bundle.main.object(forInfoDictionaryKey: internalInfoPlistKey)
        )
    }

    /// Launch-time default (no account `betaFeatures` active). Strictly `false`
    /// in Release builds and `false` by default in Debug unless
    /// `-AtumAppleSourcesBridge YES` is set.
    static var isEnabled: Bool {
        isEnabled(betaFeatures: false)
    }

    static func isEnabled(
        betaFeatures: Bool,
        defaults: UserDefaults = .standard,
        internalBuildFlag: Bool = isInternalBuild
    ) -> Bool {
        let debugLaunch: Bool
        #if DEBUG
        debugLaunch = defaults.bool(forKey: defaultsKey)
        #else
        debugLaunch = false
        #endif
        return AppleSourcesGatePolicy.isEnabled(
            isDebugBuild: isDebugBuild,
            debugLaunchEnabled: debugLaunch,
            internalBuildFlag: internalBuildFlag,
            betaFeaturesEnabled: betaFeatures
        )
    }
}

// MARK: - Transport seam

/// A received to-device message with only the facts the gate needs.
struct AppleInboundToDevice: Equatable, Sendable {
    var eventType: String
    var content: String
    var transport: AppleDeviceTransportFacts
}

protocol AppleToDeviceSubscription: AnyObject, Sendable {
    func cancel()
}

/// The SDK calls the bridge makes, so tests drive every path with doubles.
@MainActor
protocol AppleToDeviceTransport: AnyObject {
    func ownDeviceID() -> String?
    /// `Client.sendEncryptedToDeviceMessage`; returns `SendToDeviceOutcome.failures`.
    func send(eventType: String, recipients: [String: [String]], content: String) async throws -> [String: [String]]
    /// `Client.subscribeToCustomToDeviceMessages`.
    func subscribeToDeviceMessages(eventTypes: [String],
                                   onMessage: @escaping @Sendable (AppleInboundToDevice) -> Void)
        -> any AppleToDeviceSubscription
    /// `Client.subscribeToSendQueueUpdates`, reporting `sentEvent` only.
    func subscribeToSentEvents(onSent: @escaping @Sendable (_ roomID: String, _ eventID: String) -> Void) async throws
        -> any AppleToDeviceSubscription
}

@MainActor
final class MatrixSDKAppleToDeviceTransport: AppleToDeviceTransport {
    private let client: Client

    init(client: Client) {
        self.client = client
    }

    func ownDeviceID() -> String? {
        try? client.deviceId()
    }

    func send(eventType: String, recipients: [String: [String]], content: String) async throws -> [String: [String]] {
        let outcome = try await client.sendEncryptedToDeviceMessage(eventType: eventType, recipients: recipients,
                                                                    content: content)
        return outcome.failures
    }

    func subscribeToDeviceMessages(eventTypes: [String],
                                   onMessage: @escaping @Sendable (AppleInboundToDevice) -> Void)
        -> any AppleToDeviceSubscription {
        AppleTaskHandleSubscription(client.subscribeToCustomToDeviceMessages(
            eventTypes: eventTypes, listener: AppleToDeviceMessageListener(onMessage)))
    }

    func subscribeToSentEvents(onSent: @escaping @Sendable (_ roomID: String, _ eventID: String) -> Void) async throws
        -> any AppleToDeviceSubscription {
        AppleTaskHandleSubscription(try await client.subscribeToSendQueueUpdates(
            listener: AppleSentEventListener(onSent)))
    }

    /// Trust `encryptionInfo.senderId`, never the outer `senderId`; nil
    /// encryption info means the message arrived in the clear.
    nonisolated static func facts(_ info: EventEncryptionInfo?) -> AppleDeviceTransportFacts {
        guard let info else { return AppleDeviceTransportFacts(isEncrypted: false, attestedSenderID: nil, senderDeviceID: nil) }
        var flag: AppleShieldRedFlag?
        if case let .red(code) = info.shieldStateStrict {
            switch code {
            case .unknownDevice: flag = .unknownDevice
            case .mismatchedSender: flag = .mismatchedSender
            default: flag = nil
            }
        }
        return AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: info.senderId,
                                         senderDeviceID: info.senderDeviceId, shieldRedFlag: flag)
    }
}

private final class AppleTaskHandleSubscription: AppleToDeviceSubscription {
    private let handle: TaskHandle

    init(_ handle: TaskHandle) {
        self.handle = handle
    }

    func cancel() {
        handle.cancel()
    }
}

private final class AppleToDeviceMessageListener: ToDeviceMessageListener {
    private let handler: @Sendable (AppleInboundToDevice) -> Void

    init(_ handler: @escaping @Sendable (AppleInboundToDevice) -> Void) {
        self.handler = handler
    }

    func onMessage(message: ToDeviceMessage) {
        handler(AppleInboundToDevice(eventType: message.eventType, content: message.content,
                                     transport: MatrixSDKAppleToDeviceTransport.facts(message.encryptionInfo)))
    }
}

private final class AppleSentEventListener: SendQueueRoomUpdateListener {
    private let handler: @Sendable (String, String) -> Void

    init(_ handler: @escaping @Sendable (String, String) -> Void) {
        self.handler = handler
    }

    func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
        if case let .sentEvent(_, eventId) = update { handler(roomId, eventId) }
    }
}

// MARK: - Request fence

/// The synchronous authorization fence the Apple-sources service consults on
/// its own executor, immediately before `EKEventStore.save` (Sol R1 P1 #1),
/// and the table of admitted in-flight requests (Sol R1 P1 #3).
///
/// Lock-backed, never an actor: reading it costs no hop, so a Stop, an AI
/// consent withdrawal, a switch turned off, the scene going to the
/// background or a session teardown that lands while a write waits for the
/// service actor is seen at the save boundary. The main actor updates it
/// synchronously at each of those moments.
///
/// - An unknown request ID (never admitted, finished, torn down, signed out)
///   is refused with `phone_not_open`: the fence fails closed.
/// - `backgroundInvalidated` is sticky per request: a request in flight when
///   the scene went to the background stays refused even if the app returns
///   to the front before the request resumes. `.inactive` (an OS permission
///   dialog, audit F4-11c) never sets it.
final class AppleRequestFence: Sendable {
    private struct Entry: Sendable {
        var ownerEventID: String
        var source: AppleSource?
        var cancelled = false
        var backgroundInvalidated = false
    }

    private struct State: Sendable {
        var consentGranted = false
        var switchesOn: Set<AppleSource> = []
        var entries: [String: Entry] = [:]
        var cancelledOwnerEvents: [String] = []
    }

    /// Stopped owner turns remembered; matches `ApplePromptQueue`.
    static let cancelledOwnerEventCapacity = 64

    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {}

    func admit(requestID: String, ownerEventID: String, source: AppleSource?) {
        state.withLock { $0.entries[requestID] = Entry(ownerEventID: ownerEventID, source: source) }
    }

    func finish(requestID: String) {
        _ = state.withLock { $0.entries.removeValue(forKey: requestID) }
    }

    /// A session teardown: these requests are refused from now on.
    func remove(requestIDs: [String]) {
        state.withLock { state in for id in requestIDs { state.entries[id] = nil } }
    }

    /// Sign-out: every request is refused, and every input reads "no".
    func revokeAll() {
        state.withLock { $0 = State() }
    }

    func cancel(requestID: String) {
        state.withLock { $0.entries[requestID]?.cancelled = true }
    }

    /// A local Stop on the owner turn: its requests now and later.
    func cancelOwnerEvent(_ ownerEventID: String) {
        guard !ownerEventID.isEmpty else { return }
        state.withLock { state in
            if !state.cancelledOwnerEvents.contains(ownerEventID) {
                state.cancelledOwnerEvents.append(ownerEventID)
                if state.cancelledOwnerEvents.count > Self.cancelledOwnerEventCapacity {
                    state.cancelledOwnerEvents.removeFirst()
                }
            }
            for (id, entry) in state.entries where entry.ownerEventID == ownerEventID { state.entries[id]?.cancelled = true }
        }
    }

    /// The scene went to the background: every request admitted so far.
    func invalidateForBackground() {
        state.withLock { state in for id in state.entries.keys { state.entries[id]?.backgroundInvalidated = true } }
    }

    func setConsent(_ granted: Bool) {
        state.withLock { $0.consentGranted = granted }
    }

    func setSwitchesOn(_ sources: Set<AppleSource>) {
        state.withLock { $0.switchesOn = sources }
    }

    func isBackgroundInvalidated(_ requestID: String) -> Bool {
        state.withLock { $0.entries[requestID]?.backgroundInvalidated ?? false }
    }

    /// Liveness only (admitted, not stopped, not background-invalidated):
    /// the check before a prompt or the OS dialog, where the source is still
    /// off by definition.
    func liveDecision(for requestID: String) -> AppleDeviceStatus? {
        state.withLock { Self.live($0, requestID) }
    }

    /// The full decision: nil when the request may save or release data.
    func decision(for requestID: String) -> AppleDeviceStatus? {
        state.withLock { state in
            if let blocked = Self.live(state, requestID) { return blocked }
            guard state.consentGranted else { return .sourceOff }
            if let source = state.entries[requestID]?.source, !state.switchesOn.contains(source) { return .sourceOff }
            return nil
        }
    }

    /// What the service calls on its executor right before `save`.
    func authorizer(for requestID: String) -> AppleWriteAuthorization {
        { [self] in decision(for: requestID) }
    }

    /// The OS permission dialog (Sol R2 P1 #2, Sol R3 P1 #2): liveness, AI
    /// consent and the source switch must all still hold on the service
    /// executor right before the OS dialog. On `.osPermission` the switch is
    /// already on; on contextual Allow `AppleSourcesState.setSwitch` turns it
    /// on and syncs the fence synchronously before awaiting `requestAccess`.
    /// Turning the source off during that actor hop therefore blocks the OS
    /// dialog. Settings toggles use `settingsPermissionAuthorizer(for:)`.
    func permissionDecision(for requestID: String) -> AppleDeviceStatus? {
        decision(for: requestID)
    }

    /// What the service calls on its executor right before the OS dialog.
    func permissionAuthorizer(for requestID: String) -> AppleRequestAuthorization {
        authorizer(for: requestID)
    }

    /// A Settings switch turned on (no request): AI consent and the source's
    /// switch must still hold on the service executor right before the OS
    /// dialog, so consent withdrawn during the actor hop blocks it (S4u Sol
    /// R1 P1 #2).
    func settingsPermissionAuthorizer(for source: AppleSource) -> AppleRequestAuthorization {
        { [self] in
            state.withLock { state in
                guard state.consentGranted, state.switchesOn.contains(source) else { return .sourceOff }
                return nil
            }
        }
    }

    /// The receipt of a save that already committed (spec §6, Sol R2 P1 #1):
    /// Stop or cancel cannot undo or hide it, so they are not read here.
    /// Everything else still is: the request torn down, the background, AI
    /// consent and the source switch.
    func committedReleaseDecision(for requestID: String) -> AppleDeviceStatus? {
        state.withLock { state in
            guard let entry = state.entries[requestID] else { return .phoneNotOpen }
            if entry.backgroundInvalidated { return .phoneNotOpen }
            guard state.consentGranted else { return .sourceOff }
            if let source = entry.source, !state.switchesOn.contains(source) { return .sourceOff }
            return nil
        }
    }

    private static func live(_ state: State, _ requestID: String) -> AppleDeviceStatus? {
        guard let entry = state.entries[requestID] else { return .phoneNotOpen }
        if entry.cancelled || state.cancelledOwnerEvents.contains(entry.ownerEventID) { return .cancelled }
        if entry.backgroundInvalidated { return .phoneNotOpen }
        return nil
    }
}

/// Room-scoped echo emitted after a committed EventKit save (`ledger.finish(.ok)`),
/// driving `AppleAddedBanner` above the requesting chat's composer.
struct AppleCommittedSaveEvent: Equatable, Sendable, Identifiable {
    var id: UUID = UUID()
    var roomID: String
    var kind: AppleAddedBanner.Kind
}

/// Room-scoped non-blocking notice emitted when a source switch is on in Atum
/// but iOS permission is denied (`.openSettings`), driving `AppleDeniedCard`.
struct AppleDeniedSourceNotice: Equatable, Sendable, Identifiable {
    var id: UUID = UUID()
    var roomID: String
    var source: AppleSource
}

// MARK: - Account-scoped engine

/// Everything the bridge keeps per signed-in account: it outlives the
/// Matrix session replacements of a token renewal (so a turn sent before a
/// renewal can still be served) and is purged on sign-out. `LiveAppModel`
/// owns one and hands it to each `LiveMatrixSession`.
@MainActor
@Observable
final class AppleSourcesEngine {
    private static let log = Logger(subsystem: "com.atum.mobile", category: "apple-sources")

    /// Set while a sign-out's purge of the Apple folder has not finished; a
    /// relaunch finishes it (`resumePendingPurge`) before anything else.
    static let purgePendingKey = "AtumAppleSourcesPurgePending"

    private(set) var isFeatureEnabled: Bool
    /// Most recent committed Calendar/Reminders write, scoped to its assistant room.
    private(set) var lastCommittedSave: AppleCommittedSaveEvent?
    /// Most recent OS-denied source prompt (`.openSettings`), scoped to its room.
    private(set) var lastDeniedPrompt: AppleDeniedSourceNotice?

    @ObservationIgnored let service: any AppleSourcesProviding
    @ObservationIgnored let state: AppleSourcesState
    @ObservationIgnored let prompts: ApplePromptQueue
    /// The lock-backed authorization snapshot the service reads before every
    /// save, and the in-flight request table (Sol R1 P1 #1, #3).
    @ObservationIgnored let fence = AppleRequestFence()
    /// Own-send log and replay guard; cleared on sign-out.
    @ObservationIgnored var gate = AppleDeviceGate()
    @ObservationIgnored private(set) var ledger: AppleWriteLedgerStore?
    @ObservationIgnored private(set) var accountID: String?
    @ObservationIgnored private(set) var installGeneration: String?
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored fileprivate weak var pickerBridge: AppleDeviceBridge?

    /// The owner's own assistants (`agentsRead`), read per request.
    @ObservationIgnored var ownAssistantIDs: @MainActor () -> Set<String> = { [] }
    /// The assistant a roster room belongs to, for the origin hint.
    @ObservationIgnored var assistantForRoom: @MainActor (_ roomID: String) -> String? = { _ in nil }
    /// Third-party AI consent, read fresh on every request and before every
    /// release or save.
    @ObservationIgnored var aiConsentGranted: @MainActor () -> Bool = { false }
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    init(service: any AppleSourcesProviding = LiveAppleSourcesService(), directory: URL? = nil,
         isFeatureEnabled: Bool = AppleSourcesFeatureFlag.isEnabled, prompts: ApplePromptQueue = ApplePromptQueue(),
         defaults: UserDefaults = .standard) {
        self.service = service
        self.directory = directory
        self.isFeatureEnabled = isFeatureEnabled
        self.prompts = prompts
        self.defaults = defaults
        state = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: isFeatureEnabled,
                                  fence: fence)
    }

    /// Updates dynamic feature availability (e.g., when account `betaFeatures`
    /// loads or is revoked on `Atum Internal` TestFlight builds). Turning it off
    /// immediately fences in-flight requests and cancels active prompts.
    func setFeatureEnabled(_ enabled: Bool) {
        guard isFeatureEnabled != enabled else { return }
        isFeatureEnabled = enabled
        state.setFeatureEnabled(enabled)
        if !enabled {
            gate.clear()
            fence.revokeAll()
            prompts.cancelAllForSignOut()
            lastCommittedSave = nil
            lastDeniedPrompt = nil
            pickerBridge = nil
        }
    }

    func recordCommittedSave(roomID: String, kind: AppleAddedBanner.Kind) {
        guard isFeatureEnabled, !roomID.isEmpty else { return }
        lastCommittedSave = AppleCommittedSaveEvent(roomID: roomID, kind: kind)
    }

    func recordDeniedPrompt(roomID: String, source: AppleSource) {
        guard isFeatureEnabled, !roomID.isEmpty else { return }
        lastDeniedPrompt = AppleDeniedSourceNotice(roomID: roomID, source: source)
    }

    /// Re-queries Contacts locally on-device after the user grants access to
    /// additional contacts via iOS 18+ `ContactAccessButton` inside an open
    /// picker, updating both the open sheet and the bridge's lookup pool.
    @discardableResult
    func refreshPickContactCandidates(promptID: UUID, roomID: String,
                                      approvedIDs: [String]) async -> [AppleContactCandidate] {
        guard isFeatureEnabled, !approvedIDs.isEmpty else { return [] }
        return await pickerBridge?.refreshPicker(promptID, roomID: roomID, approvedIDs: Set(approvedIDs)) ?? []
    }

    /// Binds the account (idempotent for the same account and generation:
    /// a renewal never reloads the ledger mid-write). Opening the ledger runs
    /// the crash recovery. Returns false, touching nothing, while the flag is
    /// off.
    @discardableResult
    func bind(accountID: String, deviceID: String, installGeneration: String) -> Bool {
        guard isFeatureEnabled, !accountID.isEmpty, !deviceID.isEmpty, !installGeneration.isEmpty else { return false }
        if self.accountID != accountID || self.installGeneration != installGeneration {
            gate.clear()
            ledger = nil
            self.accountID = accountID
            self.installGeneration = installGeneration
            do {
                let store = try AppleWriteLedgerStore(accountID: accountID, installGeneration: installGeneration,
                                                      directory: directory)
                ledger = store
                if store.recoveredInFlight > 0 {
                    Self.log.notice("Apple ledger recovered \(store.recoveredInFlight, privacy: .public) in-flight writes as outcome_unknown")
                }
            } catch {
                // Writes answer `unavailable` until sign-out purges the file.
                Self.log.error("Apple ledger unavailable")
            }
        }
        state.bind(accountID: accountID, deviceID: deviceID)
        aiConsentDidChange()
        return true
    }

    /// Third-party AI consent changed (or may have): copies the fresh answer
    /// into the fence synchronously, so a withdrawal reaches a write already
    /// waiting for the service. `LiveAppModel` calls this on every consent
    /// revision; the bridge also calls it at each main-actor re-check.
    func aiConsentDidChange() {
        guard isFeatureEnabled else { return }
        fence.setConsent(accountID != nil && aiConsentGranted())
    }

    /// The person tapped Stop on this owner turn.
    func cancelPending(ownerEventID: String) {
        guard isFeatureEnabled else { return }
        fence.cancelOwnerEvent(ownerEventID)
        prompts.cancelForOwnerEvent(ownerEventID)
    }

    /// Sign-out started: no prompt may outlive it, and no request may save
    /// or release anything from now on.
    func beginSignOut() {
        gate.clear()
        fence.revokeAll()
        prompts.cancelAllForSignOut()
        lastCommittedSave = nil
        lastDeniedPrompt = nil
        pickerBridge = nil
    }

    /// Sign-out or account deletion: forget every own send and request,
    /// every switch and every ledger record, and delete the whole Apple
    /// folder (every account's ledger and sources state). Runs whatever the
    /// flag says, so a Debug build's files never outlive a sign-out.
    ///
    /// Throws when a file could not be removed (an absent folder is fine).
    /// A durable marker is set first and cleared only after the removal
    /// succeeded, so a failure or a killed process is retried by
    /// `resumePendingPurge` at the next launch and never forgotten.
    func purge() throws {
        let root = try directory ?? AppleProtectedFile.defaultDirectory()
        let present = FileManager.default.fileExists(atPath: root.path)
        if present { defaults.set(true, forKey: Self.purgePendingKey) }
        fence.revokeAll()
        prompts.cancelAllForSignOut()
        lastCommittedSave = nil
        lastDeniedPrompt = nil
        pickerBridge = nil
        gate.clear()
        state.purge()
        ledger?.markPurged()
        ledger = nil
        accountID = nil
        installGeneration = nil
        do {
            try AppleProtectedFile.remove(root)
        } catch {
            defaults.set(true, forKey: Self.purgePendingKey)
            Self.log.error("Apple sources files not purged")
            throw error
        }
        defaults.removeObject(forKey: Self.purgePendingKey)
    }

    /// A launch after an interrupted or failed sign-out purge finishes it.
    func resumePendingPurge() throws {
        guard defaults.bool(forKey: Self.purgePendingKey) else { return }
        try purge()
    }

    var isPurgePending: Bool { defaults.bool(forKey: Self.purgePendingKey) }
}

// MARK: - Bridge

@MainActor
final class AppleDeviceBridge {
    typealias ScenePhaseObservation = @MainActor (@escaping @MainActor (ScenePhase) -> Void) -> (@MainActor () -> Void)
    typealias BackgroundAssertionFactory = @MainActor (_ name: String) -> (@MainActor () -> Void)

    private static let log = Logger(subsystem: "com.atum.mobile", category: "apple-bridge")
    static let inboundEventTypes = [AppleDeviceWire.EventType.request.rawValue, AppleDeviceWire.EventType.cancel.rawValue]
    static let originRetryDelay = Duration.milliseconds(500)
    static let backgroundPresenceTimeout = Duration.seconds(4)

    /// An admitted request; its cancel and background state live in the
    /// engine's `AppleRequestFence` so the service can read them off the
    /// main actor.
    private struct Pending {
        var admission: AppleDeviceAdmission
        var promptID: UUID?
        var responding = false
        var confirmingWrite = false
        var pickerCandidates: [AppleContactCandidate]?
    }

    let engine: AppleSourcesEngine
    private let transport: any AppleToDeviceTransport
    private let sessionIsCurrent: @MainActor () -> Bool
    private let roomProof: @MainActor (_ roomID: String, _ assistantID: String) async -> Bool
    private let observeScenePhase: ScenePhaseObservation
    private let beginBackgroundAssertion: BackgroundAssertionFactory
    private let retrySleep: @Sendable (Duration) async throws -> Void
    private(set) var isRunning = false
    private(set) var scenePhase: ScenePhase?
    private var started = false
    /// Set by `stop()`, even before `start()` ran: a fenced bridge never starts.
    private var finished = false
    private var ownDeviceID: String?
    private var deviceSubscription: (any AppleToDeviceSubscription)?
    private var attaching: Task<Void, Never>?
    private var sentSubscription: (any AppleToDeviceSubscription)?
    private var stopObservingScene: (@MainActor () -> Void)?
    private var pending: [String: Pending] = [:]

    /// - `roomProof`: true only when the room is proven a two-member private
    ///   encrypted assistant room with exactly that assistant.
    init(transport: any AppleToDeviceTransport, engine: AppleSourcesEngine,
         sessionIsCurrent: @escaping @MainActor () -> Bool,
         roomProof: @escaping @MainActor (_ roomID: String, _ assistantID: String) async -> Bool,
         observeScenePhase: @escaping ScenePhaseObservation = AppleDeviceBridge.observeLiveScenePhases,
         beginBackgroundAssertion: @escaping BackgroundAssertionFactory = AppleDeviceBridge.liveBackgroundAssertion,
         retrySleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.transport = transport
        self.engine = engine
        self.sessionIsCurrent = sessionIsCurrent
        self.roomProof = roomProof
        self.observeScenePhase = observeScenePhase
        self.beginBackgroundAssertion = beginBackgroundAssertion
        self.retrySleep = retrySleep
    }

    static func observeLiveScenePhases(_ handler: @escaping @MainActor (ScenePhase) -> Void) -> (@MainActor () -> Void) {
        let relay = LiveScenePhaseRelay.shared
        let token = relay.observe(handler)
        return { relay.remove(token) }
    }

    static func liveBackgroundAssertion(name: String) -> (@MainActor () -> Void) {
        let assertion = LiveBackgroundAssertion(name: name)
        return { assertion.end() }
    }

    var pendingRequestCount: Int { pending.count }

    // MARK: Lifecycle

    // A task group would wait for a cancellation-insensitive SDK call on exit.
    // Finishing the stream also releases the waiter on parent cancellation.
    private static func waitForCompletion(_ stream: AsyncStream<Void>, until timeout: Duration,
                                          signal: AsyncStream<Void>.Continuation, count: Int = 1) async {
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            signal.finish()
        }
        defer { timer.cancel() }
        for await _ in stream.prefix(count) {}
    }

    func start(timeout: Duration = .seconds(1)) async {
        guard !started, !finished, engine.isFeatureEnabled, sessionIsCurrent() else { return }
        started = true
        isRunning = true
        engine.pickerBridge = self
        ownDeviceID = transport.ownDeviceID()
        stopObservingScene = observeScenePhase { [weak self] phase in self?.scenePhaseChanged(phase) }
        deviceSubscription = transport.subscribeToDeviceMessages(eventTypes: Self.inboundEventTypes) { [weak self] message in
            Task { @MainActor in await self?.receive(message) }
        }
        let (stream, signal) = AsyncStream<Void>.makeStream()
        // A slow subscription can still attach later, but only to this live epoch.
        attaching = Task { @MainActor [weak self, transport] in
            defer { signal.finish() }
            guard !Task.isCancelled else { return }
            do {
                let subscription = try await transport.subscribeToSentEvents { [weak self] roomID, eventID in
                    Task { @MainActor in await self?.recordOwnSend(roomID: roomID, eventID: eventID) }
                }
                guard let self, self.isRunning, self.sessionIsCurrent(), self.engine.isFeatureEnabled,
                      !Task.isCancelled else { subscription.cancel(); return }
                self.sentSubscription = subscription
            } catch {
                Self.log.error("Apple origin hints unavailable: send queue subscription failed")
            }
        }
        await Self.waitForCompletion(stream, until: timeout, signal: signal)
    }

    /// Epoch fence, session teardown or sign-out. Idempotent. Prompts this
    /// bridge is waiting on end `.cancelled`; nothing is answered afterwards.
    func stop() {
        finished = true
        guard started, isRunning else { return }
        _ = tearDownActiveState()
    }

    /// Graceful teardown before a runtime replacement or explicit session stop:
    /// fences immediately (so `respond()` never sends Apple data or double-replies
    /// and no in-flight write can cross the save boundary), cancels active prompts,
    /// and — while the transport is still current — sends a single status-only
    /// terminal response for each pending request so the platform does not hang
    /// waiting up to 90 s.
    func stopGracefully(status: AppleDeviceStatus = .phoneNotOpen, timeout: Duration = .seconds(1)) async {
        await beginGracefulStop(status: status, timeout: timeout)?.value
    }

    /// Detach synchronously, before the session changes epochs or yields.
    func beginGracefulStop(status: AppleDeviceStatus = .phoneNotOpen,
                           timeout: Duration = .seconds(1)) -> Task<Void, Never>? {
        finished = true
        guard started, isRunning else { return nil }
        let canSend = sessionIsCurrent()
        let drained = tearDownActiveState().filter { !$0.responding }
        guard canSend, !drained.isEmpty else { return nil }
        let fallback: AppleDeviceStatus = status == .outcomeUnknown ? .outcomeUnknown : .phoneNotOpen
        let replies = drained.map { entry in
            let admission = entry.admission
            let request = admission.request
            var terminal = recordedWriteRefusal(admission, fallback) ?? fallback
            // Only a confirm sheet owns a pending ledger entry. A consent
            // sheet may share an effect ID with a different request.
            if entry.confirmingWrite, let effectID = request.effectID, let ledger = engine.ledger {
                terminal = fallback
                try? ledger.finish(effectID: effectID, outcome: AppleWriteOutcome(status: terminal), now: engine.now())
            }
            let body = AppleDeviceResponse(id: request.id, effectID: request.effectID, status: terminal).contentJSON
            return ([admission.replyUserID: [admission.replyDeviceID]], body)
        }
        return Task { @MainActor [transport] in
            let (stream, signal) = AsyncStream<Void>.makeStream()
            let sends = replies.map { recipients, body in
                Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    _ = try? await transport.send(eventType: AppleDeviceWire.EventType.response.rawValue,
                                                  recipients: recipients, content: body)
                    signal.yield(())
                }
            }
            await Self.waitForCompletion(stream, until: timeout, signal: signal, count: sends.count)
            signal.finish()
            for send in sends { send.cancel() }
        }
    }

    private func tearDownActiveState() -> [Pending] {
        isRunning = false
        if engine.pickerBridge === self { engine.pickerBridge = nil }
        deviceSubscription?.cancel()
        deviceSubscription = nil
        attaching?.cancel()
        attaching = nil
        sentSubscription?.cancel()
        sentSubscription = nil
        stopObservingScene?()
        stopObservingScene = nil
        let drained = Array(pending.values)
        let prompts = drained.compactMap(\.promptID)
        engine.fence.remove(requestIDs: Array(pending.keys))
        pending.removeAll()
        for id in prompts { engine.prompts.cancel(id: id) }
        return drained
    }

    // MARK: Origin hint

    /// `VoiceNoteMatrixSend` raw sends (voice notes, capture) do not pass the
    /// send queue, so they report their event ID here.
    func recordOwnVoiceOrRawSend(roomID: String, eventID: String) {
        Task { @MainActor [weak self] in await self?.recordOwnSend(roomID: roomID, eventID: eventID) }
    }

    func recordOwnSend(roomID: String, eventID: String) async {
        guard isRunning, engine.isFeatureEnabled, sessionIsCurrent(), !roomID.isEmpty, !eventID.isEmpty,
              let assistant = engine.assistantForRoom(roomID), engine.ownAssistantIDs().contains(assistant) else { return }
        let now = engine.now()
        // One hint per turn: a turn seen twice keeps its first nonce.
        guard !engine.gate.ownSends.contains(ownerEventID: eventID, now: now) else { return }
        let nonce = AppleOriginHint.newNonce()
        guard let hint = engine.state.originHint(roomID: roomID, eventID: eventID, nonce: nonce,
                                                 aiConsentGranted: engine.aiConsentGranted(),
                                                 foreground: scenePhase == .active) else { return }
        engine.gate.ownSends.record(ownerEventID: eventID, roomID: roomID, assistantID: assistant, nonce: nonce,
                                    sentAt: now)
        let delivered = await send(.origin, to: [assistant: ["*"]], content: hint.contentJSON)
        Self.log.info("Apple origin hint sources=\(hint.sources.count, privacy: .public) delivered=\(delivered, privacy: .public)")
    }

    // MARK: Inbound

    func receive(_ message: AppleInboundToDevice) async {
        guard isRunning, engine.isFeatureEnabled, sessionIsCurrent() else { return }
        switch AppleDeviceWire.EventType(rawValue: message.eventType) {
        case .request?: await handleRequest(message)
        case .cancel?: handleCancel(message)
        default: return
        }
    }

    private func handleRequest(_ message: AppleInboundToDevice) async {
        let request: AppleDeviceRequest
        switch AppleDeviceGate.screen(content: message.content, transport: message.transport,
                                      ownAssistantIDs: engine.ownAssistantIDs()) {
        case let .failure(drop):
            Self.log.notice("Apple request dropped: \(drop.rawValue, privacy: .public)")
            return
        case let .success(value):
            request = value
        }
        let sender = message.transport.attestedSenderID ?? ""
        let proven = await roomProof(request.roomID, sender)
        guard isRunning, engine.isFeatureEnabled, sessionIsCurrent() else { return }
        let verdict = engine.gate.evaluate(content: message.content, transport: message.transport,
                                           context: contextFacts(provenRoomAssistantID: proven ? sender : nil))
        switch verdict {
        case let .drop(drop):
            Self.log.notice("Apple request dropped: \(drop.rawValue, privacy: .public)")
        case let .respond(admission, status):
            admit(admission)
            if let recorded = recordedWriteRefusal(admission, status) {
                await respond(admission, recorded)
            } else {
                await answerNotReady(admission, status: status)
            }
            release(admission)
        case let .execute(admission):
            admit(admission)
            await execute(admission)
            release(admission)
        }
    }

    /// Enters the request in the pending table and the fence.
    private func admit(_ admission: AppleDeviceAdmission) {
        let request = admission.request
        pending[request.id] = Pending(admission: admission)
        engine.aiConsentDidChange()
        engine.fence.admit(requestID: request.id, ownerEventID: request.ownerEventID, source: request.operation.source)
    }

    private func release(_ admission: AppleDeviceAdmission) {
        guard pending.removeValue(forKey: admission.request.id) != nil else { return }
        engine.fence.finish(requestID: admission.request.id)
    }

    /// `spec/apple-device/v1` `rules.recorded_write` (§5.2): a refusal never
    /// denies a recorded write. When a write would be refused with one of
    /// the five "nothing was saved" statuses and the ledger already holds a
    /// record (any state) for its `effect_id` with the same owner event,
    /// operation and arguments, the answer is `outcome_unknown` with no
    /// result. Read-only: `begin` is never called here.
    private func recordedWriteRefusal(_ admission: AppleDeviceAdmission,
                                      _ status: AppleDeviceStatus) -> AppleDeviceStatus? {
        let request = admission.request
        guard request.operation.isWrite, Self.nothingSavedStatuses.contains(status),
              let effectID = request.effectID, let record = engine.ledger?.ledger.record(effectID: effectID),
              record.ownerEventID == request.ownerEventID, record.operation == request.operation,
              record.argumentsDigest == AppleWriteLedger.argumentsDigest(request.args) else { return nil }
        return .outcomeUnknown
    }

    /// A local Stop after a write is already recorded in the ledger (Sol R3
    /// P1 #1, spec §6): if the first reply was lost and the assistant
    /// retransmits with a new request ID, Stop alone never turns a committed
    /// or ambiguous write into `cancelled` (which tells the platform nothing
    /// was saved).
    private func stoppedRecordedWriteReply(_ admission: AppleDeviceAdmission)
        -> (status: AppleDeviceStatus, result: AppleDeviceJSON?, committedWrite: Bool)? {
        let request = admission.request
        guard request.operation.isWrite, let effectID = request.effectID,
              let record = engine.ledger?.ledger.record(effectID: effectID) else { return nil }
        guard record.ownerEventID == request.ownerEventID, record.operation == request.operation,
              record.argumentsDigest == AppleWriteLedger.argumentsDigest(request.args) else {
            return (.conflict, nil, false)
        }
        switch record.state {
        case .pending, .outcomeUnknown:
            return (.outcomeUnknown, nil, false)
        case .done:
            guard let outcome = record.outcome else { return (.outcomeUnknown, nil, false) }
            switch outcome.status {
            case .ok:
                if let result = outcome.result { return (.ok, result, true) }
                return (.outcomeUnknown, nil, false)
            case .outcomeUnknown:
                return (.outcomeUnknown, nil, false)
            case .conflict:
                return (.conflict, nil, false)
            default:
                return nil
            }
        }
    }

    static let nothingSavedStatuses: Set<AppleDeviceStatus> = [
        .limitReached, .unavailable, .phoneNotOpen, .sourceOff, .needsPermission
    ]

    private func handleCancel(_ message: AppleInboundToDevice) {
        guard let claimed = try? AppleDeviceCancel.parse(message.content), let entry = pending[claimed.id] else { return }
        switch AppleDeviceGate.screenCancel(content: message.content, transport: message.transport,
                                            ownAssistantIDs: engine.ownAssistantIDs(),
                                            expectedSenderID: entry.admission.replyUserID,
                                            expectedDeviceID: entry.admission.replyDeviceID) {
        case let .failure(drop):
            Self.log.notice("Apple cancel dropped: \(drop.rawValue, privacy: .public)")
        case let .success(cancel):
            guard cancel.id == claimed.id else { return }
            cancelRequest(cancel.id)
        }
    }

    /// A local Stop for this owner turn.
    func cancelPending(ownerEventID: String) {
        for (id, entry) in pending where entry.admission.request.ownerEventID == ownerEventID { cancelRequest(id) }
        engine.cancelPending(ownerEventID: ownerEventID)
    }

    private func cancelRequest(_ id: String) {
        guard let entry = pending[id] else { return }
        engine.fence.cancel(requestID: id)
        if let promptID = entry.promptID { engine.prompts.cancel(id: promptID) }
    }

    // MARK: Scene phase

    func scenePhaseChanged(_ phase: ScenePhase) {
        let previous = scenePhase
        scenePhase = phase
        if phase == .active, previous != .active { engine.state.refreshAuthorization() }
        // `.inactive` (an OS permission dialog, the app switcher) keeps
        // prompts and in-flight requests; only the background ends them.
        guard phase == .background, previous != .background else { return }
        // Sticky per request: a request suspended across a background and
        // a return to the front is still refused when it resumes (P1 #3).
        engine.fence.invalidateForBackground()
        engine.prompts.cancelAllForBackground()
        Task { @MainActor [weak self] in await self?.sendBackgroundPresence() }
    }

    /// `io.atum.device.presence {state: "background"}` to the assistants this
    /// phone sent a turn to in the last 10 minutes, inside a bounded
    /// `LiveBackgroundAssertion` so iOS does not suspend the process mid-send.
    /// It carries no Apple data, so like the origin hint it addresses the
    /// assistant user.
    func sendBackgroundPresence(timeout: Duration = AppleDeviceBridge.backgroundPresenceTimeout) async {
        guard isRunning, let device = ownDeviceID else { return }
        let now = engine.now()
        let assistants = Set(engine.gate.ownSends.entries.values.filter {
            let age = now.timeIntervalSince($0.sentAt)
            return age >= 0 && age < OwnSendLog.window
        }.map(\.assistantID))
        guard !assistants.isEmpty else { return }
        let endAssertion = beginBackgroundAssertion("atum.apple-presence")
        defer { endAssertion() }
        let recipients = Dictionary(uniqueKeysWithValues: assistants.map { ($0, ["*"]) })
        let (stream, signal) = AsyncStream<Void>.makeStream()
        let sending = Task { @MainActor [weak self] in
            defer { signal.finish() }
            _ = await self?.send(.presence, to: recipients, content: AppleDevicePresence(deviceID: device).contentJSON)
        }
        defer { sending.cancel() }
        await Self.waitForCompletion(stream, until: timeout, signal: signal)
    }

    // MARK: Gate facts and re-checks

    private func contextFacts(provenRoomAssistantID: String?) -> AppleDeviceContextFacts {
        AppleDeviceContextFacts(ownAssistantIDs: engine.ownAssistantIDs(), provenRoomAssistantID: provenRoomAssistantID,
                                now: engine.now(), sceneIsActive: scenePhase == .active,
                                sessionIsCurrent: sessionIsCurrent(), sources: engine.state.gateSources(),
                                aiConsentGranted: engine.aiConsentGranted())
    }

    /// Liveness: the session, Stop or cancel, and the background (sticky
    /// per request, P1 #3). Checked before a prompt is queued and before the
    /// OS dialog, where the source is still off by definition. `.inactive`
    /// passes (an OS dialog is on screen or just closed).
    private func liveBlock(_ admission: AppleDeviceAdmission) -> AppleDeviceStatus? {
        let request = admission.request
        guard isRunning, engine.isFeatureEnabled, sessionIsCurrent() else { return .phoneNotOpen }
        if request.operation.source == .contacts {
            let now = engine.now()
            guard now < request.expiresAt,
                  let sent = engine.gate.ownSends.entry(for: request.ownerEventID, now: now),
                  sent.roomID == request.roomID, sent.assistantID == admission.replyUserID,
                  engine.ownAssistantIDs().contains(admission.replyUserID) else { return .phoneNotOpen }
        }
        if engine.prompts.isOwnerEventCancelled(request.ownerEventID) { return .cancelled }
        if let blocked = engine.fence.liveDecision(for: request.id) { return blocked }
        guard let scenePhase, scenePhase != .background else { return .phoneNotOpen }
        return nil
    }

    /// The re-check before the receipt of a committed save leaves the phone
    /// (spec §6, Sol R2 P1 #1). Stop and cancel are not read: a cancel never
    /// undoes a save and never hides one, so with the session, the
    /// foreground, AI consent, the switch and the OS grant all still valid
    /// the answer is `ok` with the receipt. Anything else ended the release
    /// authorization independently and the answer is `outcome_unknown`.
    private func committedReleaseBlock(_ admission: AppleDeviceAdmission) -> AppleDeviceStatus? {
        let request = admission.request
        guard isRunning, sessionIsCurrent() else { return .phoneNotOpen }
        guard let scenePhase, scenePhase != .background else { return .phoneNotOpen }
        engine.aiConsentDidChange()
        guard engine.aiConsentGranted() else { return .sourceOff }
        if let source = request.operation.source, let status = (engine.state.gateSources()[source] ?? .off).gateStatus {
            return status
        }
        return engine.fence.committedReleaseDecision(for: request.id)
    }

    /// The re-check before any data leaves the phone (every send attempt)
    /// and before any save: nil when the request may proceed. Adds AI
    /// consent, the switch and the OS grant to `liveBlock`.
    private func releaseBlock(_ admission: AppleDeviceAdmission) -> AppleDeviceStatus? {
        if let blocked = liveBlock(admission) { return blocked }
        let request = admission.request
        engine.aiConsentDidChange()
        guard engine.aiConsentGranted() else { return .sourceOff }
        if let source = request.operation.source, let status = (engine.state.gateSources()[source] ?? .off).gateStatus {
            return status
        }
        return engine.fence.decision(for: request.id)
    }

    // MARK: Not ready: the contextual card or the OS dialog

    private func answerNotReady(_ admission: AppleDeviceAdmission, status: AppleDeviceStatus) async {
        guard status == .sourceOff || status == .needsPermission,
              let source = admission.request.operation.source else {
            return await respond(admission, status)
        }
        let request = admission.request
        let prompt = engine.state.contextualPrompt(
            for: source, turnTypedOnThisPhone: engine.gate.ownSends.contains(ownerEventID: request.ownerEventID,
                                                                            now: engine.now()),
            sceneIsActive: scenePhase == .active, aiConsentGranted: engine.aiConsentGranted())
        switch prompt {
        case .notNeeded:
            await execute(admission)
        case .consentCard, .aiConsentFirst:
            if let blocked = await announce(admission, .consent) { return await respond(admission, blocked) }
            let outcome = await ask(admission, .consent(id: UUID(), ownerEventID: request.ownerEventID, source: source,
                                                       requiresAIConsentFirst: prompt == .aiConsentFirst))
            switch outcome {
            case .allowed:
                // Turning the switch on may show the OS dialog: never for a
                // request the background has invalidated.
                if let blocked = liveBlock(admission) { return await respond(admission, blocked) }
                // The service re-reads the fence on its executor right before
                // the OS dialog (Sol R2 P1 #2).
                await engine.state.setSwitch(source, on: true,
                                             authorize: engine.fence.permissionAuthorizer(for: request.id))
                await execute(admission)
            case .notNow:
                engine.state.recordNotNow(source: source)
                await respond(admission, status)
            case .cancelled:
                await respond(admission, .cancelled)
            case .confirmed, .picked, .dismissed, .timedOut:
                await respond(admission, status)
            }
        case .osPermission:
            if let blocked = await announce(admission, .consent) { return await respond(admission, blocked) }
            // The main-actor check in `announce` is not enough: the service
            // actor may run later, so it consults the fence again on its
            // executor immediately before the OS call (Sol R2 P1 #2).
            _ = await engine.service.requestAccess(for: source,
                                                   authorize: engine.fence.permissionAuthorizer(for: request.id))
            engine.state.refreshAuthorization()
            await execute(admission)
        case .openSettings:
            engine.recordDeniedPrompt(roomID: request.roomID, source: source)
            await respond(admission, status)
        case .none:
            await respond(admission, status)
        }
    }

    /// `io.atum.device.progress {waiting}`, then the liveness re-check on the
    /// far side of that suspension: nil means the prompt (or the OS dialog)
    /// may be shown now, with no suspension point before it is queued.
    private func announce(_ admission: AppleDeviceAdmission,
                          _ waiting: AppleDeviceProgress.Waiting) async -> AppleDeviceStatus? {
        if let blocked = liveBlock(admission) { return blocked }
        await progress(admission, waiting)
        return liveBlock(admission)
    }

    // MARK: Execution

    private func execute(_ admission: AppleDeviceAdmission) async {
        if let blocked = releaseBlock(admission) {
            if blocked == .cancelled, let reply = stoppedRecordedWriteReply(admission) {
                return await respond(admission, reply.status, result: reply.result, committedWrite: reply.committedWrite)
            }
            return await respond(admission, recordedWriteRefusal(admission, blocked) ?? blocked)
        }
        let service = engine.service
        switch admission.request.args {
        case .status:
            await respond(admission, .ok, result: AppleDeviceResults.status(engine.state.gateSources()))
        case let .calendarEvents(start, end, limit):
            await read(admission, encode: AppleDeviceResults.events) {
                try await service.calendarEvents(from: start, to: end, maxRows: limit)
            }
        case let .remindersList(scope, days, limit):
            let now = engine.now()
            await read(admission, encode: AppleDeviceResults.reminders) {
                try await service.remindersList(scope: scope, days: days, maxRows: limit, now: now)
            }
        case let .contactsSearch(query, limit):
            await searchContacts(admission, query: query, limit: limit)
        case .calendarCreate, .remindersCreate, .remindersComplete:
            await write(admission)
        }
    }

    private func read<Value: Sendable>(_ admission: AppleDeviceAdmission, encode: (Value) -> AppleDeviceJSON,
                                       fetch: () async throws -> Value) async {
        let value: Value
        do {
            value = try await fetch()
        } catch let AppleSourcesServiceError.notSaved(status) {
            return await respond(admission, status)
        } catch {
            return await respond(admission, .unavailable)
        }
        if let blocked = releaseBlock(admission) { return await respond(admission, blocked) }
        await respond(admission, .ok, result: encode(value))
    }

    /// A delayed ContactsUI callback has no authority of its own. Reuse the
    /// admitted query and limit only while the original picker remains live.
    fileprivate func refreshPicker(_ promptID: UUID, roomID: String,
                                   approvedIDs: Set<String>) async -> [AppleContactCandidate] {
        guard let entry = pending.values.first(where: { $0.promptID == promptID }),
              case let .contactsSearch(query, limit) = entry.admission.request.args else { return [] }
        let admission = entry.admission
        let request = admission.request
        func authorized() -> Bool {
            !Task.isCancelled && engine.pickerBridge === self && request.roomID == roomID
                && engine.prompts.active(inRoom: roomID)?.id == promptID
                && pending[request.id]?.promptID == promptID && releaseBlock(admission) == nil
        }
        guard authorized(), await roomProof(roomID, admission.replyUserID), authorized(),
              let result = try? await engine.service.searchContacts(query: query, maxRows: limit,
                                                                   preferredIDs: approvedIDs),
              authorized(), await roomProof(roomID, admission.replyUserID), authorized() else { return [] }
        pending[request.id]?.pickerCandidates = result.candidates
        engine.prompts.updatePickCandidates(id: promptID, candidates: result.candidates)
        return result.candidates
    }

    /// Count matches before limiting the list so limit: 1 never auto-picks.
    private func searchContacts(_ admission: AppleDeviceAdmission, query: String, limit: Int) async {
        let found: AppleContactsSearchResult
        do {
            found = try await engine.service.searchContacts(query: query, maxRows: limit, preferredIDs: [])
        } catch let AppleSourcesServiceError.notSaved(status) {
            return await respond(admission, status)
        } catch {
            return await respond(admission, .unavailable)
        }
        if let blocked = releaseBlock(admission) { return await respond(admission, blocked) }
        let matches = found.candidates
        if found.totalMatchCount == 0 || matches.isEmpty {
            return await respond(admission, .ok, result: AppleDeviceResults.contacts([], picked: false))
        }
        if found.totalMatchCount == 1, matches.count == 1, matches[0].phones.count <= 1, matches[0].emails.count <= 1 {
            return await respond(admission, .ok, result: AppleDeviceResults.contacts(matches, picked: false))
        }
        if let blocked = await announce(admission, .picker) { return await respond(admission, blocked) }
        let promptID = UUID()
        let outcome = await ask(admission, .pickContact(id: promptID, ownerEventID: admission.request.ownerEventID,
                                                       query: query, candidates: matches))
        let current = pending[admission.request.id]?.pickerCandidates ?? matches
        guard case let .picked(contactID, valueID) = outcome,
              let contact = current.first(where: { $0.id == contactID }),
              let value = contact.values.first(where: { $0.id == valueID }) else {
            return await respond(admission, .cancelled)
        }
        guard await roomProof(admission.request.roomID, admission.replyUserID) else {
            return await respond(admission, .phoneNotOpen)
        }
        if let blocked = releaseBlock(admission) { return await respond(admission, blocked) }
        await respond(admission, .ok, result: AppleDeviceResults.contacts([AppleDeviceResults.only(value, of: contact)],
                                                                         picked: true))
    }

    private func write(_ admission: AppleDeviceAdmission) async {
        let request = admission.request
        let effectID = request.effectID ?? ""
        guard let ledger = engine.ledger else { return await respond(admission, .unavailable) }
        guard let ownSend = engine.gate.ownSends.entry(for: request.ownerEventID, now: engine.now()) else {
            return await respond(admission, .phoneNotOpen)
        }
        // Step 1: `pending` on disk before anything else.
        let begin: AppleWriteLedger.Begin
        do {
            begin = try ledger.begin(request, turnExpiresAt: ownSend.sentAt.addingTimeInterval(OwnSendLog.window),
                                     now: engine.now())
        } catch {
            return await respond(admission, .unavailable)
        }
        switch begin {
        case .proceed: break
        case let .replay(outcome):
            return await respond(admission, outcome.status, result: outcome.result, committedWrite: true)
        case .outcomeUnknown, .limitReached, .conflict, .unavailable:
            return await respond(admission, begin.status ?? .unavailable)
        }
        // From here every path ends in `finish` or `markOutcomeUnknown`.
        let target: AppleWriteTarget
        do {
            target = try await engine.service.writeTarget(for: request.args)
        } catch let AppleSourcesServiceError.notSaved(status) {
            return await settle(admission, ledger: ledger, status: status)
        } catch {
            return await settle(admission, ledger: ledger, status: .unavailable)
        }
        // Step 2: OD-2. Check 5 proved a live turn this phone sent.
        guard let decision = AppleWriteLedger.decide(request, liveOwnerTurn: true, destination: target.destination) else {
            return await settle(admission, ledger: ledger, status: .unavailable)
        }
        // `confirmed` in the receipt: the person tapped Save on the exact preview.
        var confirmed = false
        if case let .confirmRequired(reason) = decision {
            guard let preview = AppleDeviceResults.preview(request.args, target: target, reason: reason) else {
                return await settle(admission, ledger: ledger, status: .unavailable)
            }
            if let blocked = await announce(admission, .confirm) {
                return await settle(admission, ledger: ledger, status: blocked)
            }
            switch await ask(admission, .confirm(id: UUID(), ownerEventID: request.ownerEventID, preview: preview)) {
            case .confirmed: confirmed = true
            case .timedOut: return await settle(admission, ledger: ledger, status: .confirmRequired)
            case .allowed, .notNow, .picked, .dismissed, .cancelled:
                return await settle(admission, ledger: ledger, status: .cancelled)
            }
        }
        if let blocked = releaseBlock(admission) { return await settle(admission, ledger: ledger, status: blocked) }
        // Step 3: save with `commit: true`. The main-actor re-check above is
        // not enough on its own: the service actor may run later, so it
        // consults the fence again on its executor right before `save` and
        // reports a refusal there as `notSaved(status)` (P1 #1).
        let authorize = engine.fence.authorizer(for: request.id)
        let saved: AppleSavedItem
        do {
            switch request.args {
            case let .calendarCreate(args):
                saved = try await engine.service.createCalendarEvent(args, in: target, authorize: authorize)
            case let .remindersCreate(args):
                saved = try await engine.service.createReminder(args, in: target, authorize: authorize)
            case let .remindersComplete(reminderID, _):
                saved = try await engine.service.completeReminder(id: reminderID, in: target, authorize: authorize)
            case .calendarEvents, .remindersList, .contactsSearch, .status:
                return await settle(admission, ledger: ledger, status: .unavailable)
            }
        } catch let AppleSourcesServiceError.notSaved(status) {
            return await settle(admission, ledger: ledger, status: status)
        } catch {
            // Ambiguous: terminal, never retried here or anywhere else.
            do { try ledger.markOutcomeUnknown(effectID: effectID, now: engine.now()) } catch {
                Self.log.error("Apple ledger not saved after an ambiguous write")
            }
            return await respond(admission, .outcomeUnknown)
        }
        // Step 4: `done` with the echo a retransmit will receive. The record
        // stays `done` whatever happens next; `respond` re-checks before the
        // echo leaves and, if authorization ended in the meantime, answers
        // `outcome_unknown` with no result (P1 #2, spec §5.2).
        guard let result = AppleDeviceResults.saved(saved, args: request.args, target: target, confirmed: confirmed) else {
            // Unreachable for the three writes; never claim nothing was saved.
            do { try ledger.markOutcomeUnknown(effectID: effectID, now: engine.now()) } catch {
                Self.log.error("Apple ledger not saved after a write")
            }
            return await respond(admission, .outcomeUnknown)
        }
        do {
            try ledger.finish(effectID: effectID, outcome: AppleWriteOutcome(status: .ok, result: result), now: engine.now())
            if engine.ledger === ledger, releaseBlock(admission) == nil,
               ledger.ledger.record(effectID: effectID)?.outcome?.status == .ok,
               let kind = Self.addedBannerKind(for: request.args) {
                engine.recordCommittedSave(roomID: request.roomID, kind: kind)
            }
        } catch { Self.log.error("Apple ledger not saved after a write") }
        await respond(admission, .ok, result: result, committedWrite: true)
    }

    private static func addedBannerKind(for args: AppleDeviceArgs) -> AppleAddedBanner.Kind? {
        switch args {
        case .calendarCreate: .calendar
        case .remindersCreate: .reminders
        case .remindersComplete: .completedReminder
        case .calendarEvents, .remindersList, .contactsSearch, .status: nil
        }
    }

    /// A known outcome with nothing saved.
    private func settle(_ admission: AppleDeviceAdmission, ledger: AppleWriteLedgerStore,
                        status: AppleDeviceStatus) async {
        do { try ledger.finish(effectID: admission.request.effectID ?? "", outcome: AppleWriteOutcome(status: status),
                               now: engine.now()) }
        catch { Self.log.error("Apple ledger not saved") }
        await respond(admission, status)
    }

    // MARK: Prompts and replies

    private func ask(_ admission: AppleDeviceAdmission, _ prompt: ApplePrompt) async -> ApplePromptOutcome {
        let id = admission.request.id
        // No suspension between this check and the enqueue below.
        guard var entry = pending[id], liveBlock(admission) == nil else { return .cancelled }
        entry.promptID = prompt.id
        if case .confirm = prompt { entry.confirmingWrite = true }
        pending[id] = entry
        // Only the requesting assistant chat shows it (S4u Sol R1 P1 #3).
        let outcome = await engine.prompts.enqueue(prompt, roomID: admission.request.roomID)
        pending[id]?.promptID = nil
        pending[id]?.confirmingWrite = false
        return outcome
    }

    private func progress(_ admission: AppleDeviceAdmission, _ waiting: AppleDeviceProgress.Waiting) async {
        let content = AppleDeviceProgress(id: admission.request.id, waiting: waiting).contentJSON
        _ = await send(.progress, to: [admission.replyUserID: [admission.replyDeviceID]], content: content)
    }

    /// Only to the attested sender and its device; 64 KiB cap applied by
    /// `AppleDeviceResponse.contentJSON`. A response that carries Apple data
    /// (`result`) is re-authorized before every attempt, the retry included
    /// (Sol R1 P1 #2). If the session ended it is dropped.
    ///
    /// - A read: Stop, the background, AI consent, the switch or the OS grant
    ///   ending it means no data leaves; it answers that refusal status.
    /// - The receipt of a save that committed (`committedWrite`): Stop or a
    ///   cancel alone never suppresses it, so it answers `ok` with the
    ///   receipt (spec §6, Sol R2 P1 #1). If the background, AI consent, the
    ///   switch or the OS grant ended the release authorization, it answers
    ///   `outcome_unknown` with no result: never "nothing was saved"
    ///   (spec §5.2) and no echo after a withdrawal. The ledger stays `done`.
    private func respond(_ admission: AppleDeviceAdmission, _ status: AppleDeviceStatus,
                         result: AppleDeviceJSON? = nil, committedWrite: Bool = false) async {
        let request = admission.request
        guard isRunning, pending[request.id]?.responding == false else { return }
        pending[request.id]?.responding = true
        var sentStatus = status
        let delivered = await send(.response, to: [admission.replyUserID: [admission.replyDeviceID]]) { () -> String? in
            guard let result else {
                return AppleDeviceResponse(id: request.id, effectID: request.effectID, status: status).contentJSON
            }
            guard self.isRunning, self.sessionIsCurrent() else { return nil }
            if let blocked = committedWrite ? self.committedReleaseBlock(admission) : self.releaseBlock(admission) {
                sentStatus = committedWrite ? .outcomeUnknown : blocked
                return AppleDeviceResponse(id: request.id, effectID: request.effectID, status: sentStatus).contentJSON
            }
            sentStatus = status
            return AppleDeviceResponse(id: request.id, effectID: request.effectID, status: status, result: result).contentJSON
        }
        Self.log.info("Apple response op=\(request.operation.rawValue, privacy: .public) status=\(sentStatus.rawValue, privacy: .public) delivered=\(delivered, privacy: .public)")
    }

    private func send(_ type: AppleDeviceWire.EventType, to recipients: [String: [String]], content: String) async -> Bool {
        await send(type, to: recipients) { content }
    }

    /// One send, and one retry when the SDK reports failures or throws. A
    /// retry re-sends without executing anything again; `content` is asked
    /// afresh before each attempt and nil drops the message.
    private func send(_ type: AppleDeviceWire.EventType, to recipients: [String: [String]],
                      content: () -> String?) async -> Bool {
        for attempt in 1...2 {
            guard !Task.isCancelled, isRunning, engine.isFeatureEnabled, let body = content() else { return false }
            do {
                let failures = try await transport.send(eventType: type.rawValue, recipients: recipients, content: body)
                if failures.isEmpty { return true }
                Self.log.notice("Apple to-device \(type.rawValue, privacy: .public) attempt \(attempt, privacy: .public) undelivered to \(failures.values.reduce(0) { $0 + $1.count }, privacy: .public) devices")
            } catch {
                Self.log.notice("Apple to-device \(type.rawValue, privacy: .public) attempt \(attempt, privacy: .public) failed")
            }
            if attempt == 1, type == .origin {
                try? await retrySleep(Self.originRetryDelay)
            }
        }
        return false
    }
}

// MARK: - Result encoding

/// The `result` objects of `ok` responses and the confirm previews, exactly
/// the frozen `spec/apple-device/v1` shapes (README §3 and §12.1;
/// `contract.json` `result.<op>` types, vendored under
/// `ios/Tests/AtumChat/Fixtures/apple-device-v1/`):
///
/// - `status`: `{calendar, reminders, contacts}`, each `ready`, `off`,
///   `needs_permission` or `restricted`; contacts may also be `limited`.
/// - `calendar.events`: `{events: [{id, title, start, end, all_day, calendar, location?}], more}`.
/// - `reminders.list`: `{reminders: [{id, title, list, due?}], more}`.
/// - `contacts.search`: `{contacts: [{name, organization?, phones, emails}], picked}`.
/// - `calendar.create`: `{id, saved: {title, start, end, all_day, location?, notes?}, destination, confirmed}`.
/// - `reminders.create`: `{id, saved: {title, due?, notes?, repeat?}, destination, confirmed}`.
/// - `reminders.complete`: `{id, title, destination, confirmed}`.
///
/// `destination` is `{name, verified_personal}`; `confirmed` is true only
/// when the person tapped Save on the exact preview, so `confirmed: false`
/// always comes with `verified_personal: true` (the OD-2 invariant).
/// Rows never carry notes (the optional row field is left out: minimal
/// disclosure), attendees or an organizer. Instants carry the phone's
/// current UTC offset (§12.6). Text is clipped to the spec's code-point
/// bounds; a row whose identifier is not wire-safe is left out and `more`
/// says so.
enum AppleDeviceResults {
    /// The spec's bounds (`contract.json` types).
    static let titleMax = 200
    static let nameMax = 200
    static let contactValueMax = 254
    static let contactLabelMax = 64
    static let identifierMax = 255

    static func time(_ date: Date) -> AppleDeviceJSON {
        let millis = (date.timeIntervalSince1970 * 1_000).rounded()
        let rounded = Date(timeIntervalSince1970: millis / 1_000)
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = millis.truncatingRemainder(dividingBy: 1_000) == 0
            ? [.withInternetDateTime]
            : [.withInternetDateTime, .withFractionalSeconds]
        return .string(formatter.string(from: rounded))
    }

    static func due(_ due: AppleReminderDue) -> AppleDeviceJSON {
        switch due {
        case let .timed(date): time(date)
        case let .date(day): .string(day.wire)
        }
    }

    /// At most `max` Unicode code points, cut at a character boundary.
    static func clip(_ text: String, max: Int) -> String {
        guard text.unicodeScalars.count > max else { return text }
        var kept = "", count = 0
        for character in text {
            let width = character.unicodeScalars.count
            guard count + width <= max else { break }
            kept.append(character)
            count += width
        }
        return kept
    }

    /// A calendar or list name: 1–200 characters. EventKit allows an
    /// untitled calendar; the wire does not.
    static func listName(_ name: String, fallback: String) -> String {
        let clipped = clip(name.trimmingCharacters(in: .whitespacesAndNewlines), max: nameMax)
        return clipped.isEmpty ? fallback : clipped
    }

    /// 1–255 printable ASCII characters with no space, or nil.
    static func wireIdentifier(_ id: String) -> String? {
        guard !id.isEmpty, id.utf8.count <= identifierMax, id.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
            return nil
        }
        return id
    }

    static func wireState(_ state: AppleSourceUIState, for source: AppleSource) -> String {
        switch state {
        case .off: "off"
        case .on: "ready"
        case .needsPermission: "needs_permission"
        // iOS limited access exists for Contacts only; elsewhere it reads.
        case .limited: source == .contacts ? "limited" : "ready"
        case .restricted: "restricted"
        }
    }

    /// `status`: `{calendar, reminders, contacts}`.
    static func status(_ rows: [AppleSource: AppleSourceUIState]) -> AppleDeviceJSON {
        .object(Dictionary(uniqueKeysWithValues: AppleSource.allCases.map {
            ($0.rawValue, AppleDeviceJSON.string(wireState(rows[$0] ?? .off, for: $0)))
        }))
    }

    /// `calendar.events`: `{events: [{id, title, start, end, all_day, calendar, location?}], more}`.
    static func events(_ page: ApplePage<AppleCalendarEventRow>) -> AppleDeviceJSON {
        var more = page.more
        let rows: [AppleDeviceJSON] = page.rows.compactMap { row in
            guard let id = wireIdentifier(row.id) else { more = true; return nil }
            var object: [String: AppleDeviceJSON] = [
                "id": .string(id), "title": .string(clip(row.title, max: titleMax)), "start": time(row.start),
                "end": time(row.end), "all_day": .bool(row.allDay),
                "calendar": .string(listName(row.calendarName, fallback: "Calendar"))
            ]
            if let location = row.location.map({ clip($0.trimmingCharacters(in: .whitespacesAndNewlines), max: titleMax) }),
               !location.isEmpty {
                object["location"] = .string(location)
            }
            return .object(object)
        }
        return .object(["events": .array(rows), "more": .bool(more)])
    }

    /// `reminders.list`: `{reminders: [{id, title, list, due?}], more}`.
    static func reminders(_ page: ApplePage<AppleReminderRow>) -> AppleDeviceJSON {
        var more = page.more
        let rows: [AppleDeviceJSON] = page.rows.compactMap { row in
            guard let id = wireIdentifier(row.id) else { more = true; return nil }
            var object: [String: AppleDeviceJSON] = [
                "id": .string(id), "title": .string(clip(row.title, max: titleMax)),
                "list": .string(listName(row.listName, fallback: "Reminders"))
            ]
            if let due = row.due { object["due"] = Self.due(due) }
            return .object(object)
        }
        return .object(["reminders": .array(rows), "more": .bool(more)])
    }

    /// `contacts.search`: `{contacts: [{name, organization?, phones: [{label?, value}], emails}], picked}`.
    /// At most one contact; `picked` is true when the person chose on the
    /// phone, and then exactly the one value leaves.
    static func contacts(_ candidates: [AppleContactCandidate], picked: Bool) -> AppleDeviceJSON {
        .object(["picked": .bool(picked), "contacts": .array(candidates.map { candidate in
            let person = [candidate.givenName, candidate.familyName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
            let organization = clip(candidate.organization.trimmingCharacters(in: .whitespacesAndNewlines), max: nameMax)
            var object: [String: AppleDeviceJSON] = [
                "name": .string(clip(person.isEmpty ? organization : person, max: nameMax)),
                "phones": .array(candidate.phones.map(value)),
                "emails": .array(candidate.emails.map(value))
            ]
            if !person.isEmpty, !organization.isEmpty { object["organization"] = .string(organization) }
            return .object(object)
        })])
    }

    /// The picked contact reduced to the one chosen value.
    static func only(_ chosen: AppleContactValue, of contact: AppleContactCandidate) -> AppleContactCandidate {
        var reduced = contact
        reduced.phones = chosen.kind == .phone ? [chosen] : []
        reduced.emails = chosen.kind == .email ? [chosen] : []
        return reduced
    }

    /// `{value, label?}`: an empty label is left out.
    private static func value(_ value: AppleContactValue) -> AppleDeviceJSON {
        var object: [String: AppleDeviceJSON] = ["value": .string(clip(value.value, max: contactValueMax))]
        let label = clip(value.label.trimmingCharacters(in: .whitespacesAndNewlines), max: contactLabelMax)
        if !label.isEmpty { object["label"] = .string(label) }
        return .object(object)
    }

    /// The receipt of a committed save: what was saved (`saved`, from the
    /// validated arguments), where (`destination`) and how it was authorized
    /// (`confirmed`). Nil for a read.
    static func saved(_ item: AppleSavedItem, args: AppleDeviceArgs, target: AppleWriteTarget,
                      confirmed: Bool) -> AppleDeviceJSON? {
        guard let id = wireIdentifier(item.id) else { return nil }
        let fallback = args.operation == .calendarCreate ? "Calendar" : "Reminders"
        let destination = AppleDeviceJSON.object([
            "name": .string(listName(item.destinationName.isEmpty ? target.name : item.destinationName,
                                     fallback: fallback)),
            "verified_personal": .bool(target.verifiedPersonal)
        ])
        var object: [String: AppleDeviceJSON] = ["id": .string(id), "destination": destination,
                                                 "confirmed": .bool(confirmed)]
        switch args {
        case let .calendarCreate(value):
            var saved: [String: AppleDeviceJSON] = ["title": .string(value.title), "start": time(value.start),
                                                    "end": time(value.end), "all_day": .bool(value.allDay)]
            if let location = value.location { saved["location"] = .string(location) }
            if let notes = value.notes { saved["notes"] = .string(notes) }
            object["saved"] = .object(saved)
        case let .remindersCreate(value):
            var saved: [String: AppleDeviceJSON] = ["title": .string(value.title)]
            if let due = value.due { saved["due"] = Self.due(due) }
            if let notes = value.notes { saved["notes"] = .string(notes) }
            if let rule = value.repeatRule { saved["repeat"] = .string(rule.rawValue) }
            object["saved"] = .object(saved)
        case .remindersComplete:
            object["title"] = .string(clip(item.title, max: titleMax))
        case .calendarEvents, .remindersList, .contactsSearch, .status:
            return nil
        }
        return .object(object)
    }

    static func preview(_ args: AppleDeviceArgs, target: AppleWriteTarget,
                        reason: AppleWriteDecision.Reason) -> AppleWritePreview? {
        switch args {
        case let .calendarCreate(value):
            AppleWritePreview(operation: .createEvent, destinationName: target.name, reason: reason, title: value.title,
                              start: value.start, end: value.end, allDay: value.allDay, location: value.location,
                              notes: value.notes)
        case let .remindersCreate(value):
            AppleWritePreview(operation: .createReminder, destinationName: target.name, reason: reason,
                              title: value.title, due: value.due, repeatRule: value.repeatRule, notes: value.notes)
        case .remindersComplete:
            AppleWritePreview(operation: .completeReminder, destinationName: target.name, reason: reason,
                              title: target.itemTitle ?? "")
        case .calendarEvents, .remindersList, .contactsSearch, .status:
            nil
        }
    }
}
