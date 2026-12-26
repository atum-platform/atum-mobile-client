#if DEBUG
import AtumChat
import AtumNativeAPI
import AtumVoiceNote
import SwiftUI
import UIKit

/// Debug only (plan §2.10): `-AtumScripted <chat scenario>` opens the chat
/// on a `ScriptedTimelineSource` instead of signing in. The real store, core,
/// pipeline, transcript and rows run unchanged (`attach(source:)`); only the
/// timeline is synthetic. The chat is pushed on an empty root, as from Home,
/// so it has the system back button. Release builds compile none of this,
/// and the owner never passes launch arguments.
///
/// `-AtumScriptedStartAt <seconds since 1970>` holds the open until that wall
/// time, so a UI test knows the scenario's clock exactly (the simulator and
/// the test share the Mac's clock; app launch takes a few seconds).
///
/// `-AtumScriptedConnectionGlyph` shows B30's glyph, as when sync is offline
/// (no sync runs here); the live root sets it from the session's lifecycle.
struct ScriptedChatHost: View {
    private static let appStoreCapture = ProcessInfo.processInfo.arguments
        .contains(AtumLaunchArguments.scriptedAppStoreFlag)

    let script: ScriptedScript

    @State private var store: LiveConversationStore
    @State private var path: [String]
    @State private var infoPinned = false
    @State private var infoMuted = false
    /// REL-B2: `-AtumScriptedAIConsentDeclined` starts the scripted account
    /// without Allow, so an assistant chat shows the question for the composer.
    @State private var scriptedAIConsentAllowed = !ProcessInfo.processInfo.arguments
        .contains(AtumLaunchArguments.scriptedAIConsentDeclinedFlag)

    /// REL-B4/B2 finalize: whether an assistant reads the scripted room, by
    /// the live rule (`AIProviderConsentPolicy.roomReachesAssistant`). An
    /// assistant chat always; a group only with `-AtumScriptedAssistantMember`.
    private var scriptedRoomReachesAssistant: Bool {
        var context = script.context
        var members = context.agentUserIDs.union([context.ownUserID])
        if ProcessInfo.processInfo.arguments.contains(AtumLaunchArguments.scriptedAssistantMemberFlag) {
            let agent = "@scripted-assistant:atum.invalid"
            context.knownAgentUserIDs = (context.knownAgentUserIDs ?? context.agentUserIDs).union([agent])
            members.insert(agent)
        }
        return AIProviderConsentPolicy.roomReachesAssistant(context, memberUserIDs: members)
    }
    /// S3: the scripted room's notification mode (inherited All at first).
    @State private var scriptedNotifications = ScriptedRoomNotifications()
    @State private var infoLowPriority = false
    /// HC-7: the name Rename gave the scripted chat.
    @State private var scriptedTitle: String?
    @State private var scriptedIgnored = Set<String>()
    @State private var scriptedRemoved = Set<String>()
    @State private var scriptedBanned: Set<String> = [ScriptedCast.anhKhoa]
    @State private var scriptedDefinition: AgentDefinitionSnapshot
    @State private var scriptedElsewhereSent = false
    @State private var scriptedModelBox: ScriptedModelBootstrapBox
    /// Set by a scripted training-off confirmation (`-AtumScriptedTraining required`).
    @State private var scriptedTrainingConfirmed = false
    @State private var scriptedPresentation: AgentPresentationSnapshot
    @State private var scriptedRoutines: AgentRoutinesSnapshot
    @State private var scriptedOpeningPhase: AppBotRoomOpeningPhase?
    @State private var scriptedHandle: NativeHandle?
    /// Until XCTest releases the room info, only the roster seed is known.
    @State private var scriptedInfoResolved = UITestProbe.roomInfoRelease == nil
    @Environment(\.colorScheme) private var scheme
    private let design: LiveDesign

    init(script: ScriptedScript) {
        self.script = script
        let design = try! LiveDesign()
        self.design = design
        let info = ConversationRoomInfo(roomID: script.name, title: script.title, context: script.context,
                                        knownNames: script.names,
                                        catalogBotUserIDs: [ScriptedCast.moon, ScriptedCast.andy],
                                        languageCode: design.locale,
                                        roomIsEncrypted: false)
        let store = LiveConversationStore(info: info, history: .onScroll)
        store.scriptedReport = { request in
            guard case let .event(eventID) = request.target,
                  let data = try? JSONSerialization.data(withJSONObject: [
                    "roomID": request.roomID, "eventID": eventID, "reason": request.reason
                  ], options: [.sortedKeys]),
                  let line = String(data: data, encoding: .utf8) else { return false }
            UITestProbe.append(line, to: "reports.txt")
            return true
        }
        // The scripted cast stands in for the room's joined members, so the
        // composer's `@` picker has people to offer.
        if ComposerRules.offersMentions(kind: script.context.kind) {
            store.setMentionCandidates(MentionRules.candidates(
                members: script.names.map { (userID: $0.key, displayName: $0.value) },
                ownUserID: script.context.ownUserID))
        }
        _store = State(initialValue: store)
        _path = State(initialValue: [script.name])
        _scriptedDefinition = State(initialValue: Self.definition(
            name: script.title,
            soul: Self.personaLong
                ? "# \(script.title)\n\n## Who you are\n\nCalm.\n\n## What you do\n\n"
                    + String(repeating: "Plans and writes. ", count: 1_200)
                : nil))
        let initialModels = Self.models()
        let initialDestinations = Self.subscriptionDemo == nil
            ? Self.modelDestinations() : Self.subscriptionDestinations()
        let modelBox = ScriptedModelBootstrapBox(models: initialModels, destinations: initialDestinations)
        modelBox.bind(accountID: script.context.ownUserID, allowsWorkReads: Self.allowsScriptedWork)
        _scriptedModelBox = State(initialValue: modelBox)
        _scriptedPresentation = State(initialValue: Self.presentation())
        if Self.appStoreCapture {
            _scriptedRoutines = State(initialValue: Self.routines(rows: Self.appStoreRoutines(design: design)))
        } else {
            _scriptedRoutines = State(initialValue: Self.routines())
        }
        let joining = script.name == ScriptedScenario.botMoonRoomJoin.rawValue
            || script.name == ScriptedScenario.botMoonRoomJoinFails.rawValue
        _scriptedOpeningPhase = State(initialValue: joining ? .joining : nil)
    }

    /// As Home would show the chat: the scripted assistant is the default
    /// agent, Atum (the eclipse). A catalog bot's avatar is a remote image,
    /// which a scripted run does not fetch, so bots and people show their
    /// monogram here.
    static func avatar(for script: ScriptedScript) -> LiveProductAvatar? {
        script.context.kind == .assistant ? .eclipse : nil
    }

