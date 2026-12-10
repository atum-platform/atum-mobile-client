import AtumChat
import Foundation
import MatrixRustSDK
import OSLog
import SwiftUI

// REQ-APPLE-INTEGRATIONS-01 Wave 3: the iPhone end of the encrypted Matrix
// to-device bridge (audit F4 §2.3 and §3.1, plan §7 Rev 2: P0-2, P0-3, P1-3,
// P1-4, P1-5, OD-2, OD-4).
//
// Default OFF. `AppleSourcesFeatureFlag` is false in Release builds, so on
// `main` this file has no runtime effect until S4u and the F4 live proof pass.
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
//  4. Reads release data only after a fresh re-check. An ambiguous Contacts
//     match goes through the local picker; only the chosen value leaves.
//  5. Writes: ledger `pending` on disk first, OD-2, the exact-preview confirm
//     when required (`waiting: "confirm"`), a re-check, `save(commit: true)`,
//     then `done`. A throwing save is `outcome_unknown` and never retried.
//  6. The response goes only to the request's attested sender and device, at
//     most 64 KiB; a non-empty `failures` map is retried once, without
//     re-executing anything.
//  7. `io.atum.device.cancel` (bound to the pending request's sender and
//     device), a local Stop, the scene going to the background and sign-out
//     cancel prompts. Background also sends `io.atum.device.presence`.
//
// Logging: closed codes and counts only. No titles, names, numbers,
// addresses, queries or identifiers of Apple items.

/// The bridge's launch flag. Release builds compile it to `false`; a
/// founder's Debug build turns it on with the launch argument
/// `-AtumAppleSourcesBridge YES` for the F4 live proof.
enum AppleSourcesFeatureFlag {
    static let defaultsKey = "AtumAppleSourcesBridge"

    static var isEnabled: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: defaultsKey)
        #else
        false
        #endif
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

// MARK: - Account-scoped engine

/// Everything the bridge keeps per signed-in account: it outlives the
/// Matrix session replacements of a token renewal (so a turn sent before a
/// renewal can still be served) and is purged on sign-out. `LiveAppModel`
/// owns one and hands it to each `LiveMatrixSession`.
@MainActor
final class AppleSourcesEngine {
    private static let log = Logger(subsystem: "com.atum.mobile", category: "apple-sources")

    let isFeatureEnabled: Bool
    let service: any AppleSourcesProviding
    let state: AppleSourcesState
    let prompts: ApplePromptQueue
    /// Own-send log and replay guard; cleared on sign-out.
    var gate = AppleDeviceGate()
    private(set) var ledger: AppleWriteLedgerStore?
    private(set) var accountID: String?
    private(set) var installGeneration: String?
    private let directory: URL?

    /// The owner's own assistants (`agentsRead`), read per request.
    var ownAssistantIDs: @MainActor () -> Set<String> = { [] }
    /// The assistant a roster room belongs to, for the origin hint.
    var assistantForRoom: @MainActor (_ roomID: String) -> String? = { _ in nil }
    /// Third-party AI consent, read fresh on every request and before every
    /// release or save.
    var aiConsentGranted: @MainActor () -> Bool = { false }
    var now: @MainActor () -> Date = { Date() }

    init(service: any AppleSourcesProviding = LiveAppleSourcesService(), directory: URL? = nil,
         isFeatureEnabled: Bool = AppleSourcesFeatureFlag.isEnabled, prompts: ApplePromptQueue = ApplePromptQueue()) {
        self.service = service
        self.directory = directory
        self.isFeatureEnabled = isFeatureEnabled
        self.prompts = prompts
        state = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: isFeatureEnabled)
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
        return true
    }

    /// The person tapped Stop on this owner turn.
    func cancelPending(ownerEventID: String) {
        prompts.cancelForOwnerEvent(ownerEventID)
    }

    /// Sign-out started: no prompt may outlive it.
    func beginSignOut() {
        prompts.cancelAllForSignOut()
    }

    /// Sign-out or account deletion completed: forget every own send and
    /// request, every switch and every ledger record of the account. Runs
    /// whatever the flag says, so a Debug build's files never outlive it.
    func purge(accountID: String) {
        prompts.cancelAllForSignOut()
        gate.clear()
        state.purge()
        try? ledger?.purge()
        ledger = nil
        do { try AppleWriteLedgerStore.purge(accountID: accountID, directory: directory) } catch {
            Self.log.error("Apple sources files not purged")
        }
        self.accountID = nil
        installGeneration = nil
    }
}

