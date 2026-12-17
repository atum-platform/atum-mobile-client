#if DEBUG
import AtumChat
import AtumNativeAPI
import CryptoKit
import Foundation
import Observation
import SwiftUI

/// Debug only (lane C3): `-AtumScripted voice-capture` shows Settings with
/// the real Voice capture row, page and recording overlay on scripted capture
/// state, with scripted intake, status, cancel, decision and alias routes. It
/// signs in to nothing, records nothing and calls no server. Release builds
/// compile none of it (`Scripted*.swift`).
///
/// Flags:
/// - `-AtumScriptedCaptureState <state>`: one of `ScriptedCaptureState`
///   (default `ready`).
/// - `-AtumScriptedCaptureWidth <points>`: draws the host in a column that
///   wide (the 320 pt check).
/// - `-AtumScriptedCaptureElapsed <seconds>`: how long the `recording` state
///   has been recording at launch (1770 shows the warning colour).
/// - `-AtumScriptedCapturePage`: opens on the Voice capture page instead of
///   the Settings row.
enum ScriptedCaptureState: String, CaseIterable, Sendable {
    case fresh
    case micDenied = "mic-denied"
    case consentPending = "consent-pending"
    case liveActivitiesOff = "la-off"
    case ready
    case waiting
    case needsOK = "needs-ok"
    case queued
    case dispatched
    case recovered
    /// Two recordings delivery holds: one too large (with a file to share),
    /// one whose chat changed (no staged file, Delete only).
    case held
    case signedOut = "signed-out"
    case recording
    case overlayStarting = "overlay-starting"
    case overlaySaving = "overlay-saving"
    /// Stop released into `.sending`, unmeasured: the sweep ring and rail.
    case overlaySending = "overlay-sending"
    /// `.sending` with this attempt's measured bytes (62%): the real arc.
    case overlaySendingProgress = "overlay-sending-progress"
    /// Delivery held the capture: Couldn't send, Review & send.
    case overlayNeedsAction = "overlay-needs-action"
    case overlayFailedKept = "overlay-failed-kept"
    case overlayFailedStart = "overlay-failed-start"
    case overlayMicBusy = "overlay-mic-busy"
    case attentionMicPrompt = "attention-mic-prompt"
    case attentionNeedsSetup = "attention-needs-setup"
    case attentionLiveActivitiesOff = "attention-la-off"
    case attentionRoomUnavailable = "attention-room-unavailable"
    /// Cold start after an update, before delivery attaches
    /// (`ScriptedCaptureHistoryShell`): the owner is known and the store holds
    /// a recording an earlier build queued.
    case historyLegacy = "history-legacy"
    /// The same cold start when Atum can't tell which account is current.
    case historyLocked = "history-locked"

    var isHistoryShell: Bool { self == .historyLegacy || self == .historyLocked }
}

@MainActor
enum ScriptedCaptureLaunch {
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    private static func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static var state: ScriptedCaptureState {
        value("-AtumScriptedCaptureState").flatMap(ScriptedCaptureState.init(rawValue:)) ?? .ready
    }

    static var width: CGFloat? { value("-AtumScriptedCaptureWidth").flatMap(Double.init).map { CGFloat($0) } }
    static var elapsed: TimeInterval { value("-AtumScriptedCaptureElapsed").flatMap(TimeInterval.init) ?? 0 }
    static var opensPage: Bool { arguments.contains("-AtumScriptedCapturePage") }
}

/// The scripted account, server and recorder behind the host.
@MainActor @Observable
final class ScriptedCaptureWorld {
    static let raymond = "@raymond:atum.test"
    static let linh = "@linh:atum.test"
    static let queuedID = UUID(uuidString: "0b5e2c1a-4f3d-4a6b-9c2e-1d2f3a4b5c6d")!
    static let confirmID = UUID(uuidString: "6a1f0e2d-3c4b-4d5e-8f60-718293a4b5c6")!
    static let heldID = UUID(uuidString: "9c8b7a6f-5e4d-4c3b-a2a1-908f7e6d5c4b")!
    static let roomChangedID = UUID(uuidString: "3d2c1b0a-9f8e-4d7c-b6a5-4433221100ff")!