    /// `-AtumScriptedColdOpen <seconds>` holds the first rows back.
    static let coldOpenFlag = "-AtumScriptedColdOpen"
    private static func seconds(after flag: String) -> TimeInterval? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return TimeInterval(arguments[index + 1])
    }
    private static let coldOpenSeconds = seconds(after: coldOpenFlag)

    static let connectionGlyphFlag = "-AtumScriptedConnectionGlyph"
    /// Gives Atum's room face and the group's members a Matrix photo (a
    /// generated gradient served by a scripted thumbnail loader), so captures
    /// show photos where the live chat has them.
    static let photosFlag = "-AtumScriptedPhotos"
    private static let showsPhotos = ProcessInfo.processInfo.arguments.contains(photosFlag)

    static func scriptedPhotoURI(_ userID: String) -> String? {
        guard showsPhotos else { return nil }
        let local = userID.drop(while: { $0 == "@" }).prefix(while: { $0 != ":" })
        return "mxc://scripted.invalid/\(local)"
    }

    private static let photoLoader: ((String, Int) async -> Data?)? = showsPhotos
        ? { uri, pixelSide in await scriptedPhoto(uri: uri, pixelSide: pixelSide) }
        : nil

    /// A square two-colour gradient, its hue taken from the URI, as PNG.
    static func scriptedPhoto(uri: String, pixelSide: Int) async -> Data? {
        guard showsPhotos, uri.hasPrefix("mxc://scripted.invalid/") else { return nil }
        let side = CGFloat(max(pixelSide, 8))
        let hue = CGFloat(uri.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let colors = [UIColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1).cgColor,
                          UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.8,
                                  brightness: 0.55, alpha: 1).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side),
                                                     options: [])
            }
            UIColor.white.withAlphaComponent(0.85).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: side * 0.34, y: side * 0.2, width: side * 0.32, height: side * 0.32))
            context.cgContext.fillEllipse(in: CGRect(x: side * 0.18, y: side * 0.58, width: side * 0.64, height: side * 0.6))
        }
        return image.pngData()
    }
    static let showsConnectionGlyph = ProcessInfo.processInfo.arguments.contains(connectionGlyphFlag)
    /// R17 VN2 (`-AtumScriptedVoiceNote`): the real engine on a tone recorder;
    /// a sent note is logged to `voice-note.txt` and the composer clears.
    private static var voiceNotes: ChatVoiceNotes? {
        ProcessInfo.processInfo.arguments.contains(AtumLaunchArguments.scriptedVoiceNoteFlag)
        ? ChatVoiceNotes(available: { _ in true }, engine: { store in
            if let engine = store.voiceNoteEngine { return engine }
            let answer = Self.voiceNoteSendAnswer
            let engine = VoiceNoteEngine.scripted { draft, provider in
                switch answer {
                case "fail":
                    UITestProbe.append("failed", to: "voice-note.txt")
                    throw VoiceNotePlaybackError.unavailable
                case "consent" where provider == nil:
                    UITestProbe.append("consent groq", to: "voice-note.txt")
                    return .transcriptionRequired(.groq)
                default:
                    break
                }
                UITestProbe.append("sent \(draft.metadata.duration >= VoiceNoteFormat.minimumMilliseconds)"
                                   + " \(provider?.rawValue ?? "none")", to: "voice-note.txt")
                return .sent
            }
            store.voiceNoteEngine = engine
            return engine
        })
        : nil
    }
    /// `-AtumScriptedVoiceNoteSend <fail|consent>`, or nil for a plain send.
    private static let voiceNoteSendAnswer: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: AtumLaunchArguments.scriptedVoiceNoteSendFlag),
              index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }()
    /// `-AtumScriptedOtherAssistant`: the scripted assistant is not the
    /// primary, so its card offers "Delete {name}…" and has no handle yet
    /// (AS-4, AS-5). `-AtumScriptedRetireFails` makes the retire call fail.
    static let otherAssistantFlag = "-AtumScriptedOtherAssistant"
    private static let isOtherAssistant = ProcessInfo.processInfo.arguments.contains(otherAssistantFlag)
    private static let retireFails = ProcessInfo.processInfo.arguments.contains("-AtumScriptedRetireFails")
    /// Desktop PR #95 scenarios: the first persona write meets a newer
    /// definition whose "What you do" another device changed, and a persona
    /// longer than the agent's context-file budget.
    private static let personaElsewhere = ProcessInfo.processInfo.arguments
        .contains("-AtumScriptedPersonaElsewhere")
    private static let personaLong = ProcessInfo.processInfo.arguments.contains("-AtumScriptedPersonaLong")
    static let scriptedElsewhereWhat = "Writes the weekly report."
    private static let scriptedAssistantID = try! NativeID("14600000-0000-4000-8000-0000000000a2")
    private static let pinsAreFull = ProcessInfo.processInfo.arguments
        .contains(AtumLaunchArguments.scriptedPinsFullFlag)

    /// `-AtumScriptedTurnStop`: a synthetic stop route. Each request is
    /// logged (`turn-stop.txt`: event ID and request ID) so a UI test can
    /// prove a retry re-sends the same key.
    private static let scriptedTurnStop: AssistantTurnStopActions? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: AtumLaunchArguments.scriptedTurnStopFlag),
              index + 1 < arguments.count else { return nil }
        let answer = arguments[index + 1]
        var calls = 0
        return AssistantTurnStopActions { intent in
            calls += 1
            UITestProbe.append("stop \(intent.eventID) \(intent.requestID)", to: "turn-stop.txt")
            try? await Task.sleep(for: .milliseconds(400))
            switch answer {
            case "stopped": return .stopped
            case "stop_requested": return .stopRequested
            case "completed": return .completed
            case "failed-then-stopped": return calls == 1 ? .failed : .stopped
            default: return .failed
            }
        }
    }()

    private static let startAt: Date? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-AtumScriptedStartAt"), index + 1 < arguments.count,
              let seconds = TimeInterval(arguments[index + 1]) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }()

    private var scriptedConsentAction: (@MainActor () -> Void)? {
        guard !scriptedAIConsentAllowed, scriptedRoomReachesAssistant else { return nil }
        return {
            scriptedAIConsentAllowed = true
            UITestProbe.append("allowed", to: "ai-consent.txt")
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            design.color("ground", scheme: scheme)
                .ignoresSafeArea()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: String.self) { _ in
                    if let phase = scriptedOpeningPhase, let app = scriptedAppBot {
                        AppBotRoomOpeningView(
                            opening: AppBotRoomOpening(roomID: script.name, app: app, phase: phase),
                            design: design,
                            retry: { scriptedOpeningPhase = .joining }
                        )
                    } else {
                        ChatScreen(
                            store: store, design: design,
                            presentation: ChatScreenPresentation(
                                avatar: Self.avatar(for: script),
                                info: scriptedInfoResolved ? chatInfo : nil,
                                teamSpaceChat: false,
                                infoActions: ChatInfoActions(
                                setPinned: { _, value in infoPinned = value },
                                setMuted: { _, value in infoMuted = value },
                                deleteAppRoom: { _ in path = [] },
                                assistantDefinition: script.context.kind == .assistant
                                    ? AssistantDefinitionActions(
                                        read: { .value(scriptedDefinition) },
                                        save: { snapshot, definition in
                                            if Self.personaElsewhere, !scriptedElsewhereSent {
                                                // Another device's edit lands first: the
                                                // write is refused for its stale revision.
                                                scriptedElsewhereSent = true
                                                scriptedDefinition = Self.definition(
                                                    name: script.title,
                                                    soul: (snapshot.definition?.soul ?? "")
                                                        .replacingOccurrences(of: "Plans and writes.",
                                                                              with: Self.scriptedElsewhereWhat),
                                                    revision: Int(scriptedDefinition.definitionRevision + 1)
                                                )
                                                return .conflict(scriptedDefinition)
                                            }
                                            UITestProbe.append(definition.soul.replacingOccurrences(of: "\n", with: "|"),
                                                               to: "persona-save.txt")
                                            scriptedDefinition = Self.definition(
                                                name: script.title,
                                                soul: definition.soul,
                                                revision: Int(scriptedDefinition.definitionRevision + 1)
                                            )
                                            return .saved(scriptedDefinition)
                                        },
                                        rename: { snapshot, name in
                                            scriptedDefinition = Self.definition(
                                                name: name,
                                                soul: snapshot.definition?.soul,
                                                revision: Int(snapshot.definitionRevision + 1)
                                            )
                                            return .renamed(scriptedDefinition)
                                        }
                                    ) : nil,
                                assistantModels: script.context.kind == .assistant
                                    ? AssistantModelActions(
                                        matrixAccountID: script.context.ownUserID,
                                        read: {
                                            await Self.slowOfferRead()
                                            return .value(scriptedModelBox.models)
                                        },
                                        save: { snapshot, model, effort, _, work, isCurrent in
                                            guard isCurrent() else { return .failed }
                                            if let work {
                                                let current = scriptedWorkSnapshot
                                                guard work == current,
                                                      current.permitsCloudEffortWrite(at: snapshot.revision) else {
                                                    return .conflict(scriptedModelBox.models)
                                                }
                                            }
                                            let nextOffer = Self.models(model: model, effort: effort,
                                                                        revision: Self.nextCloudRevision(after: scriptedModelBox.models.revision))
                                            // The server's destination read projects the same saved Atum choice.
                                            let nextDest = Self.modelDestinations(
                                                updating: scriptedModelBox.destinations,
                                                destination: try! ManagedModelDestinationID("cloud"),
                                                model: model,
                                                revision: Int(scriptedModelBox.destinations.revision) + 1,
                                                effort: effort
                                            )
                                            scriptedModelBox.updateOffer(nextOffer)
                                            scriptedModelBox.updateDestination(nextDest)
                                            UITestProbe.append(
                                                "saved \(model) \(nextOffer.revision) \(effort.rawValue)",
                                                to: "model-choice.txt"
                                            )
                                            Self.cloudWriteClearsWork(at: nextOffer.revision, box: scriptedModelBox)
                                            return .saved(nextOffer)
                                        },
                                        faceKey: scriptedModelFaceKey
                                    ) : nil,
                                assistantModelDestinations: script.context.kind == .assistant
                                    ? AssistantModelDestinationActions(
                                        matrixAccountID: script.context.ownUserID,
                                        isCurrent: { true },
                                        read: {
                                            Self.pickerReads.contains("destination-failed")
                                                ? .failed : .value(scriptedModelBox.destinations)
                                        },
                                        readOffer: {
                                            await Self.slowOfferRead()
                                            return .value(scriptedModelBox.models)
                                        },
                                        save: { _, destination, model, effort, _ in
                                            let nextDest = Self.modelDestinations(
                                                destination: destination,
                                                model: model,
                                                revision: Int(scriptedModelBox.destinations.revision) + 1,
                                                effort: effort ?? .medium
                                            )
                                            scriptedModelBox.updateDestination(nextDest)
                                            if destination.isCloud {
                                                let nextOffer = Self.models(
                                                    model: model, effort: effort ?? .medium,
                                                    revision: Self.nextCloudRevision(after: scriptedModelBox.models.revision)
                                                )
                                                scriptedModelBox.updateOffer(nextOffer)
                                                UITestProbe.append("destination cloud \(model) \(nextDest.revision)",
                                                                   to: "model-choice.txt")
                                                Self.cloudWriteClearsWork(at: nextOffer.revision, box: scriptedModelBox)
                                            }
                                            return .saved(nextDest)
                                        },
                                        subscriptions: scriptedSubscriptions,
                                        makeWorkSelection: makeScriptedWork,
                                        faceKey: scriptedModelFaceKey,
                                        bootstrapStore: scriptedModelBox.store,
                                        agentPrincipal: scriptedModelBox.models.agentPrincipal,
                                        makeBootstrapBudget: Self.scriptedBootstrapBudget
                                    ) : nil,
                                assistantPresentation: script.context.kind == .assistant
                                    ? AssistantPresentationActions(
                                        read: { .value(scriptedPresentation) },
                                        save: { _, title, mark in
                                            scriptedPresentation = Self.presentation(
                                                title: title, mark: mark,
                                                revision: scriptedPresentation.identityRevision + 1
                                            )
                                            return .saved(scriptedPresentation)
                                        }
                                    ) : nil,
                                assistantRoutines: script.context.kind == .assistant
                                    ? AssistantRoutineActions(
                                        scope: "14600000-0000-4000-8000-0000000000a2",
                                        read: { .value(scriptedRoutines) },
                                        create: { value in
                                            let row = Self.routine(
                                                id: "22800000-0000-4000-8000-000000000005",
                                                title: value.title, instruction: value.instruction,
                                                schedule: value.schedule, timezone: value.timezone,
                                                enabled: value.enabled, notifications: value.notifications,
                                                revision: 1
                                            )
                                            scriptedRoutines = Self.routines(rows: scriptedRoutines.routines + [row])
                                            return .saved(scriptedRoutines)
                                        },
                                        update: { value in
                                            let row = Self.routine(
                                                id: value.routineId.rawValue, title: value.title,
                                                instruction: value.instruction, schedule: value.schedule,
                                                timezone: value.timezone, enabled: value.enabled,
                                                notifications: value.notifications,
                                                revision: value.expectedRevision + 1
                                            )
                                            scriptedRoutines = Self.routines(rows: scriptedRoutines.routines.map {
                                                $0.id == value.routineId ? row : $0
                                            })
                                            return .saved(scriptedRoutines)
                                        },
                                        run: { _ in .saved(scriptedRoutines) },
                                        delete: { value in
                                            scriptedRoutines = Self.routines(rows: scriptedRoutines.routines.filter {
                                                $0.id != value.routineId
                                            })
                                            return .saved(scriptedRoutines)
                                        },
                                        runs: { id in .value(Self.runs(id)) }
                                    ) : nil,
                                assistantHandles: script.context.kind == .assistant && Self.isOtherAssistant
                                    ? scriptedHandleActions : nil,
                                assistantRetire: script.context.kind == .assistant && Self.isOtherAssistant
                                    ? AssistantRetireActions(retire: {
                                        try? await Task.sleep(for: .milliseconds(300))
                                        UITestProbe.append(Self.retireFails ? "retire failed" : "retired",
                                                           to: "assistant-retire.txt")
                                        return Self.retireFails ? .failed : .retired
                                    }) : nil,
                                onAssistantRetired: { path = [] },
                                exitRoom: { _, _ in path = [] },
                                setIgnored: { userID, ignored in
                                    if ignored { scriptedIgnored.insert(userID) } else { scriptedIgnored.remove(userID) }
                                    UITestProbe.append("ignored \(userID) \(ignored)", to: "panel.txt")
                                    return true
                                },
                                // A scripted chat has no homeserver: the report is recorded for the UI probe.
                                reportPerson: { userID, _ in
                                    UITestProbe.append("report \(userID)", to: "panel.txt")
                                    return true
                                },
                                setLowPriority: { _, value in infoLowPriority = value },
                                loadDetails: { _ in scriptedDetails },
                                moderateMember: { _, userID, action in
                                    switch action {
                                    case .remove: scriptedRemoved.insert(userID)
                                    case .ban: scriptedBanned.insert(userID)
                                    case .unban: scriptedBanned.remove(userID)
                                    case .block, .unblock, .report: return false
                                    }
                                    UITestProbe.append("\(action.rawValue) \(userID)", to: "panel.txt")
                                    return true
                                },
                                assistantTurnStop: script.context.kind == .assistant
                                    ? Self.scriptedTurnStop : nil,
                                sharedCollections: ScriptedSharedCollectionsScope.opener(),
                                appPanel: ScriptedAppPanel.actions(isAppChat: script.context.kind == .appBot),
                                appManage: ScriptedAppPanel.manageActions(isAppChat: script.context.kind == .appBot),
                                agentDesk: ScriptedAgentDesk.actions(scenario: script.name),
                                // HC-7: Rename names a group for everyone (the
                                // scripted admin may), a person chat privately.
                                rename: script.context.kind == .person || script.context.kind == .group
                                    ? ChatRenameActions(
                                        request: { roomID in
                                            ChatRenameRequest(roomID: roomID, current: scriptedTitle ?? script.title,
                                                              shared: script.context.kind == .group)
                                        },
                                        save: { request, name in
                                            let title = ChatPrivateTitle.normalized(name)
                                            scriptedTitle = title.isEmpty ? nil : title
                                            UITestProbe.append("rename \(request.shared) \(title)", to: "panel.txt")
                                            return true
                                        }) : nil,
                                notifications: scriptedNotifications.actions,
                                handles: ScriptedHandles.lookup
                            ),
                                appBot: scriptedAppBot,
                                appBotCatalog: scriptedAppBotCatalog,
                                lookActions: ScriptedLook.actions(roomKind: script.context.kind),
                                // W4-AG2 captures (`-AtumScriptedAgentScreen <mode>`).
                                agentScreen: ScriptedAgentScreen.entry(scenario: script.name),
                                headerSeed: headerSeed,
                                // REL-B2 (`-AtumScriptedAIConsentDeclined`): Allow is logged to `ai-consent.txt`.
                                // REL-B4/B2 finalize: the same room rule as the live app
                                // (`-AtumScriptedAssistantMember` puts an assistant in a group).
                                aiConsentAllow: scriptedConsentAction
                            ),
                            dependencies: ChatScreenDependencies(
                                mediaAccess: ScriptedMediaAccess.access,
                                voiceNotes: Self.voiceNotes,
                                loadMatrixThumbnail: Self.photoLoader
                            )
                        )
                    }
                }
        }
        .atumDesign(design)
        .environment(\.showsConnectionGlyph, Self.showsConnectionGlyph)
        .environment(\.atumBetaFeatures, AtumDebugLaunch.scriptedBetaFeatures)
        // W4-AK2 fixtures (`-AtumScriptedAgentPlace`); none by default.
        .environment(\.assistantPlaces, ScriptedAssistantProjections.places ?? AssistantPlaces.none)
        .foregroundStyle(design.color("ink", scheme: scheme))
        .tint(design.color("ink", scheme: scheme))
        .onChange(of: UITestProbe.moonAnswerRelease != nil && store.snapshot.rows.contains {
            $0.id == UITestProbe.moonAnswerID
        }) { _, arrived in
            if arrived { UITestProbe.append("moon-answer-projected", to: "clock.txt") }
        }
        .onChange(of: ChatBlipProbe.enabled ? store.snapshot : .empty, initial: true) { old, new in
            guard ChatBlipProbe.enabled else { return }
            let ids = new.rows.map(\.id)
            let seen = new.rows.filter { if case .seen = $0.delivery { true } else { false } }.count
            ChatBlipProbe.record("snapshot generation=\(new.generation) rows=\(ids.count) "
                                 + "idsChanged=\(ids != old.rows.map(\.id)) "
                                 + "marker=\(ids.contains(DisplayIdentityTable.readMarkerID)) "
                                 + "loading=\(ids.contains(Projection.loadingEarlierRowID)) seen=\(seen)")
        }
        .onChange(of: ChatBlipProbe.enabled ? store.scrollRequest.sequence : 0) { _, sequence in
            ChatBlipProbe.record("scroll sequence=\(sequence)")
        }
        .task {
            guard let release = UITestProbe.roomInfoRelease else { return }
            while !Task.isCancelled, !FileManager.default.fileExists(atPath: release.path) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled else { return }
            scriptedInfoResolved = true
        }
        .task {
            if let startAt = Self.startAt, startAt > Date() {
                try? await Task.sleep(for: .seconds(startAt.timeIntervalSinceNow))
            }
            guard let scripted = AtumScriptedLaunch.makeChatSource() else { return }
            seedWave2State()
            if script.name == ScriptedScenario.botMoonRoomJoin.rawValue {
                try? await Task.sleep(for: .seconds(3))
                scriptedOpeningPhase = nil
            } else if script.name == ScriptedScenario.botMoonRoomJoinFails.rawValue {
                try? await Task.sleep(for: .seconds(3))
                scriptedOpeningPhase = .failed
            }
            let source: any ChatTimelineSource = UITestProbe.folder != nil || UITestProbe.lateDetails || UITestProbe.searchPageDelay > 0
                ? ScriptedSourceProbe(inner: scripted, lateDetails: UITestProbe.lateDetails)
                : scripted
            if let cold = Self.coldOpenSeconds {
                try? await Task.sleep(for: .seconds(cold))
            }
            UITestProbe.append("source-start", to: "clock.txt")
            await store.attach(source: source)
        }
    }

    /// A scripted directory: handles containing "taken" are taken, claims
    /// and renames succeed and are logged (`assistant-handle.txt`).
    private var scriptedHandleActions: AssistantHandleActions {
        AssistantHandleActions(
            assistantID: Self.scriptedAssistantID,
            current: {
                scriptedHandle.map { .assigned(handle: $0, generation: 1) } ?? AliasCurrentResponse.none
            },
            check: { handle in
                let taken = handle.rawValue.contains("taken")
                return AgentAliasCheck(handle: handle, available: !taken,
                                       code: taken ? .unavailable : nil)
            },
            claim: { request in
                scriptedHandle = request.handle
                UITestProbe.append("claim \(request.handle.rawValue)", to: "assistant-handle.txt")
                return AgentAliasAssignment(handle: request.handle, principal: Self.scriptedAssistantID,
                                            generation: 1)
            },
            rename: { request in
                scriptedHandle = request.handle
                UITestProbe.append("rename \(request.from.rawValue) \(request.handle.rawValue)",
                                   to: "assistant-handle.txt")
                return AgentAliasAssignment(handle: request.handle, principal: Self.scriptedAssistantID,
                                            generation: 2, previous: request.from)
            }
        )
    }

    private func seedWave2State() {
        if script.name == ScriptedScenario.chatMediaSend.rawValue,
           store.mediaComposer.items.isEmpty {
            store.mediaComposer.restore(ScriptedMediaAccess.stagedAttachments())
            store.draft = "Chú thích cho ảnh đầu tiên"
        } else if script.name == ScriptedScenario.chatMediaRefusal.rawValue {
            let arguments = ProcessInfo.processInfo.arguments
            let value = arguments.firstIndex(of: AtumLaunchArguments.scriptedMediaRefusalFlag).flatMap { index in
                index + 1 < arguments.count ? arguments[index + 1] : nil
            }
            let refusal: MediaAttachmentRefusal = switch value {
            case "tooLargeFile": .tooLargeFile
            case "tooLargeSome": .tooLargeSome(count: 2)
            case "unreadable": .unreadable
            default: .tooMany(limit: MediaAttachmentPolicy.maximumItems)
            }
            store.mediaComposer.showScriptedRefusal(refusal)
        }
    }

    private var scriptedAppBot: AppBotPresentation? {
        guard script.context.kind == .appBot else { return nil }
        let fallback: String? = if ProcessInfo.processInfo.arguments
            .contains(AtumLaunchArguments.scriptedMissingAccentFlag) {
            nil
        } else if script.name == ScriptedScenario.botAccentFallback.rawValue {
            "#6a4bbc"
        } else {
            "#D8612F"
        }
        return AppBotPresentation(
            appID: ScriptedCast.moonAppID,
            slug: "moon",
            botUserID: ScriptedCast.moon,
            name: "Moon",
            subtitle: "Lắng nghe và cùng bạn nhìn lại hôm nay.",
            avatarURL: URL(string: "https://example.test/moon.png")!,
            avatarSHA256: String(repeating: "0", count: 64),
            accentHex: fallback,
            verification: .official,
            purchaseRouteID: "purchase",
            setupComplete: Self.appStoreCapture,
            composerActions: ScriptedAppPanel.composerActions(locale: design.locale)
        )
    }

    private var scriptedAppBotCatalog: AppBotCatalogPresentation {
        guard let app = scriptedAppBot else { return .empty }
        return AppBotCatalogPresentation(appsByBotUserID: [app.botUserID: app],
                                         roomIDBySlug: [app.slug: script.name])
    }

    /// What Home's row knew about the chat: the same name and face sources
    /// the room info resolves to.
    private var headerSeed: ChatHeaderSeed {
        let info = chatInfo
        return ChatHeaderSeed(roomID: info.roomID, title: info.title,
                              subtitle: ChatTitleCapsule.subtitle(info), avatar: info.avatar,
                              matrixAvatarURI: info.matrixAvatarURI, avatarSHA256: info.avatarSHA256,
                              avatarCandidates: info.avatarCandidates,
                              appVerification: script.context.kind == .appBot ? .official : nil)
    }

    private var chatInfo: ChatInfoPresentation {
        let kind: ChatInfoPresentation.Kind = switch script.context.kind {
        case .assistant: .assistant
        case .appBot: .app(.official)
        case .person: .person
        case .group: .group(memberCount: scriptedMembers.count)
        }
        return ChatInfoPresentation(
            roomID: script.name, title: scriptedTitle ?? script.title,
            subtitle: script.context.kind == .assistant ? scriptedPresentation.title : nil,
            kind: kind,
            avatar: scriptedAppBot.map { .photo(url: $0.avatarURL, fallback: $0.name) }
                ?? Self.avatar(for: script),
            matrixAvatarURI: script.context.kind == .assistant ? Self.scriptedPhotoURI(ScriptedCast.atum) : nil,
            avatarSHA256: scriptedAppBot?.avatarSHA256,
            accent: scriptedAppBot?.brandAccentColor,
            isPinned: infoPinned,
            isMuted: infoMuted, roomIsEncrypted: store.roomIsEncrypted != false,
            pinLimitReached: !infoPinned && Self.pinsAreFull,
            members: scriptedMembers,
            isPrimaryAssistant: script.context.kind == .assistant && !Self.isOtherAssistant,
            botHandle: script.context.kind == .assistant && !Self.isOtherAssistant ? "atum" : nil,
            topic: script.context.kind == .group
                ? (Self.appStoreCapture ? Self.appStoreGroupTopic(locale: design.locale) : "Lên kế hoạch cuối tuần")
                : nil,
            isLowPriority: infoLowPriority,
            offersLowPriority: !infoPinned
                && (script.context.kind == .person || script.context.kind == .group)
        )
    }

    /// The panel's scripted facts (M2): a fixed start date, a shared
    /// Team Space for the person chat, and a group where I am an admin, one
    /// moderator outranks the others and one person is banned.
    private var scriptedDetails: ChatInfoDetails {
        let powers: [String: Int64] = [ScriptedCast.me: 100, ScriptedCast.huy: 50]
        var members = scriptedMembers.filter { !scriptedRemoved.contains($0.userID) }.map { member in
            ChatInfoDetails.Member(userID: member.userID, name: member.name, matrixAvatarURI: nil,
                                   power: powers[member.userID] ?? 0,
                                   membership: scriptedBanned.contains(member.userID) ? .banned : .joined)
        }
        if script.context.kind == .group {
            for userID in scriptedBanned where !members.contains(where: { $0.userID == userID }) {
                members.append(.init(userID: userID, name: script.names[userID] ?? "Anh Khoa",
                                     matrixAvatarURI: nil, power: 0, membership: .banned))
            }
        }
        return ChatInfoDetails(
            startedAt: Date(timeIntervalSince1970: 1_791_763_200), // 2026-10-12
            teamSpaces: script.context.kind == .person ? ["Example Team"] : [],
            ignoredUserIDs: scriptedIgnored,
            moderation: script.context.kind == .group
                ? ChatMemberModeration(ownPower: 100, kickLevel: 50, banLevel: 50) : nil,
            members: script.context.kind == .group ? members : []
        )
    }

    private var scriptedMembers: [ChatInfoMember] {
        if script.context.kind == .person {
            // The other person: whoever the script names who isn't me.
            guard let peer = script.names.keys.sorted().first(where: { $0 != script.context.ownUserID })
            else { return [] }
            return [ChatInfoMember(userID: peer, name: script.names[peer] ?? peer, matrixAvatarURI: nil,
                                   isAssistant: false, isCurrentUser: false),
                    ChatInfoMember(userID: ScriptedCast.me, name: "Test User", matrixAvatarURI: nil,
                                   isAssistant: false, isCurrentUser: true)]
        }
        guard script.context.kind == .group else { return [] }
        let userIDs = [ScriptedCast.me, ScriptedCast.huy] + (Self.appStoreCapture
            ? [ScriptedCast.hoa, ScriptedCast.atum] : [ScriptedCast.lan, ScriptedCast.quan])
        return userIDs.map { userID in
            ChatInfoMember(userID: userID,
                           name: userID == ScriptedCast.me
                               ? "Minh"
                               : script.names[userID] ?? userID,
                           matrixAvatarURI: Self.scriptedPhotoURI(userID),
                           isAssistant: script.context.agentUserIDs.contains(userID),
                           isCurrentUser: userID == ScriptedCast.me)
        }
    }

    private static func definition(name: String,
                                   soul: String? = nil,
                                   revision: Int = 1) -> AgentDefinitionSnapshot {
        let value: [String: Any] = [
            "assistant": [
                "id": "14600000-0000-4000-8000-0000000000a2",
                "identity_id": "14600000-0000-4000-8000-0000000000a3",
                "principal": "14600000-0000-4000-8000-0000000000a1",
                "display_name": name,
                "slug": NSNull(),
                "avatar": "",
                "avatar_url": NSNull(),
                "is_default": false,
                "lifecycle_revision": 1,
                "identity_revision": 1,
                "definition_revision": revision,
                "status": "active",
            ],
            "definition": [
                "schema_version": 1,
                "soul": soul ?? "# \(name)\n\n## Who you are\n\nCalm.\n\n## What you do\n\nPlans and writes.",
                "model_alias": "binh-minh",
                "reasoning": NSNull(),
                "skills": [],
            ],
            "definition_revision": revision,
            "identity_revision": 1,
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(AgentDefinitionSnapshot.self, from: data)
    }

    private static func models(model: String = ManagedModelLineup.defaultAlias,
                               effort: ManagedModelEffort = .medium,
                               revision: Int = 1) -> ManagedModelSnapshot {
        let digest = String(repeating: "a", count: 64)
        func offer(_ alias: String, _ name: String, _ providerModel: String) -> [String: Any] {
            [
                "alias": alias, "displayName": name,
                "providerModel": providerModel,
                "contextBudget": 120_000, "outputBudget": 16_384,
                "efforts": ["low", "medium", "high"], "defaultEffort": "medium",
                "cost": ["currency": "USD", "inputPerMtok": "1.00",
                         "outputPerMtok": "2.00", "maxTurnMicroProtons": 10_000_000],
                "eligibility": ["state": "ready"],
                "inputModalities": ["text", "image"], "supportsTools": true,
            ]
        }
        let value: [String: Any] = [
            "profile": "atum.model-choice/1.1",
            "agentPrincipal": "14600000-0000-4000-8000-0000000000a1",
            "revision": revision, "source": "saved",
            "policyVersion": "2026-10-17.1", "policyDigest": digest,
            "choice": ["v": 2, "source": "atum", "model": model, "effort": effort.rawValue],
            "models": [
                offer(ManagedModelLineup.defaultAlias, "GPT-6 Luna", "openai/gpt-6-luna"),
                offer(ManagedModelLineup.hardAlias, "GPT-6.1 Terra", "openai/gpt-6.1-terra"),
            ],
            "runtimes": [["runtime": "cloud"]],
            "grant": [
                "profile": "atum.model-grant/1", "state": "active", "alias": model,
                "model": model, "effort": effort.rawValue, "policyDigest": digest,
                "contextBudget": 120_000, "outputBudget": 16_384,
                "maxTurnMicroProtons": 10_000_000,
            ],
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(ManagedModelSnapshot.self, from: data)
    }

    /// The wire spelling of a destination source; the API keeps its own spelling private.
    private static func scriptedSource(_ source: ManagedModelDestinationSource) -> String {
        switch source {
        case .atum: "atum"
        case .chatGPTPlan: "chatgpt_plan"
        case .opencodeGo: "opencode_go"
        case let .ownKey(provider): "own_key:" + provider
        }
    }

    private static func modelDestinations(
        updating current: ManagedModelDestinationSnapshot? = nil,
        destination changed: ManagedModelDestinationID? = nil,
        model changedModel: String? = nil,
        revision: Int = 3,
        effort: ManagedModelEffort = .medium
    ) -> ManagedModelDestinationSnapshot {
        var choices: [[String: Any]] = current?.choices.map { choice in
            ["destination": choice.destination.rawValue, "source": Self.scriptedSource(choice.source),
             "model": choice.model, "effort": choice.effort]
        } ?? [
            ["destination": "cloud", "source": "atum",
             "model": ManagedModelLineup.defaultAlias, "effort": "medium"],
            ["destination": "mac:mini-b", "source": "atum",
             "model": ManagedModelLineup.hardAlias, "effort": "medium"],
            ["destination": "mac:book-a", "source": "own_key:openrouter",
             "model": "openai/gpt-6.1-sol", "effort": "high"],
        ]
        if let changed, let changedModel {
            if let index = choices.firstIndex(where: { ($0["destination"] as? String) == changed.rawValue }) {
                choices[index]["source"] = "atum"
                choices[index]["model"] = changedModel
                choices[index]["effort"] = effort.rawValue
            } else {
                choices.append(["destination": changed.rawValue, "source": "atum",
                                "model": changedModel, "effort": effort.rawValue])
            }
        }
        let value: [String: Any] = [
            "profile": "atum.model-choice/1.3",
            "agentPrincipal": "14600000-0000-4000-8000-0000000000a1",
            "revision": revision,
            "policyDigest": String(repeating: "a", count: 64),
            "recommended": ["source": "atum", "model": ManagedModelLineup.defaultAlias,
                            "effort": "medium"],
            "choices": choices,
            "dailyCap": ["dailyProtons": 200_000, "timeZone": "Asia/Ho_Chi_Minh",
                         "warningPercent": 80, "counts": "atum_billed_only"],
            "spend": ["day": "2026-10-20", "usedProtons": 42_000,
                      "state": "normal", "notice": "none"],
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: data)
    }

    /// `-AtumScriptedSubscriptions ready|not-ready`: the cloud answers with a
    /// saved ChatGPT plan model; `ready` has an owner Mac relaying the plan and
    /// OpenCode Go connected, `not-ready` has no relay up. Synthetic data, for
    /// the subscription picker's captures and UI tests.
    static let subscriptionsFlag = "-AtumScriptedSubscriptions"
    private static let subscriptionDemo: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: subscriptionsFlag), index + 1 < arguments.count
        else { return nil }
        return arguments[index + 1]
    }()

    /// An isolated room namespace can be reused across two test launches.
    private var scriptedModelFaceKey: ModelPickerPreferencesStore.AgentScope? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-AtumScriptedModelMemory"), index + 1 < args.count else { return nil }
        return .init(accountID: script.context.ownUserID, roomID: script.name + "/" + args[index + 1],
                     principal: scriptedModelBox.models.agentPrincipal.rawValue)
    }

    /// The scripted subscription actions, only with `-AtumScriptedSubscriptions`.
    private var scriptedSubscriptions: AssistantSubscriptionActions? {
        guard let demo = Self.subscriptionDemo else { return nil }
        let account = Self.subscriptionAccount(demo)
        return AssistantSubscriptionActions(
            read: PhoneSubscriptionAccountReads(
                chatGPT: {
                    if Self.pickerReads.contains("chatgpt-failed") { throw ScriptedReadFailure() }
                    return account.chatGPT
                },
                openCodeGo: { account.openCodeGo },
                accountConnections: { account.accountConnections }
            ),
            save: { (_: ManagedModelDestinationSnapshot, source: ManagedModelDestinationSource, model: String,
                     effort: ManagedModelEffort, _: NativeID,
                     _: ChatGPTTrainingConsent?, isSelectionCurrent: @escaping NativeDispatchGate)
                -> AssistantModelDestinationSaveResult in
                guard isSelectionCurrent() else { return .cancelled }
                let next = Self.subscriptionDestinations(
                    source: source == .opencodeGo ? "opencode_go" : "chatgpt_plan",
                    model: model, effort: effort.rawValue,
                    revision: Int(scriptedModelBox.destinations.revision) + 1)
                scriptedModelBox.updateDestination(next)
                return .saved(next)
            },
            training: ChatGPTTrainingActions(
                read: {
                    ChatGPTTrainingStatus(current: !Self.trainingRequired || scriptedTrainingConfirmed,
                                          connectionID: Self.trainingConnection,
                                          confirmedAt: Self.trainingConfirmedAt, revision: 1)
                },
                confirm: { connectionID, isSelectionCurrent in
                    guard isSelectionCurrent() else { return .unavailable }
                    guard connectionID == Self.trainingConnection else { return .stale }
                    scriptedTrainingConfirmed = true
                    return .confirmed(ChatGPTTrainingStatus(current: true, connectionID: connectionID,
                                                            confirmedAt: Self.trainingConfirmedAt, revision: 1))
                }),
                makeConnectionsPoll: nil)
    }

    /// `-AtumScriptedWork claude:claude-opus-5-5` (W4-Y2): the assistant's
    /// saved Work selection, read and written through synthetic owner calls;
    /// `none` starts with no Work choice. The flag also supplies synthetic
    /// assistant eligibility independently of the account connections.
    static let workFlag = "-AtumScriptedWork"
    fileprivate static let workDemo: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: workFlag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }()
    @MainActor private static var scriptedWork: WorkModelSelectionSnapshot = {
        let parts = (ScriptedChatHost.workDemo ?? "none").split(separator: ":", maxSplits: 1).map(String.init)
        let selection: Any = parts.count == 2
            ? ["provider": "atum-work", "plan": parts[0], "model": parts[1]] as [String: Any] : NSNull()
        return ScriptedChatHost.workSnapshot(revision: parts.count == 2 ? 4 : 0, selection: selection)
    }()

    @MainActor private var scriptedWorkSnapshot: WorkModelSelectionSnapshot {
        Self.workDemo == nil ? .init(revision: scriptedModelBox.models.revision, selection: nil) : Self.scriptedWork
    }

    private static var allowsScriptedWork: Bool {
        !(workDemo == nil && scriptedConnectionsDemo == "work")
    }

    private static var scriptedBootstrapBudget: (@MainActor () -> PhoneModelPickerRead)? {
        guard pickerReads.contains("slow-offer") else { return nil }
        return { PhoneModelPickerRead(sourceLimit: .seconds(25), overallLimit: .seconds(30)) }
    }

    @MainActor private var makeScriptedWork: (@MainActor () -> PhoneModelPickerWorkSelection?)? {
        // The work account fixture without a Work picker still exercises W4-X2.
        guard Self.allowsScriptedWork else { return nil }
        return {
            PhoneModelPickerWorkSelection(agentPrincipal: scriptedModelBox.models.agentPrincipal, calls: scriptedWorkCalls,
                                          isCurrent: { true })
        }
    }

    @MainActor private static func nextCloudRevision(after revision: Int64) -> Int {
        Int(max(revision, workDemo == nil ? 0 : scriptedWork.revision) + 1)
    }

    /// The platform's 0536 trigger runs when an Atum choice updates the managed row.
    @MainActor private static func cloudWriteClearsWork(at revision: Int64, box: ScriptedModelBootstrapBox? = nil) {
        guard workDemo != nil else { return }
        let hadSelection = scriptedWork.selection != nil
        scriptedWork = workSnapshot(revision: Int(revision), selection: NSNull())
        if let box { box.store.recordWorkSelection(scriptedWork, for: box.models.agentPrincipal) }
        if hadSelection { UITestProbe.append("work cleared \(revision)", to: "model-choice.txt") }
    }

    @MainActor private final class ScriptedModelBootstrapBox {
        var models: ManagedModelSnapshot
        var destinations: ManagedModelDestinationSnapshot
        let store = LiveModelBootstrapStore(retryPolicy: .disabled)

        init(models: ManagedModelSnapshot, destinations: ManagedModelDestinationSnapshot) {
            self.models = models
            self.destinations = destinations
        }

        func updateOffer(_ value: ManagedModelSnapshot) {
            models = value
            store.recordOffer(value, for: value.agentPrincipal)
        }

        func updateDestination(_ value: ManagedModelDestinationSnapshot) {
            destinations = value
            store.recordDestination(value, for: models.agentPrincipal)
        }

        func bind(accountID: String, allowsWorkReads: Bool) {
            let transport = ModelBootstrapTransport(
                fetchBootstrap: { [weak self] principals, includeAccount, _, _, isCurrent in
                    async let offerDelay: Void = ScriptedChatHost.slowOfferRead()
                    async let workDelay: Void = ScriptedChatHost.slowWorkRead()
                    _ = await (offerDelay, workDelay)
                    guard isCurrent(), let self else { throw ScriptedReadFailure() }
                    let account: PhoneSubscriptionAccount?
                    let planMachines: [AccountPlan: [WorkPlanMachine]]
                    let planMachineStates: [AccountPlan: PhoneModelPickerReadState]
                    if includeAccount {
                        if let demo = ScriptedChatHost.subscriptionDemo {
                            let base = ScriptedChatHost.subscriptionAccount(demo)
                            let chatGPTFailed = ScriptedChatHost.pickerReads.contains("chatgpt-failed")
                            account = PhoneSubscriptionAccount(
                                chatGPT: chatGPTFailed ? nil : base.chatGPT,
                                openCodeGo: base.openCodeGo,
                                accountConnections: base.accountConnections,
                                chatGPTState: chatGPTFailed ? .failed : nil
                            )
                        } else {
                            account = PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil, accountConnections: nil)
                        }
                        var machines: [AccountPlan: [WorkPlanMachine]] = [:]
                        var states: [AccountPlan: PhoneModelPickerReadState] = [:]
                        for plan in AccountPlan.allCases {
                            machines[plan] = ScriptedChatHost.scriptedWorkMachines(plan)
                            states[plan] = .ready
                        }
                        planMachines = machines
                        planMachineStates = states
                    } else {
                        account = nil
                        planMachines = [:]
                        planMachineStates = [:]
                    }
                    let revision = max(self.models.revision, self.destinations.revision)
                    let records: [AgentModelBootstrapRecord] = principals.map { principal in
                        let destination: PhoneModelPickerReadResult<ManagedModelDestinationSnapshot> =
                            ScriptedChatHost.pickerReads.contains("destination-failed")
                                ? .failed : .value(self.destinations)
                        let workSelection: WorkModelSelectionSnapshot = ScriptedChatHost.workDemo == nil
                            ? .init(revision: self.models.revision, selection: nil)
                            : ScriptedChatHost.scriptedWork
                        let workEligible = ScriptedChatHost.workDemo != nil
                            && !ScriptedChatHost.pickerReads.contains("work-failed")
                        let eligibility: WorkPlanEligibilitySnapshot? = workEligible
                            ? ScriptedChatHost.scriptedWorkEligibility : nil
                        let eligibilityState: PhoneModelPickerReadState = workEligible ? .ready : .failed
                        var recordMachines: [AccountPlan: [WorkPlanMachine]] = [:]
                        var recordStates: [AccountPlan: PhoneModelPickerReadState] = [:]
                        if let eligibility {
                            for row in eligibility.plans where row.status == .selectable {
                                guard let plan = AccountPlan(rawValue: row.plan) else { continue }
                                recordMachines[plan] = ScriptedChatHost.scriptedWorkMachines(plan)
                                recordStates[plan] = .ready
                            }
                        }
                        return AgentModelBootstrapRecord(
                            agentPrincipal: principal,
                            offer: .value(self.models),
                            destination: destination,
                            workSelection: workSelection,
                            workSelectionState: .ready,
                            planEligibility: eligibility,
                            planEligibilityState: eligibilityState,
                            planMachines: recordMachines,
                            planMachineStates: recordStates,
                            revision: revision
                        )
                    }
                    return .batch(ModelBootstrapBatchResponse(
                        agents: records,
                        account: account,
                        planMachines: planMachines,
                        planMachineStates: planMachineStates,
                        snapshotRevision: revision
                    ))
                },
                writeWorkSelection: { [weak self] _, selection, revision, isCurrent in
                    guard isCurrent(), ScriptedChatHost.workDemo != nil else { throw ScriptedReadFailure() }
                    guard revision == ScriptedChatHost.scriptedWork.revision else { return .conflict }
                    var saved: [String: Any] = ["provider": "atum-work", "plan": selection.plan.rawValue,
                                                "model": selection.model]
                    if let effort = selection.effort { saved["effort"] = effort.rawValue }
                    ScriptedChatHost.scriptedWork = ScriptedChatHost.workSnapshot(revision: Int(revision) + 1,
                                                                                  selection: saved)
                    UITestProbe.append("work \(selection.plan.rawValue) \(selection.model) \(ScriptedChatHost.scriptedWork.revision)"
                                       + (selection.effort.map { " effort \($0.rawValue)" } ?? ""),
                                       to: "model-choice.txt")
                    if let self {
                        self.store.recordWorkSelection(ScriptedChatHost.scriptedWork, for: self.models.agentPrincipal)
                    }
                    return .saved(ScriptedChatHost.scriptedWork)
                }
            )
            store.bind(accountID: accountID, transport: transport, allowsWorkReads: { allowsWorkReads }, isCurrent: { true })
        }
    }

    /// `-AtumScriptedPickerReads work-efforts` (picker parity, 2026-12-12):
    /// the Work read advertises low, medium and high, as the platform's
    /// `efforts` does, so a staged Work model's Reasoning can be checked.
    private static func workSnapshot(revision: Int, selection: Any) -> WorkModelSelectionSnapshot {
        var value: [String: Any] = ["revision": revision, "selection": selection]
        if pickerReads.contains("work-efforts") { value["efforts"] = ["low", "medium", "high"] }
        return try! NativeAPI.decode(WorkModelSelectionSnapshot.self,
                                     from: JSONSerialization.data(withJSONObject: value))
    }

    @MainActor private var scriptedWorkCalls: WorkSelectionCalls {
        WorkSelectionCalls(
            read: { _, isCurrent in
                await Self.slowWorkRead()
                guard isCurrent() else { throw ScriptedReadFailure() }
                return scriptedWorkSnapshot
            },
            readEligibility: { _, isCurrent in
                guard isCurrent(), Self.workDemo != nil, !Self.pickerReads.contains("work-failed") else {
                    throw ScriptedReadFailure()
                }
                return Self.scriptedWorkEligibility
            },
            write: { _, selection, revision, isCurrent in
                guard isCurrent(), Self.workDemo != nil else { throw ScriptedReadFailure() }
                guard revision == ScriptedChatHost.scriptedWork.revision else { return .conflict }
                var saved: [String: Any] = ["provider": "atum-work", "plan": selection.plan.rawValue,
                                            "model": selection.model]
                if let effort = selection.effort { saved["effort"] = effort.rawValue }
                ScriptedChatHost.scriptedWork = ScriptedChatHost.workSnapshot(revision: Int(revision) + 1,
                                                                              selection: saved)
                UITestProbe.append("work \(selection.plan.rawValue) \(selection.model) \(ScriptedChatHost.scriptedWork.revision)"
                                   + (selection.effort.map { " effort \($0.rawValue)" } ?? ""),
                                   to: "model-choice.txt")
                return .saved(ScriptedChatHost.scriptedWork)
            },
            readMachines: { plan, isCurrent in
                guard isCurrent() else { throw ScriptedReadFailure() }
                return Self.scriptedWorkMachines(plan)
            })
    }

    /// `-AtumScriptedPickerReads macs-mixed` (W4-UI-A plan cues): the Claude
    /// plan's Macs, synthetic. The MacBook Air is on and lists Sonnet; the
    /// Mac mini is off and alone lists Opus, so Opus waits with "Your Macs
    /// are off". Without the flag no Mac is known and every row is choosable.
    private static func scriptedWorkMachines(_ plan: AccountPlan) -> [WorkPlanMachine] {
        guard pickerReads.contains("macs-mixed"), plan == .claude else { return [] }
        return [
            WorkPlanMachine(id: try! NativeID("33333333-3333-4333-8333-33333333abcd"), plan: .claude,
                            name: "MacBook Air", online: true, models: ["claude-sonnet-5-5"]),
            WorkPlanMachine(id: try! NativeID("44444444-4444-4444-8444-44444444abcd"), plan: .claude,
                            name: "Mac mini", online: false, models: ["claude-opus-5-5"]),
        ]
    }

    private static let scriptedClaudeModels = [
        ["id": "claude-sonnet-5-5", "displayName": "Claude Sonnet 5.5"],
        ["id": "claude-opus-5-5", "displayName": "Claude Opus 5.5"],
    ]
    private static let scriptedCodexModels = [
        ["id": "gpt-6.1", "displayName": "GPT-6.1"],
        ["id": "gpt-6.1-900k", "displayName": "GPT-6.1 900K"],
        ["id": "gpt-6.1-mini", "displayName": "GPT-6.1 mini"],
        ["id": "gpt-6-sol", "displayName": "GPT-6 Sol"],
        ["id": "gpt-5.6-codex", "displayName": "GPT-5.6 Codex"],
    ]
    private static let scriptedWorkEligibility: WorkPlanEligibilitySnapshot = {
        let codex = subscriptionDemo == "overlap"
        let plan: [String: Any] = ["plan": codex ? "codex" : "claude", "status": "selectable",
                                   "models": codex ? scriptedCodexModels : scriptedClaudeModels]
        let value = ["plans": [plan]]
        return try! NativeAPI.decode(WorkPlanEligibilitySnapshot.self,
                                     from: JSONSerialization.data(withJSONObject: value))
    }()

    /// `-AtumScriptedPickerReads chatgpt-failed,destination-failed` (W4-X2):
    /// the picker's ChatGPT relay read throws, and/or its destination readback
    /// fails, so the settled status lines and Try again show. `work-failed`
    /// (relay-honest r3): the Work plan read throws; `claude-one-model`: the
    /// registry reports Claude Sonnet only, so a saved Sonnet takes the plan's
    /// one model. Synthetic.
    static let pickerReadsFlag = "-AtumScriptedPickerReads"
    private static let pickerReads: Set<String> = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: pickerReadsFlag), index + 1 < arguments.count else { return [] }
        return Set(arguments[index + 1].split(separator: ",").map(String.init))
    }()
    private struct ScriptedReadFailure: Error {}

    /// `-AtumScriptedPickerReads slow-offer` (W4-AF): the 1.1 offer answers
    /// after 20 s, so the chip's and the card's loading state can be seen and
    /// captured. Nothing may name a model meanwhile.
    private static func slowOfferRead() async {
        guard pickerReads.contains("slow-offer") else { return }
        try? await Task.sleep(for: .seconds(20))
    }

    /// `-AtumScriptedPickerReads slow-work` (R16 L7, desktop #190's Work
    /// startup hold): the Work selection read answers after 3 s (inside the
    /// picker read's 4 s source limit), so the
    /// chip's pulsing hold can be seen and captured before it names the plan.
    private static func slowWorkRead() async {
        guard pickerReads.contains("slow-work") else { return }
        try? await Task.sleep(for: .seconds(3))
    }

    /// `-AtumScriptedTraining required`: the account has no current
    /// training-off confirmation, so a ChatGPT pick asks first (synthetic).
    /// Without it the scripted confirmation is already current.
    static let trainingFlag = "-AtumScriptedTraining"
    private static let trainingRequired: Bool = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: trainingFlag), index + 1 < arguments.count else { return false }
        return arguments[index + 1] == "required"
    }()
    private static let trainingConnection = "14600000-0000-4000-8000-0000000000c1"
    private static let trainingConfirmedAt = Date(timeIntervalSince1970: 1_795_000_000)

    private static func subscriptionDestinations(source: String = "chatgpt_plan", model: String = "gpt-6.1",
                                                 effort: String = "medium",
                                                 revision: Int = 3) -> ManagedModelDestinationSnapshot {
        let value: [String: Any] = [
            "profile": "atum.model-choice/1.5",
            "agentPrincipal": "14600000-0000-4000-8000-0000000000a1",
            "revision": revision,
            "policyDigest": String(repeating: "a", count: 64),
            "recommended": ["source": "atum", "model": ManagedModelLineup.defaultAlias, "effort": "medium"],
            "choices": [["destination": "cloud", "source": source, "model": model, "effort": effort]],
            "dailyCap": ["dailyProtons": 200_000, "timeZone": "Asia/Ho_Chi_Minh",
                         "warningPercent": 80, "counts": "atum_billed_only"],
            "spend": ["day": "2026-10-20", "usedProtons": 42_000, "state": "normal", "notice": "none"],
        ]
        return try! NativeAPI.decode(ManagedModelDestinationSnapshot.self,
                                     from: JSONSerialization.data(withJSONObject: value))
    }

    private static func subscriptionAccount(_ demo: String) -> PhoneSubscriptionAccount {
        func model(_ id: String, _ name: String, _ efforts: [String]) -> [String: Any] {
            ["id": id, "displayName": name, "efforts": efforts, "defaultEffort": "medium",
             "contextBudget": 200_000, "outputBudget": 32_000]
        }
        let efforts = ["low", "medium", "high"]
        // `overlap` also exposes these models through Work eligibility.
        let relayModels = demo == "many" || demo == "overlap"
            ? [model("gpt-6.1", "GPT-6.1", efforts), model("gpt-6.1-900k", "GPT-6.1 900K", efforts),
               model("gpt-6.1-mini", "GPT-6.1 mini", efforts), model("gpt-6-luna", "GPT-6 Luna", efforts),
               model("gpt-6-sol", "GPT-6 Sol", efforts), model("gpt-5.6-codex", "GPT-5.6 Codex", efforts)]
            : [model("gpt-6.1", "GPT-6.1", efforts), model("gpt-6.1-mini", "GPT-6.1 mini", efforts)]
        let goModels = demo == "many"
            ? [model("glm-5.2", "GLM 5.2", ["medium", "high"]), model("kimi-k3", "Kimi K3", ["medium", "high"]),
               model("qwen-3.8", "Qwen 3.8", ["medium", "high"]), model("deepseek-v4", "DeepSeek V4", ["medium", "high"])]
            : [model("glm-5.2", "GLM 5.2", ["medium", "high"])]
        let relay: [String: Any] = ["ready", "many", "overlap"].contains(demo)
            ? ["profile": "atum.chatgpt-relay/1", "revision": 2, "state": "enabled",
               "deviceServiceId": "14600000-0000-4000-8000-0000000000d1", "selectedAt": 1_760_000_000,
               "models": relayModels]
            : ["profile": "atum.chatgpt-relay/1", "revision": 3, "state": "disabled", "models": []]
        let connections: [String: Any] = [
            "profile": "atum.provider-connections/1", "revision": 1,
            "connections": [["provider": "opencode_go", "state": "connected", "revision": 1,
                             "models": goModels,
                             "modelPolicy": "subscription", "connectedAt": 1_760_000_000, "keyVersion": 1]],
        ]
        return PhoneSubscriptionAccount(
            chatGPT: try! NativeAPI.decode(ChatGPTRelayStatus.self,
                                           from: JSONSerialization.data(withJSONObject: relay)),
            openCodeGo: try! NativeAPI.decode(ProviderConnectionsStatus.self,
                                              from: JSONSerialization.data(withJSONObject: connections)),
            accountConnections: scriptedAccountConnections)
    }

    /// `-AtumScriptedConnections plans`: the account registry the picker's
    /// Connect entries read (W4-E6), decoded from its wire shape: ChatGPT on a
    /// Mac, Claude and Antigravity connected nowhere. Without the flag the
    /// picker has no registry and offers no Connect entry. `work` (W4-X2) also
    /// has Claude connected on that Mac, so the picker draws its Work models
    /// read-only, each with desktop's `planReadReason` (relay-honest r2: no
    /// hand-off line). Synthetic data.
    static let connectionsFlag = "-AtumScriptedConnections"
    private static let scriptedConnectionsDemo: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: connectionsFlag), index + 1 < arguments.count,
              ["plans", "work"].contains(arguments[index + 1]) else { return nil }
        return arguments[index + 1]
    }()
    private static let scriptedAccountConnections: AccountConnections? = {
        guard let demo = scriptedConnectionsDemo else { return nil }
        let reach: [String: Any] = ["chat": "relay", "work": "native", "agents": "all"]
        let none: [String: Any] = ["chat": "none", "work": "none", "agents": "all"]
        func plan(_ id: String, connected: Bool) -> [String: Any] {
            ["id": id, "kind": "plan", "provider": id, "custody": "device",
             "status": connected ? "connected" : "not_connected",
             "devices": connected ? [["deviceServiceId": "14600000-0000-4000-8000-0000000000d1",
                                      "displayName": "MacBook Pro", "status": "connected",
                                      "observedAt": 1_760_000_000_000]] : [],
             "models": !connected ? []
                 : id == "claude" ? (pickerReads.contains("claude-one-model")
                     ? Array(scriptedClaudeModels.prefix(1)) : scriptedClaudeModels)
                 : [["id": "gpt-6.1", "displayName": "GPT-6.1"]],
             "reach": connected ? reach : none]
        }
        let value: [String: Any] = ["profile": "atum.account-connections/1",
                                    "connections": [plan("codex", connected: true),
                                                    plan("claude", connected: demo == "work"),
                                                    plan("antigravity", connected: false)]]
        return try! NativeAPI.decode(AccountConnections.self, from: JSONSerialization.data(withJSONObject: value))
    }()

    private static func presentation(title: String? = nil,
                                     mark: AgentMark = AgentMark(shape: .spark, color: .violet),
                                     revision: Int64 = 1) -> AgentPresentationSnapshot {
        let value: [String: Any] = [
            "profile": "atum.agent-presentation/1",
            "assistant_id": "14600000-0000-4000-8000-0000000000a2",
            "assistant_principal": "14600000-0000-4000-8000-0000000000a1",
            "title": title ?? NSNull(),
            "mark": ["shape": mark.shape.rawValue, "color": mark.color.rawValue],
            "default_mark": ["shape": "circle", "color": "blue"],
            "avatar_url": NSNull(),
            "identity_revision": revision,
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(AgentPresentationSnapshot.self, from: data)
    }

    private static func routine(
        id: String = "22800000-0000-4000-8000-000000000003",
        title: String = "Morning brief",
        instruction: String = "Summarize my priorities.",
        schedule: AgentRoutineSchedule = .daily(hour: 8, minute: 30),
        timezone: String = "Asia/Ho_Chi_Minh",
        enabled: Bool = true,
        notifications: Bool = true,
        revision: Int64 = 1,
        nextRunAt: Date? = nil
    ) -> AgentRoutine {
        let scheduleObject = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(schedule))
        let value: [String: Any] = [
            "id": id, "title": title, "instruction": instruction,
            "schedule": scheduleObject, "timezone": timezone, "enabled": enabled,
            "notifications": notifications, "revision": revision,
            "nextRunAt": enabled ? Int64((nextRunAt ?? Date().addingTimeInterval(3_600)).timeIntervalSince1970 * 1_000) : NSNull(),
            "lastRun": NSNull(),
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(AgentRoutine.self, from: data)
    }

    private static func nextScheduledRun(
        for schedule: AgentRoutineSchedule,
        timezone: String,
        now: Date = Date()
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezone) ?? .current
        switch schedule {
        case let .daily(hour, minute):
            let matching = DateComponents(hour: hour, minute: minute, second: 0)
            return calendar.nextDate(after: now, matching: matching, matchingPolicy: .nextTime)
                ?? now.addingTimeInterval(3_600)
        case let .weekly(hour, minute, weekdays):
            // AgentRoutineSchedule weekdays run 1 (Monday) ... 7 (Sunday);
            // Gregorian Calendar.weekday runs 1 (Sunday), 2 (Monday) ... 7 (Saturday).
            let candidates = weekdays.compactMap { day -> Date? in
                let gregorianWeekday = (day % 7) + 1
                let matching = DateComponents(hour: hour, minute: minute, second: 0, weekday: gregorianWeekday)
                return calendar.nextDate(after: now, matching: matching, matchingPolicy: .nextTime)
            }
            return candidates.min() ?? now.addingTimeInterval(86_400)
        default:
            return now.addingTimeInterval(3_600)
        }
    }

    private static func appStoreGroupTopic(locale: String) -> String {
        switch locale {
        case "vi": "Lên kế hoạch cuối tuần"
        case "ja": "週末の予定づくり"
        case "zh", "zh-Hans": "周末计划"
        case "zh-Hant": "週末計畫"
        default: "Weekend planning"
        }
    }

    @MainActor
    private static func appStoreRoutines(design: LiveDesign) -> [AgentRoutine] {
        let locale = design.locale
        let zone = TimeZone.current.identifier
        let weeklyTitle: String
        let weeklyInstruction: String
        let eveningTitle: String
        let eveningInstruction: String
        switch locale {
        case "vi":
            weeklyTitle = "Tổng kết tuần"
            weeklyInstruction = "Tổng hợp những việc đã xong và ưu tiên cho tuần mới."
            eveningTitle = "Tổng kết cuối ngày"
            eveningInstruction = "Ghi lại các việc còn dang dở trước khi nghỉ."
        case "ja":
            weeklyTitle = "週次の振り返り"
            weeklyInstruction = "先週の成果と今週の優先事項をまとめてください。"
            eveningTitle = "夕方のふり返り"
            eveningInstruction = "今日の残りのタスクを整理してください。"
        case "zh", "zh-Hans":
            weeklyTitle = "每周复盘"
            weeklyInstruction = "总结上周进展并列出本周重点。"
            eveningTitle = "晚间小结"
            eveningInstruction = "整理今天未完成的事项。"
        case "zh-Hant":
            weeklyTitle = "每週回顧"
            weeklyInstruction = "總結上週進度並整理本週重點。"
            eveningTitle = "晚間小結"
            eveningInstruction = "整理今天尚未完成的事項。"
        default:
            weeklyTitle = "Weekly review"
            weeklyInstruction = "Review last week's progress and top priorities."
            eveningTitle = "Evening wrap-up"
            eveningInstruction = "List open follow-ups before wrapping up the day."
        }
        let morningSchedule: AgentRoutineSchedule = .daily(hour: 8, minute: 30)
        let weeklySchedule: AgentRoutineSchedule = .weekly(hour: 9, minute: 0, weekdays: [1])
        return [
            routine(
                id: "22800000-0000-4000-8000-000000000003",
                title: design.text(AssistantRoutinePolishCopy.Key.routineSuggestBrief.exportKey),
                instruction: design.text(AssistantRoutinePolishCopy.Key.routineSuggestBriefInstruction.exportKey),
                schedule: morningSchedule,
                timezone: zone,
                enabled: true,
                nextRunAt: nextScheduledRun(for: morningSchedule, timezone: zone)
            ),
            routine(
                id: "22800000-0000-4000-8000-000000000005",
                title: weeklyTitle,
                instruction: weeklyInstruction,
                schedule: weeklySchedule,
                timezone: zone,
                enabled: true,
                nextRunAt: nextScheduledRun(for: weeklySchedule, timezone: zone)
            ),
            routine(
                id: "22800000-0000-4000-8000-000000000006",
                title: eveningTitle,
                instruction: eveningInstruction,
                schedule: .daily(hour: 18, minute: 30),
                timezone: zone,
                enabled: false
            ),
        ]
    }

    private static func routines(rows: [AgentRoutine] = [routine()]) -> AgentRoutinesSnapshot {
        let values = rows.map { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(EncodableRoutine($0))) }
        let value: [String: Any] = [
            "profile": "atum.agent-routines/1",
            "assistantId": "14600000-0000-4000-8000-0000000000a2",
            "assistantPrincipal": "14600000-0000-4000-8000-0000000000a1",
            "serverTime": Int64(Date().timeIntervalSince1970 * 1_000),
            "legacyState": "clear",
            "routines": values,
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(AgentRoutinesSnapshot.self, from: data)
    }

    private static func runs(_ routineID: NativeID) -> AgentRoutineRunsSnapshot {
        let value: [String: Any] = [
            "profile": "atum.agent-routine-runs/1", "routineId": routineID.rawValue,
            "runs": [[
                "occurrenceId": "22800000-0000-4000-8000-000000000004",
                "scheduledAt": Int64(Date().addingTimeInterval(-3_600).timeIntervalSince1970 * 1_000),
                "state": "completed", "outcome": "answered",
            ]],
        ]
        let data = try! JSONSerialization.data(withJSONObject: value)
        return try! NativeAPI.decode(AgentRoutineRunsSnapshot.self, from: data)
    }
}

