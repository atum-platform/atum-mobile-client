import Foundation

// AtumChat is the pure chat core of the iPhone revamp (plan §2.2). It imports
// no Matrix SDK, SwiftUI or UIKit, so `swift test` proves every rule that
// decides what the person sees. The app layer (`ios/App/Chat/SDK`) maps SDK
// values onto these types; nothing here names an SDK type.

/// One entry of a room's timeline, as plain values (plan §2.3 rule 6).
///
/// The timeline buffer holds one `ChatItem` per SDK `TimelineItem`, at the
/// same index. The projection adds two synthetic kinds (`typing`,
/// `loadingEarlier`) that never enter the buffer.
/// Media facts the pure chat core can carry without importing an SDK. The
/// handles are opaque to AtumChat; the app layer owns their mapping back to
/// Matrix media sources. Byte size is only an upload-limit input and is never
/// presentation copy.
public struct ChatMedia: Equatable, Hashable, Sendable {
    public var sourceHandle: String
    public var thumbnailSourceHandle: String?
    public var mimetype: String?
    public var filename: String?
    public var isAnimated: Bool
    public var byteSize: UInt64?
    /// Native message type survives missing or misleading MIME/filename data.
    public var nativeKind: MediaKind?
    public var isVoice: Bool
    public var voiceDurationMilliseconds: Int?
    public var voiceWaveform: [UInt16]

    public func presentationKind(fallbackFilename: String? = nil) -> MediaKind {
        nativeKind ?? MediaKind(mimetype: mimetype, filename: filename ?? fallbackFilename)
    }

    public init(sourceHandle: String, thumbnailSourceHandle: String? = nil,
                mimetype: String? = nil, filename: String? = nil,
                isAnimated: Bool = false, byteSize: UInt64? = nil,
                nativeKind: MediaKind? = nil, isVoice: Bool = false,
                voiceDurationMilliseconds: Int? = nil, voiceWaveform: [UInt16] = []) {
        self.sourceHandle = sourceHandle
        self.thumbnailSourceHandle = thumbnailSourceHandle
        self.mimetype = mimetype
        self.filename = filename
        self.isAnimated = isAnimated
        self.byteSize = byteSize
        self.nativeKind = nativeKind
        self.isVoice = isVoice
        self.voiceDurationMilliseconds = voiceDurationMilliseconds
        self.voiceWaveform = voiceWaveform
    }
}

/// Keep absent media and agent metadata to one pointer each in the unbounded timeline.
/// Copies can share a populated payload: setting a field always creates a new value.
private final class TimelinePayload<Value: Hashable & Sendable>: Hashable, Sendable {
    let value: Value

    init(_ value: Value) { self.value = value }

    static func == (lhs: TimelinePayload, rhs: TimelinePayload) -> Bool {
        if lhs === rhs { return true }
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) { value.hash(into: &hasher) }
}