    /// A stand-in staged recording for Share recording: a few bytes in the
    /// app's temporary directory, never a real capture.
    static var heldFile: URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scripted-capture.ogg")
        do { try Data("OggS".utf8).write(to: url, options: .atomic) } catch { return nil }
        return url
    }

    var state: VoiceCaptureSettingsState
    var destinations: [CaptureDestination]
    var selectedAssistantUserID: String?
    /// The overlay's phase; nil when nothing is recording.
    var overlay: VoiceCaptureOverlay.Phase?
    /// The overlay's measured upload while `.sending` (`overlay-sending-progress`).
    var overlayUploadFraction: Double?
    /// In-place setup / unavailable attention state, if any.
    var attention: CaptureController.Attention?
    /// Counters a UI test reads through `capture.scripted.*`.
    private(set) var stops = 0
    private(set) var overlayCancels = 0
    private(set) var cancels = 0
    private(set) var decisions: [String] = []
    private(set) var openedChat = 0
    private(set) var openedSettings = 0

    @ObservationIgnored weak var model: VoiceCaptureSettingsModel?

    var selectedDestination: CaptureDestination? {
        if let id = selectedAssistantUserID,
           let match = destinations.first(where: { $0.assistantUserID == id }) {
            return match
        }
        return destinations.first
    }

    init(_ scenario: ScriptedCaptureState, elapsed: TimeInterval) {
        state = Self.state(scenario)
        destinations = scenario == .attentionRoomUnavailable || scenario == .signedOut ? [] : [
            CaptureDestination(assistantUserID: Self.raymond, roomID: "!raymond:atum.test",
                               name: "Raymond", isPrimary: true),
            CaptureDestination(assistantUserID: Self.linh, roomID: "!linh:atum.test",
                               name: "Linh", isPrimary: false),
        ]
        switch scenario {
        case .recording:
            overlay = .recording(captureID: UUID(), startedAt: Date().addingTimeInterval(-elapsed))
        case .overlayStarting:
            overlay = .starting(captureID: UUID())
        case .overlaySaving:
            overlay = .saving(captureID: UUID())
        case .overlaySending:
            overlay = .finished(.sending, hasLocalCopy: false)
        case .overlaySendingProgress:
            overlay = .finished(.sending, hasLocalCopy: false)
            overlayUploadFraction = 0.62
        case .overlayNeedsAction:
            overlay = .finished(.needsAction, hasLocalCopy: true)
        case .overlayFailedKept:
            overlay = .finished(.failed, hasLocalCopy: true)
        case .overlayFailedStart:
            overlay = .finished(.failed, hasLocalCopy: false)
        case .overlayMicBusy:
            overlay = .finished(.micBusy, hasLocalCopy: false)
        case .attentionMicPrompt:
            attention = CaptureController.Attention(reason: .microphoneUndetermined, source: .inApp)
        case .attentionNeedsSetup:
            attention = CaptureController.Attention(reason: .needsSetup, source: .inApp)
        case .attentionLiveActivitiesOff:
            attention = CaptureController.Attention(reason: .liveActivitiesDisabled, source: .control)
        case .attentionRoomUnavailable:
            attention = CaptureController.Attention(reason: .roomUnavailable, source: .inApp)
        default:
            break
        }
    }

    static func state(_ scenario: ScriptedCaptureState) -> VoiceCaptureSettingsState {
        var state = VoiceCaptureSettingsState(
            microphone: .allowed, routingConsent: true, room: .ready,
            agents: [.init(userID: raymond, name: "Raymond", aliases: ["Ray"]),
                     .init(userID: linh, name: "Linh", aliases: [])])
        switch scenario {
        case .fresh:
            state.microphone = .undetermined
            state.routingConsent = false
            state.room = .ready
        case .micDenied:
            state.microphone = .denied
            state.routingConsent = false
            state.room = .ready
        case .consentPending:
            state.routingConsent = false
            state.room = .ready
        case .liveActivitiesOff:
            state.liveActivitiesEnabled = false
        case .ready, .recording, .overlayStarting, .overlaySaving,
             .overlaySending, .overlaySendingProgress, .overlayNeedsAction,
             .overlayFailedKept, .overlayFailedStart, .overlayMicBusy,
             .historyLegacy, .historyLocked:
            break
        case .attentionMicPrompt:
            state.microphone = .undetermined
        case .attentionNeedsSetup:
            state.routingConsent = false
            state.room = .ready
        case .attentionLiveActivitiesOff:
            state.liveActivitiesEnabled = false
        case .attentionRoomUnavailable:
            state.room = .unavailable
            state.agents = []
        case .waiting:
            state.waiting = 2
        case .needsOK:
            state.confirmations = [.init(
                captureID: confirmID,
                transcript: "Raymon, move the design review to Thursday afternoon and tell the team.",
                transcriptSha256: String(repeating: "a", count: 64),
                candidates: [raymond, linh])]
        case .queued:
            state.commands = [.init(captureID: queuedID, agentUserID: raymond, phase: .queued)]
        case .dispatched:
            state.commands = [.init(captureID: queuedID, agentUserID: raymond, phase: .dispatched)]
        case .recovered:
            state.recovered = 1
            state.waiting = 1
            state.held = [.init(id: heldID, reason: .unrecoverable, file: nil)]
        case .held:
            state.held = [.init(id: heldID, reason: .tooLarge, file: heldFile),
                          .init(id: roomChangedID, reason: .roomChanged, file: nil)]
        case .signedOut:
            state = VoiceCaptureSettingsState(signedIn: false)
        }
        return state
    }

    var operations: VoiceCaptureSettingsModel.Operations {
        .init(
            refresh: { [unowned self] in self.state },
            allowMicrophone: { [unowned self] in self.state.microphone = .allowed },
            // Two steps, as live: the check names the provider, the
            // confirmation of that provider grants (REQ-CAPTURE-DELIVERY-01).
            allowRouting: { [unowned self] confirming in
                let shown = CaptureTranscriptionConsentRequest(assistantUserID: Self.raymond, provider: .openrouter)
                guard confirming == shown else { return shown }
                self.state.routingConsent = true
                return nil
            },
            createRoom: { [unowned self] in self.state.room = .ready },
            cancel: { [unowned self] id in try await self.cancel(id) },
            decide: { [unowned self] id, decision in
                self.decisions.append(decision.action.rawValue + ":" + (decision.agentUserId ?? "-"))
                self.state.confirmations.removeAll { $0.captureID == id }
            },
            setAliases: { [unowned self] userID, aliases in try self.setAliases(userID, aliases) },
            retryNow: { [unowned self] in self.state.waiting = 0 },
            allowHeldTranscription: { [unowned self] id, confirming in
                let shown = CaptureTranscriptionConsentRequest(assistantUserID: Self.raymond, provider: .openrouter)
                guard confirming == shown else { return shown }
                self.state.held.removeAll { $0.id == id }
                return nil
            },
            checkHeldRecovery: { id in
                guard id == Self.roomChangedID else { return .blocked(.notHeld) }
                let destination = CaptureDestination(assistantUserID: Self.raymond, roomID: "!recovery:atum.test",
                                                     name: "Raymond", isPrimary: true)
                return .confirm(.init(id: id, destination: destination, previousRoomID: "!previous:atum.test",
                                      attempts: 1))
            },
            confirmHeldRecovery: { [unowned self] proposal in
                guard self.state.held.contains(where: { $0.id == proposal.id }) else { return .blocked(.notHeld) }
                self.state.held.removeAll { $0.id == proposal.id }
                self.state.waiting += 1
                return .queued
            },
            deleteHeld: { [unowned self] id in self.state.held.removeAll { $0.id == id } },
            openChat: { [unowned self] in self.openedChat += 1 },
            openSystemSettings: { [unowned self] in self.openedSettings += 1 })
    }

    /// `POST …/cancel`: a queued command cancels (`200`); a dispatched one
    /// answers `202 stop_requested`, and the next status poll, a second
    /// later, reports it stopped.
    private func cancel(_ id: UUID) async throws -> CaptureIntakeClient.Cancellation {
        cancels += 1
        guard let index = state.commands.firstIndex(where: { $0.captureID == id }) else {
            throw CaptureIntakeClient.Failure(status: 409, code: "capture_decision_closed")
        }
        let command = state.commands[index]
        switch command.phase {
        case .queued:
            state.commands[index] = .init(captureID: id, agentUserID: command.agentUserID, phase: .cancelled)
            return .cancelled
        case .dispatched:
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.state.commands[index] = .init(captureID: id, agentUserID: command.agentUserID, phase: .stopped)
                self.model?.apply(self.state)
            }
            return .stopRequested
        case .cancelled, .stopped, .uncertain:
            throw CaptureIntakeClient.Failure(status: 409, code: "capture_decision_closed")
        }
    }

    /// `PUT …/aliases`: another assistant's name or alias answers `409 capture_alias_conflict`.
    private func setAliases(_ userID: String, _ aliases: [String]) throws {
        let taken = state.agents.filter { $0.userID != userID }
            .flatMap { [$0.name] + $0.aliases }
            .map { $0.lowercased() }
        guard aliases.allSatisfy({ !taken.contains($0.lowercased()) }) else {
            throw CaptureIntakeClient.Failure(status: 409, code: "capture_alias_conflict")
        }
        guard let index = state.agents.firstIndex(where: { $0.userID == userID }) else { return }
        state.agents[index].aliases = aliases
    }

    /// The overlay's stop: saving, then sent after the scripted intake answers.
    func stop(_ captureID: UUID) {
        guard case let .recording(activeID, _) = overlay, activeID == captureID else { return }
        stops += 1
        overlay = .saving(captureID: activeID)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.overlay = .finished(.sent, hasLocalCopy: false)
        }
    }

    /// The overlay's cancel: discards immediately without stopping or sending.
    func cancelOverlay(_ captureID: UUID) {
        guard overlay?.activeCaptureID == captureID else { return }
        overlayCancels += 1
        overlay = nil
    }

    func selectDestination(_ assistantUserID: String) {
        guard destinations.contains(where: { $0.assistantUserID == assistantUserID }) else { return }
        selectedAssistantUserID = assistantUserID
    }

    func startScriptedRecording() {
        attention = nil
        overlay = .recording(captureID: UUID(), startedAt: .now)
    }

    func openSystemSettings() {
        openedSettings += 1
    }
}