private struct EncodableRoutine: Encodable {
    let value: AgentRoutine
    init(_ value: AgentRoutine) { self.value = value }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(value.id, forKey: .id); try c.encode(value.title, forKey: .title)
        try c.encode(value.instruction, forKey: .instruction); try c.encode(value.schedule, forKey: .schedule)
        try c.encode(value.timezone, forKey: .timezone); try c.encode(value.enabled, forKey: .enabled)
        try c.encode(value.notifications, forKey: .notifications); try c.encode(value.revision, forKey: .revision)
        try c.encodeIfPresent(value.nextRunAt, forKey: .nextRunAt)
        if value.nextRunAt == nil { try c.encodeNil(forKey: .nextRunAt) }
        try c.encodeNil(forKey: .lastRun)
    }
    enum Keys: String, CodingKey { case id, title, instruction, schedule, timezone, enabled, notifications, revision, nextRunAt, lastRun }
}

/// S3: one scripted room's Matrix notification mode. A choice lands after a
/// short write and reaches every observer, as a synced change does.
@MainActor
final class ScriptedRoomNotifications {
    private var snapshot = ChatNotificationSettings(effectiveMode: .all, isInherited: true,
                                                    hasEncryptedMentionCaveat: false)
    private var observers: [UUID: AsyncStream<ChatNotificationSettings>.Continuation] = [:]

