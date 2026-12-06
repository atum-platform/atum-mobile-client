#if DEBUG
import Foundation

/// What `-AtumScripted <scenario>` opens: a chat, a chat list, or both; or,
/// for `voice-capture`, the app's scripted Voice capture host.
public struct ScriptedSelection: Sendable {
    public var name: String
    /// The chat to open at launch, for chat scenarios.
    public var chat: ScriptedScript?
    /// The chat list, for roster scenarios.
    public var roster: ScriptedRoster?
    /// Wave 5a C3: Settings › Voice capture and the recording overlay on
    /// scripted capture state (`ScriptedCaptureHost` in the app).
    public var voiceCapture: Bool

    public init(name: String, chat: ScriptedScript?, roster: ScriptedRoster?, voiceCapture: Bool = false) {
        self.name = name
        self.chat = chat
        self.roster = roster
        self.voiceCapture = voiceCapture
    }
}

/// The scenario registry (plan §2.10). Names come from the frozen
/// `ScriptedScenario` enum, which gained S1's two names in the day-1
/// contract amendment (§5.3).
public enum ScriptedScenarios {
    /// S1: the long-press menu, reply and quote, reactions.
    public static let chatActions = ScriptedScenario.chatActions.rawValue
    /// S1: every B19 kind, image boxes and file rows.
    public static let chatKinds = ScriptedScenario.chatKinds.rawValue
    /// Wave 5a C3: the Voice capture settings page and overlay. It has no
    /// chat or roster, so it is not a frozen `ScriptedScenario` name and is
    /// not in `allNames`; the app's host reads its own sub-state flags.
    public static let voiceCapture = "voice-capture"

    /// Every scenario name the app accepts.
    public static var allNames: [String] {
        ScriptedScenario.allCases.map(\.rawValue)
    }

    /// The name after `-AtumScripted`, whether or not the enum knows it
    /// (`AtumLaunchArguments` drops names it does not know).
    public static func name(in arguments: [String]) -> String? {
        guard let flag = arguments.firstIndex(of: AtumLaunchArguments.scriptedFlag),
              flag + 1 < arguments.count else { return nil }
        return arguments[flag + 1]
    }

    /// The launch arguments a UI test passes for any scenario name.
    public static func arguments(name: String, disablesAnimations: Bool = true) -> [String] {
        (disablesAnimations ? [AtumLaunchArguments.noAnimationsFlag] : []) + [AtumLaunchArguments.scriptedFlag, name]
    }

    /// The scenario the launch arguments pick, built for this launch.
    public static func selection(arguments: [String], environment: ScriptedEnvironment = ScriptedEnvironment())
        -> ScriptedSelection? {
        guard let name = name(in: arguments) else { return nil }
        if let flag = arguments.firstIndex(of: AtumLaunchArguments.scriptedAppStoreFlag),
           arguments.indices.contains(flag + 1),
           let language = ScriptedAppStore.Language(rawValue: arguments[flag + 1]),
           let capture = ScriptedAppStore.selection(named: name, language: language, environment: environment) {
            return capture
        }
        return selection(named: name, environment: environment)
    }

