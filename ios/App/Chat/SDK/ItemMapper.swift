import AtumChat
import AtumNativeAPI
import Foundation
import MatrixRustSDK

struct ItemMapperRoom: Sendable {
    let roomID: String
    let context: RoomContext
    /// `Room.latestEncryptionState()` at open: false = plain, true = encrypted, nil = unknown (fail-closed).
    var isEncrypted: Bool?
    let knownNames: [String: String]
    let catalogBotUserIDs: Set<String>
    let languageCode: String
    var confirmedAppBot: String? = nil
}

struct MappedItem: Sendable {
    let item: ChatItem
    let uniqueID: String
    let replyDetails: ChatReplyDetails?
    let isTokenParked: Bool
    let isHiddenPlaintext: Bool
    let sendFailureClass: String?
}

/// Bounded per-timeline memoization for `botAPI` and `appBotMeta` parses so
/// receipt, reaction, and send-state `.set` diffs skip redundant UniFFI JSON decoding.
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
        let envelope: Data
    }

    struct Value: Equatable, Sendable {
        var botAPI: BotAPIMessage?
        var appBotMeta: String?
    }

    let capacity: Int
    private var entries = [Key: Value]()
    private var insertionOrder = [Key]()

    init(capacity: Int = 256) { self.capacity = max(1, capacity) }
    var count: Int { entries.count }

    mutating func clear() {
        entries.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
    }

    mutating func value(for key: Key, resolve: () -> Value) -> Value {
        if let cached = entries[key] { return cached }
        let resolved = resolve()
        if insertionOrder.count >= capacity { entries.removeValue(forKey: insertionOrder.removeFirst()) }
        insertionOrder.append(key)
        entries[key] = resolved
        return resolved
    }
}

final class ItemMapper {
    private var room: ItemMapperRoom
    private let calendar: Calendar
    private var identities: DisplayIdentityTable
    private var botParseCache = ItemMapperBotParseCache()

    init(room: ItemMapperRoom, aliases: [String: String] = [:], calendar: Calendar = .current) {
        self.room = room
        self.calendar = calendar
        identities = DisplayIdentityTable(aliases: aliases)
    }

    func updateEncryption(_ isEncrypted: Bool?) {
        room.isEncrypted = isEncrypted
    }

    var aliases: [String: String] { identities.aliases }
    func beginReset() { identities.beginReset(); botParseCache.clear() }
    func finishBatch() { identities.finishBatch() }