    var actions: ChatNotificationActions {
        ChatNotificationActions(session: .init(
            id: ObjectIdentifier(self),
            observe: { [weak self] _, onChange in
                guard let self else { return }
                let (changes, continuation) = AsyncStream.makeStream(
                    of: ChatNotificationSettings.self, bufferingPolicy: .bufferingNewest(1))
                let id = UUID()
                observers[id] = continuation
                continuation.yield(snapshot)
                defer { observers[id] = nil }
                // The stream ends when the sheet's task is cancelled.
                for await change in changes { onChange(change) }
            },
            set: { [weak self] _, choice in
                try await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                snapshot = switch choice {
                case .restoreDefault:
                    ChatNotificationSettings(effectiveMode: .all, isInherited: true, hasEncryptedMentionCaveat: false)
                case let .set(mode):
                    ChatNotificationSettings(effectiveMode: mode, isInherited: false, hasEncryptedMentionCaveat: false)
                }
                UITestProbe.append("notifications \(ChatNotificationMenuOption(choice).rawValue)", to: "panel.txt")
                for observer in observers.values { observer.yield(snapshot) }
            },
            legacyLevel: { _ in nil }
        ))
    }
}

/// Debug only: what the app did that the screen cannot show, for the UI
/// tests (receipts, how each hold of the row being read landed). Written
/// only with `-AtumUITestProbeDir <folder on the Mac>`, which a UI test
/// passes (the simulator shares the Mac's file system); one line per event,
/// wall-clock seconds first.
enum UITestProbe {
    static let folder: URL? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-AtumUITestProbeDir"), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }()

