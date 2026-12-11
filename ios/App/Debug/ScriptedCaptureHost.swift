#if DEBUG
import AtumChat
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
    case overlayFailedKept = "overlay-failed-kept"
    case overlayFailedStart = "overlay-failed-start"
    case overlayMicBusy = "overlay-mic-busy"
    case attentionMicPrompt = "attention-mic-prompt"
    case attentionNeedsSetup = "attention-needs-setup"
    case attentionLiveActivitiesOff = "attention-la-off"
    case attentionRoomUnavailable = "attention-room-unavailable"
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
             .overlayFailedKept, .overlayFailedStart, .overlayMicBusy:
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
            allowRouting: { [unowned self] in self.state.routingConsent = true },
            createRoom: { [unowned self] in self.state.room = .ready },
            cancel: { [unowned self] id in try await self.cancel(id) },
            decide: { [unowned self] id, decision in
                self.decisions.append(decision.action.rawValue + ":" + (decision.agentUserId ?? "-"))
                self.state.confirmations.removeAll { $0.captureID == id }
            },
            setAliases: { [unowned self] userID, aliases in try self.setAliases(userID, aliases) },
            retryNow: { [unowned self] in self.state.waiting = 0 },
            allowHeldTranscription: { [unowned self] id in self.state.held.removeAll { $0.id == id } },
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
                                        destinations: world.destinations,
                                        selectedDestination: world.selectedDestination,
                                        onSelectDestination: { world.selectDestination($0) },
                                        stop: { world.stop($0) },
                                        cancel: { world.cancelOverlay($0) },
                                        onFinished: { world.overlay = nil },
                                        onRetry: { world.startScriptedRecording() },
                                        onOpenVoiceCaptureSettings: {
                                            world.overlay = nil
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
                            completeSetup: {
                                world.state.routingConsent = true
                                world.state.room = .ready
                                world.startScriptedRecording()
                                return true
                            },
                            recordNow: {
                                world.startScriptedRecording()
                            },
                            openSystemSettings: {
                                world.openSystemSettings()
                            },
                            dismiss: {
                                world.attention = nil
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
#endif