    func map(_ timelineItem: TimelineItem) -> MappedItem {
        let uniqueID = timelineItem.uniqueId().id
        if let virtual = timelineItem.asVirtual() {
            let kind = ChatItem.Kind(virtual)
            return MappedItem(item: ChatItem(id: identities.id(uniqueID: uniqueID, virtual: kind, calendar: calendar), kind: kind),
                              uniqueID: uniqueID, replyDetails: nil, isTokenParked: false, isHiddenPlaintext: false, sendFailureClass: nil)
        }
        guard let event = timelineItem.asEvent() else {
            return MappedItem(item: ChatItem(id: identities.id(uniqueID: uniqueID, virtual: nil), kind: .placeholder(.unsupported)),
                              uniqueID: uniqueID, replyDetails: nil, isTokenParked: false, isHiddenPlaintext: false, sendFailureClass: nil)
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
        // Unedited remote events share the original JSON, skipping an extra UniFFI crossing on receipt/reaction diffs.
        let effectiveLatest: String? = (event.isRemote && !content.isEdited && original != nil) ? original : latestJSON()
        let originalJSON = content.isEdited ? original : (effectiveLatest ?? original)
        let voiceTranscriptJSON = VoiceTranscriptContract.sidecarJSON(original: original, latest: effectiveLatest)
        let hiddenVoiceTranscript = voiceTranscriptJSON != nil
        let hiddenWorkProtocol = WorkProtocolFilter.isHiddenLearningEvent(json: originalJSON)
        let hiddenFirstRunGreeting = event.isOwn
            && ((content.kind == .message && Self.isTextMessage(event.content) && WorkProtocolFilter.isFirstRunGreetingSeed(content.body))
                || WorkProtocolFilter.isHiddenFirstRunGreetingSeed(json: originalJSON, isOwn: true))
        let isEmptyNotice = content.kind == .notice && content.body.isEmpty
        let consentMapping = room.context.workConsentMapping(
            isEmptyNotice ? WorkConsentPrompt.parse(json: originalJSON) : nil, sender: event.sender, isOwn: event.isOwn)
        let macCompanionMapping = room.context.macCompanionMapping(
            isEmptyNotice ? MacCompanionBridgePrompt.parse(json: originalJSON) : nil, sender: event.sender, isOwn: event.isOwn)
        let hiddenFromTranscript = hiddenPlaintext || hiddenWorkProtocol || hiddenFirstRunGreeting
            || hiddenVoiceTranscript || consentMapping.hidden || macCompanionMapping.hidden
        let media = hiddenFromTranscript ? nil : ChatMedia.fromTimelineContent(event.content)
        let kind: ChatItem.Kind = hiddenFromTranscript ? .roomState : Self.presentationKind(content.kind, media: media)
        let sender = event.sender
        let sentEventID: String? = if case let .sent(eventId)? = event.localSendState { eventId } else { nil }
        let ref = ChatEventRef(event.eventOrTransactionId)
        let mayCarryMarkers = !event.isOwn
            && (room.context.companyTurnScope != nil || room.context.transientAgentUserIDs.contains(sender))
        let markers = mayCarryMarkers && (kind == .notice || kind == .message)
            ? AtumTurnMarkers.parse(json: content.isEdited ? latestJSON() : originalJSON,
                                    originalJSON: content.isEdited ? originalJSON : nil)
            : AtumTurnMarkers()
        let botMetadata = botMetadata(event, uniqueID: uniqueID, content: content, kind: kind,
                                      versionJSON: effectiveLatest, latestJSON: latestJSON)
        var item = ChatItem(
            id: identities.id(uniqueID: uniqueID, ref: ref, sentEventID: sentEventID),
            kind: kind, sender: sender,
            senderName: MobileSenderLabelPolicy.label(senderID: sender, profileDisplayName: ChatItem.senderName(event.senderProfile), knownNames: room.knownNames),
            isOwn: event.isOwn, isLocalEcho: ChatItem.isLocalEcho(event),
            timestamp: ChatItem.date(event.timestamp),
            delivery: ChatDelivery(event.localSendState, isRemote: event.isRemote),
            eventOrTransactionId: ref,
            body: hiddenFromTranscript ? "" : body(content, kind: kind, sender: sender),
            media: media, isEdited: content.isEdited, replyTo: relations.replyTo, threadRoot: relations.threadRoot,
            reactions: ChatItem.reactions(event.reactions), receiptUserIDs: ChatItem.receiptUserIDs(event.readReceipts),
            resultFor: ChatItem.resultFor(kind: kind, sender: sender, replyTo: relations.replyTo, agentUserIDs: room.context.agentUserIDs),
            appBotMeta: botMetadata.appBotMeta, botAPI: botMetadata.botAPI,
            senderAvatarURI: ChatItem.senderAvatarURI(event.senderProfile),
            privateCosGreeting: kind == .message ? privateCosGreeting(event.content, body: content.body, sender: sender) : nil,
            redactedAsEndedTurn: kind == .placeholder(.redacted) && ClearedWorkingLine.matches(json: original, originalSender: sender)
        )
        markers.apply(to: &item)
        if !hiddenFromTranscript,
           ChatItem.admitsFormattedHTML(kind: kind, senderIsCatalogBot: room.catalogBotUserIDs.contains(sender),
                                        senderIsAppBotRoomAgent: room.context.kind == .appBot && room.context.agentUserIDs.contains(sender)) {
            item.formattedHTML = Self.formattedHTML(event.content)
        }
        if room.context.companyTurnScope != nil || sender != room.context.workingLineSenderID { item.turnStatus = nil }
        if !event.isOwn, kind == .notice, room.context.transientAgentUserIDs.contains(sender) {
            item.subscriptionFallback = ChatSubscriptionFallback.parse(json: originalJSON)
        }
        if kind == .message, !hiddenPlaintext, !hiddenFromTranscript, item.resultFor != nil,
           Self.isTextMessage(event.content) {
            item.servedOnMac = ServedOnMac.admitted(
                json: originalJSON,
                provenance: .init(sender: sender, eventID: item.eventID, isOwn: event.isOwn,
                                  isLocalEcho: item.isLocalEcho, isRemote: event.isRemote, isEdited: content.isEdited),
                context: room.context)
        }
        item.workConsentPrompt = hiddenVoiceTranscript ? nil : consentMapping.prompt
        item.macCompanionPrompt = hiddenVoiceTranscript ? nil : macCompanionMapping.prompt
        if hiddenVoiceTranscript {
            item.isSuppressedVoiceTranscript = true
            if !hiddenPlaintext, !content.isEdited || voiceTranscriptJSON == original {
                item.voiceTranscriptNotice = VoiceTranscriptContract.parseEvent(
                    json: voiceTranscriptJSON, fallbackEventID: item.eventID,
                    fallbackOriginServerTS: Int64(exactly: event.timestamp))
            }
        }
        if room.context.showsGroupThreads, !hiddenFromTranscript,
           case let .msgLike(message) = event.content, case .message = message.kind {
            if message.threadRoot == nil { item.threadSummary = threadSummary(message.threadSummary) }
            else { item.isLegacyThreadResult = AtumTurnMarkers.isLegacyThreadResult(json: originalJSON ?? latestJSON()) }
        }
        ChatActionEventFacts.apply(from: event, to: &item, plainRoom: room.isEncrypted == false)
        return MappedItem(item: item, uniqueID: uniqueID,
                          replyDetails: hiddenFromTranscript ? nil : replyDetails(event.content),
                          isTokenParked: Self.isTokenParked(event.localSendState),
                          isHiddenPlaintext: hiddenPlaintext,
                          sendFailureClass: event.isOwn ? Self.sendFailureClass(event.localSendState) : nil)
    }

    private func threadSummary(_ native: ThreadSummary?) -> ChatThreadSummary? {
        guard let native, native.numReplies() > 0 else { return nil }
        let latest: ChatThreadSummary.Reply? = if case let .ready(_, sender, profile, timestamp, .eventId(id)) = native.latestEvent() {
            .init(eventID: id, senderID: sender,
                  senderName: MatrixPersonName.name(ChatItem.senderName(profile), userID: sender),
                  senderAvatarURI: ChatItem.senderAvatarURI(profile), timestamp: timestamp)
        } else { nil }
        return ChatThreadSummary(replyCount: Int(clamping: native.numReplies()), latest: latest)
    }

    private static func presentationKind(_ kind: ChatItem.Kind, media: ChatMedia?) -> ChatItem.Kind {
        guard case .image = kind, let media,
              !MediaKind.usesImagePresentation(mimetype: media.mimetype, filename: media.filename) else { return kind }
        return .file(name: media.filename ?? "")
    }

    private func body(_ content: RowContent, kind: ChatItem.Kind, sender: String) -> String {
        guard room.context.kind == .appBot else { return content.body }
        return MobileAppBotRoomPolicy.noticeLine(body: content.body,
                                                 senderIsCatalogBot: room.context.agentUserIDs.contains(sender),
                                                 isNotice: kind == .notice, languageCode: room.languageCode)
    }

    static func content(_ content: TimelineItemContent) -> RowContent {
        let (fact, isEdited) = Self.fact(content)
        return ContentRules.content(fact, isEdited: isEdited)
    }

    private static func fact(_ content: TimelineItemContent) -> (ContentFact, isEdited: Bool) {
        if ChatItem.Kind.isRoomState(content) { return (.roomState, false) }
        switch content {
        case let .msgLike(messageLike):
            switch messageLike.kind {
            case let .message(m): return (fact(m.msgType), m.isEdited)
            case let .sticker(body, _, _): return (.sticker(body: body), false)
            case let .poll(q, _, _, _, _, _, edited): return (.poll(question: q), edited)
            case .redacted: return (.redacted, false)
            case let .unableToDecrypt(enc): return (.undecryptable(cause(enc)), false)
            case .other: return (.customMessageLike, false)
            case .liveLocation: return (.liveLocation, false)
            }
        case .failedToParseMessageLike, .failedToParseState: return (.parseFailure, false)
        case .callInvite, .rtcNotification, .roomMembership, .profileChange, .state: return (.roomState, false)
        }
    }

    private static func fact(_ type: MessageType) -> ContentFact {
        switch type {
        case let .text(v): .text(body: v.body)
        case let .emote(v): .emote(body: v.body)
        case let .notice(v): .notice(body: v.body)
        case let .image(v): .image(caption: v.caption, width: v.info?.width.map(Double.init), height: v.info?.height.map(Double.init))
        case let .file(v): .file(name: v.filename, caption: v.caption)
        case let .video(v): .video(name: v.filename, caption: v.caption)
        case let .audio(v): .audio(name: v.filename, caption: v.caption)
        case let .location(v): .location(description: v.description, body: v.body, geoURI: v.geoUri)
        case let .gallery(v): .gallery(body: v.body)
        case let .other(_, body): .otherMessageType(body: body)
        }
    }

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
        case .malformed: return .malformed
        }
    }

    private func replyDetails(_ content: TimelineItemContent) -> ChatReplyDetails? {
        guard case let .msgLike(messageLike) = content, let inReplyTo = messageLike.inReplyTo else { return nil }
        let state: ChatReplyDetails.State
        switch inReplyTo.event() {
        case .unavailable: state = .unavailable
        case .pending: state = .pending
        case .error: state = .error
        case let .ready(repliedContent, sender, senderProfile, _, _):
            guard let preview = Self.replyPreview(for: repliedContent, sender: sender, ownUserID: room.context.ownUserID) else { return nil }
            let name = MobileSenderLabelPolicy.label(senderID: sender, profileDisplayName: ChatItem.senderName(senderProfile), knownNames: room.knownNames)
            state = .ready(sender: sender, senderName: name, preview: preview)
        }
        return ChatReplyDetails(eventID: inReplyTo.eventId(), state: state)
    }

    static func replyPreview(for repliedContent: TimelineItemContent, sender: String, ownUserID: String) -> ReplyPreview? {
        let mapped = Self.content(repliedContent)
        if sender == ownUserID, mapped.kind == .message, Self.isTextMessage(repliedContent),
           WorkProtocolFilter.isFirstRunGreetingSeed(mapped.body) { return nil }
        return ReplyPreview(kind: mapped.kind, body: mapped.body)
    }

    private static func isTextMessage(_ content: TimelineItemContent) -> Bool {
        if case let .msgLike(m) = content, case let .message(msg) = m.kind, case .text = msg.msgType { return true }
        return false
    }

    private func isHiddenPlaintext(_ event: EventTimelineItem, content: RowContent) -> Bool {
        guard room.isEncrypted != false, content.kind.isEventContent, content.kind != .roomState else { return false }
        let sentInClear: Bool = if case .red(code: .sentInClear) = event.lazyProvider.getShields(strict: false) { true } else { false }
        return !MobilePlaintextEventPolicy.shows(roomEncrypted: room.isEncrypted, sentInClear: sentInClear)
    }

    private func botMetadata(_ event: EventTimelineItem, uniqueID: String, content: RowContent, kind: ChatItem.Kind,
                             versionJSON: String?, latestJSON: () -> String?) -> ItemMapperBotParseCache.Value {
        let acceptsBotMetadata: Bool = switch kind {
        case .notice, .message, .image: true
        default: false
        }
        guard room.isEncrypted == false,
              room.context.kind != .appBot || room.confirmedAppBot == event.sender,
              room.catalogBotUserIDs.contains(event.sender),
              acceptsBotMetadata,
              let versionJSON else { return .init(botAPI: nil, appBotMeta: nil) }
        let key = ItemMapperBotParseCache.Key(
            uniqueID: uniqueID, body: content.body, isEdited: content.isEdited, roomIsEncrypted: room.isEncrypted,
            sender: event.sender, event: ChatEventRef(event.eventOrTransactionId), timestamp: event.timestamp,
            kind: kind, envelope: Data(versionJSON.utf8))
        return botParseCache.value(for: key) {
            guard let raw = latestJSON() else { return .init(botAPI: nil, appBotMeta: nil) }
            if case .notice = kind { return .init(botAPI: nil, appBotMeta: raw) }
            return .init(botAPI: BotAPIMessage.parse(latestJSON: raw, authorization: .init(
                expectedCatalogBotUserID: event.sender, itemSender: event.sender, roomIsEncrypted: false)), appBotMeta: nil)
        }
    }

    private func privateCosGreeting(_ content: TimelineItemContent, body: String, sender: String) -> PrivateCosGreeting? {
        guard room.context.isCompanyPrivateCos, case let .msgLike(m) = content,
              case let .message(msg) = m.kind, case let .text(text) = msg.msgType,
              let formatted = text.formatted, case .html = formatted.format else { return nil }
        return PrivateCosGreeting.parse(sender: sender, body: body, format: "org.matrix.custom.html", formattedBody: formatted.body)
    }

    static func formattedHTML(_ content: TimelineItemContent) -> String? {
        guard case let .msgLike(m) = content, case let .message(msg) = m.kind else { return nil }
        let formatted: FormattedBody? = switch msg.msgType {
        case let .text(v): v.formatted
        case let .notice(v): v.formatted
        case let .emote(v): v.formatted
        default: nil
        }
        guard let formatted, case .html = formatted.format, !formatted.body.isEmpty else { return nil }
        return formatted.body
    }

    private static func isTokenParked(_ state: EventSendState?) -> Bool {
        if case let .sendingFailed(.expiredAccessToken, false)? = state { return true }
        return false
    }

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

