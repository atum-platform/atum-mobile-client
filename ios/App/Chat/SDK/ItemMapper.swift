import AtumChat
import AtumNativeAPI
import Foundation
import MatrixRustSDK

// The stateful SDK → AtumChat mapper (plan §2.2, §2.3 rules 2, 3, 6, 10;
// B19, B21). One per `TimelineController`, used only by its projector task.
// It composes the stateless pieces of `SDKValueMapping.swift`. Names are
// checked against the pinned bindings (atum-matrix-rust-components-swift
// 26.10.15-atum.2, 66c18d37).

/// What the mapper knows about the room it maps for, fixed when the chat
/// opens.
struct ItemMapperRoom: Sendable {
    let roomID: String
    let context: RoomContext
    /// `Room.latestEncryptionState()` at open: false for a plain room (0.20
    /// agent and bot rooms), true with encryption, nil while unknown. Unknown
    /// is treated as encrypted by the plaintext rule.
    let isEncrypted: Bool?
    /// Server-authored names for the owner's agents and the catalog bots,
    /// keyed by Matrix user ID (`MobileSenderLabelPolicy`).
    let knownNames: [String: String]
    let catalogBotUserIDs: Set<String>
    /// The app's copy language, for a catalog bot's two-language notice
    /// (`MobileAppBotRoomPolicy.noticeLine`, §4.2 item 3).
    let languageCode: String
    /// Provisional app DMs do not authorize rich actions or setup notices.
    var confirmedAppBot: String? = nil
}

/// One mapped SDK item: the row value plus the facts the contract does not
/// carry yet.
struct MappedItem: Sendable {
    let item: ChatItem
    /// The SDK's `TimelineItem.uniqueId()`, for the S0 identity probe only.
    let uniqueID: String
    /// B21: the quote's details when the item replies to an event.
    let replyDetails: ChatReplyDetails?
    /// A failed send the SDK parked because the server rejected the access
    /// token (`QueueWedgeError.expiredAccessToken`). The SDK only unparks it
    /// through its own token refresh, which this app does not use, so the
    /// controller retries it once on a renewed session (the hotfix rule,
    /// `MobileSendRecoveryPolicy.autoRetriesAfterRenewal`).
    let isTokenParked: Bool
    /// A message sent without encryption into an encrypted room
    /// (`MobilePlaintextEventPolicy`): never shown as a normal message.
    let isHiddenPlaintext: Bool
    /// A failed send's closed failure class and whether the SDK disabled the
    /// queue (`_recoverable`) or parked the request (`_parked`), for the
    /// content-free `send_failed` log line. Nil unless the send failed.
    let sendFailureClass: String?
}

/// Bounded per-timeline memoization for `botAPI` and `appBotMeta` parses so
/// read-receipt, reaction, and local send-state `.set` diffs skip redundant
/// UniFFI `latestJson()` crossings and JSON decoding.
struct ItemMapperBotParseCache {
    struct Key: Hashable, Sendable {
        let uniqueID: String
        let body: String
        let isEdited: Bool
        let roomIsEncrypted: Bool?
        let sender: String
        let event: ChatEventRef
        let timestamp: UInt64
        let kind: ChatItem.Kind
        // Compare exact bytes, including action-only edits and m.new_content.
        let envelope: Data
    }

    struct Value: Equatable, Sendable {
        var botAPI: BotAPIMessage?
        var appBotMeta: String?
    }

    let capacity: Int
    private var entries = [Key: Value]()
    private var insertionOrder = [Key]()

    init(capacity: Int = 256) {
        self.capacity = max(1, capacity)
    }

    var count: Int { entries.count }

    mutating func clear() {
        entries.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
    }

    mutating func value(for key: Key, resolve: () -> Value) -> Value {
        if let cached = entries[key] {
            return cached
        }
        let resolved = resolve()
        if insertionOrder.count >= capacity {
            let evicted = insertionOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        insertionOrder.append(key)
        entries[key] = resolved
        return resolved
    }
}

final class ItemMapper {
    private let room: ItemMapperRoom
    private let calendar: Calendar
    private var identities: DisplayIdentityTable
    private var botParseCache = ItemMapperBotParseCache()

    /// `aliases`: the previous timeline's (`DisplayIdentityTable`), so a
    /// timeline rebuilt on a token renewal keeps every row's ID.
    init(room: ItemMapperRoom, aliases: [String: String] = [:], calendar: Calendar = .current) {
        self.room = room
        self.calendar = calendar
        identities = DisplayIdentityTable(aliases: aliases)
    }

