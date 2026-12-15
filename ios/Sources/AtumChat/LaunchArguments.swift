#if DEBUG
/// Debug-only launch arguments (plan §2.10). The owner never passes any:
/// tapping the icon starts the normal app.
public struct AtumLaunchArguments: Equatable, Sendable {
    /// Turns off UIKit and SwiftUI animations so UI-test frame checks are
    /// stable.
    public static let noAnimationsFlag = "-AtumUITestNoAnimations"
    /// `-AtumScripted <scenario>` picks a synthetic timeline.
    public static let scriptedFlag = "-AtumScripted"
    /// Selects localized, settled fixture content for App Store captures.
    public static let scriptedAppStoreFlag = "-AtumScriptedAppStore"
    public static let scriptedPinsFullFlag = "-AtumScriptedPinsFull"
    public static let scriptedMediaRefusalFlag = "-AtumScriptedMediaRefusal"
    public static let scriptedMissingAccentFlag = "-AtumScriptedMissingAccent"
    public static let scriptedSlowFileDownloadFlag = "-AtumScriptedSlowFileDownload"
    /// R17 VN2: gives a scripted chat a voice-note engine whose recorder writes
    /// a tone (no microphone). Sent notes are logged to `voice-note.txt`.
    public static let scriptedVoiceNoteFlag = "-AtumScriptedVoiceNote"
    /// `-AtumScriptedVoiceNoteSend <fail|consent>`: the scripted send fails
    /// ("Could not send"), or asks to transcribe with Groq until OK confirms.
    public static let scriptedVoiceNoteSendFlag = "-AtumScriptedVoiceNoteSend"
    /// `-AtumScriptedTurnStop <answer>` gives a scripted assistant chat a
    /// stop route that answers `stopped`, `stop_requested`, `completed` or
    /// `failed`; `failed-then-stopped` fails once, then stops. Without it a
    /// scripted chat, like a live one without the route, offers no Stop.
    public static let scriptedTurnStopFlag = "-AtumScriptedTurnStop"
    /// `-AtumScriptedAppPanel <pages|empty|failed|connect>` gives a scripted
    /// app chat's side panel its declared pages (AS-11) from a synthetic Moon
    /// catalog entry and manifest, run through the real page policy. A page's
    /// launch is recorded for the UI probe and answers "could not open"; no
    /// network. Without it a scripted app chat's panel shows no pages.
    public static let scriptedAppPanelFlag = "-AtumScriptedAppPanel"
    /// `-AtumScriptedAppManage <linked|unknown|cantCheck|botapi|heldGate|reconnect|unreachable>`
    /// gives the scripted app chat's panel its standard Account and Settings
    /// sections (account-settings plan slices 1 and 5) over scripted reads and
    /// answers, run through the real `AppManageSession`. Reads, sends and a
    /// started onboarding are logged to `app-manage.txt`; no network. Without
    /// it they are absent.
    public static let scriptedAppManageFlag = "-AtumScriptedAppManage"
    /// `-AtumScriptedAppAbout <declared|none>` gives the scripted app's catalog
    /// entry About fields (slice 2): a description, a developer and four
    /// public links, one of which the phone's link policy holds; or none at
    /// all. Needs `-AtumScriptedAppManage`. Without it the entry declares none.
    public static let scriptedAppAboutFlag = "-AtumScriptedAppAbout"
    /// `-AtumScriptedLook <moon|fails|atum>` gives a scripted chat a look pack
    /// (W4-AH2): Moon's identity ground and bubbles with an Atum gallery
    /// background in its picker, refused saves, or the Atum background in a
    /// chat without identity bubbles. Saves are logged to `look.txt`; no network.
    public static let scriptedLookFlag = "-AtumScriptedLook"
    /// REL-B2: the scripted account has not allowed third-party AI
    /// processing, so a scripted assistant chat shows the question in the
    /// composer's place. Allow is logged to `ai-consent.txt`.
    public static let scriptedAIConsentDeclinedFlag = "-AtumScriptedAIConsentDeclined"
    /// REL-B4/B2 finalize: a scripted group or person chat has one of the
    /// account's assistants as a member, so the consent gate applies there too.
    public static let scriptedAssistantMemberFlag = "-AtumScriptedAssistantMember"

    public var disablesAnimations: Bool
    public var scriptedScenario: ScriptedScenario?