// MARK: - SDK Value Conversions

extension ChatDiff {
    init(_ diff: TimelineDiff, mapping map: (TimelineItem) -> ChatItem) {
        switch diff {
        case let .append(v): self = .append(v.map(map))
        case .clear: self = .clear
        case let .pushFront(v): self = .pushFront(map(v))
        case let .pushBack(v): self = .pushBack(map(v))
        case .popFront: self = .popFront
        case .popBack: self = .popBack
        case let .insert(i, v): self = .insert(index: Int(i), item: map(v))
        case let .set(i, v): self = .set(index: Int(i), item: map(v))
        case let .remove(i): self = .remove(index: Int(i))
        case let .truncate(n): self = .truncate(length: Int(n))
        case let .reset(v): self = .reset(v.map(map))
        }
    }
}

extension ChatEventRef {
    init(_ id: EventOrTransactionId) {
        switch id {
        case let .eventId(id): self = .event(id)
        case let .transactionId(id): self = .transaction(id)
        }
    }
}

extension ChatDelivery {
    init(_ state: EventSendState?, isRemote: Bool) {
        let local: ChatDelivery? = switch state {
        case nil: nil
        case let .notSentYet(p)?: .sending(progress: p?.atumNormalizedFraction)
        case let .sendingFailed(_, r)?: .failed(isRecoverable: r)
        case let .sent(id)?: .sent(eventID: id)
        }
        self = ChatDelivery.resolve(local, isRemote: isRemote)
    }
}