struct ScriptedCaptureHost: View {
    @State private var world: ScriptedCaptureWorld
    @State private var model: VoiceCaptureSettingsModel
    @State private var path: [String]
    private let design: LiveDesign

    init() {
        let design = try! LiveDesign()
        let world = ScriptedCaptureWorld(ScriptedCaptureLaunch.state, elapsed: ScriptedCaptureLaunch.elapsed)
        let model = VoiceCaptureSettingsModel(state: world.state, operations: world.operations)
        world.model = model
        self.design = design
        _world = State(initialValue: world)
        _model = State(initialValue: model)
        _path = State(initialValue: ScriptedCaptureLaunch.opensPage ? ["voiceCapture"] : [])
    }

    var body: some View {
        if ScriptedCaptureLaunch.state.isHistoryShell {
            ScriptedCaptureHistoryShell(design: design, locked: ScriptedCaptureLaunch.state == .historyLocked)
        } else {
            settingsHost
        }
    }

    private var settingsHost: some View {
        NavigationStack(path: $path) {
            ScriptedCaptureIndex(design: design, summary: model.summary) { path.append("voiceCapture") }
                .navigationDestination(for: String.self) { _ in
                    VoiceCaptureSettingsPage(design: design, model: model)
                }
        }
        .frame(maxWidth: ScriptedCaptureLaunch.width ?? .infinity)
        .atumDesign(design)
        .overlay(alignment: .topLeading) { probes }
        .atumFullScreenCover(isPresented: Binding(get: { world.overlay != nil || world.attention != nil },
                                                  set: { if !$0 { world.overlay = nil; world.attention = nil } })) {
            Group {
                if let phase = world.overlay {
                    VoiceCaptureOverlay(design: design, phase: phase,
                                        uploadFraction: world.overlayUploadFraction,
                                        destinations: world.destinations,
                                        selectedDestination: world.selectedDestination,
                                        onSelectDestination: { world.selectDestination($0) },
                                        stop: { world.stop($0) },
                                        cancel: { world.cancelOverlay($0) },
                                        onFinished: {
                                            world.overlay = nil
                                            world.overlayUploadFraction = nil
                                        },
                                        onRetry: { world.startScriptedRecording() },
                                        onOpenVoiceCaptureSettings: {
                                            world.overlay = nil
                                            world.overlayUploadFraction = nil
                                            path = ["voiceCapture"]
                                        })
                } else if let attention = world.attention {
                    VoiceCaptureAttentionOverlay(
                        design: design,
                        attention: attention,
                        actions: .init(
                            allowMicrophone: {
                                world.state.microphone = .allowed
                                world.startScriptedRecording()
                            },
                            // The unified first-time step, as live
                            // (REQ-VOICE-CAPTURE-MOCKUP-UX-01): the read-only
                            // check names OpenRouter, and only that shown
                            // provider is granted on Allow.
                            needsAIConsent: !world.state.routingConsent,
                            isCurrent: { world.attention?.id == attention.id },
                            preflightSetup: {
                                world.state.routingConsent
                                    ? .allowed
                                    : .confirm(.init(assistantUserID: ScriptedCaptureWorld.raymond,
                                                     provider: .openrouter))
                            },
                            completeUnifiedSetup: { shown in
                                let named = CaptureTranscriptionConsentRequest(
                                    assistantUserID: ScriptedCaptureWorld.raymond, provider: .openrouter)
                                if !world.state.routingConsent {
                                    guard shown == named else { return .disclose(named) }
                                    world.state.routingConsent = true
                                }
                                world.state.microphone = .allowed
                                world.state.room = .ready
                                world.startScriptedRecording()
                                return .started
                            },
                            recordNow: {
                                world.startScriptedRecording()
                            },
                            openSystemSettings: {
                                world.openSystemSettings()
                            },
                            dismiss: {
                                world.attention = nil
                            },
                            openRecordings: {
                                world.attention = nil
                                path = ["voiceCapture"]
                            }
                        )
                    )
                }
            }
            .frame(maxWidth: ScriptedCaptureLaunch.width ?? .infinity)
            .atumDesign(design)
            // The cover hides the host from accessibility, so it carries its own probes.
            .overlay(alignment: .topLeading) { probes }
        }
    }