    public init(_ arguments: [String]) {
        disablesAnimations = arguments.contains(Self.noAnimationsFlag)
        if let flag = arguments.firstIndex(of: Self.scriptedFlag), flag + 1 < arguments.count {
            scriptedScenario = ScriptedScenario(rawValue: arguments[flag + 1])
        } else {
            scriptedScenario = nil
        }
    }

    /// The arguments a UI test passes for a scenario.
    public static func arguments(scenario: ScriptedScenario?, disablesAnimations: Bool = true) -> [String] {
        var values: [String] = []
        if disablesAnimations { values.append(noAnimationsFlag) }
        if let scenario { values += [scriptedFlag, scenario.rawValue] }
        return values
    }
}

/// The synthetic scenarios of plan §2.10. The data lives in
/// `Sources/AtumChat/Scripted`; only the names are frozen here. `chat.actions`
/// and `chat.kinds` joined in the S1 day-1 contract amendment.
public enum ScriptedScenario: String, CaseIterable, Sendable {
    case chatLong = "chat.long"
    case chatOpenBlip = "chat.open-blip"
    case chatLongAnswer = "chat.long-answer"
    case chatReplyAtBottom = "chat.reply-at-bottom"
    case chatReplyScrolledUp = "chat.reply-scrolled-up"
    case chatOwnOtherDevice = "chat.own-other-device"
    case chatSend = "chat.send"
    case chatSendFails = "chat.send-fails"
    case chatPaginate = "chat.paginate"
    case chatKeyboard = "chat.keyboard"
    case chatEmpty = "chat.empty"
    case chatPeople = "chat.people"
    case homeRoster = "home.roster"
    case homeInvite = "home.invite"
    case homePinsFull = "home.pins-full"
    case botMoonNoRoom = "bot.moon-no-room"
    case botMoonNotice = "bot.moon-notice"
    case botMoonNotices = "bot.moon-notices"
    case botMoonNoticeEdited = "bot.moon-notice-edited"
    case botMoonNoticeSpoofed = "bot.moon-notice-spoofed"
    case botContinueOnMac = "bot.continue-on-mac"
    case botMoonChat = "bot.moon-chat"
    case botMoonEmpty = "bot.moon-empty"
    case botMoonRoomJoin = "bot.moon-room-join"
    case botMoonRoomJoinFails = "bot.moon-room-join-fails"
    case botAccentFallback = "bot.accent-fallback"
    case chatMedia = "chat.media"
    case chatMediaFiles = "chat.media-files"
    case chatMediaSend = "chat.media-send"
    case chatMediaUpload = "chat.media-upload"
    case chatMediaRefusal = "chat.media-refusal"
    case chatMediaAnswers = "chat.media-answers"
    /// R17 VN2: a received and a sent voice note in a people chat.
    case chatVoiceNotes = "chat.voice-notes"
    /// S1: the long-press menu, reply and quote, reactions.
    case chatActions = "chat.actions"
    /// S1: every B19 kind, image boxes and file rows.
    case chatKinds = "chat.kinds"
    /// Review C1: my assistant keeps working on what I send and never
    /// answers, for the composer's working state and Stop.
    case chatTurnStop = "chat.turn-stop"
    /// HC-6: an assistant chat whose one "Đà Lạt" is three older pages back,
    /// for the in-chat search walking history.
    case chatSearch = "chat.search"
    /// Desktop timeline parity (2026-11-11): Atum's Seen face under my
    /// message, then Atum typing (the atom alone), then a live working line
    /// with its checklist that stays until the turn ends.
    case chatTimelineParity = "chat.timeline-parity"
    case chatTimelineReading = "chat.timeline-reading"
    /// Bubble width, tight hug and the long-message fold (2026-11-11): my
    /// assistant's chat with short and long answers, the long one folded.
    case chatBubbles = "chat.bubbles"
    /// The same in a group with faces.
    case chatBubblesGroup = "chat.bubbles-group"
    /// The fold reader rules (owner, 2026-11-12): a long answer streams in
    /// while Atum types and folds once it is final.
    case chatBubblesLive = "chat.bubbles-live"
    /// W4-E3: my assistant's chat for the agent's desk: a file it sent, then
    /// a live working line with its checklist (the panel opens on the desk).
    case chatAgentDesk = "chat.agent-desk"
    /// Polish P7: the bubble corner on photos (with and without a caption),
    /// file cards and deleted messages, theirs and mine.
    case chatCorners = "chat.corners"
    /// Polish P7 r3: the bubble corner on text: wrapped Vietnamese,
    /// right-to-left and CJK text, my edited, failed and sending messages.
    case chatCornersText = "chat.corners-text"
}

#endif