    /// Event ID → display ID of my phone-sent messages, for the next timeline.
    var aliases: [String: String] { identities.aliases }

    /// Before mapping a `reset` or `clear` batch.
    func beginReset() {
        identities.beginReset()
        botParseCache.clear()
    }

    /// After every batch.
    func finishBatch() { identities.finishBatch() }

    func map(_ timelineItem: TimelineItem) -> MappedItem {
        let uniqueID = timelineItem.uniqueId().id
        if let virtual = timelineItem.asVirtual() {
            let kind = ChatItem.Kind(virtual)
            return MappedItem(item: ChatItem(id: identities.id(uniqueID: uniqueID, virtual: kind, calendar: calendar),
                                             kind: kind),
                              uniqueID: uniqueID, replyDetails: nil, isTokenParked: false, isHiddenPlaintext: false,
                              sendFailureClass: nil)
        }
        guard let event = timelineItem.asEvent() else {
            // Neither virtual nor an event: nothing the bindings define today.
            return MappedItem(item: ChatItem(id: identities.id(uniqueID: uniqueID, virtual: nil),
                                             kind: .placeholder(.unsupported)),
                              uniqueID: uniqueID, replyDetails: nil, isTokenParked: false, isHiddenPlaintext: false,
                              sendFailureClass: nil)
        }
        return map(event, uniqueID: uniqueID)
    }