    /// One-point elements a UI test reads; nothing visible.
    private var probes: some View {
        HStack(spacing: 0) {
            probe("capture.scripted.stops", world.stops)
            probe("capture.scripted.overlayCancels", world.overlayCancels)
            probe("capture.scripted.cancels", world.cancels)
            probe("capture.scripted.openedChat", world.openedChat)
            probe("capture.scripted.openedSettings", world.openedSettings)
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(world.decisions.joined(separator: ","))
                .accessibilityIdentifier("capture.scripted.decisions")
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(world.selectedDestination?.assistantUserID ?? "")
                .accessibilityIdentifier("capture.scripted.selectedDestination")
        }
        .allowsHitTesting(false)
    }

    private func probe(_ identifier: String, _ value: Int) -> some View {
        Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(String(value))
            .accessibilityIdentifier(identifier)
    }
}

/// Settings, reduced to the row this lane adds (it sits after Notifications
/// on the live Notifications page).
private struct ScriptedCaptureIndex: View {
    let design: LiveDesign
    let summary: VoiceCaptureSettingsState.Summary
    let open: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        List {
            Section {
                VoiceCaptureSettingsRow(design: design, summary: summary, action: open)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(AtumVisualSystem(design: design).color(.ground, scheme: scheme).ignoresSafeArea())
        .phoneScreenName(design.text("desktop.atum.settings.notifications"))
        .accessibilityIdentifier("capture.scripted.index")
    }
}

/// `-AtumScriptedCaptureState history-legacy | history-locked`: the first
/// launch after an update, before the delivery session attaches. The live
/// shell's own pieces (the tab bar's voice hero, the recorder's blocked-state
/// screen, the Settings sheet's index and Notifications page, and the Voice
/// capture page) over a real `CaptureQueue` in a scratch folder. The folder
/// holds what an earlier build left behind: a v1 manifest queued under an
/// older account generation and device, a recording held for transcription
/// consent, and another account's recording that must never be listed. The
/// page reads it through `VoiceCaptureSettingsState.history`, the function
/// the live app uses before delivery attaches.
///
/// `capture-history.txt` (with `-AtumUITestProbeDir`) gets a line per read
/// with a digest of every file in the store, so a test proves that opening
/// and reading the history wrote nothing, and a line for anything that would
/// write (a setup tap, a Delete). Nothing here signs in, records or sends.
@MainActor
private struct ScriptedCaptureHistoryShell: View {
    static let ownerID = "@scripted:atum.test"
    static let otherAccountID = "@someone-else:atum.test"
    static let generation = UUID(uuidString: "5c0ffee0-1d2e-4f3a-8b4c-5d6e7f8091a2")!
    static let earlierGeneration = UUID(uuidString: "0e1de000-0000-4000-8000-000000000001")!
    static let legacyID = UUID(uuidString: "1e9ac1e0-0000-4000-8000-0000000000a1")!
    static let heldID = UUID(uuidString: "1e9ac1e0-0000-4000-8000-0000000000b2")!
    static let otherAccountRecordingID = UUID(uuidString: "1e9ac1e0-0000-4000-8000-0000000000c3")!
    static let probe = "capture-history.txt"