public struct ChatItem: Identifiable, Equatable, Hashable, Sendable {
    /// Stable display identity (§2.3 rule 2), chosen in one place,
    /// `DisplayIdentityTable`, and never the SDK's raw
    /// `TimelineItem.uniqueId()`, which is generated per timeline instance
    /// (the phone rebuilds its timeline on every token renewal):
    /// - a remote event: its event ID;
    /// - a local echo: `local.<transaction ID>`; once its send state names
    ///   the event ID, that event ID is aliased to this key, so the remote
    ///   copy keeps the row's ID, and the aliases are handed to the next
    ///   timeline;
    /// - a virtual item, by what it is (`virtual.` prefix): a day divider by
    ///   its calendar day, the read marker and the start header by fixed IDs;
    /// - a held send (no timeline attached): `atum.held.<n>`; the synthetic
    ///   typing and loading rows: `atum.` IDs (`Projection`).
    /// Scripted items keep the fixed IDs their scenario gives them.
    /// (Contract amendment, S1 day 1.)
    public var id: String
    public var kind: Kind
    /// Matrix user ID of the sender. Empty for virtual and synthetic rows.
    public var sender: String
    /// The sender's display name when the SDK has a ready profile.
    public var senderName: String?
    /// Sent by this Matrix account, from any device. Styles only: follow and
    /// pill rules never read it (the Mac and the phone are the same user).
    public var isOwn: Bool
    /// Sent from this device (`origin == .local`, a local send state or a
    /// transaction ID). The only flag FollowPolicy reads for "my send".
    public var isLocalEcho: Bool
    public var timestamp: Date
    public var delivery: ChatDelivery
    /// Event ID once the server has it, else the local transaction ID.
    public var eventOrTransactionId: ChatEventRef?
    /// The message text as typed, for text, notice and emote kinds; the
    /// fallback body where a placeholder has one; empty otherwise.
    ///
    /// Rule 6 lists `body (parsed)`. The contract keeps the raw text here
    /// (Copy copies it; my plain-text sends show it literally) and puts the
    /// parsed form in the app layer, because it is a rendering type AtumChat
    /// cannot name: the store's projector Task parses markdown off the main
    /// actor once per `(id, body)` into a cache it publishes together with
    /// the snapshot (rule 3), and row views look the parsed body up by
    /// `(id, body)`. No view parses in `body` (§2.6).
    public var body: String
    /// Image/file download inputs. Nil for text, notices, placeholders and
    /// legacy scripted media boxes that do not exercise S4 loading.
    public var media: ChatMedia? {
        get { storedMedia?.value }
        set { storedMedia = newValue.map(TimelinePayload.init) }
    }
    private var storedMedia: TimelinePayload<ChatMedia>?
    /// The sender's `formatted_body` when its `format` is exactly
    /// `org.matrix.custom.html` (an `m.text`, `m.notice` or `m.emote`; the
    /// SDK's content is the latest edit). The bubble renders it through the
    /// Matrix-HTML converter instead of Markdown from `body`; search, chat
    /// previews, notifications, copy and forwarding keep `body`.
    public var formattedHTML: String? {
        get { storedFormattedHTML?.value }
        set { storedFormattedHTML = newValue.map(TimelinePayload.init) }
    }
    private var storedFormattedHTML: TimelinePayload<String>?
    public var isEdited: Bool
    /// Event ID this message replies to (`MsgLikeContent.inReplyTo`).
    public var replyTo: String?
    /// Thread root event ID. Thread messages always show their quote (B21,
    /// desktop `message.thread`); added to the rule-6 list for that rule.
    public var threadRoot: String?
    /// Historical Atum results used a thread relation for a top-level answer.
    public var isLegacyThreadResult = false
    /// The SDK's thread aggregate for this root, independent of list pages.
    public var threadSummary: ChatThreadSummary? {
        get { storedThreadSummary?.value }
        set { storedThreadSummary = newValue.map(TimelinePayload.init) }
    }
    private var storedThreadSummary: TimelinePayload<ChatThreadSummary>?
    var isGroupThreadReply: Bool { threadRoot != nil && !isLegacyThreadResult }
    public var reactions: [ChatReaction]
    /// Users whose read receipt sits on this item, sorted.
    public var receiptUserIDs: [String]
    /// The event a text answer from the room's agent or bot replies to
    /// (B17, B21). Derived from `replyTo` with `ChatItem.resultFor(...)`.
    public var resultFor: String?
    /// Raw `io.atum.app_bot` JSON, read only for catalog-bot senders in plain
    /// bot rooms (S5). Never parsed here.
    public var appBotMeta: String?
    /// Strict per-message Bot API presentation metadata. Catalog transport
    /// mode never populates this; the SDK mapper requires the exact catalog
    /// bot sender and `io.atum.bot_api/1` envelope for every message.
    public var botAPI: BotAPIMessage? {
        get { storedBotAPI?.value }
        set { storedBotAPI = newValue.map(TimelinePayload.init) }
    }
    private var storedBotAPI: TimelinePayload<BotAPIMessage>?
    /// The sender's Matrix avatar URI (`ProfileDetails.avatarUrl`), for the
    /// squircle beside the last bubble of an incoming run (§9.1). Nil when
    /// the profile has no avatar.
    public var senderAvatarURI: String?
    /// `io.atum.interim: true`: the agent's mid-turn remark is a real message
    /// (agent-turns/1.4 A9). It never ends a working line's turn and is never
    /// the answer for the no-answer line.
    public var interim: Bool
    /// Original sender removed this event with exactly the reason `Turn ended`.
    public var redactedAsEndedTurn: Bool = false
    /// The `io.atum.progress` marker on a working-line notice (agent-turns/1.4
    /// A7/A8). Nil for every other row.
    public var progress: ChatProgress? {
        get { storedProgress?.value }
        set { storedProgress = newValue.map(TimelinePayload.init) }
    }
    private var storedProgress: TimelinePayload<ChatProgress>?
    public var companyTurn: CompanyTurnMarker? {
        get { storedCompanyTurn?.value }
        set { storedCompanyTurn = newValue.map(TimelinePayload.init) }
    }
    private var storedCompanyTurn: TimelinePayload<CompanyTurnMarker>?
    /// The bound assistant's recognized result status, if this is a notice.
    public var turnStatus: ChatTurnStatus? = nil
    /// The agent's fallback notice (agent-turns/1.7, `ChatSubscriptionFallback`)
    /// on the empty `m.notice` itself. Such an item is never a row of its own:
    /// the projection folds it onto the answer it replies to.
    public var subscriptionFallback: ChatSubscriptionFallback? = nil
    /// Set by the projection on the answer a fallback notice names; the row
    /// draws one faint "Answered with a fallback" line under it.
    public var answeredByFallback: ChatSubscriptionFallback? = nil
    /// Which of the owner's Macs gave this final answer, set only when the
    /// SDK's own facts and the marker agree (`ServedOnMac.admitted`). Rows
    /// read `visibleServedOnMac`.
    public var servedOnMac: ServedOnMac? = nil
    /// The room's own assistant's Work consent notice (`work_consent_required`)
    /// on the empty `m.notice` itself, set only when the room admits it
    /// (`RoomContext.admitsWorkConsentPrompt`). Never a row: the projection
    /// folds it away and the chat shows its card above the composer.
    public var workConsentPrompt: WorkConsentPrompt? = nil
    /// The room's own assistant's "this needs Atum on your Mac" notice
    /// (`mac_companion_required`), admitted like `workConsentPrompt`. Never a
    /// row: the projection folds it away and the chat may show its card.
    public var macCompanionPrompt: MacCompanionBridgePrompt? = nil
    /// Set by the projection on the event row just before a folded fallback
    /// notice: the notice's own event ID. Never drawn; `ReadPolicy` aims the
    /// read receipt at it, since the SDK counts the hidden notice as unread.
    public var foldedNoticeEventID: String? = nil
    /// `atum.voice-transcript/1`: true when this event's `content` object carries
    /// own key `"io.atum.voice_transcript"` (fail-closed suppression even for
    /// malformed or unknown future `v > 1` payloads).
    public var isSuppressedVoiceTranscript = false
    /// Valid v1 voice transcript sidecar notice parsed from this buffer item.
    /// Never rendered as its own row; folded by `Projection` onto the target
    /// main-timeline `m.audio` / voice message row.
    public var voiceTranscriptNotice: VoiceTranscriptNotice? {
        get { storedVoiceTranscriptNotice?.value }
        set { storedVoiceTranscriptNotice = newValue.map(TimelinePayload.init) }
    }
    private var storedVoiceTranscriptNotice: TimelinePayload<VoiceTranscriptNotice>?
    /// Resolved `atum.voice-transcript/1` state attached to a main-timeline
    /// `m.audio` / voice message row by `Projection`. `.ready` carries literal
    /// plain text only (never Markdown or HTML).
    public var voiceTranscript: VoiceTranscriptState? {
        get { storedVoiceTranscript?.value }
        set { storedVoiceTranscript = newValue.map(TimelinePayload.init) }
    }
    private var storedVoiceTranscript: TimelinePayload<VoiceTranscriptState>?
    /// Eligible plain-room URL from a settled text event. Loading is owned
    /// by the open chat and rechecks the SDK room before asking the server.
    public var linkPreviewURL: URL? = nil
    /// The displayed event's explicit Matrix room mention intent.
    public var hasRoomMention = false
    /// The Chief of Staff greeting's pill and titled board link, parsed only
    /// in this account's company-private CoS room (desktop
    /// `privateCosAgentPill` / `privateCosBoardLink`). Nil everywhere else.
    public var privateCosGreeting: PrivateCosGreeting? {
        get { storedPrivateCosGreeting?.value }
        set { storedPrivateCosGreeting = newValue.map(TimelinePayload.init) }
    }
    private var storedPrivateCosGreeting: TimelinePayload<PrivateCosGreeting>?