    private func map(_ event: EventTimelineItem, uniqueID: String) -> MappedItem {
        let content = Self.content(event.content)
        let relations = ChatItem.relations(event.content)
        let hiddenPlaintext = isHiddenPlaintext(event, content: content)
        let original = event.lazyProvider.debugInfo().originalJson
        var resolvedLatestJSON: String?? = nil
        func latestJSON() -> String? {
            if let cached = resolvedLatestJSON { return cached }
            let value = event.lazyProvider.latestJson()
            resolvedLatestJSON = .some(value)
            return value
        }
        // An unedited remote event's latest JSON is identical to `original`;
        // skipping `latestJson()` avoids an unnecessary UniFFI crossing on
        // receipt/reaction `.set` diffs.
        let effectiveLatestForSidecars: String? = (event.isRemote && !content.isEdited && original != nil)
            ? original : latestJSON()
        let originalJSON = content.isEdited ? original : (effectiveLatestForSidecars ?? original)
        let voiceTranscriptJSON = VoiceTranscriptContract.sidecarJSON(original: original,
                                                                      latest: effectiveLatestForSidecars)
        let hiddenVoiceTranscript = voiceTranscriptJSON != nil
        let hiddenWorkProtocol = WorkProtocolFilter.isHiddenLearningEvent(json: originalJSON)
        let hiddenFirstRunGreeting = event.isOwn
            && ((content.kind == .message && Self.isTextMessage(event.content)
                 && WorkProtocolFilter.isFirstRunGreetingSeed(content.body))
                || WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: originalJSON, isOwn: true))
        // REQ-WORK-CONSENT-UX-01: a Work consent notice is an empty `m.notice`.
        // Only the owner's private assistant chat admits it, from that chat's
        // own assistant (`RoomContext.admitsWorkConsentPrompt`); anyone else's,
        // my own echo included, never draws a row or a card.
        let consentMapping = room.context.workConsentMapping(
            content.kind == .notice && content.body.isEmpty ? WorkConsentPrompt.parse(json: originalJSON) : nil,
            sender: event.sender, isOwn: event.isOwn
        )
        // REQ-NF4B-COMPANION-BRIDGES-01: a "needs Atum on your Mac" notice,
        // admitted by the same fence as the Work consent notice.
        let macCompanionMapping = room.context.macCompanionMapping(
            content.kind == .notice && content.body.isEmpty ? MacCompanionBridgePrompt.parse(json: originalJSON) : nil,
            sender: event.sender, isOwn: event.isOwn
        )
        let hiddenFromTranscript = hiddenPlaintext || hiddenWorkProtocol || hiddenFirstRunGreeting
            || hiddenVoiceTranscript || consentMapping.hidden || macCompanionMapping.hidden
        let media = hiddenFromTranscript ? nil : ChatMedia.fromTimelineContent(event.content)
        let kind: ChatItem.Kind = hiddenFromTranscript ? .roomState : Self.presentationKind(content.kind, media: media)
        let sender = event.sender
        let sentEventID: String? = if case let .sent(eventId)? = event.localSendState { eventId } else { nil }
        let ref = ChatEventRef(event.eventOrTransactionId)
        // A company proof can arrive after these events were cached. Keep
        // the marker as a display fact and let the projector check the
        // current binding, sender and audience before using it.
        let mayCarryMarkers = !event.isOwn
            && (room.context.companyTurnScope != nil || room.context.transientAgentUserIDs.contains(sender))
        let markers = mayCarryMarkers && (kind == .notice || kind == .message)
            ? AtumTurnMarkers.parse(json: content.isEdited ? latestJSON() : originalJSON,
                                    originalJSON: content.isEdited ? originalJSON : nil)
            : AtumTurnMarkers()
        let botMetadata = botMetadata(event, uniqueID: uniqueID, content: content, kind: kind,
                                      versionJSON: effectiveLatestForSidecars, latestJSON: latestJSON)
        var item = ChatItem(
            // §2.3 rule 2, the one place a row's ID is chosen; the rule is
            // `DisplayIdentityTable` (AtumChat, tested).
            id: identities.id(uniqueID: uniqueID, ref: ref, sentEventID: sentEventID),
            kind: kind,
            sender: sender,
            senderName: MobileSenderLabelPolicy.label(senderID: sender,
                                                      profileDisplayName: ChatItem.senderName(event.senderProfile),
                                                      knownNames: room.knownNames),
            isOwn: event.isOwn,
            isLocalEcho: ChatItem.isLocalEcho(event),
            timestamp: ChatItem.date(event.timestamp),
            delivery: ChatDelivery(event.localSendState, isRemote: event.isRemote),
            eventOrTransactionId: ref,
            body: hiddenFromTranscript ? "" : body(content, kind: kind, sender: sender),
            media: media,
            isEdited: content.isEdited,
            replyTo: relations.replyTo,
            threadRoot: relations.threadRoot,
            reactions: ChatItem.reactions(event.reactions),
            receiptUserIDs: ChatItem.receiptUserIDs(event.readReceipts),
            resultFor: ChatItem.resultFor(kind: kind, sender: sender, replyTo: relations.replyTo,
                                          agentUserIDs: room.context.agentUserIDs),
            appBotMeta: botMetadata.appBotMeta,
            botAPI: botMetadata.botAPI,
            senderAvatarURI: ChatItem.senderAvatarURI(event.senderProfile),
            privateCosGreeting: kind != .message ? nil
                : privateCosGreeting(event.content, body: content.body, sender: sender),
            redactedAsEndedTurn: kind == .placeholder(.redacted) && ClearedWorkingLine.matches(
                json: original, originalSender: sender)
        )
        markers.apply(to: &item)
        // Matrix HTML for people and agents (desktop's rule): only a text,
        // notice or emote whose `format` is exactly `org.matrix.custom.html`.
        // A catalog bot's HTML goes through its Bot API envelope only, and an
        // app-bot room's own bot keeps its rewritten body; people in that
        // room keep their formatting (`ChatItem.admitsFormattedHTML`).
        if !hiddenFromTranscript,
           ChatItem.admitsFormattedHTML(
               kind: kind, senderIsCatalogBot: room.catalogBotUserIDs.contains(sender),
               senderIsAppBotRoomAgent: room.context.kind == .appBot && room.context.agentUserIDs.contains(sender)) {
            item.formattedHTML = Self.formattedHTML(event.content)
        }
        // Company markers are admitted separately against a fresh binding.
        // Personal outcomes only come from this chat's selected assistant.
        if room.context.companyTurnScope != nil || sender != room.context.workingLineSenderID {
            item.turnStatus = nil
        }
        // agent-turns/1.7: an agent's fallback notice, read from its original
        // content only (desktop `message.ts` `matrixSubscriptionFallback(original)`).
        // The projection folds it onto the answer it replies to.
        if !event.isOwn, kind == .notice,
           room.context.transientAgentUserIDs.contains(sender) {
            item.subscriptionFallback = ChatSubscriptionFallback.parse(json: originalJSON)
        }
        // The projection folds it away; the chat shows its card above the composer.
        item.workConsentPrompt = hiddenVoiceTranscript ? nil : consentMapping.prompt
        item.macCompanionPrompt = hiddenVoiceTranscript ? nil : macCompanionMapping.prompt
        // atum.voice-transcript/1: fail-closed suppression for any event carrying
        // `io.atum.voice_transcript`, and strict v1 parsing for timeline attachment.
        if hiddenVoiceTranscript {
            item.isSuppressedVoiceTranscript = true
            if !hiddenPlaintext, !content.isEdited || voiceTranscriptJSON == original {
                item.voiceTranscriptNotice = VoiceTranscriptContract.parseEvent(
                    json: voiceTranscriptJSON,
                    fallbackEventID: item.eventID,
                    fallbackOriginServerTS: Int64(exactly: event.timestamp)
                )
            }
        }
        if room.context.showsGroupThreads, !hiddenFromTranscript,
           case let .msgLike(message) = event.content, case .message = message.kind {
            if message.threadRoot == nil {
                item.threadSummary = threadSummary(message.threadSummary)
            } else {
                item.isLegacyThreadResult = AtumTurnMarkers.isLegacyThreadResult(
                    json: originalJSON ?? latestJSON())
            }
        }
        ChatActionEventFacts.apply(from: event, to: &item, plainRoom: room.isEncrypted == false)
        return MappedItem(item: item, uniqueID: uniqueID,
                          replyDetails: hiddenFromTranscript ? nil : replyDetails(event.content),
                          isTokenParked: Self.isTokenParked(event.localSendState),
                          isHiddenPlaintext: hiddenPlaintext,
                          sendFailureClass: event.isOwn ? Self.sendFailureClass(event.localSendState) : nil)
    }