extension MediaUploadProgress {
    var atumNormalizedFraction: Double? {
        let value = progress
        guard value.total > 0, value.current <= value.total else { return nil }
        let fraction = Double(value.current) / Double(value.total)
        return fraction.isFinite && (0...1).contains(fraction) ? fraction : nil
    }
}

extension ChatMedia {
    static func fromTimelineContent(_ content: TimelineItemContent) -> ChatMedia? {
        guard case let .msgLike(m) = content, case let .message(msg) = m.kind else { return nil }
        switch msg.msgType {
        case let .image(v):
            return ChatMedia(sourceHandle: v.source.toJson(), thumbnailSourceHandle: v.info?.thumbnailSource?.toJson(),
                             mimetype: v.info?.mimetype, filename: v.filename, isAnimated: v.info?.isAnimated == true, byteSize: v.info?.size)
        case let .file(v):
            return ChatMedia(sourceHandle: v.source.toJson(), thumbnailSourceHandle: v.info?.thumbnailSource?.toJson(),
                             mimetype: v.info?.mimetype, filename: v.filename, byteSize: v.info?.size)
        case let .video(v):
            return ChatMedia(sourceHandle: v.source.toJson(), thumbnailSourceHandle: v.info?.thumbnailSource?.toJson(),
                             mimetype: v.info?.mimetype, filename: v.filename, byteSize: v.info?.size, nativeKind: .video)
        case let .audio(v):
            let voice = v.voice != nil
            let seconds = voice ? (v.audio?.duration ?? v.info?.duration) : nil
            return ChatMedia(sourceHandle: v.source.toJson(), mimetype: v.info?.mimetype, filename: v.filename,
                             byteSize: v.info?.size, nativeKind: .audio, isVoice: voice,
                             voiceDurationMilliseconds: seconds.flatMap { Int(exactly: ($0 * 1000).rounded()) },
                             voiceWaveform: voice ? (v.audio?.waveform ?? []) : [])
        case .emote, .gallery, .notice, .text, .location, .other:
            return nil
        }
    }
}