    /// The Markdown the bubble renders: the greeting's safe projection
    /// (desktop `privateCosGreetingMarkdown`), else the body as sent. Copy
    /// still copies `body`.
    public var markdownBody: String {
        privateCosGreeting?.markdown(body: body) ?? body
    }

    /// The Matrix HTML the bubble renders instead of `markdownBody`: the
    /// sender's `formattedHTML`, unless a Bot API envelope (its own
    /// authorised HTML) or the Chief of Staff greeting's projection owns the
    /// rendering. Nil keeps today's Markdown-from-`body` path.
    public var bubbleHTML: String? {
        botAPI == nil && privateCosGreeting == nil ? formattedHTML : nil
    }

    /// Whether the mapper keeps an event's `formatted_body` (desktop's
    /// people/agent rule) for a text, notice or emote. A catalog bot's HTML
    /// renders only through its authorised Bot API envelope (`botAPI`), and
    /// an app-bot room rewrites its bot's notice bodies, so those keep
    /// `body`. Everyone else, in any room (app-bot rooms included), keeps
    /// their formatting and mention links.
    public static func admitsFormattedHTML(kind: Kind, senderIsCatalogBot: Bool,
                                           senderIsAppBotRoomAgent: Bool) -> Bool {
        guard kind == .message || kind == .notice else { return false }
        return !senderIsCatalogBot && !senderIsAppBotRoomAgent
    }