    private func threadSummary(_ native: ThreadSummary?) -> ChatThreadSummary? {
        guard let native else { return nil }
        let count = native.numReplies()
        guard count > 0 else { return nil }
        let latest: ChatThreadSummary.Reply?
        if case let .ready(_, sender, profile, timestamp, .eventId(id)) = native.latestEvent() {
            latest = .init(eventID: id, senderID: sender,
                           senderName: MatrixPersonName.name(ChatItem.senderName(profile), userID: sender),
                           senderAvatarURI: ChatItem.senderAvatarURI(profile), timestamp: timestamp)
        } else {
            latest = nil
        }
        return ChatThreadSummary(replyCount: Int(clamping: count), latest: latest)
    }

    /// SVGs travel as Matrix `m.image` but must be a file row: homeservers do
    /// not provide usable thumbnails. `MediaKind` owns that MIME decision;
    /// this mapper only changes the already-mapped presentation kind.
    private static func presentationKind(_ kind: ChatItem.Kind, media: ChatMedia?) -> ChatItem.Kind {
        guard case .image = kind, let media,
              !MediaKind.usesImagePresentation(mimetype: media.mimetype, filename: media.filename) else {
            return kind
        }
        return .file(name: media.filename ?? "")
    }

    /// §4.2 item 3 (S1, text only until S5's buttons): in a bot room, a
    /// notice from the room's catalog bot shows the line in the app's
    /// language; everything else shows its body as sent.
    private func body(_ content: RowContent, kind: ChatItem.Kind, sender: String) -> String {
        guard room.context.kind == .appBot else { return content.body }
        return MobileAppBotRoomPolicy.noticeLine(body: content.body,
                                                 senderIsCatalogBot: room.context.agentUserIDs.contains(sender),
                                                 isNotice: kind == .notice, languageCode: room.languageCode)
    }

    // MARK: B19 content (SDK cases → AtumChat's mirrors; `ContentRules` decides)

    /// A row kind, its body and the edited flag for one event's content.
    static func content(_ content: TimelineItemContent) -> RowContent {
        let (fact, isEdited) = Self.fact(content)
        return ContentRules.content(fact, isEdited: isEdited)
    }

    private static func fact(_ content: TimelineItemContent) -> (ContentFact, isEdited: Bool) {
        if ChatItem.Kind.isRoomState(content) { return (.roomState, false) }
        switch content {
        case let .msgLike(messageLike):
            return fact(messageLike.kind)
        case .failedToParseMessageLike, .failedToParseState:
            return (.parseFailure, false)
        case .callInvite, .rtcNotification, .roomMembership, .profileChange, .state:
            return (.roomState, false)
        }
    }

    private static func fact(_ kind: MsgLikeKind) -> (ContentFact, isEdited: Bool) {
        switch kind {
        case let .message(message):
            return (fact(message.msgType), message.isEdited)
        case let .sticker(body, _, _):
            return (.sticker(body: body), false)
        case let .poll(question, _, _, _, _, _, hasBeenEdited):
            return (.poll(question: question), hasBeenEdited)
        case .redacted:
            return (.redacted, false)
        case let .unableToDecrypt(encrypted):
            return (.undecryptable(cause(encrypted)), false)
        case .other:
            return (.customMessageLike, false)
        case .liveLocation:
            return (.liveLocation, false)
        }
    }