extension ChatItem.Kind {
    init(_ virtual: VirtualTimelineItem) {
        switch virtual {
        case let .dateDivider(ts): self = .dayDivider(ChatItem.date(ts))
        case .readMarker: self = .readMarker
        case .timelineStart: self = .timelineStart
        }
    }

    static func isRoomState(_ content: TimelineItemContent) -> Bool {
        switch content {
        case .state, .callInvite, .rtcNotification, .roomMembership, .profileChange: true
        case .msgLike, .failedToParseMessageLike, .failedToParseState: false
        }
    }
}

extension ChatItem {
    static func date(_ milliseconds: UInt64) -> Date { Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000) }

    static func isLocalEcho(_ event: EventTimelineItem) -> Bool {
        let hasTxn: Bool = if case .transactionId = event.eventOrTransactionId { true } else { false }
        return isLocalEcho(originIsLocal: event.origin == .local, hasLocalSendState: event.localSendState != nil, hasTransactionID: hasTxn)
    }

    static func senderName(_ profile: ProfileDetails) -> String? {
        if case let .ready(name, _, _, _, _) = profile { return name } else { return nil }
    }

    static func senderAvatarURI(_ profile: ProfileDetails) -> String? {
        if case let .ready(_, _, avatarUrl, _, _) = profile { return avatarUrl } else { return nil }
    }

    static func reactions(_ values: [Reaction]) -> [ChatReaction] {
        values.map { ChatReaction(key: $0.key, senderIDs: $0.senders.map(\.senderId)) }
    }

    static func receiptUserIDs(_ receipts: [String: Receipt]) -> [String] {
        Delivery.receiptOrder(receipts.mapValues(\.timestamp))
    }

    static func relations(_ content: TimelineItemContent) -> (replyTo: String?, threadRoot: String?) {
        guard case let .msgLike(m) = content else { return (nil, nil) }
        return (m.inReplyTo?.eventId(), m.threadRoot)
    }
}