    /// R16 lane C releases the room info after XCTest measures the seed or reading row.
    static let roomInfoRelease: URL? = {
        guard ProcessInfo.processInfo.arguments.contains("-AtumScriptedHoldRoomInfo") else { return nil }
        return folder?.appendingPathComponent("release-room-info")
    }()

    /// B13 releases Moon's answer after XCTest observes the message menu.
    static let moonAnswerRelease: URL? = {
        guard ProcessInfo.processInfo.arguments.contains("-AtumScriptedHoldMoonAnswer") else { return nil }
        return folder?.appendingPathComponent("release-moon-answer")
    }()
    static let moonAnswerID = "\(ScriptedScenario.botMoonNotice.rawValue).answer"

    /// U4b releases the chat.send receipt after XCTest observes the unread message.
    static let sendReceiptRelease: URL? = {
        guard ProcessInfo.processInfo.arguments.contains("-AtumScriptedHoldSendReceipt") else { return nil }
        return folder?.appendingPathComponent("release-send-receipt")
    }()

    /// `-AtumScriptedLateDetails`: the quotes of each older page arrive
    /// late, as the SDK delivers them (`ScriptedSourceProbe`).
    static let lateDetails = ProcessInfo.processInfo.arguments.contains("-AtumScriptedLateDetails")