    private static func fact(_ type: MessageType) -> ContentFact {
        switch type {
        case let .text(text): .text(body: text.body)
        case let .emote(emote): .emote(body: emote.body)
        case let .notice(notice): .notice(body: notice.body)
        case let .image(image): .image(caption: image.caption, width: image.info?.width.map(Double.init),
                                       height: image.info?.height.map(Double.init))
        case let .file(file): .file(name: file.filename, caption: file.caption)
        case let .video(video): .video(name: video.filename, caption: video.caption)
        case let .audio(audio): .audio(name: audio.filename, caption: audio.caption)
        case let .location(location): .location(description: location.description, body: location.body, geoURI: location.geoUri)
        case let .gallery(gallery): .gallery(body: gallery.body)
        case let .other(_, body): .otherMessageType(body: body)
        }
    }

    /// `UtdCause` (`matrix_sdk_crypto.swift`) case for case; exhaustive, so
    /// an SDK bump that adds a cause fails to compile here.
    private static func cause(_ message: EncryptedMessage) -> UndecryptableCause {
        guard case let .megolmV1AesSha2(_, cause) = message else { return .notMegolm }
        switch cause {
        case .unknown: return .unknown
        case .sentBeforeWeJoined: return .sentBeforeWeJoined
        case .verificationViolation: return .verificationViolation
        case .unsignedDevice: return .unsignedDevice
        case .unknownDevice: return .unknownDevice
        case .historicalMessageAndBackupIsDisabled: return .historicalMessageAndBackupIsDisabled
        case .withheldForUnverifiedOrInsecureDevice: return .withheldForUnverifiedOrInsecureDevice
        case .withheldBySender: return .withheldBySender
        case .historicalMessageAndDeviceIsUnverified: return .historicalMessageAndDeviceIsUnverified
        }
    }

    // MARK: B21 reply details

    private func replyDetails(_ content: TimelineItemContent) -> ChatReplyDetails? {
        guard case let .msgLike(messageLike) = content, let inReplyTo = messageLike.inReplyTo else { return nil }
        let eventID = inReplyTo.eventId()
        let state: ChatReplyDetails.State
        switch inReplyTo.event() {
        case .unavailable:
            state = .unavailable
        case .pending:
            state = .pending
        case .error:
            state = .error
        case let .ready(repliedContent, sender, senderProfile, _, _):
            guard let preview = Self.replyPreview(for: repliedContent,
                                                  sender: sender,
                                                  ownUserID: room.context.ownUserID) else { return nil }
            let name = MobileSenderLabelPolicy.label(senderID: sender,
                                                     profileDisplayName: ChatItem.senderName(senderProfile),
                                                     knownNames: room.knownNames)
            state = .ready(sender: sender, senderName: name, preview: preview)
        }
        return ChatReplyDetails(eventID: eventID, state: state)
    }

    static func replyPreview(for repliedContent: TimelineItemContent,
                             sender: String, ownUserID: String) -> ReplyPreview? {
        let mapped = Self.content(repliedContent)
        if sender == ownUserID, mapped.kind == .message, Self.isTextMessage(repliedContent),
           WorkProtocolFilter.isFirstRunGreetingSeed(mapped.body) {
            return nil
        }
        return ReplyPreview(kind: mapped.kind, body: mapped.body)
    }

    private static func isTextMessage(_ content: TimelineItemContent) -> Bool {
        guard case let .msgLike(messageLike) = content,
              case let .message(message) = messageLike.kind,
              case .text = message.msgType else { return false }
        return true
    }

    // MARK: Plaintext rule, bot metadata, token parking

    /// Rule 10 and `MobilePlaintextEventPolicy`: in a room with encryption
    /// (or not known yet), a message the SDK marks as sent in the clear is
    /// not shown as a normal message. Plain rooms skip `getShields`.
    private func isHiddenPlaintext(_ event: EventTimelineItem, content: RowContent) -> Bool {
        guard room.isEncrypted != false, content.kind.isEventContent, content.kind != .roomState else {
            return false
        }
        let sentInClear: Bool
        if case .red(code: .sentInClear) = event.lazyProvider.getShields(strict: false) {
            sentInClear = true
        } else {
            sentInClear = false
        }
        return !MobilePlaintextEventPolicy.shows(roomEncrypted: room.isEncrypted, sentInClear: sentInClear)
    }