    let design: LiveDesign
    private let locked: Bool
    @State private var router = Router()
    @State private var attention: CaptureController.Attention?
    private let bootWithoutTabs = ProcessInfo.processInfo.arguments.contains("-AtumScriptedCaptureBootWithoutTabs")
    @State private var showsColdHistory = false
    @State private var setupRequests: UInt64 = 0
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, locked: Bool) {
        self.design = design
        self.locked = locked
    }

    private var model: VoiceCaptureSettingsModel { Self.model }

    /// Seeded and built once per launch, so a re-created shell never seeds
    /// the store again (or undoes a Delete).
    private static let model: VoiceCaptureSettingsModel = {
        let root = ScriptedCaptureHistoryShell.seed()
        let queue = CaptureQueue(root: root)
        let account = ShareAccount(userID: ScriptedCaptureHistoryShell.ownerID,
                                   generation: ScriptedCaptureHistoryShell.generation)
        let owner = ScriptedCaptureLaunch.state == .historyLocked
            ? nil : CaptureQueue.Owner(account: account, deviceID: "SCRIPTEDPHONE")
        let raymond = VoiceCaptureSettingsState.Agent(userID: ScriptedCaptureWorld.raymond, name: "Raymond", aliases: [])
        let read: @MainActor () -> VoiceCaptureSettingsState = {
            let state = VoiceCaptureSettingsState.history(owner: owner, queue: queue, protectedDataAvailable: true,
                                                          agents: [raymond],
                                                          primaryAssistantUserID: ScriptedCaptureWorld.raymond)
            UITestProbe.append("read access=\(state.access) rows=\(state.recordings.count) held=\(state.held.count)"
                               + " store=\(ScriptedCaptureHistoryShell.digest(root))", to: ScriptedCaptureHistoryShell.probe)
            return state
        }
        return VoiceCaptureSettingsModel(state: read(), operations: .readOnly(
            refresh: read,
            deleteHeld: { id in
                UITestProbe.append("write delete \(id.uuidString.lowercased())", to: ScriptedCaptureHistoryShell.probe)
                guard let owner, let item = try queue.items(accountUserID: owner.account.userID)
                    .first(where: { $0.id == id }) else { throw CaptureQueue.Failure.accountChanged }
                try queue.deleteHeld(id: id, owner: item.owner)
            }))
    }()