    /// One scenario by name; nil for an unknown name.
    public static func selection(named name: String, environment env: ScriptedEnvironment = ScriptedEnvironment())
        -> ScriptedSelection? {
        func chat(_ script: ScriptedScript) -> ScriptedSelection {
            ScriptedSelection(name: name, chat: script, roster: nil)
        }
        if name == voiceCapture {
            return ScriptedSelection(name: name, chat: nil, roster: nil, voiceCapture: true)
        }
        guard let scenario = ScriptedScenario(rawValue: name) else { return nil }
        switch scenario {
        case .chatLong: return chat(ScriptedChats.chatLong(env))
        case .chatOpenBlip: return chat(ScriptedChats.chatOpenBlip(env))
        case .chatLongAnswer: return chat(ScriptedChats.chatLongAnswer(env))
        case .chatReplyAtBottom: return chat(ScriptedChats.chatReplyAtBottom(env))
        case .chatReplyScrolledUp: return chat(ScriptedChats.chatReplyScrolledUp(env))
        case .chatOwnOtherDevice: return chat(ScriptedChats.chatOwnOtherDevice(env))
        case .chatSend: return chat(ScriptedChats.chatSend(env))
        case .chatSendFails: return chat(ScriptedChats.chatSendFails(env))
        case .chatPaginate: return chat(ScriptedChats.chatPaginate(env))
        case .chatKeyboard: return chat(ScriptedChats.chatKeyboard(env))
        case .chatEmpty: return chat(ScriptedChats.chatEmpty(env))
        case .chatPeople: return chat(ScriptedChats.chatPeople(env))
        case .homeRoster:
            return ScriptedSelection(name: name, chat: nil, roster: ScriptedRosters.homeRoster(env))
        case .homeInvite:
            return ScriptedSelection(name: name, chat: nil, roster: ScriptedRosters.homeInvite(env))
        case .homePinsFull:
            return ScriptedSelection(name: name, chat: nil, roster: ScriptedRosters.homePinsFull(env))
        case .botMoonNoRoom:
            return ScriptedSelection(name: name, chat: nil, roster: ScriptedRosters.botMoonNoRoom(env))
        case .botMoonNotice:
            return ScriptedSelection(name: name, chat: ScriptedChats.botMoonNotice(env),
                                     roster: ScriptedRosters.botMoonNotice(env))
        case .botMoonNotices: return chat(ScriptedChats.botMoonNotices(env))
        case .botMoonNoticeEdited: return chat(ScriptedChats.botMoonNoticeEdited(env))
        case .botMoonNoticeSpoofed: return chat(ScriptedChats.botMoonNoticeSpoofed(env))
        case .botContinueOnMac: return chat(ScriptedChats.botContinueOnMac(env))
        case .botMoonChat: return chat(ScriptedChats.botMoonChat(env))
        case .botMoonEmpty: return chat(ScriptedChats.botMoonEmpty(env))
        case .botMoonRoomJoin: return chat(ScriptedChats.botMoonRoomJoin(env))
        case .botMoonRoomJoinFails: return chat(ScriptedChats.botMoonRoomJoinFails(env))
        case .botAccentFallback: return chat(ScriptedChats.botAccentFallback(env))
        case .chatMedia: return chat(ScriptedChats.chatMedia(env))
        case .chatMediaFiles: return chat(ScriptedChats.chatMediaFiles(env))
        case .chatMediaSend: return chat(ScriptedChats.chatMediaSend(env))
        case .chatMediaUpload: return chat(ScriptedChats.chatMediaUpload(env))
        case .chatMediaRefusal: return chat(ScriptedChats.chatMediaRefusal(env))
        case .chatMediaAnswers: return chat(ScriptedChats.chatMediaAnswers(env))
        case .chatVoiceNotes: return chat(ScriptedChats.chatVoiceNotes(env))
        case .chatActions: return chat(ScriptedChats.chatActions(env))
        case .chatKinds: return chat(ScriptedChats.chatKinds(env))
        case .chatTurnStop: return chat(ScriptedChats.chatTurnStop(env))
        case .chatSearch: return chat(ScriptedChats.chatSearch(env))
        case .chatTimelineParity: return chat(ScriptedChats.chatTimelineParity(env))
        case .chatTimelineReading: return chat(ScriptedChats.chatTimelineParity(env, reading: true))
        case .chatBubbles: return chat(ScriptedChats.chatBubbles(env))
        case .chatBubblesGroup: return chat(ScriptedChats.chatBubblesGroup(env))
        case .chatBubblesLive: return chat(ScriptedChats.chatBubblesLive(env))
        case .chatAgentDesk: return chat(ScriptedChats.chatAgentDesk(env))
        case .chatCorners: return chat(ScriptedChats.chatCorners(env))
        case .chatCornersText: return chat(ScriptedChats.chatCornersText(env))
        }
    }

    /// The rows a scenario shows after `seconds` with nobody touching it:
    /// for SwiftUI previews and spike seeds. Runs the player through the
    /// real reducer and projection.
    public static func rows(_ script: ScriptedScript, after seconds: TimeInterval = 0,
                            environment env: ScriptedEnvironment = ScriptedEnvironment(),
                            options: ProjectionOptions = .s1a) -> [ChatRow] {
        var player = ScriptedTimelinePlayer(script: script, reference: env.reference, calendar: env.calendar)
        var buffer = TimelineBuffer()
        var typing: [String] = []
        var outputs = player.open()
        outputs += player.advance(to: seconds)
        for output in outputs {
            switch output {
            case let .diffs(diffs): _ = try? buffer.apply(diffs)
            case let .typing(userIDs): typing = userIDs
            case .pagination: break
            }
        }
        let names = TypingNames.displayNames(typing, ownUserID: script.context.ownUserID, kind: script.context.kind,
                                             roomTitle: script.title, name: script.name(for:))
        let presentation = TypingNames.presentation(kind: script.context.kind, names: names)
        return Projection.rows(buffer.items, context: script.context, typingNames: presentation.rowNames,
                               options: options)
    }
}
#endif