    /// Hostile search fixture: the call returns before the page is projected.
    static let searchPageDelay: TimeInterval = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-AtumScriptedSearchPageDelay"), i + 1 < args.count else { return 0 }
        return max(0, TimeInterval(args[i + 1]) ?? 0)
    }()

    static func append(_ line: String, to name: String) {
        guard let folder else { return }
        let data = Data((String(format: "%.3f ", Date().timeIntervalSince1970) + line + "\n").utf8)
        let file = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }
}

/// Debug only: the scripted source as the UI tests need it.
/// - Every receipt the store sends goes to `receipts.txt` (scripted rooms
///   have no server, so nothing on screen shows it; B13).
/// - With `-AtumScriptedLateDetails`, the quotes in each older page arrive
///   the way the SDK delivers a page's reply details: pending first, ready
///   0.8 s later in `set` diffs, with a reaction landing on the page's
///   newest message at the same moment. Those rows sit above the row being
///   read and change height (B4, B5, G-scroll check 4).
actor ScriptedSourceProbe: ChatTimelineSource {
    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    private let continuation: AsyncStream<ChatTimelineOutput>.Continuation
    private let inner: any ChatTimelineSource
    private let lateDetails: Bool
    /// The items as the store has them, for the indices of later `set`s.
    private var buffer = TimelineBuffer()
    /// The reply details the store holds per item (a `set` without an entry
    /// would clear them).
    private var details: [String: ChatReplyDetails] = [:]
    private var relay: Task<Void, Never>?

    init(inner: any ChatTimelineSource, lateDetails: Bool) {
        self.inner = inner
        self.lateDetails = lateDetails
        (outputs, continuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
    }

    func start() async {
        if relay == nil {
            relay = Task {
                defer { continuation.finish() }
                for await output in inner.outputs {
                    if let release = Self.releaseFile(for: output) {
                        while !FileManager.default.fileExists(atPath: release.path) {
                            do { try await Task.sleep(for: .milliseconds(100)) }
                            catch { return }
                        }
                    }
                    // Reproduce a slow mapper/projector independently of the
                    // page call's return. Preserve output order, including idle.
                    if case let .batch(batch) = output,
                       batch.diffs.contains(where: Self.addsAtFront), UITestProbe.searchPageDelay > 0 {
                        try? await Task.sleep(for: .seconds(UITestProbe.searchPageDelay))
                    }
                    guard !Task.isCancelled else { return }
                    forward(output)
                }
            }
        }
        await inner.start()
    }

    private static func releaseFile(for output: ChatTimelineOutput) -> URL? {
        guard case let .batch(batch) = output else { return nil }
        if let release = UITestProbe.moonAnswerRelease,
           batch.diffs.contains(where: { $0.carriedItems.contains { $0.id == UITestProbe.moonAnswerID } }) {
            return release
        }
        if let release = UITestProbe.sendReceiptRelease,
           batch.diffs.contains(where: { diff in
               diff.carriedItems.contains {
                   $0.id.hasPrefix("\(ScriptedScenario.chatSend.rawValue).send-")
                       && $0.receiptUserIDs.contains(ScriptedCast.atum)
               }
           }) {
            if !FileManager.default.fileExists(atPath: release.path) {
                UITestProbe.append("send-receipt-held", to: "clock.txt")
            }
            return release
        }
        return nil
    }

    func stop() async {
        relay?.cancel()
        continuation.finish()
        await inner.stop()
    }

    func send(text: String, replyTo eventID: String?) async throws { try await inner.send(text: text, replyTo: eventID) }
    /// The mention payload a send carries, written for the UI tests to read
    /// (`m.mentions.user_ids` and whether the pill HTML rode along).
    func send(text: String, replyTo eventID: String?, mentions: OutgoingMentions) async throws {
        UITestProbe.append("send mentions=\(mentions.userIDs.joined(separator: ",")) html=\(mentions.formattedHTML != nil)",
                           to: "chat-actions.txt")
        try await inner.send(text: text, replyTo: eventID, mentions: mentions)
    }
    func send(attachment: OutgoingChatAttachment, caption: String?, replyTo eventID: String?) async throws {
        try await inner.send(attachment: attachment, caption: caption, replyTo: eventID)
    }
    func edit(_ item: ChatEventRef, text: String) async throws { try await inner.edit(item, text: text) }
    func redact(_ item: ChatEventRef) async throws { try await inner.redact(item) }
    func toggleReaction(_ item: ChatEventRef, key: String) async throws { try await inner.toggleReaction(item, key: key) }
    func isSendQueueEnabled() async -> Bool { await inner.isSendQueueEnabled() }
    func enableSendQueue() async { await inner.enableSendQueue() }
    func retrySend(_ item: ChatEventRef) async throws { try await inner.retrySend(item) }
    func abortSend(_ item: ChatEventRef) async throws { try await inner.abortSend(item) }
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { try await inner.paginateBackwards(numEvents: numEvents) }
    func markOutputBoundary(_ id: UUID) async -> Bool { await inner.markOutputBoundary(id) }
    func fetchReplyDetails(eventID: String) async { await inner.fetchReplyDetails(eventID: eventID) }

    func sendReceipt(_ receipt: ChatReceipt) async throws {
        switch receipt {
        case .readPublic: UITestProbe.append("receipt readPublic", to: "receipts.txt")
        case .readPrivate: UITestProbe.append("receipt readPrivate", to: "receipts.txt")
        case .readMain: UITestProbe.append("receipt readMain", to: "receipts.txt")
        case .fullyRead: UITestProbe.append("receipt fullyRead", to: "receipts.txt")
        }
        try await inner.sendReceipt(receipt)
    }

    private func forward(_ output: ChatTimelineOutput) {
        guard lateDetails, case var .batch(batch) = output, batch.diffs.contains(where: Self.addsAtFront) else {
            return emit(output)
        }
        var late: [String: ChatReplyDetails] = [:]
        for (id, detail) in batch.replyDetails {
            guard case .ready = detail.state else { continue }
            late[id] = detail
            batch.replyDetails[id] = ChatReplyDetails(eventID: detail.eventID, state: .pending)
        }
        emit(.batch(batch))
        // The page's newest message: the one just above the row being read.
        let added = Set(batch.diffs.flatMap(\.carriedItems).filter { $0.kind.isEventContent }.map(\.id))
        let newest = buffer.items.last { added.contains($0.id) }?.id
        guard !late.isEmpty || newest != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            resolve(late, reactingTo: newest)
        }
    }

    /// The SDK's later `set`s: the same items, their quotes now ready, the
    /// newest one with a 👍 from the room's agent.
    private func resolve(_ late: [String: ChatReplyDetails], reactingTo newest: String?) {
        var diffs: [ChatDiff] = []
        var replyDetails: [String: ChatReplyDetails] = [:]
        for (index, item) in buffer.items.enumerated() where late[item.id] != nil || item.id == newest {
            var item = item
            if item.id == newest {
                item.reactions.append(ChatReaction(key: "👍", senderIDs: [ScriptedCast.atum]))
            }
            if let detail = late[item.id] ?? details[item.id] { replyDetails[item.id] = detail }
            diffs.append(.set(index: index, item: item))
        }
        guard !diffs.isEmpty else { return }
        emit(.batch(ChatTimelineBatch(diffs: diffs, replyDetails: replyDetails)))
    }

    private func emit(_ output: ChatTimelineOutput) {
        if case let .batch(batch) = output {
            _ = try? buffer.apply(batch.diffs)
            for item in batch.diffs.flatMap(\.carriedItems) { details[item.id] = batch.replyDetails[item.id] }
        }
        continuation.yield(output)
    }

    private static func addsAtFront(_ diff: ChatDiff) -> Bool {
        switch diff {
        case .pushFront: true
        case let .insert(index, _): index == 0
        default: false
        }
    }
}
#endif