    var body: some View {
        ZStack {
            if bootWithoutTabs {
                S6BootWait(design: design)
            } else {
                RootTabs(router: router, design: design, availability: PhoneTabAvailability(),
                         teamSpaceGate: .hidden,
                         onVoiceCapture: {
                             // Before delivery attaches the recorder cannot start:
                             // setup is unknown with an owner, signed out without one.
                             attention = CaptureController.Attention(reason: locked ? .signedOut : .needsSetup,
                                                                     source: .inApp)
                         }) {
                    home
                } drive: {
                    PhoneComingSoonView(design: design, tab: .drive)
                } store: {
                    Color.clear
                } teamSpace: {
                    EmptyView()
                } account: {
                    settings
                }
            }
            if let attention {
                VoiceCaptureAttentionOverlay(
                    design: design,
                    attention: attention,
                    actions: .init(
                        completeSetup: {
                            UITestProbe.append("write setup", to: Self.probe)
                            return false
                        },
                        dismiss: { self.attention = nil },
                        openRecordings: {
                            self.attention = nil
                            // The live path: `LiveAppModel.openVoiceCaptureSettings`
                            // bumps a request the root hands to the router.
                            setupRequests &+= 1
                            if bootWithoutTabs { showsColdHistory = true }
                            else { router.presentCaptureSetup(request: setupRequests) }
                        }
                    )
                )
            }
        }
        .environment(\.voiceCaptureSettings, model)
        .foregroundStyle(design.color("ink", scheme: scheme))
        .tint(design.color("ink", scheme: scheme))
        .coldCaptureHistory(isPresented: $showsColdHistory, design: design, model: model)
        .onAppear {
            router.setTeamSpaceHidden(true)
            if bootWithoutTabs {
                attention = CaptureController.Attention(reason: .needsSetup, source: .control)
            }
        }
    }