    public init(id: String, kind: Kind, sender: String = "", senderName: String? = nil,
                isOwn: Bool = false, isLocalEcho: Bool = false,
                timestamp: Date = Date(timeIntervalSince1970: 0),
                delivery: ChatDelivery = .remote, eventOrTransactionId: ChatEventRef? = nil,
                body: String = "", media: ChatMedia? = nil, isEdited: Bool = false, replyTo: String? = nil,
                threadRoot: String? = nil, reactions: [ChatReaction] = [],
                receiptUserIDs: [String] = [], resultFor: String? = nil,
                appBotMeta: String? = nil, botAPI: BotAPIMessage? = nil,
                senderAvatarURI: String? = nil,
                interim: Bool = false, progress: ChatProgress? = nil,
                privateCosGreeting: PrivateCosGreeting? = nil, redactedAsEndedTurn: Bool = false) {
        self.id = id
        self.kind = kind
        self.sender = sender
        self.senderName = senderName
        self.isOwn = isOwn
        self.isLocalEcho = isLocalEcho
        self.timestamp = timestamp
        self.delivery = delivery
        self.eventOrTransactionId = eventOrTransactionId
        self.body = body
        storedMedia = media.map(TimelinePayload.init)
        self.isEdited = isEdited
        self.replyTo = replyTo
        self.threadRoot = threadRoot
        self.reactions = reactions
        self.receiptUserIDs = receiptUserIDs
        self.resultFor = resultFor
        self.appBotMeta = appBotMeta
        storedBotAPI = botAPI.map(TimelinePayload.init)
        self.senderAvatarURI = senderAvatarURI
        self.interim = interim
        self.redactedAsEndedTurn = redactedAsEndedTurn
        storedProgress = progress.map(TimelinePayload.init)
        storedPrivateCosGreeting = privateCosGreeting.map(TimelinePayload.init)
    }