    /// Memoized `appBotMeta` + `botAPI` decode for a catalog bot's plain-room
    /// messages and notices. Fail-closed on encrypted or unknown rooms;
    /// unedited remote events reuse the original JSON. Edited events use
    /// the latest envelope already fetched for the other sidecars.
    private func botMetadata(_ event: EventTimelineItem, uniqueID: String,
                             content: RowContent, kind: ChatItem.Kind,
                             versionJSON: String?, latestJSON: () -> String?) -> ItemMapperBotParseCache.Value {
        guard room.isEncrypted == false,
              room.context.kind != .appBot || room.confirmedAppBot == event.sender,
              room.catalogBotUserIDs.contains(event.sender) else {
            return .init(botAPI: nil, appBotMeta: nil)
        }
        switch kind {
        case .notice, .message, .image: break
        default: return .init(botAPI: nil, appBotMeta: nil)
        }
        guard let versionJSON else { return .init(botAPI: nil, appBotMeta: nil) }
        let key = ItemMapperBotParseCache.Key(
            uniqueID: uniqueID,
            body: content.body,
            isEdited: content.isEdited,
            roomIsEncrypted: room.isEncrypted,
            sender: event.sender, event: ChatEventRef(event.eventOrTransactionId),
            timestamp: event.timestamp, kind: kind, envelope: Data(versionJSON.utf8)
        )
        return botParseCache.value(for: key) {
            // Only the SDK's latest envelope can supply actionable metadata.
            guard let raw = latestJSON() else { return .init(botAPI: nil, appBotMeta: nil) }
            if case .notice = kind {
                return .init(botAPI: nil, appBotMeta: raw)
            }
            let parsed = BotAPIMessage.parse(
                latestJSON: raw,
                authorization: .init(expectedCatalogBotUserID: event.sender,
                                     itemSender: event.sender, roomIsEncrypted: false)
            )
            return .init(botAPI: parsed, appBotMeta: nil)
        }
    }

    /// The Chief of Staff greeting's links (desktop `privateCosGreetingLinks`):
    /// only in a room the platform binds as this account's company-private
    /// CoS, only from an HTML-formatted `m.text` (the SDK's content already
    /// carries the sender's latest edit, as desktop `shownContent`).
    private func privateCosGreeting(_ content: TimelineItemContent, body: String,
                                    sender: String) -> PrivateCosGreeting? {
        guard room.context.isCompanyPrivateCos, case let .msgLike(messageLike) = content,
              case let .message(message) = messageLike.kind, case let .text(text) = message.msgType,
              let formatted = text.formatted, case .html = formatted.format else { return nil }
        return PrivateCosGreeting.parse(sender: sender, body: body, format: "org.matrix.custom.html",
                                        formattedBody: formatted.body)
    }

    /// The sender's latest `formatted_body` when its format is exactly
    /// `org.matrix.custom.html` (the SDK maps any other value to `.unknown`).
    static func formattedHTML(_ content: TimelineItemContent) -> String? {
        guard case let .msgLike(messageLike) = content, case let .message(message) = messageLike.kind
        else { return nil }
        let formatted: FormattedBody? = switch message.msgType {
        case let .text(text): text.formatted
        case let .notice(notice): notice.formatted
        case let .emote(emote): emote.formatted
        default: nil
        }
        guard let formatted, case .html = formatted.format, !formatted.body.isEmpty else { return nil }
        return formatted.body
    }

    private static func isTokenParked(_ state: EventSendState?) -> Bool {
        guard case let .sendingFailed(error, isRecoverable)? = state, !isRecoverable,
              case .expiredAccessToken = error else { return false }
        return true
    }

    /// The hotfix's closed classes (raw SDK errors can carry user IDs,
    /// device IDs, MIME types or server text and are never logged).
    private static func sendFailureClass(_ state: EventSendState?) -> String? {
        guard case let .sendingFailed(error, isRecoverable)? = state else { return nil }
        let failure: String = switch error {
        case .crossVerificationRequired: "device_verification_required"
        case .insecureDevices, .identityViolations: "room_devices_unverified"
        case .expiredAccessToken: "token_rejected"
        case .missingMediaContent, .invalidMimeType: "media_unavailable"
        case .genericApiError: "service_unavailable"
        }
        return failure + (isRecoverable ? "_recoverable" : "_parked")
    }
}