// MARK: - Bridge

@MainActor
final class AppleDeviceBridge {
    typealias ScenePhaseObservation = @MainActor (@escaping @MainActor (ScenePhase) -> Void) -> (@MainActor () -> Void)

    private static let log = Logger(subsystem: "com.atum.mobile", category: "apple-bridge")
    static let inboundEventTypes = [AppleDeviceWire.EventType.request.rawValue, AppleDeviceWire.EventType.cancel.rawValue]

    private struct Pending {
        var admission: AppleDeviceAdmission
        var promptID: UUID?
        var cancelled = false
    }

    let engine: AppleSourcesEngine
    private let transport: any AppleToDeviceTransport
    private let sessionIsCurrent: @MainActor () -> Bool
    private let roomProof: @MainActor (_ roomID: String, _ assistantID: String) async -> Bool
    private let observeScenePhase: ScenePhaseObservation
    private(set) var isRunning = false
    private(set) var scenePhase: ScenePhase?
    private var started = false
    /// Set by `stop()`, even before `start()` ran: a fenced bridge never starts.
    private var finished = false
    private var ownDeviceID: String?
    private var deviceSubscription: (any AppleToDeviceSubscription)?
    private var sentSubscription: (any AppleToDeviceSubscription)?
    private var stopObservingScene: (@MainActor () -> Void)?
    private var pending: [String: Pending] = [:]

    /// - `roomProof`: true only when the room is proven a two-member private
    ///   encrypted assistant room with exactly that assistant.
    init(transport: any AppleToDeviceTransport, engine: AppleSourcesEngine,
         sessionIsCurrent: @escaping @MainActor () -> Bool,
         roomProof: @escaping @MainActor (_ roomID: String, _ assistantID: String) async -> Bool,
         observeScenePhase: @escaping ScenePhaseObservation = AppleDeviceBridge.observeLiveScenePhases) {
        self.transport = transport
        self.engine = engine
        self.sessionIsCurrent = sessionIsCurrent
        self.roomProof = roomProof
        self.observeScenePhase = observeScenePhase
    }

    static func observeLiveScenePhases(_ handler: @escaping @MainActor (ScenePhase) -> Void) -> (@MainActor () -> Void) {
        let relay = LiveScenePhaseRelay.shared
        let token = relay.observe(handler)
        return { relay.remove(token) }
    }

    var pendingRequestCount: Int { pending.count }

    // MARK: Lifecycle

    func start() async {
        guard !started, !finished else { return }
        started = true
        isRunning = true
        ownDeviceID = transport.ownDeviceID()
        stopObservingScene = observeScenePhase { [weak self] phase in self?.scenePhaseChanged(phase) }
        deviceSubscription = transport.subscribeToDeviceMessages(eventTypes: Self.inboundEventTypes) { [weak self] message in
            Task { @MainActor in await self?.receive(message) }
        }
        do {
            let subscription = try await transport.subscribeToSentEvents { [weak self] roomID, eventID in
                Task { @MainActor in await self?.recordOwnSend(roomID: roomID, eventID: eventID) }
            }
            if isRunning { sentSubscription = subscription } else { subscription.cancel() }
        } catch {
            Self.log.error("Apple origin hints unavailable: send queue subscription failed")
        }
    }

    /// Epoch fence, session teardown or sign-out. Idempotent. Prompts this
    /// bridge is waiting on end `.cancelled`; nothing is answered afterwards.
    func stop() {
        finished = true
        guard started, isRunning else { return }
        isRunning = false
        deviceSubscription?.cancel()
        deviceSubscription = nil
        sentSubscription?.cancel()
        sentSubscription = nil
        stopObservingScene?()
        stopObservingScene = nil
        let prompts = pending.values.compactMap(\.promptID)
        pending.removeAll()
        for id in prompts { engine.prompts.cancel(id: id) }
    }

    // MARK: Origin hint

    /// `VoiceNoteMatrixSend` raw sends (voice notes, capture) do not pass the
    /// send queue, so they report their event ID here.
    func recordOwnVoiceOrRawSend(roomID: String, eventID: String) {
        Task { @MainActor [weak self] in await self?.recordOwnSend(roomID: roomID, eventID: eventID) }
    }