    /// What a row is (plan §2.2: message | notice | image | file |
    /// placeholder | dayDivider | readMarker | timelineStart | typing |
    /// loadingEarlier, plus `roomState`).
    public enum Kind: Equatable, Hashable, Sendable {
        /// `m.text` and `m.emote` (an emote shows as text, B19).
        case message
        /// `m.notice`: one quiet centred line (B17).
        case notice
        /// Sized from `ImageInfo` so the row never changes height (B19).
        case image(width: Double?, height: Double?)
        case file(name: String)
        case placeholder(PlaceholderReason)
        /// An item that takes an SDK index but never shows. They stay in the
        /// buffer for index alignment; the projection always hides them, and
        /// the pill never counts them.
        /// - Room state and call events (SDK `TimelineItemContent.state`,
        ///   `.callInvite`, `.rtcNotification`): the timeline filter excludes
        ///   only membership and profile changes (§2.3 rule 1), so room
        ///   creation, name, topic, power-level and encryption events still
        ///   take indices.
        /// - A message sent in the clear into an encrypted room
        ///   (`MobilePlaintextEventPolicy`, rule 10): mapped here with an
        ///   empty body, so it is never shown as a normal message (contract
        ///   amendment, S1 day 1).
        case roomState
        /// SDK `VirtualTimelineItem.dateDivider(ts:)`.
        case dayDivider(Date)
        case readMarker
        case timelineStart
        /// Synthetic working footer while typing or a live working line exists.
        /// `body` carries the current working line; empty means the atom alone.
        case typing(names: [String])
        /// Synthetic first row while older history loads (B5, S1b).
        case loadingEarlier

        /// SDK virtual items: date dividers, the read marker, the start.
        public var isVirtual: Bool {
            switch self {
            case .dayDivider, .readMarker, .timelineStart: true
            default: false
            }
        }

        /// Rows added by the projection, never present in the buffer.
        public var isSynthetic: Bool {
            switch self {
            case .typing, .loadingEarlier: true
            default: false
            }
        }

        /// Something a person (or agent) sent: what sender lines, quotes and
        /// the jump pill are about.
        public var isEventContent: Bool { !isVirtual && !isSynthetic }
    }

    /// Why a row shows a placeholder instead of content (B19). One
    /// fixed-height line. The words come from the exported copy, by key
    /// (atum-app `apps/desktop/src/matrix/mobile-copy.ts`); none is
    /// written here, so this comment cannot drift from the export.
    public enum PlaceholderReason: Equatable, Hashable, Sendable {
        /// Kinds with no body (`MsgLikeKind.other`, `.liveLocation`,
        /// parse failures): `src.matrix.mobile-copy.mobileChatCopy.placeholder.unsupported`.
        case unsupported
        /// A deleted message:
        /// `src.matrix.mobile-copy.mobileChatCopy.placeholder.redacted`.
        case redacted
        /// `UtdCause` says old history (sent before we joined, or backup
        /// and verification missing):
        /// `src.matrix.mobile-copy.mobileChatCopy.placeholder.undecryptableOldHistory`.
        case undecryptableOldHistory
        /// Every other cause:
        /// `src.matrix.mobile-copy.mobileChatCopy.placeholder.undecryptable`.
        case undecryptable
    }

    /// The server event ID, once known. A local echo keeps its transaction
    /// ID as `eventOrTransactionId` until its remote copy replaces it, but
    /// `.sent(eventID:)` already carries the event ID: replies and receipts
    /// that point at it must match in that window (B21 quotes, B7 Seen).
    public var eventID: String? {
        if case let .event(id) = eventOrTransactionId { return id }
        if case let .sent(id) = delivery { return id }
        return nil
    }

    /// True when this row carries an `m.audio` / voice message payload eligible
    /// for inline `atum.voice-transcript/1` attachment.
    public var isAudioMessage: Bool {
        guard let media else { return false }
        return media.isVoice || media.nativeKind == .audio
    }

    /// Counted by the jump pill (B4): content from anyone except this
    /// device. Notices, suppressed voice transcripts, virtual and synthetic rows never count.
    public var countsAsNewMessage: Bool {
        guard !isLocalEcho, !isSuppressedVoiceTranscript, voiceTranscriptNotice == nil else { return false }
        switch kind {
        case .message, .image, .file, .placeholder: return true
        default: return false
        }
    }

    /// The agent posted an `io.atum.progress` working line (agent-turns/1.4).
    public var isProgressLine: Bool { progress != nil }

    /// SDK redaction; visibility also depends on the persisted redaction fact.
    public var isRedacted: Bool {
        if case .placeholder(.redacted) = kind { return true }
        return false
    }

    /// B17/B21: a text message from the room's agent or bot that replies to
    /// an event is that event's result. Notices are status lines, never
    /// results.
    public static func resultFor(kind: Kind, sender: String, replyTo: String?,
                                 agentUserIDs: Set<String>) -> String? {
        guard kind == .message, agentUserIDs.contains(sender) else { return nil }
        return replyTo
    }