    /// Home's account face stands in as the way into the Settings index.
    private var home: some View {
        VStack {
            Button(design.text("desktop.atum.settings.title")) { router.presentAccount() }
                .accessibilityIdentifier("capture.history.home.settings")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(design.color("ground", scheme: scheme).ignoresSafeArea())
    }

    private var settings: some View {
        AccountScreen(
            design: design,
            presentation: AccountPresentation(
                matrixUserID: Self.ownerID, displayName: nil, offersHistoryRecovery: false,
                holdsRecoveryKey: false, recoveryKeySavedOnThisPhone: false, signOutInProgress: false,
                signOutFailureToken: 0, version: ""),
            actions: AccountActions(
                readNotificationState: { .off },
                requestNotifications: { .off },
                openNotificationSettings: {},
                openAppSettings: {},
                loadRecoveryKey: { .unavailable },
                markRecoveryKeySaved: {},
                restoreMessages: { _ in .failed },
                signOut: { _, _ in .failed },
                openWebPage: { _ in }),
            route: router.settingsRoute,
            routeGeneration: router.settingsRouteGeneration,
            teamSpace: .hidden)
    }

    // MARK: The store an earlier build left

    private static func seed() -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("scripted-capture-history", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        let root = folder.appendingPathComponent("CaptureQueue", isDirectory: true)
        let recordedAt = Date(timeIntervalSince1970: 1_796_000_000)
        // v1, as builds before per-recording status wrote it: `deviceID`, no
        // target, an older generation of the same account.
        write(id: legacyID, root: root, manifest: [
            "v": 1, "id": legacyID.uuidString, "userID": ownerID,
            "generation": earlierGeneration.uuidString, "deviceID": "OLDPHONE",
            "recordedAt": recordedAt.timeIntervalSinceReferenceDate, "tz": "Asia/Ho_Chi_Minh",
            "source": "action_button", "state": "queued", "attempts": 0,
            "receiptPosted": false, "recovered": false,
        ])
        write(id: heldID, root: root, manifest: [
            "v": 2, "id": heldID.uuidString, "userID": ownerID,
            "generation": generation.uuidString, "startDeviceId": "SCRIPTEDPHONE",
            "recordedAt": recordedAt.addingTimeInterval(3_600).timeIntervalSinceReferenceDate,
            "tz": "Asia/Ho_Chi_Minh", "source": "in_app", "state": "queued", "attempts": 1,
            "lastError": "transcriptionConsentRequired", "receiptPosted": false, "recovered": false,
            "targetAssistantUserID": ScriptedCaptureWorld.raymond, "targetRoomID": "!raymond:atum.test",
        ])
        write(id: otherAccountRecordingID, root: root, manifest: [
            "v": 2, "id": otherAccountRecordingID.uuidString, "userID": otherAccountID,
            "generation": generation.uuidString, "startDeviceId": "SCRIPTEDPHONE",
            "recordedAt": recordedAt.addingTimeInterval(7_200).timeIntervalSinceReferenceDate,
            "tz": "Asia/Ho_Chi_Minh", "source": "in_app", "state": "queued", "attempts": 0,
            "receiptPosted": false, "recovered": false,
        ])
        return root
    }

    private static func write(id: UUID, root: URL, manifest: [String: Any]) {
        let directory = root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("meta.json"))
        }
        try? Data("OggS scripted".utf8).write(to: directory.appendingPathComponent("capture.ogg"))
    }

    /// Every file in the store, path and bytes, as one short digest.
    private static func digest(_ root: URL) -> String {
        let base = root.deletingLastPathComponent().path
        var hasher = SHA256()
        let files = (FileManager.default.enumerator(at: root.deletingLastPathComponent(),
                                                    includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL } ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.path < $1.path }
        for file in files {
            hasher.update(data: Data(file.path.replacingOccurrences(of: base, with: "").utf8))
            hasher.update(data: (try? Data(contentsOf: file)) ?? Data())
        }
        return hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