    func recordOwnSend(roomID: String, eventID: String) async {
        guard isRunning, sessionIsCurrent(), !roomID.isEmpty, !eventID.isEmpty,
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
        guard isRunning, sessionIsCurrent() else { return }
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
        guard isRunning, sessionIsCurrent() else { return }
        let verdict = engine.gate.evaluate(content: message.content, transport: message.transport,
                                           context: contextFacts(provenRoomAssistantID: proven ? sender : nil))
        switch verdict {
        case let .drop(drop):
            Self.log.notice("Apple request dropped: \(drop.rawValue, privacy: .public)")
        case let .respond(admission, status):
            pending[admission.request.id] = Pending(admission: admission)
            await answerNotReady(admission, status: status)
            pending[admission.request.id] = nil
        case let .execute(admission):
            pending[admission.request.id] = Pending(admission: admission)
            await execute(admission)
            pending[admission.request.id] = nil
        }
    }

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
        engine.prompts.cancelForOwnerEvent(ownerEventID)
    }

    private func cancelRequest(_ id: String) {
        guard var entry = pending[id] else { return }
        entry.cancelled = true
        pending[id] = entry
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
        engine.prompts.cancelAllForBackground()
        Task { @MainActor [weak self] in await self?.sendBackgroundPresence() }
    }

    /// `io.atum.device.presence {state: "background"}` to the assistants this
    /// phone sent a turn to in the last 10 minutes, inside the 8 s grace, so
    /// the platform can answer `phone_not_open` before dispatch. It carries no
    /// Apple data, so like the origin hint it addresses the assistant user.
    func sendBackgroundPresence() async {
        guard isRunning, let device = ownDeviceID else { return }
        let now = engine.now()
        let assistants = Set(engine.gate.ownSends.entries.values.filter {
            let age = now.timeIntervalSince($0.sentAt)
            return age >= 0 && age < OwnSendLog.window
        }.map(\.assistantID))
        guard !assistants.isEmpty else { return }
        let recipients = Dictionary(uniqueKeysWithValues: assistants.map { ($0, ["*"]) })
        _ = await send(.presence, to: recipients, content: AppleDevicePresence(deviceID: device).contentJSON)
    }

    // MARK: Gate facts and re-checks

    private func contextFacts(provenRoomAssistantID: String?) -> AppleDeviceContextFacts {
        AppleDeviceContextFacts(ownAssistantIDs: engine.ownAssistantIDs(), provenRoomAssistantID: provenRoomAssistantID,
                                now: engine.now(), sceneIsActive: scenePhase == .active,
                                sessionIsCurrent: sessionIsCurrent(), sources: engine.state.gateSources(),
                                aiConsentGranted: engine.aiConsentGranted())
    }

    /// The re-check before any data leaves the phone or any save: nil when
    /// the request may proceed. `.inactive` passes (an OS dialog just closed);
    /// the background does not.
    private func releaseBlock(_ admission: AppleDeviceAdmission) -> AppleDeviceStatus? {
        let request = admission.request
        guard isRunning, sessionIsCurrent() else { return .phoneNotOpen }
        if pending[request.id]?.cancelled == true || engine.prompts.isOwnerEventCancelled(request.ownerEventID) {
            return .cancelled
        }
        guard let scenePhase, scenePhase != .background else { return .phoneNotOpen }
        guard engine.aiConsentGranted() else { return .sourceOff }
        if let source = request.operation.source, let status = (engine.state.gateSources()[source] ?? .off).gateStatus {
            return status
        }
        return nil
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
            await progress(admission, .consent)
            let outcome = await ask(admission, .consent(id: UUID(), ownerEventID: request.ownerEventID, source: source,
                                                       requiresAIConsentFirst: prompt == .aiConsentFirst))
            switch outcome {
            case .allowed:
                await engine.state.setSwitch(source, on: true)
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
            await progress(admission, .consent)
            _ = await engine.service.requestAccess(for: source)
            await execute(admission)
        case .openSettings, .none:
            await respond(admission, status)
        }
    }

    // MARK: Execution

    private func execute(_ admission: AppleDeviceAdmission) async {
        if let blocked = releaseBlock(admission) { return await respond(admission, blocked) }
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

    /// One unambiguous match (one contact, at most one number and one
    /// address) is answered directly; otherwise the person picks one contact
    /// and one value locally and only that value is transmitted (P1-5).
    private func searchContacts(_ admission: AppleDeviceAdmission, query: String, limit: Int) async {
        let matches: [AppleContactCandidate]
        do {
            matches = try await engine.service.searchContacts(query: query, maxRows: limit)
        } catch let AppleSourcesServiceError.notSaved(status) {
            return await respond(admission, status)
        } catch {
            return await respond(admission, .unavailable)
        }
        if let blocked = releaseBlock(admission) { return await respond(admission, blocked) }
        if matches.isEmpty { return await respond(admission, .ok, result: AppleDeviceResults.contacts([])) }
        if matches.count == 1, matches[0].phones.count <= 1, matches[0].emails.count <= 1 {
            return await respond(admission, .ok, result: AppleDeviceResults.contacts(matches))
        }
        await progress(admission, .picker)
        let outcome = await ask(admission, .pickContact(id: UUID(), ownerEventID: admission.request.ownerEventID,
                                                       query: query, candidates: matches))
        guard case let .picked(contactID, valueID) = outcome,
              let contact = matches.first(where: { $0.id == contactID }),
              let value = contact.values.first(where: { $0.id == valueID }) else {
            return await respond(admission, .cancelled)
        }
        if let blocked = releaseBlock(admission) { return await respond(admission, blocked) }
        await respond(admission, .ok, result: AppleDeviceResults.contacts([AppleDeviceResults.only(value, of: contact)]))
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
        case let .replay(outcome): return await respond(admission, outcome.status, result: outcome.result)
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
        if case let .confirmRequired(reason) = decision {
            guard let preview = AppleDeviceResults.preview(request.args, target: target, reason: reason) else {
                return await settle(admission, ledger: ledger, status: .unavailable)
            }
            await progress(admission, .confirm)
            switch await ask(admission, .confirm(id: UUID(), ownerEventID: request.ownerEventID, preview: preview)) {
            case .confirmed: break
            case .timedOut: return await settle(admission, ledger: ledger, status: .confirmRequired)
            case .allowed, .notNow, .picked, .dismissed, .cancelled:
                return await settle(admission, ledger: ledger, status: .cancelled)
            }
        }
        if let blocked = releaseBlock(admission) { return await settle(admission, ledger: ledger, status: blocked) }
        // Step 3: save with `commit: true`.
        let saved: AppleSavedItem
        do {
            switch request.args {
            case let .calendarCreate(args): saved = try await engine.service.createCalendarEvent(args, in: target)
            case let .remindersCreate(args): saved = try await engine.service.createReminder(args, in: target)
            case let .remindersComplete(reminderID, _):
                saved = try await engine.service.completeReminder(id: reminderID, in: target)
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
        // Step 4: `done` with the echo a retransmit will receive.
        let result = AppleDeviceResults.saved(saved)
        do { try ledger.finish(effectID: effectID, outcome: AppleWriteOutcome(status: .ok, result: result), now: engine.now()) }
        catch { Self.log.error("Apple ledger not saved after a write") }
        await respond(admission, .ok, result: result)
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
        guard var entry = pending[id], !entry.cancelled else { return .cancelled }
        entry.promptID = prompt.id
        pending[id] = entry
        let outcome = await engine.prompts.enqueue(prompt)
        pending[id]?.promptID = nil
        return outcome
    }

    private func progress(_ admission: AppleDeviceAdmission, _ waiting: AppleDeviceProgress.Waiting) async {
        let content = AppleDeviceProgress(id: admission.request.id, waiting: waiting).contentJSON
        _ = await send(.progress, to: [admission.replyUserID: [admission.replyDeviceID]], content: content)
    }

    /// Only to the attested sender and its device; 64 KiB cap applied by
    /// `AppleDeviceResponse.contentJSON`.
    private func respond(_ admission: AppleDeviceAdmission, _ status: AppleDeviceStatus,
                         result: AppleDeviceJSON? = nil) async {
        guard isRunning else { return }
        let request = admission.request
        let response = AppleDeviceResponse(id: request.id, effectID: request.effectID, status: status, result: result)
        let delivered = await send(.response, to: [admission.replyUserID: [admission.replyDeviceID]],
                                   content: response.contentJSON)
        Self.log.info("Apple response op=\(request.operation.rawValue, privacy: .public) status=\(status.rawValue, privacy: .public) delivered=\(delivered, privacy: .public)")
    }

    /// One send, and one retry when the SDK reports failures or throws. A
    /// retry re-sends the same content: nothing is executed again.
    private func send(_ type: AppleDeviceWire.EventType, to recipients: [String: [String]], content: String) async -> Bool {
        for attempt in 1...2 {
            guard isRunning else { return false }
            do {
                let failures = try await transport.send(eventType: type.rawValue, recipients: recipients, content: content)
                if failures.isEmpty { return true }
                Self.log.notice("Apple to-device \(type.rawValue, privacy: .public) attempt \(attempt, privacy: .public) undelivered to \(failures.values.reduce(0) { $0 + $1.count }, privacy: .public) devices")
            } catch {
                Self.log.notice("Apple to-device \(type.rawValue, privacy: .public) attempt \(attempt, privacy: .public) failed")
            }
        }
        return false
    }
}

// MARK: - Result encoding

/// The `result` objects of `ok` responses and the confirm previews. Shapes
/// follow plan §2.2 and must be checked against the shared `device-protocol`
/// fixture set when it is locked (S4m-Core handoff).
enum AppleDeviceResults {
    static func time(_ date: Date) -> AppleDeviceJSON {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return .string(formatter.string(from: date))
    }

    static func due(_ due: AppleReminderDue) -> AppleDeviceJSON {
        switch due {
        case let .timed(date): time(date)
        case let .date(day): .string(day.wire)
        }
    }

    static func wireState(_ state: AppleSourceUIState) -> String {
        switch state {
        case .off: "off"
        case .on: "on"
        case .needsPermission: "needs_permission"
        case .limited: "limited"
        case .restricted: "restricted"
        }
    }

    /// `status`: `{sources: {calendar, reminders, contacts}}`.
    static func status(_ rows: [AppleSource: AppleSourceUIState]) -> AppleDeviceJSON {
        .object(["sources": .object(Dictionary(uniqueKeysWithValues: AppleSource.allCases.map {
            ($0.rawValue, AppleDeviceJSON.string(wireState(rows[$0] ?? .off)))
        }))])
    }

    /// `calendar.events`: `{events: [{title, start, end, all_day, location?, calendar}], more}`. No notes.
    static func events(_ page: ApplePage<AppleCalendarEventRow>) -> AppleDeviceJSON {
        .object(["more": .bool(page.more), "events": .array(page.rows.map { row in
            var object: [String: AppleDeviceJSON] = ["title": .string(row.title), "start": time(row.start),
                                                     "end": time(row.end), "all_day": .bool(row.allDay),
                                                     "calendar": .string(row.calendarName)]
            if let location = row.location { object["location"] = .string(location) }
            return .object(object)
        })])
    }

    /// `reminders.list`: `{reminders: [{id, title, due?, list}], more}`.
    static func reminders(_ page: ApplePage<AppleReminderRow>) -> AppleDeviceJSON {
        .object(["more": .bool(page.more), "reminders": .array(page.rows.map { row in
            var object: [String: AppleDeviceJSON] = ["id": .string(row.id), "title": .string(row.title),
                                                     "list": .string(row.listName)]
            if let due = row.due { object["due"] = Self.due(due) }
            return .object(object)
        })])
    }

    /// `contacts.search`: `{contacts: [{name, organization?, phones: [{label, value}], emails: [...]}]}`.
    static func contacts(_ candidates: [AppleContactCandidate]) -> AppleDeviceJSON {
        .object(["contacts": .array(candidates.map { candidate in
            let name = [candidate.givenName, candidate.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            var object: [String: AppleDeviceJSON] = [
                "name": .string(name),
                "phones": .array(candidate.phones.map(value)),
                "emails": .array(candidate.emails.map(value))
            ]
            if !candidate.organization.isEmpty { object["organization"] = .string(candidate.organization) }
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

    private static func value(_ value: AppleContactValue) -> AppleDeviceJSON {
        .object(["label": .string(value.label), "value": .string(value.value)])
    }

    /// The echo of a save: `{id, title, destination, start?, end?, all_day?, due?, completed?}`.
    static func saved(_ item: AppleSavedItem) -> AppleDeviceJSON {
        var object: [String: AppleDeviceJSON] = ["id": .string(item.id), "title": .string(item.title),
                                                 "destination": .string(item.destinationName)]
        if let start = item.start { object["start"] = time(start) }
        if let end = item.end { object["end"] = time(end) }
        if let allDay = item.allDay { object["all_day"] = .bool(allDay) }
        if let due = item.due { object["due"] = Self.due(due) }
        if let completed = item.completed { object["completed"] = .bool(completed) }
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