    /// §2.3 rule 5: sent from this device. Never inferred from `isOwn`.
    public static func isLocalEcho(originIsLocal: Bool, hasLocalSendState: Bool,
                                   hasTransactionID: Bool) -> Bool {
        originIsLocal || hasLocalSendState || hasTransactionID
    }
}

public struct ChatThreadSummary: Equatable, Hashable, Sendable {
    public struct Reply: Equatable, Hashable, Sendable {
        public let eventID: String
        public let senderID: String
        public let senderName: String?
        public let senderAvatarURI: String?
        public let timestamp: UInt64

        public init(eventID: String, senderID: String, senderName: String?, senderAvatarURI: String?,
                    timestamp: UInt64) {
            self.eventID = eventID
            self.senderID = senderID
            self.senderName = senderName
            self.senderAvatarURI = senderAvatarURI
            self.timestamp = timestamp
        }
    }

    public let replyCount: Int
    public let latest: Reply?

    public init(replyCount: Int, latest: Reply?) {
        self.replyCount = replyCount
        self.latest = latest
    }
}

/// SDK `EventOrTransactionId` as a plain value.
public enum ChatEventRef: Equatable, Hashable, Sendable {
    case event(String)
    case transaction(String)
}

/// Where a message is on its way to the server (SDK `EventSendState`,
/// `SDK:34795-34826`). Only the facts the UI needs: the failure's error
/// payload stays in the app layer.
public enum ChatDelivery: Equatable, Hashable, Sendable {
    /// From the server, with no local send state (anyone's message,
    /// including mine from another device).
    case remote
    /// `.notSentYet`: queued or uploading. Nil means the SDK has no bounded
    /// upload fraction; S4 draws a ring only for a finite 0...1 value.
    case sending(progress: Double? = nil)
    /// `.sent(eventId:)`: the server accepted it.
    case sent(eventID: String)
    /// `.sendingFailed(isRecoverable:)`: recoverable failures disabled the
    /// room's queue; unrecoverable ones parked the request (B8).
    case failed(isRecoverable: Bool)

    /// A ring is valid only for a finite, normalized SDK fraction. Invalid
    /// producer values fall back to the ordinary track-only sending state.
    public var uploadProgress: Double? {
        guard case let .sending(progress?) = self, progress.isFinite,
              (0...1).contains(progress) else { return nil }
        return progress
    }

    /// An item with no local send state is settled if it is remote and
    /// still sending otherwise (the hotfix's rule for local echoes).
    public static func resolve(_ localState: ChatDelivery?, isRemote: Bool) -> ChatDelivery {
        localState ?? (isRemote ? .remote : .sending())
    }
}

/// One reaction key and who reacted (SDK `Reaction`).
public struct ChatReaction: Equatable, Hashable, Sendable {
    public var key: String
    public var senderIDs: [String]

    public init(key: String, senderIDs: [String]) {
        self.key = key
        self.senderIDs = senderIDs
    }

    public var count: Int { senderIDs.count }

    public func includes(_ userID: String) -> Bool { senderIDs.contains(userID) }
}

/// The `io.atum.progress` marker on an agent's working line
/// (`atum.agent-turns/1.4` A2/A7/A8). Only the phase decides what a client
/// does: `settled` hides the line even before the publisher's redaction.
public struct ChatProgress: Equatable, Hashable, Sendable {
    public enum Phase: String, Equatable, Hashable, Sendable {
        case working
        case waiting
        case settled
        /// A marker with a phase this build does not know: treat it as live
        /// rather than deleting a working line early.
        case unknown
    }

    public var phase: Phase
    public var kind: String?
    public var revision: Int?
    public var presentation: ChatProgressPresentation?
    /// A cron line can be live while its exact execution is unavailable.
    public var isScheduled = false
    public var schedule: ChatScheduleExecution?
    var scheduledRevisedAt: Date?

    public init(phase: Phase, kind: String? = nil, revision: Int? = nil,
                presentation: ChatProgressPresentation? = nil) {
        self.phase = phase
        self.kind = kind
        self.revision = revision
        self.presentation = presentation
    }
}
