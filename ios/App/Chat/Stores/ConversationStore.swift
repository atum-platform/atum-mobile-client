import AtumChat
import AtumNativeAPI
import AtumVoiceNote
import Foundation
import MatrixRustSDK
import Observation
import os.signpost
import UIKit

struct ConversationRoomInfo: Sendable {
    let roomID: String
    let title: String
    var context: RoomContext
    let knownNames: [String: String]
    let catalogBotUserIDs: Set<String>
    let languageCode: String
    var roomIsEncrypted: Bool? = nil
    var isMarkedUnread = false
    var shareActivity = true
    var threadRootID: String? = nil
    var companyChannelClaim: CompanyRoomClaim? = nil
    var roomMentionAuthority = false
    var confirmedMemberUserIDs: Set<String>? = nil

    fileprivate var confirmedBot: String? {
        guard context.agentUserIDs.count == 1, let bot = context.agentUserIDs.first,
              catalogBotUserIDs.contains(bot),
              BotAPIRichMessage.isConfirmedOneToOneBotRoom(
                kind: context.kind, ownUserID: context.ownUserID, expectedBotUserID: bot,
                confirmedMemberUserIDs: confirmedMemberUserIDs, isThread: threadRootID != nil
              ) else { return nil }
        return bot
    }

    fileprivate var mappingContext: RoomContext {
        var context = context
        context.knownAgentUserIDs = nil
        switch context.companyTurnScope {
        case let .channel(root, _): context.companyTurnScope = .channel(threadRoot: root, binding: nil)
        case .privateCos: context.companyTurnScope = .privateCos(binding: nil)
        case nil: break
        }
        return context
    }

    fileprivate var mappingAgentUserIDs: Set<String> {
        context.companyTurnScope == nil ? context.transientAgentUserIDs : []
    }
}

typealias ConversationTypingFactory = @MainActor (Room) -> any TypingControlling

@MainActor
final class ChatOpenTrace {
    private static let log = OSLog(subsystem: "com.atum.mobile", category: .pointsOfInterest)
    private let id = OSSignpostID(log: ChatOpenTrace.log)
    private var navigated = false, projectedRows = false

    init() { os_signpost(.event, log: Self.log, name: "Chat Open Requested", signpostID: id) }
    func markNavigation() { guard !navigated else { return }; navigated = true; os_signpost(.event, log: Self.log, name: "Chat Navigation", signpostID: id) }
    fileprivate func markFirstRows() { guard !projectedRows else { return }; projectedRows = true; os_signpost(.event, log: Self.log, name: "Chat First Usable Rows", signpostID: id) }
}

enum PendingComposerAction: Equatable { case focus(UUID) }
enum InitialChatTimelineState: Equatable { case waiting, cacheHit, cacheMiss, unavailable }

@MainActor
final class ConversationLocalMediaDraft {
    private var pending = [OutgoingChatAttachment]()
    private var matched = [String: OutgoingChatAttachment]()
    private var joining = Set<String>()
    private var abortedWhileJoining = Set<String>()
    private(set) var filesByDisplayID = [String: URL]()

    func append(_ values: [OutgoingChatAttachment]) {
        pending.append(contentsOf: values)
        joining.formUnion(values.map(\.id))
    }

    func didJoin(_ attachment: OutgoingChatAttachment) {
        joining.remove(attachment.id)
        if abortedWhileJoining.remove(attachment.id) != nil {
            Task { await AttachmentPreparer.shared.remove(attachment) }
        }
    }

    func didAbortVoice(rowID: String) {
        guard let attachment = matched[rowID], case .voice = attachment.kind else { return }
        matched[rowID] = nil
        filesByDisplayID[rowID] = nil
        if joining.contains(attachment.id) {
            abortedWhileJoining.insert(attachment.id)
        } else {
            Task { await AttachmentPreparer.shared.remove(attachment) }
        }
    }

    func removePending(ids: Set<String>) {
        joining.subtract(ids)
        abortedWhileJoining.subtract(ids)
        pending.removeAll { ids.contains($0.id) }
        for (rowID, value) in matched where ids.contains(value.id) {
            matched[rowID] = nil
            filesByDisplayID[rowID] = nil
        }
    }

    func match(rows: [ChatRow]) -> [String: URL] {
        guard !rows.isEmpty, !pending.isEmpty || !matched.isEmpty else { return filesByDisplayID }
        for row in rows where row.item.isLocalEcho && row.item.media != nil && matched[row.id] == nil {
            let candidates = pending.indices.filter { kindMatches(pending[$0], row: row) }
            let exact = candidates.first { factsMatch(pending[$0], row: row) }
            let hasFacts = row.item.media.map {
                $0.filename?.isEmpty == false || $0.mimetype?.isEmpty == false || $0.byteSize != nil
            } ?? false
            guard let index = exact ?? (!hasFacts && candidates.count == 1 ? candidates.first : nil) else { continue }
            let value = pending.remove(at: index)
            matched[row.id] = value
            filesByDisplayID[row.id] = URL(fileURLWithPath: value.filePath)
        }
        // A stable display ID can outlive its local echo. Switch to the SDK
        // once the remote event arrives, never while join can still fail.
        let settled = Set(rows.lazy.filter { !$0.item.isLocalEcho && $0.item.media != nil }.map(\.id))
        for (rowID, value) in matched where settled.contains(rowID) && !joining.contains(value.id) {
            matched[rowID] = nil
            filesByDisplayID[rowID] = nil
            Task { await AttachmentPreparer.shared.retireEcho(value) }
        }
        return filesByDisplayID
    }

    private func kindMatches(_ pending: OutgoingChatAttachment, row: ChatRow) -> Bool {
        switch (pending.kind, row.item.kind) {
        case (.image, .image): true
        case (.file, .file): row.item.media?.isVoice != true
        case (.voice, .file): row.item.media?.nativeKind == .audio || row.item.media?.isVoice == true
        default: false
        }
    }

    private func factsMatch(_ pending: OutgoingChatAttachment, row: ChatRow) -> Bool {
        guard let media = row.item.media else { return false }
        var compared = false
        if let name = media.filename, !name.isEmpty { compared = true; if name != pending.filename { return false } }
        if let mime = media.mimetype, !mime.isEmpty { compared = true; if mime != pending.mimetype { return false } }
        if let size = media.byteSize { compared = true; if size != pending.byteSize { return false } }
        return compared
    }
}

/// Lean `@Observable` room store wired directly to `RoomTimelineController` and pure policies.
@MainActor
@Observable
final class LiveConversationStore: ConversationStore {
    let roomID: String
    private(set) var kind: RoomKind
    private let originalTitle: String
    @ObservationIgnored var companyBotProvider: (() -> CompanyBotIdentity)?
    var companyBot: CompanyBotIdentity { companyBotProvider?() ?? .legacyFallback }
    var privateBot: CompanyBotIdentity? { info.context.isCompanyPrivateCos ? companyBot : nil }
    var title: String { privateBot?.displayName ?? originalTitle }
    let ownUserID: String
    private(set) var roomIsEncrypted: Bool?
    let mediaComposer: ChatMediaComposerState
    var voiceNoteEngine: VoiceNoteEngine?
    private(set) var hasSendInFlight = false
    private(set) var isAwaitingAnswer = false
    @ObservationIgnored private var sendHandoff = ComposerSendHandoff()
    @ObservationIgnored private var rowsSendInFlight = false

    var allowsVoiceNoteComposer: Bool {
        !isClosed && info.threadRootID == nil && info.context.companyTurnScope == nil
            && !info.context.isCompanyPrivateCos && kind != .appBot && editTarget == nil
    }
    var activeVoiceNoteController: RoomTimelineController? { controller }

    func enqueueVoiceAttachment(_ attachment: OutgoingChatAttachment,
                                on activeController: RoomTimelineController, room: Room,
                                isCurrent: @MainActor () -> Bool) async throws {
        let token = beginSendHandoff()
        var handedOff = false
        defer { if !handedOff { endSendHandoff(token) } }
        localMediaDraft.append([attachment])
        sendHandoff.dispatch(token, rows: snapshot.rows)
        do {
            let handle = try activeController.enqueueVoice(attachment, room: room, isCurrent: isCurrent)
            try await handle.join()
            localMediaDraft.didJoin(attachment)
            let nextLocalMedia = localMediaDraft.match(rows: snapshot.rows)
            if nextLocalMedia != localMediaFiles { localMediaFiles = nextLocalMedia }
            handedOff = true
            guard isCurrent() else { endSendHandoff(token); return }
            awaitSendEcho(token)
            typing?.messageSent()
            onMessageSent?()
            LiveFlowLog.send(outcome: "voice_queued", roomKind: info.context.kind.rawValue, roomID: roomID)
        } catch {
            localMediaDraft.removePending(ids: [attachment.id])
            localMediaFiles = localMediaDraft.filesByDisplayID
            await AttachmentPreparer.shared.remove(attachment)
            throw error
        }
    }

    let turnStop: AssistantTurnStopController
    private var hasTurnStopSnapshot = false
    var canPresentTurnStop: Bool { !isClosed && kind == .assistant && hasTurnStopSnapshot }
    private(set) var agentUserIDs: Set<String>
    private(set) var latestAnswerFallback: ChatSubscriptionFallback?
    private(set) var hasCompletedFirstAssistantReply = false
    private(set) var confirmedZeroOwnMessages = false
    private(set) var latestChatChipsBotRowID: String?
    @ObservationIgnored private var snapshotHasOwnMessage = false
    @ObservationIgnored private var cachedChatChipsBotUserID: String?
    private(set) var shareActivity: Bool

    // MARK: Published state

    private(set) var snapshot = Snapshot.empty
    private(set) var snapshotRevision: UInt64 = 0
    private(set) var transcript = TranscriptDerived.empty
    private(set) var rowOrderRevision: UInt64 = 0
    private(set) var isEmptyChat = false
    private(set) var agentWorking = false
    private(set) var agentScreenAskEventID: String?
    private(set) var workConsentNotice: WorkConsentNotice?
    private(set) var macCompanionNotice: MacCompanionBridgeNotice?
    private(set) var channelTurnRefreshRevision: UInt64 = 0
    @ObservationIgnored private var channelTurnRefresh = CompanyTurnBindingRefresh()
    private(set) var follow = FollowPolicy()
    private(set) var scrollRequest = ScrollRequest.initial
    private(set) var typingNames = [String]()
    @ObservationIgnored private var typingParticipants = [TypingParticipant]()
    private(set) var pagination = PaginationState.idle(hitTimelineStart: false)
    private(set) var actions = ChatActions.none
    private(set) var editTarget: String?
    private(set) var parsedBodies = [String: ParsedBody]()
    @ObservationIgnored private var parsedBodiesSource: ParsedBodiesSource?
    private struct ParsedBodiesSource: Equatable { let generation: UInt64; let revision: UInt64 }
    private(set) var localMediaFiles = [String: URL]()
    private(set) var mediaRetryGeneration: UInt64 = 0
    private var draftValue: String
    private(set) var draftHasText = false
    private(set) var draftIsEmpty = true
    private(set) var mentionQuery: String?
    private var replyTargetValue: String?
    private var bottomVisibleValue = false

    var draft: String {
        get { draftValue }
        set {
            guard newValue != draftValue else { return }
            draftValue = newValue; draftState.draft = newValue
            draftDidChange(); mentionPicks.draftChanged(to: newValue); mediaComposer.draftDidChange()
            lastDraftEditAt = ProcessInfo.processInfo.systemUptime
            typing?.draftChanged(newValue)
        }
    }

    private(set) var composerFocusRequest: UInt64 = 0
    var pendingComposerAction: PendingComposerAction?
    var searchTargetEventID: String?

    func consumeComposerAction(_ action: PendingComposerAction) -> Bool {
        guard info.threadRootID == nil, pendingComposerAction == action else { return false }
        pendingComposerAction = nil; return true
    }

    func pickStarter(_ text: String) { draft = text; composerFocusRequest &+= 1 }

    // MARK: Mentions

    private var roomCandidates = [MentionCandidate]()
    var mentionCandidates: [MentionCandidate] { companyBot.decorate(roomCandidates) }
    private(set) var canMentionRoom = false
    @ObservationIgnored private var roomMentionPowerTask: Task<Void, Never>?
    @ObservationIgnored private var mentionPicks = MentionLedger()

    func setMentionCandidates(_ candidates: [MentionCandidate]) {
        guard candidates != roomCandidates else { return }
        roomCandidates = candidates
    }

    var mentionSuggestions: [MentionCandidate] {
        mentionQuery.map { MentionRules.suggestions(for: $0, in: mentionCandidates) } ?? []
    }

    private var isCompanyChannel: Bool { if case .channel = info.context.companyTurnScope { true } else { false } }

    private var roomMentionAudience: Int? {
        guard !mentionCandidates.isEmpty else { return nil }
        let machines = (info.context.knownAgentUserIDs ?? []).union(info.catalogBotUserIDs).union(info.context.agentUserIDs)
        return mentionCandidates.count { !machines.contains($0.userID) }
    }

    var roomMentionScope: RoomMentionRules.Scope {
        #if DEBUG
        if scriptedChannelMention {
            return .init(isCompanyChannel: true, hasAuthority: true, canNotifyRoom: canMentionRoom, audience: roomMentionAudience)
        }
        #endif
        return .init(isCompanyChannel: isCompanyChannel, hasAuthority: info.roomMentionAuthority,
                     canNotifyRoom: canMentionRoom, audience: roomMentionAudience)
    }

    var offersRoomMention: Bool { mentionQuery.map { RoomMentionRules.offersSuggestion(for: $0, scope: roomMentionScope) } ?? false }

    private func observeRoomMentionPermission(in room: Room, generation: UInt64) {
        guard ComposerRules.offersMentions(kind: kind), isCompanyChannel, info.roomMentionAuthority else { return }
        let (updates, handle) = RoomMentionMatrix.permissionUpdates(in: room)
        roomMentionPowerTask = Task { [weak self] in
            defer { handle.cancel() }
            for await _ in updates {
                guard let self, self.generation == generation, !self.isClosed, !Task.isCancelled else { break }
                await self.refreshRoomMentionPermission()
            }
        }
    }

    private func refreshRoomMentionPermission() async {
        let opened = generation
        let available: Bool = if isAttached, let room, ComposerRules.offersMentions(kind: kind),
                                 isCompanyChannel, info.roomMentionAuthority {
            await RoomMentionMatrix.canNotify(in: room)
        } else { false }
        guard generation == opened, !isClosed, !Task.isCancelled else { return }
        canMentionRoom = available
    }

    func pickRoomMention() async {
        let original = draftValue, opened = generation
        await refreshRoomMentionPermission()
        guard generation == opened, !isClosed, !Task.isCancelled, draftValue == original, offersRoomMention,
              let inserted = RoomMentionRules.insert(into: original, scope: roomMentionScope) else { return }
        draft = inserted
    }

    #if DEBUG
    @ObservationIgnored private var scriptedChannelMention = false
    func scriptRoomMentionPermission(_ allowed: Bool) { scriptedChannelMention = allowed; canMentionRoom = allowed }
    #endif

    func pickMention(_ candidate: MentionCandidate) {
        guard let inserted = MentionRules.insert(candidate, among: mentionCandidates, into: draftValue) else { return }
        draft = inserted.draft
        mentionPicks.register(token: inserted.token, userID: candidate.userID)
    }

    func restoreDraft(_ text: String) {
        guard text != draftValue else { return }
        draftValue = text; draftState.draft = text
        draftDidChange(); mentionPicks.draftChanged(to: text)
    }

    private func draftDidChange() {
        let hasText = ComposerRules.canSend(draftValue)
        if hasText != draftHasText { draftHasText = hasText }
        if draftValue.isEmpty != draftIsEmpty { draftIsEmpty = draftValue.isEmpty }
        let query = editTarget == nil && ComposerRules.offersMentions(kind: kind) ? MentionRules.activeQuery(in: draftValue) : nil
        if query != mentionQuery { mentionQuery = query }
    }

    private func syncDraftMirrors() {
        var changed = false
        if draftState.editTarget != editTarget { editTarget = draftState.editTarget; changed = true }
        if draftState.replyTarget != replyTargetValue { replyTargetValue = draftState.replyTarget }
        if draftState.draft != draftValue { draftValue = draftState.draft; mentionPicks.draftChanged(to: draftValue); changed = true }
        if changed { draftDidChange() }
    }

    var replyTarget: String? {
        get { replyTargetValue }
        set { draftState.setReplyTarget(newValue); syncDraftMirrors() }
    }

    var bottomVisible: Bool {
        get { bottomVisibleValue }
        set { guard newValue != bottomVisibleValue else { return }; bottomVisibleValue = newValue; runReadStep(now: clock()) }
    }

    func markedUnreadChanged(_ marked: Bool) {
        guard info.threadRootID == nil else { return }
        let now = clock(); read.setMarkedUnread(marked, now: Self.seconds(now)); runReadStep(now: now)
    }

    struct UnsentSend: Equatable {
        var text: String
        var replyToEventID: String?
        var attachments: [OutgoingChatAttachment] = []
        func discardAttachments() { attachments.forEach { a in Task { await AttachmentPreparer.shared.remove(a) } } }
    }

    @ObservationIgnored var onUnsentAfterClose: (@MainActor (UnsentSend) -> Void)?
    @ObservationIgnored var attachmentCapability: (@MainActor () -> ChatAttachmentCapability)?
    @ObservationIgnored var onRosterTimeline: (@MainActor (Timeline) -> Void)?
    @ObservationIgnored var onMessageSent: (@MainActor () -> Void)?
    @ObservationIgnored var aiConsentDispatch: (@MainActor (RoomContext) async -> AIProviderConsentDispatch)?
    @ObservationIgnored var allowsOrdinarySend: NativeDispatchGate?

    var aiConsentContext: RoomContext { _ = contextRevision; return info.context }
    private var contextRevision: UInt64 = 0
    var admitsWorkConsent: Bool { _ = contextRevision; return kind == .assistant && info.context.admitsWorkConsent }

    #if DEBUG
    @ObservationIgnored var scriptedReport: (@MainActor (ReportPolicy.Request) -> Bool)?
    #endif

    // MARK: Internal & Private State

    private enum PageRequest: Equatable { case scroll, background, search }

    @ObservationIgnored private let history: HistoryLoading
    @ObservationIgnored private var draftState: DraftState
    @ObservationIgnored private var followPolicy = FollowPolicy()
    @ObservationIgnored private var read = ReadPolicy()
    @ObservationIgnored private var pager = PaginationPolicy()
    @ObservationIgnored private var projected: ProjectedTimeline?
    @ObservationIgnored private var handoverRows: [ChatRow]?
    @ObservationIgnored private var mergedRows: [ChatRow]?
    @ObservationIgnored private var replacesIdentityProjection = false
    @ObservationIgnored private var localChange: SnapshotChange?
    @ObservationIgnored private var retryingIDs = Set<String>()
    @ObservationIgnored private var isAttached = false
    @ObservationIgnored private var receivedFirstProjection = false
    @ObservationIgnored private var typingIsActive = false
    @ObservationIgnored private var pageInFlight: PageRequest?
    @ObservationIgnored private var pageFailedAt: Date?
    @ObservationIgnored private var prefetchedPages = 0
    @ObservationIgnored private var requestedReplyFetches = Set<String>()
    @ObservationIgnored private var info: ConversationRoomInfo
    @ObservationIgnored private var makeTyping: ConversationTypingFactory?
    @ObservationIgnored private let localMediaDraft: ConversationLocalMediaDraft
    @ObservationIgnored private var typing: (any TypingControlling)?
    @ObservationIgnored private var lastDraftEditAt: TimeInterval?
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var scrollReasonHint: (reason: AtumDiagnostics.ScrollReason, at: Date)?
    @ObservationIgnored private var controller: RoomTimelineController?
    @ObservationIgnored private var mapperInfo: ConversationRoomInfo
    @ObservationIgnored private var mappedSenderIDs = Set<String>()
    @ObservationIgnored private var searchPage: Task<ChatHistorySearch.Page, Never>?
    @ObservationIgnored private var closingController: RoomTimelineController?
    @ObservationIgnored private var identityAliases = [String: String]()
    @ObservationIgnored private var room: Room?
    @ObservationIgnored var roomIsCurrent: (@MainActor () -> Bool)?
    @ObservationIgnored private var roomMembershipHandle: TaskHandle?
    @ObservationIgnored private var chatChipsSignalHandle: TaskHandle?
    @ObservationIgnored private var chatChipsSignalTask: Task<Void, Never>?
    @ObservationIgnored private var encryptionRefresh: Task<Void, Never>?
    @ObservationIgnored var openTrace: ChatOpenTrace?
    private(set) var initialTimelineState = InitialChatTimelineState.waiting
    private var generation: UInt64 = 0
    @ObservationIgnored private var lastSequence: UInt64 = 0
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored private var sendTail: Task<Void, Never>?
    @ObservationIgnored private var heldRetry: Task<Void, Never>?
    @ObservationIgnored private var heldRetryAttempt = 0
    @ObservationIgnored private var readWake: Task<Void, Never>?
    @ObservationIgnored private var pageWake: Task<Void, Never>?
    @ObservationIgnored private var noAnswerWake: Task<Void, Never>?
    @ObservationIgnored private var noAnswerDeadline: Date?
    @ObservationIgnored private var rebuildsAfterFailure = 0
    @ObservationIgnored private var lastTapID: String?
    @ObservationIgnored private var tapRowShown = false
    @ObservationIgnored private var tapTypingShown = false
    @ObservationIgnored private var tapSeenShown = false
    @ObservationIgnored private var publishedFirstSnapshot = false

    func setShareActivity(_ sharing: Bool) { shareActivity = sharing; typing?.setShareActivity(sharing) }

    init(info: ConversationRoomInfo, draft: String = "", history: HistoryLoading = .onScroll,
         mediaComposer: ChatMediaComposerState = ChatMediaComposerState(),
         localMediaDraft: ConversationLocalMediaDraft = ConversationLocalMediaDraft(),
         turnStop: AssistantTurnStopController = AssistantTurnStopController(),
         makeTyping: ConversationTypingFactory? = nil,
         clock: @escaping @Sendable () -> Date = { Date() }) {
        roomID = info.roomID; kind = info.context.kind; originalTitle = info.title
        ownUserID = info.context.ownUserID
        roomIsEncrypted = info.roomIsEncrypted == true ? true : nil
        agentUserIDs = info.context.agentUserIDs; shareActivity = info.shareActivity
        self.info = info; mapperInfo = info; self.history = history
        self.mediaComposer = mediaComposer; self.localMediaDraft = localMediaDraft
        self.turnStop = turnStop; self.makeTyping = makeTyping; self.clock = clock
        draftValue = draft; draftState = DraftState(draft: draft)
        localMediaFiles = localMediaDraft.filesByDisplayID
        if info.threadRootID == nil { read.setMarkedUnread(info.isMarkedUnread, now: Self.seconds(clock())) }
        actions = ChatActions(
            retrySend: { [weak self] in self?.retrySend($0) },
            deleteSend: { [weak self] in self?.deleteSend($0) },
            copy: { [weak self] in self?.copy($0) },
            reply: { [weak self] in self?.reply(to: $0) },
            toggleReaction: { [weak self] in self?.toggleReaction($0, key: $1) },
            delete: { [weak self] in self?.delete($0) },
            edit: { [weak self] in self?.beginEdit($0) },
            report: { [weak self] in await self?.report($0, reason: $1) ?? false },
            sendBotReply: { [weak self] in self?.sendBotReply($0) }
        )
        turnStop.onScheduleSettled = { [weak self] exec in
            guard let controller = self?.controller else { return }
            Task { await controller.settleSchedule(exec) }
        }
        draftDidChange()
        ProbeLog.mark(.chatOpened, id: LiveFlowLog.fingerprint(info.roomID))
    }

    // MARK: Room Identity & Scope Reconciliation

    @discardableResult
    func updateRoomInfo(_ updated: ConversationRoomInfo, makeTyping: ConversationTypingFactory? = nil) -> Bool {
        guard !isClosed, updated.roomID == roomID, updated.context.ownUserID == ownUserID else { return false }
        let scopeChanged = info.context.companyTurnScope != updated.context.companyTurnScope
        let namesChanged = info.knownNames != updated.knownNames
        let changedSenders = mapperInfo.mappingAgentUserIDs.symmetricDifference(updated.mappingAgentUserIDs)
            .union(mapperInfo.catalogBotUserIDs.symmetricDifference(updated.catalogBotUserIDs))
        let relevantSenders = updated.confirmedMemberUserIDs?.union(mappedSenderIDs)
        let encrypted = roomIsEncrypted == true || updated.roomIsEncrypted == true
            || room.map { RoomTimelineController.cachedEncryption(of: $0) == true } == true
        let effectiveUpdatedEncryption: Bool? = encrypted ? true : (room == nil ? updated.roomIsEncrypted : roomIsEncrypted)
        let mappingChanged = mapperInfo.mappingContext != updated.mappingContext
            || mapperInfo.confirmedBot != updated.confirmedBot
            || (mapperInfo.roomIsEncrypted == false) != (effectiveUpdatedEncryption == false)
            || (mapperInfo.languageCode != updated.languageCode && updated.context.kind == .appBot)
            || (relevantSenders.map { !$0.isDisjoint(with: changedSenders) } ?? !changedSenders.isEmpty)
        if info.confirmedMemberUserIDs != updated.confirmedMemberUserIDs || info.context.agentUserIDs != updated.context.agentUserIDs
            || info.catalogBotUserIDs != updated.catalogBotUserIDs || info.context.kind != updated.context.kind {
            chatChipsFactsRevision &+= 1
        }
        if encrypted, roomIsEncrypted != true {
            if mapperInfo.roomIsEncrypted == false { discardPlainProjection() }
            roomIsEncrypted = true
        }
        let previousContext = info.context
        info = updated
        if encrypted { info.roomIsEncrypted = true }
        if scopeChanged || mappingChanged { refreshAwaitingAnswer(); contextRevision &+= 1 }
        if let makeTyping { self.makeTyping = makeTyping }
        if botReplyRowID(in: transcript.contentRows) != transcript.botReplyRowID { refreshTranscript(inPlace: false) }
        refreshChatChipsMirrors()
        if !mappingChanged {
            if scopeChanged { revokeCompanyTurnPresentation(); publishSnapshot() }
            if namesChanged || scopeChanged, let typing = typing as? TypingController {
                typing.updateLabels(knownNames: updated.knownNames, agentUserIDs: updated.context.transientAgentUserIDs)
            }
            if scopeChanged || namesChanged { updateTimelinePresentation() }
            return false
        }
        let lostPrivateCos = previousContext.isCompanyPrivateCos && !updated.context.isCompanyPrivateCos
        if scopeChanged || lostPrivateCos { revokeCompanyTurnPresentation(removeGreeting: lostPrivateCos) }
        if previousContext.kind == .appBot && (updated.context.kind != .appBot || updated.context.agentUserIDs != previousContext.agentUserIDs) {
            draftState.dropBotReplies()
        }
        replacesIdentityProjection = true
        detach()
        mapperInfo = info; mapperInfo.roomIsEncrypted = effectiveUpdatedEncryption
        if kind != updated.context.kind { hasTurnStopSnapshot = false }
        kind = updated.context.kind; agentUserIDs = updated.context.agentUserIDs
        draftDidChange(); refreshLatestAnswerFallback(); refreshRowMirrors(inPlace: false)
        return true
    }

    func updateChannelThreadBinding(_ binding: CompanyTurnBinding?) {
        guard let rootID = info.threadRootID, case .channel = info.context.companyTurnScope else { return }
        if let binding { channelTurnRefresh.recordBinding(binding) }
        updateCompanyTurnScope(.channel(threadRoot: rootID, binding: binding))
    }

    func withdrawPrivateCosTurnBinding() {
        guard case .privateCos = info.context.companyTurnScope else { return }
        updateCompanyTurnScope(.privateCos(binding: nil))
    }

    private func updateCompanyTurnScope(_ scope: RoomContext.CompanyTurnScope) {
        guard info.context.companyTurnScope != scope else { return }
        info.context.companyTurnScope = scope; contextRevision &+= 1
        revokeCompanyTurnPresentation(); publishSnapshot(); updateTimelinePresentation()
    }

    private func revokeCompanyTurnPresentation(removeGreeting: Bool = false) {
        if let rows = projected?.snapshot.rows { projected?.snapshot.rows = SessionHandover.withoutCompanyTurnPresentation(rows, removeGreeting: removeGreeting) }
        handoverRows = handoverRows.map { SessionHandover.withoutCompanyTurnPresentation($0, removeGreeting: removeGreeting) }
        mergedRows = mergedRows.map { SessionHandover.withoutCompanyTurnPresentation($0, removeGreeting: removeGreeting) }
    }

    private func updateTimelinePresentation() {
        guard let controller else { return }
        Task { @MainActor [weak self] in
            guard let self, self.controller === controller else { return }
            await controller.updatePresentation(scope: self.info.context.companyTurnScope, knownNames: self.info.knownNames)
        }
    }

    // MARK: Follow & Geometry

    func handle(_ input: FollowInput) {
        if case .jumpTapped = input { searchTargetEventID = nil; scrollReasonHint = (.jump, clock()) }
        if case .opened = input { scrollReasonHint = (.open, clock()) }
        let now = clock()
        applyFollow(followPolicy.handle(input))
        if case let .geometry(_, distanceFromTop, viewportHeight, motion) = input,
           !runBackgroundPageIfNeeded(now: now), usesPager, receivedFirstProjection {
            handlePaginationDecision(pager.geometry(distanceFromTop: distanceFromTop, viewportHeight: viewportHeight,
                                                    userScrolling: motion == .user, now: Self.seconds(now)))
        }
    }

    private func applyFollow(_ command: FollowCommand) {
        if command != .none {
            scrollRequest = ScrollRequest(sequence: scrollRequest.sequence &+ 1, command: command)
            if case let .scrollToBottom(animated) = command {
                let reason = (scrollReasonHint.flatMap { clock().timeIntervalSince($0.at) < 2 ? $0.reason : nil }) ?? .follow
                scrollReasonHint = nil
                AtumDiagnostics.transcriptScrollToBottom(animated: animated, reason: reason)
            }
        }
        guard followPolicy.needsPublishing(over: follow) else { return }
        let wasFollowing = follow.isFollowing
        follow = followPolicy
        if follow.isFollowing != wasFollowing { AtumDiagnostics.transcriptFollowChanged(follow.isFollowing) }
    }

    // MARK: Composer & Row Actions

    func send() { send(memoryGate: nil) }

    func send(memoryGate: NativeDispatchGate?) {
        guard (memoryGate ?? allowsOrdinarySend)?() != false, memoryGate == nil || isAttached else { return }
        if editTarget == nil, !mediaComposer.items.isEmpty {
            guard mediaComposer.items.count <= MediaAttachmentPolicy.maximumItems else {
                mediaComposer.showTooMany()
                return
            }
            let cap = attachmentCapability?() ?? .resolve(kind: kind, isConversation: false, appTransport: nil)
            if let refusal = mediaComposer.sendRefusal(for: cap) { mediaComposer.showSendRefusal(refusal); return }
            if let attachments = mediaComposer.takeReadyAttachments(), let payload = draftState.takeMediaCaption() {
                typing?.messageSent(); syncDraftMirrors()
                enqueueAttachments(attachments, caption: payload.caption, replyToEventID: payload.replyToEventID, memoryGate: memoryGate)
                AtumDiagnostics.sendTapped(media: true, following: follow.isFollowing); scrollReasonHint = (.send, clock())
                return
            }
            if mediaComposer.isPreparing { return }
        }
        let outgoing = draftState.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !outgoing.isEmpty else { return }
        let isEdit = editTarget != nil
        let disposition = draftState.prepareSend(isAttached: isAttached, editItem: draftState.editTarget.flatMap { row($0)?.item }, kind: kind, now: clock())
        if !isEdit { mentionPicks.stage(text: outgoing) }
        typing?.messageSent()
        if ProbeLog.isEnabled {
            let tapID = UUID().uuidString
            lastTapID = tapID; tapRowShown = false; tapTypingShown = false; tapSeenShown = false
            ProbeLog.mark(.sendTapped, id: tapID)
        }
        AtumDiagnostics.sendTapped(media: false, following: follow.isFollowing); scrollReasonHint = (.send, clock())
        syncDraftMirrors()
        switch disposition {
        case .none: break
        case .held:
            localChange = .appendedAtEnd(count: 0, localEcho: true)
            applyFollow(followPolicy.handle(.appended(count: 0, localEcho: true)))
            publishSnapshot()
        case let .send(text, replyToEventID): enqueueSend(text: text, replyToEventID: replyToEventID, memoryGate: memoryGate)
        case let .edit(ref, text): performEdit(ref, text: text, memoryGate: memoryGate)
        }
    }

    // MARK: Bot API 1.3 Chips & Replies

    private var confirmedOneToOneBotUserID: String? { roomIsEncrypted == false ? info.confirmedBot : nil }
    var chatChipsBotUserID: String? { _ = chatChipsFactsRevision; return isClosed ? nil : confirmedOneToOneBotUserID }
    private var chatChipsFactsRevision: UInt64 = 0
    private(set) var chatChipsSignals = AppBotChatChipsSignalLedger()

    func chatChipsRoomEvidence(expectedBotUserID: String) -> AppBotChatChipsPolicy.RoomEvidence {
        _ = chatChipsFactsRevision
        return AppBotChatChipsPolicy.roomEvidence(
            isOpen: !isClosed && info.threadRootID == nil, ownUserID: ownUserID, expectedBotUserID: expectedBotUserID,
            confirmedMemberUserIDs: info.confirmedMemberUserIDs, liveBotUserID: chatChipsBotUserID, roomIsEncrypted: roomIsEncrypted)
    }

    func chatChipsSignalRevision(from botUserID: String) -> Int64? { chatChipsSignals.revision(from: botUserID) }

    func receiveChatChipsSignal(sender: String, eventIsEncrypted: Bool, contentJSON: String) {
        guard !isClosed else { return }
        var ledger = chatChipsSignals
        guard ledger.record(sender: sender, ownUserID: ownUserID, eventIsEncrypted: eventIsEncrypted,
                            roomIsEncrypted: roomIsEncrypted, contentJSON: contentJSON) else { return }
        chatChipsSignals = ledger
    }

    private func observeChatChipsSignals(in room: Room, generation: UInt64) {
        stopChatChipsSignals()
        guard info.threadRootID == nil else { return }
        let (signals, continuation) = AsyncStream.makeStream(of: ChatChipsSignalListener.Signal.self, bufferingPolicy: .bufferingNewest(16))
        chatChipsSignalHandle = room.subscribeToMessageLikeEvents(
            eventType: messageLikeEventTypeFromString(s: AppBotChatChipsSignal.eventType),
            listener: ChatChipsSignalListener(continuation: continuation))
        chatChipsSignalTask = Task { [weak self] in
            for await signal in signals {
                guard !Task.isCancelled, let self, self.generation == generation, !self.isClosed else { return }
                self.receiveChatChipsSignal(sender: signal.sender, eventIsEncrypted: signal.encrypted, contentJSON: signal.contentJSON)
            }
        }
    }

    private func stopChatChipsSignals() {
        chatChipsSignalHandle?.cancel(); chatChipsSignalHandle = nil
        chatChipsSignalTask?.cancel(); chatChipsSignalTask = nil
    }

    func botReplyRowID(in rows: [ChatRow]) -> String? {
        guard let bot = confirmedOneToOneBotUserID else { return nil }
        return BotAPIRichMessage.replyRowID(
            in: rows, kind: kind, ownUserID: info.context.ownUserID, expectedBotUserID: bot,
            confirmedMemberUserIDs: info.confirmedMemberUserIDs, isThread: info.threadRootID != nil)
    }

    func sendBotReply(_ text: String) {
        guard !isClosed, botReplyRowID(in: snapshot.rows) != nil else { return }
        switch draftState.prepareBotReply(text, isAppBot: kind == .appBot, isAttached: isAttached, now: clock()) {
        case .held:
            localChange = .appendedAtEnd(count: 0, localEcho: true)
            applyFollow(followPolicy.handle(.appended(count: 0, localEcho: true)))
            publishSnapshot()
        case let .send(trimmed, _): enqueueSend(text: trimmed, replyToEventID: nil, isBotReply: true)
        case .none, .edit: break
        }
    }

    func reply(to itemID: String) {
        guard let item = row(itemID)?.item, ChatItemRules.canReply(item), let eventID = item.eventID else { return }
        draftState.setReplyTarget(eventID); syncDraftMirrors()
    }
    func cancelReply() { draftState.cancelReply(); syncDraftMirrors() }
    func beginEdit(_ itemID: String) { guard let item = row(itemID)?.item, draftState.beginEdit(item, in: kind) else { return }; syncDraftMirrors() }
    func cancelEdit() { draftState.cancelEdit(); syncDraftMirrors() }

    func retrySend(_ itemID: String) {
        guard let item = row(itemID)?.item, let repair = Delivery.retry(for: item) else { return }
        act("retry") { [self] controller in
            guard await admitsQueuedDispatch(), self.controller === controller else {
                LiveFlowLog.send(outcome: "retry_consent_held", roomKind: info.context.kind.rawValue, roomID: roomID); return
            }
            if repair == .enableRoomQueue {
                retryingIDs.formUnion(displayRows.lazy.filter { $0.item.isOwn && $0.item.delivery == .failed(isRecoverable: true) }.map(\.id))
                publishLocalChange()
            }
            try await controller.repair(repair)
        }
    }

    func deleteSend(_ itemID: String) {
        if draftState.removeHeld(itemID) { publishLocalChange(); return }
        guard let item = row(itemID)?.item, let ref = Delivery.abortTarget(for: item) else { return }
        performAbort(ref, rowID: itemID)
    }

    func delete(_ itemID: String) {
        if draftState.removeHeld(itemID) { publishLocalChange(); return }
        guard let item = row(itemID)?.item else { return }
        if let ref = Delivery.abortTarget(for: item) { performAbort(ref, rowID: itemID); return }
        guard ChatItemRules.canDelete(item), let ref = item.eventOrTransactionId else { return }
        act("redact") { try await $0.redact(ref) }
    }

    func toggleReaction(_ itemID: String, key: String) {
        guard let item = row(itemID)?.item, ChatItemRules.canReact(item), let ref = item.eventOrTransactionId, !key.isEmpty else { return }
        act("reaction") { try await $0.toggleReaction(ref, key: key) }
    }

    private func performEdit(_ ref: ChatEventRef, text: String, memoryGate: NativeDispatchGate?) {
        let previous = sendTail
        sendTail = Task { @MainActor [self] in
            await previous?.value
            let context = info.context
            guard await admitsQueuedDispatch(),
                  (memoryGate ?? allowsOrdinarySend)?() != false,
                  let controller = controller ?? closingController else {
                sendRefused(text, replyToEventID: nil, roomKind: context.kind.rawValue); return
            }
            do { try await controller.edit(ref, text: text) }
            catch { sendRefused(text, replyToEventID: nil, roomKind: context.kind.rawValue) }
        }
    }

    private func performAbort(_ ref: ChatEventRef, rowID: String) {
        act("abort") { [self] controller in
            let wakesQueue = await admitsQueuedDispatch()
            try await controller.abort(ref, wakesQueue: wakesQueue && self.controller === controller)
            localMediaDraft.didAbortVoice(rowID: rowID)
            localMediaFiles = localMediaDraft.filesByDisplayID
        }
    }

    func restoreUnsent(_ item: UnsentSend) {
        guard !isClosed else { if let keep = onUnsentAfterClose { keep(item) } else { item.discardAttachments() }; return }
        if !item.text.isEmpty {
            restoreDraft(MobileComposerDraftPolicy.draftAfterRefusedSend(currentDraft: draftValue, sentBody: item.text, sameRoomOpen: true).draft)
        }
        if replyTargetValue == nil, editTarget == nil, let reply = item.replyToEventID { draftState.setReplyTarget(reply); syncDraftMirrors() }
        if !item.attachments.isEmpty {
            localMediaDraft.removePending(ids: Set(item.attachments.map(\.id)))
            localMediaFiles = localMediaDraft.filesByDisplayID
            mediaComposer.restore(item.attachments)
        }
    }

    func retryHeldDispatch() {
        guard !isClosed, isAttached, !draftState.pendingSends.isEmpty else { return }
        let flushed = draftState.flushPending(isAppBot: kind == .appBot, displayRows: displayRows, now: clock())
        publishLocalChange()
        dispatchPending(flushed)
    }

    private func dispatchDecision() async -> AIProviderConsentDispatch {
        guard let fence = aiConsentDispatch else { return .admit }
        let context = info.context
        let decision = await fence(context)
        // A thread may have acquired an assistant while consent was being read.
        return context == info.context ? decision : .restore
    }

    // Only an existing parked transaction can use this gate. Ordinary sends
    // and the transcript handover have separate lifetimes.
    var parkedTokenRecovered: (@MainActor () async -> Bool)?

    private func admitsParkedRetry(_ expected: UInt64) async -> Bool {
        guard generation == expected, !isClosed, let parkedTokenRecovered,
              await parkedTokenRecovered(), await admitsQueuedDispatch() else { return false }
        return generation == expected && !isClosed && roomIsCurrent?() == true && !Task.isCancelled
    }

    func admitsQueuedDispatch() async -> Bool { await dispatchDecision() == .admit }

    private func scheduleHeldRetry() {
        guard heldRetry == nil, !isClosed else { return }
        let delay = AIProviderConsentPolicy.heldRetryDelay(attempt: heldRetryAttempt)
        heldRetryAttempt += 1
        heldRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.heldRetry = nil; self.retryHeldDispatch()
        }
    }

    func copy(_ itemID: String) {
        guard let item = row(itemID)?.item else { return }
        let text = VoiceTranscriptPresentation.copyText(item) ?? item.body
        if !text.isEmpty { UIPasteboard.general.string = text }
    }

    // MARK: Report

    var nonPersonSenders: Set<String> { agentUserIDs.union(info.knownNames.keys).union(info.catalogBotUserIDs) }

    func report(_ itemID: String, reason: String?) async -> Bool {
        guard let item = row(itemID)?.item,
              let request = ReportPolicy.messageRequest(roomID: roomID, item: item, reason: reason, in: kind) else { return false }
        return await send(request)
    }

    func reportPerson(_ userID: String, reason: String?) async -> Bool {
        guard !nonPersonSenders.contains(userID),
              let request = ReportPolicy.personRequest(roomID: roomID, userID: userID, ownUserID: ownUserID,
                                                       kind: kind, items: snapshot.rows.map(\.item), reason: reason) else { return false }
        return await send(request)
    }

    private func send(_ request: ReportPolicy.Request) async -> Bool {
        guard !isClosed, request.roomID == roomID else { return false }
        #if DEBUG
        if room == nil, let scriptedReport { return scriptedReport(request) }
        #endif
        guard let room else { return false }
        do {
            switch request.target {
            case let .event(id): try await room.reportContent(eventId: id, reason: request.reason)
            case .room: try await room.reportRoom(reason: request.reason)
            }
            return true
        } catch { return false }
    }

    // MARK: Search Pagination & Parse Lookup

    var timelineGeneration: UInt64 { generation }
    private var reachedTimelineStart: Bool { pagination == .idle(hitTimelineStart: true) }
    private var hasCurrentHistory: Bool { isAttached && receivedFirstProjection && reachedTimelineStart }
    private var usesPager: Bool { history == .onScroll && isAttached }
    private var displayRows: [ChatRow] { mergedRows ?? projected?.snapshot.rows ?? [] }
    private func row(_ id: String) -> ChatRow? { snapshot.rows.first { $0.id == id } }

    func loadOlderPageForSearch() async -> ChatHistorySearch.Page {
        guard !Task.isCancelled, !isClosed else { return .failed }
        let generation = generation
        let page = searchPage ?? {
            let task = Task { [weak self] () -> ChatHistorySearch.Page in
                guard let self else { return .failed }
                let result = await self.performSearchPage(generation: generation)
                if generation == self.generation { self.searchPage = nil }
                return result
            }
            searchPage = task
            return task
        }()
        let result = await page.value
        guard !isClosed else { return .failed }
        return generation == self.generation ? result : .timelineReplaced
    }

    private func performSearchPage(generation: UInt64) async -> ChatHistorySearch.Page {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while true {
            guard generation == self.generation, !isClosed, !Task.isCancelled, ContinuousClock.now < deadline else { return .failed }
            if controller != nil, reachedTimelineStart { return .loaded(hasMore: false) }
            if isAttached, pageInFlight == nil, pagination == .idle(hitTimelineStart: false) {
                pageInFlight = .search
                if usesPager { _ = pager.statusChanged(.paginating, now: Self.seconds(clock())) }
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let hitStart = controller != nil ? (try? await controller!.paginateBackwards(events: ChatHistorySearch.pageEvents)) : nil
        guard generation == self.generation, !isClosed else { return .failed }
        paginationFinished(hitTimelineStart: hitStart, now: clock())
        return hitStart.map { .loaded(hasMore: !$0) } ?? .failed
    }

    func parsedBody(for row: ChatRow) -> AttributedString? { parsed(for: row)?.attributed }
    func parsed(for row: ChatRow) -> ParsedBody? {
        guard let parsed = parsedBodies[row.id], parsed.matches(row.item) else { return nil }
        return parsed
    }

    // MARK: Lifecycle

    func setTurnStopAnnouncement(_ announce: (@MainActor (AssistantTurnStopController.Announcement) -> Void)?) {
        if !isClosed { turnStop.announce = announce }
    }

    static func resolveInitialEncryption(
        kind: RoomKind, cachedEncryption: Bool?, infoEncryption: Bool?, loadLatestEncryption: () async -> Bool?
    ) async -> Bool? {
        if cachedEncryption == true || infoEncryption == true { return true }
        guard kind == .appBot else { return cachedEncryption }
        return await loadLatestEncryption()
    }

    func attach(room: Room, isCurrent: @escaping @MainActor () -> Bool = { true }) async {
        await attachVerifiedRoom(room, isCurrent: isCurrent, verifiedPlain: false)
    }

    private func attachVerifiedRoom(_ room: Room, isCurrent: @escaping @MainActor () -> Bool, verifiedPlain: Bool) async {
        guard !isClosed, !Task.isCancelled, room.membership() == .joined, isCurrent() else { return }
        if initialTimelineState == .unavailable { initialTimelineState = .waiting }
        detach()
        self.room = room; roomIsCurrent = isCurrent; mapperInfo = info; mapperInfo.roomIsEncrypted = roomIsEncrypted
        generation &+= 1
        let generation = generation
        observeChatChipsSignals(in: room, generation: generation)
        let resolved = verifiedPlain ? false : await Self.resolveInitialEncryption(
            kind: info.context.kind, cachedEncryption: RoomTimelineController.cachedEncryption(of: room),
            infoEncryption: info.roomIsEncrypted, loadLatestEncryption: { await RoomTimelineController.encryption(of: room) })
        guard generation == self.generation, !isClosed, !Task.isCancelled, isCurrent(), room.membership() == .joined else { return }
        let isEncrypted = roomIsEncrypted == true || info.roomIsEncrypted == true
            || RoomTimelineController.cachedEncryption(of: room) == true ? true : resolved
        roomIsEncrypted = isEncrypted
        if isEncrypted == true { info.roomIsEncrypted = true }
        mapperInfo = info; mapperInfo.roomIsEncrypted = isEncrypted
        let mapperRoom = ItemMapperRoom(roomID: roomID, context: info.context, isEncrypted: isEncrypted, knownNames: [:],
                                        catalogBotUserIDs: info.catalogBotUserIDs, languageCode: info.languageCode, confirmedAppBot: info.confirmedBot)
        do {
            let controller = try await RoomTimelineController.make(
                room: room, mapperRoom: mapperRoom, generation: generation, aliases: identityAliases,
                knownNames: info.knownNames, threadRootID: info.threadRootID,
                parkedRetryAdmits: { [weak self] in await self?.admitsParkedRetry(generation) ?? false }, clock: clock)
            guard generation == self.generation, !isClosed, isCurrent(), !Task.isCancelled else { controller.close(); return }
            let initialSDKState = RoomTimelineController.cachedEncryption(of: room)
            roomMembershipHandle = room.subscribeToRoomInfoUpdates(listener: ConversationRoomListener { [weak self] encrypted in
                guard let self, self.generation == generation, !self.isClosed else { return }
                guard room.membership() == .joined else { self.detach(); return }
                guard isCurrent(), self.roomIsEncrypted != true else { return }
                let wasPlain = self.roomIsEncrypted == false
                if encrypted == true {
                    if wasPlain { self.discardPlainProjection() }
                    self.info.roomIsEncrypted = true; self.roomIsEncrypted = true; self.mapperInfo.roomIsEncrypted = true
                    guard wasPlain else {
                        _ = await self.controller?.updateEncryption(true)
                        return
                    }
                } else if encrypted == nil {
                    guard wasPlain, RoomTimelineController.cachedEncryption(of: room) == nil else { return }
                    self.discardPlainProjection()
                } else {
                    guard !wasPlain, RoomTimelineController.cachedEncryption(of: room) == false else { return }
                    self.roomIsEncrypted = false; self.info.roomIsEncrypted = false; self.mapperInfo.roomIsEncrypted = false
                    let needsReload = await self.controller?.updateEncryption(false) ?? false
                    guard needsReload, self.generation == generation, self.roomIsEncrypted == false else { return }
                }
                await self.attach(room: room, isCurrent: isCurrent)
            })
            guard room.membership() == .joined else { controller.close(); detach(); return }
            if isEncrypted == false, initialSDKState == true {
                controller.close(); info.roomIsEncrypted = true; await attach(room: room, isCurrent: isCurrent); return
            }
            startTyping(on: room)
            await install(controller, generation: generation, awaitingInitialBatch: true)
            guard generation == self.generation, !isClosed, !Task.isCancelled, isCurrent() else { return }
            if let timeline = controller.rosterTimeline { onRosterTimeline?(timeline) }
            observeRoomMentionPermission(in: room, generation: generation)
            if isEncrypted == nil, kind != .appBot || initialSDKState == false {
                refreshUnknownEncryption(in: room, generation: generation, isCurrent: isCurrent)
            }
        } catch {
            guard generation == self.generation, !isClosed, isCurrent() else { return }
            attachFailed(outcome: "open_failed")
        }
    }

    private func refreshUnknownEncryption(in room: Room, generation: UInt64, isCurrent: @escaping @MainActor () -> Bool) {
        encryptionRefresh = Task { @MainActor [weak self] in
            let encryption = await RoomTimelineController.encryption(of: room)
            guard let self, !Task.isCancelled, self.generation == generation, !self.isClosed, isCurrent(), let encryption else { return }
            self.encryptionRefresh = nil
            guard self.roomIsEncrypted != true, self.info.roomIsEncrypted != true else { return }
            if encryption {
                let wasPlain = self.roomIsEncrypted == false
                if wasPlain { self.discardPlainProjection() }
                self.roomIsEncrypted = true; self.info.roomIsEncrypted = true; self.mapperInfo.roomIsEncrypted = true
                if wasPlain { await self.attach(room: room, isCurrent: isCurrent) }
                else { _ = await self.controller?.updateEncryption(true) }
            } else {
                guard self.roomIsEncrypted == nil, RoomTimelineController.cachedEncryption(of: room) != true else { return }
                self.roomIsEncrypted = false; self.info.roomIsEncrypted = false; self.mapperInfo.roomIsEncrypted = false
                if await self.controller?.updateEncryption(false) == true, self.generation == generation, self.roomIsEncrypted == false {
                    await self.attachVerifiedRoom(room, isCurrent: isCurrent, verifiedPlain: true)
                }
            }
        }
    }

    func attach(source: any ChatTimelineSource) async {
        guard !isClosed else { return }
        detach()
        room = nil; roomIsCurrent = nil; roomIsEncrypted = info.roomIsEncrypted; mapperInfo = info
        generation &+= 1
        let controller = RoomTimelineController(source: source, roomID: roomID, context: info.context,
                                                generation: generation, echoAliases: identityAliases,
                                                knownNames: info.knownNames, clock: clock)
        await install(controller, generation: generation)
    }

    private func install(_ controller: RoomTimelineController, generation: UInt64, awaitingInitialBatch: Bool = false) async {
        guard generation == self.generation, !isClosed else { controller.close(); return }
        self.controller = controller; lastSequence = 0
        controller.onPublication = { [weak self] in self?.receive($0) }
        controller.onInitialBatch = { [weak self] pub in
            guard let self, self.generation == generation, !self.isClosed,
                  self.roomIsCurrent?() != false, self.initialTimelineState == .waiting else { return }
            self.initialTimelineState = pub.projected.snapshot.rows.contains { $0.item.kind.isEventContent } ? .cacheHit : .cacheMiss
        }
        controller.onPaginationStatus = { [weak self] in self?.paginationChanged($0) }
        controller.onTypingUserIDs = { [weak self] in self?.sourceTypingChanged($0) }
        controller.onFailure = { [weak self] in self?.timelineFailed() }
        isAttached = true; receivedFirstProjection = false; requestedReplyFetches.removeAll()
        setPagination(.idle(hitTimelineStart: false))
        pageInFlight = nil; pager = PaginationPolicy(); pageFailedAt = nil; prefetchedPages = 0
        draftState.resetRequeueIndex()
        let flushed = draftState.flushPending(isAppBot: kind == .appBot, displayRows: displayRows, now: clock())
        if !flushed.isEmpty { publishSnapshot() }
        refreshChatChipsMirrors(); dispatchPending(flushed)
        await controller.start(settledSchedules: turnStop.settledSchedules, awaitingInitialBatch: awaitingInitialBatch)
        guard generation == self.generation, !isClosed else { return }
        if !typingParticipants.isEmpty { await controller.setTyping(typingParticipants) }
    }

    func attachFailed(outcome: String = "open_no_room") {
        if initialTimelineState == .waiting { initialTimelineState = .unavailable }
        LiveFlowLog.timeline(outcome: outcome, roomID: roomID, count: draftState.pendingSends.count)
        if draftState.returnHeldSends(isAppBot: kind == .appBot) { syncDraftMirrors(); publishLocalChange() }
        mentionPicks.restoreStaged(in: draftValue)
    }

    func reloadAfterRecovery() async {
        guard let room else { return }
        await attach(room: room, isCurrent: roomIsCurrent ?? { true })
    }

    /// A replacement timeline can take time to arrive. Do not carry previously
    /// admitted plaintext through the handover after plain status is revoked.
    private func discardPlainProjection() {
        projected = nil
        handoverRows = nil
        mergedRows = nil
        parsedBodies.removeAll()
        parsedBodiesSource = nil
    }

    func detach() {
        agentScreenAskEventID = nil; workConsentNotice = nil; macCompanionNotice = nil
        generation &+= 1
        encryptionRefresh?.cancel(); encryptionRefresh = nil
        canMentionRoom = false; roomMentionPowerTask?.cancel(); roomMentionPowerTask = nil
        closeTimeline(); stopTyping()
        if mapperInfo.roomIsEncrypted == false {
            if let rows = projected?.snapshot.rows { projected?.snapshot.rows = SessionHandover.withoutBotMetadata(rows) }
            handoverRows = handoverRows.map(SessionHandover.withoutBotMetadata)
            mergedRows = mergedRows.map(SessionHandover.withoutBotMetadata)
        }
        if roomIsEncrypted == false { roomIsEncrypted = nil }
        if isAttached || handoverRows == nil { handoverRows = displayRows }
        handoverRows?.removeAll { $0.id == Projection.typingRowID }
        mergedRows?.removeAll { $0.id == Projection.typingRowID }
        projected?.snapshot.rows.removeAll { $0.id == Projection.typingRowID }
        isAttached = false; pageInFlight = nil; draftState.resetRequeueIndex()
        read.setBottomVisible(false, now: 0)
        publishSnapshot(); refreshChatChipsMirrors()
    }

    func resumeAfterReconnect() {
        mediaRetryGeneration &+= 1
        let now = clock(); pageFailedAt = nil
        if !runBackgroundPageIfNeeded(now: now), usesPager { handlePaginationDecision(pager.resume(now: Self.seconds(now))) }
    }

    func close() {
        guard !isClosed else { return }
        let heldReply = draftState.pendingSends.lazy.compactMap(\.replyToEventID).first
        draftState.endEdit()
        let returned = draftState.returnHeldSends(isAppBot: kind == .appBot)
        let fullyReadID: String? = if case let .fullyRead(eventID)? = read.leave(), isAttached { eventID } else { nil }
        isClosed = true; chatChipsFactsRevision &+= 1
        roomMembershipHandle?.cancel(); roomMembershipHandle = nil
        sendHandoff = ComposerSendHandoff(); isAwaitingAnswer = false
        heldRetry?.cancel(); heldRetry = nil
        if heldReply != nil, let reply = draftState.replyTarget, let keep = onUnsentAfterClose {
            keep(UnsentSend(text: "", replyToEventID: reply))
        }
        voiceNoteEngine?.cancel(); voiceNoteEngine = nil
        if info.threadRootID == nil { VoiceNotePlaybackCoordinator.shared.stopAll() }
        encryptionRefresh?.cancel(); encryptionRefresh = nil
        roomMentionPowerTask?.cancel(); roomMentionPowerTask = nil
        turnStop.onScheduleSettled = nil; turnStop.announce = nil
        searchPage?.cancel(); searchPage = nil
        syncDraftMirrors()
        if returned { publishLocalChange() }
        refreshSendInFlight(); refreshChatChipsMirrors(); stopTyping(); stopChatChipsSignals()
        readWake?.cancel(); pageWake?.cancel(); noAnswerWake?.cancel()
        guard let controller else { return }
        self.controller = nil; closingController = controller
        let pendingSends = sendTail
        Task { @MainActor [self] in
            await pendingSends?.value
            if let fullyReadID { try? await controller.sendReceipt(.fullyRead(eventID: fullyReadID)) }
            controller.close()
            if closingController === controller { closingController = nil }
        }
    }

    // MARK: Timeline Callbacks

    private func receive(_ publication: TimelinePublication) {
        var projected = publication.projected
        guard !isClosed, roomIsCurrent?() != false,
              projected.snapshot.generation == generation, projected.sequence > lastSequence else { return }
        lastSequence = projected.sequence
        if !publication.channelTurnItems.isEmpty, let claim = info.companyChannelClaim, let root = info.threadRootID,
           channelTurnRefresh.needsRefresh(for: publication.channelTurnItems, companyID: claim.companyID,
                                           channelID: claim.channelID, roomID: claim.roomID, threadRoot: root) {
            updateChannelThreadBinding(nil); channelTurnRefreshRevision &+= 1
        }
        if agentScreenAskEventID != publication.agentScreenAskEventID { agentScreenAskEventID = publication.agentScreenAskEventID }
        if workConsentNotice != publication.workConsentNotice { workConsentNotice = publication.workConsentNotice }
        if macCompanionNotice != publication.macCompanionNotice { macCompanionNotice = publication.macCompanionNotice }
        identityAliases = publication.echoAliases; mappedSenderIDs = publication.mappedSenderIDs; rebuildsAfterFailure = 0
        let parsedSource = ParsedBodiesSource(generation: projected.snapshot.generation, revision: publication.parsedRevision)
        let parsesChanged = parsedSource != parsedBodiesSource
        if parsesChanged {
            parsedBodiesSource = parsedSource
            switch publication.parsedBodiesUpdate {
            case let .full(all):
                parsedBodies = all
            case let .delta(updated, removed):
                if projected.snapshot.generation != snapshot.generation { parsedBodies.removeAll(keepingCapacity: true) }
                for id in removed { parsedBodies.removeValue(forKey: id) }
                for (id, parsed) in updated { parsedBodies[id] = parsed }
            }
        }
        let now = clock()
        let scopeIsCurrent = publication.companyTurnScope == info.context.companyTurnScope
        if !scopeIsCurrent {
            projected.snapshot.rows = SessionHandover.withoutCompanyTurnPresentation(projected.snapshot.rows)
            projected.changedRowIDs = nil
        }
        let hadMergedRows = mergedRows != nil, hadRetrying = !retryingIDs.isEmpty
        let hadHanding = !draftState.handing.isEmpty, wasReplacingIdentity = replacesIdentityProjection
        self.projected = projected
        let rows = projected.snapshot.rows
        let hasEventRows = rows.contains { $0.item.kind.isEventContent }
        if replacesIdentityProjection {
            let hasWorkingLine = rows.last.map { $0.id == Projection.typingRowID && ($0.item.progress != nil || !$0.item.body.isEmpty) } ?? false
            if hasEventRows || hasWorkingLine || reachedTimelineStart { finishIdentityHandover() }
        }
        localChange = nil
        if !retryingIDs.isEmpty {
            retryingIDs.subtract(projected.touchedItemIDs)
            retryingIDs.formIntersection(Set(rows.lazy.map(\.id)))
        }
        if let old = handoverRows {
            if let merged = SessionHandover.rows(displayed: old, incoming: rows, following: followPolicy.isFollowing) { mergedRows = merged }
            else { handoverRows = nil; mergedRows = nil }
        }
        draftState.settleHanding(rows, now: now)
        let followInput = FollowInput.from((!hasEventRows && mergedRows != nil) ? .inPlace : projected.snapshot.change)
        let rowsMutated = publication.rowsChanged || !scopeIsCurrent || hadMergedRows || mergedRows != nil
            || wasReplacingIdentity != replacesIdentityProjection || hadRetrying || hadHanding
        if publication.followsChanges, followInput != .inPlaceEdit || rowsMutated {
            applyFollow(followPolicy.handle(followInput))
        }
        let nextLocalMedia = localMediaDraft.match(rows: rows)
        if nextLocalMedia != localMediaFiles { localMediaFiles = nextLocalMedia }
        if rowsMutated || parsesChanged || snapshot.generation != projected.snapshot.generation || snapshot.change != projected.snapshot.change {
            let sameBase = !hadMergedRows && !hadHanding && !wasReplacingIdentity && snapshot.generation == projected.snapshot.generation
            publishSnapshot(incrementalChangedIDs: sameBase ? projected.changedRowIDs : nil)
        }
        runReadStep(now: now)
        for eventID in ChatReplyDetails.fetchRequests(rows: rows, alreadyRequested: requestedReplyFetches) {
            requestedReplyFetches.insert(eventID)
            if let controller { Task { await controller.fetchReplyDetails(eventID: eventID) } }
        }
        if !receivedFirstProjection {
            receivedFirstProjection = true; refreshChatChipsMirrors()
            if hasEventRows, pageInFlight == nil, usesPager { pager.deferForInitialPlacement(now: Self.seconds(now)) }
            else if !hasEventRows { startBackgroundPage(now: now) }
        }
        _ = runBackgroundPageIfNeeded(now: now)
        scheduleNoAnswer(projected.nextNoAnswerChange)
        if hasEventRows { openTrace?.markFirstRows() }
        markProbes(projected.snapshot)
    }

    private func paginationChanged(_ state: PaginationState) {
        let now = clock(); setPagination(state)
        if replacesIdentityProjection, receivedFirstProjection, state == .idle(hitTimelineStart: true) {
            finishIdentityHandover(); publishSnapshot()
        }
        guard usesPager, pageInFlight != .background, pageInFlight != .search else { return }
        handlePaginationDecision(pager.statusChanged(state, now: Self.seconds(now)))
    }

    private func paginationFinished(hitTimelineStart: Bool?, now: Date) {
        let finished = pageInFlight; pageInFlight = nil
        if hitTimelineStart == true {
            setPagination(.idle(hitTimelineStart: true))
            if replacesIdentityProjection, receivedFirstProjection { finishIdentityHandover(); publishSnapshot() }
        }
        var dispatched = false
        switch finished {
        case .scroll?:
            let s = Self.seconds(now)
            dispatched = handlePaginationDecision(hitTimelineStart.map { pager.requestFinished(hitTimelineStart: $0, now: s) } ?? pager.requestFailed(now: s))
        case .background?:
            pageFailedAt = hitTimelineStart == nil ? now : nil
            if usesPager { dispatched = handlePaginationDecision(pager.statusChanged(pagination, now: Self.seconds(now))) }
        case .search?:
            if usesPager { dispatched = handlePaginationDecision(pager.statusChanged(pagination, now: Self.seconds(now))) }
        case nil: break
        }
        if !dispatched { _ = runBackgroundPageIfNeeded(now: now) }
    }

    @discardableResult
    private func handlePaginationDecision(_ decision: PaginationPolicy.Decision) -> Bool {
        switch decision {
        case .none: return false
        case let .retry(at): schedulePageWake(at: Date(timeIntervalSinceReferenceDate: at)); return true
        case .request: startPaginateBackwards(events: PaginationPolicy.pageSize, kind: .scroll); return true
        }
    }

    @discardableResult
    private func startBackgroundPage(now: Date) -> Bool {
        guard isAttached, pageInFlight == nil, pagination == .idle(hitTimelineStart: false) else { return false }
        if usesPager { _ = pager.statusChanged(.paginating, now: Self.seconds(now)) }
        startPaginateBackwards(events: ConversationCore.pageSize, kind: .background)
        return true
    }

    @discardableResult
    private func runBackgroundPageIfNeeded(now: Date) -> Bool {
        guard isAttached, pageInFlight == nil, pagination == .idle(hitTimelineStart: false) else { return false }
        if let pageFailedAt, now < pageFailedAt.addingTimeInterval(ConversationCore.pageRetryDelay) { return false }
        if mergedRows != nil { return startBackgroundPage(now: now) }
        guard case let .whileFollowing(pages) = history, followPolicy.isFollowing, prefetchedPages < pages else { return false }
        prefetchedPages += 1
        return startBackgroundPage(now: now)
    }

    private func startPaginateBackwards(events: UInt16, kind: PageRequest) {
        pageInFlight = kind
        guard let controller else { paginationFinished(hitTimelineStart: nil, now: clock()); return }
        let generation = generation
        Task { @MainActor [weak self] in
            let hitStart = try? await controller.paginateBackwards(events: events)
            guard let self, generation == self.generation else { return }
            self.paginationFinished(hitTimelineStart: hitStart, now: self.clock())
        }
    }

    private func schedulePageWake(at date: Date) {
        pageWake?.cancel()
        pageWake = Task { @MainActor [weak self, clock] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSince(clock()))))
            guard !Task.isCancelled, let self else { return }
            let now = self.clock()
            if !self.runBackgroundPageIfNeeded(now: now), self.usesPager {
                self.handlePaginationDecision(self.pager.decide(now: Self.seconds(now)))
            }
        }
    }

    private func finishIdentityHandover() { handoverRows = nil; mergedRows = nil; replacesIdentityProjection = false }

    private func setPagination(_ state: PaginationState) {
        guard state != pagination else { return }
        pagination = state; refreshEmptyChat(); refreshChatChipsMirrors()
    }

    // MARK: Typing

    private func startTyping(on room: Room) {
        stopTyping()
        guard let makeTyping else { return }
        let controller = makeTyping(room)
        controller.setShareActivity(shareActivity)
        controller.onParticipantsChange = { [weak self] in self?.typingChanged($0) }
        typing = controller
        if !controller.participants.isEmpty { typingChanged(controller.participants) }
        if DraftTypingReplay.replays(draft: draftValue, lastEditAt: lastDraftEditAt, now: ProcessInfo.processInfo.systemUptime) {
            controller.draftChanged(draftValue)
        }
    }

    private func stopTyping() {
        typing?.onParticipantsChange = nil; typing?.close(); typing = nil; typingChanged([])
    }

    private func typingChanged(_ participants: [TypingParticipant]) {
        let participants = roomIsCurrent?() == false ? [] : participants
        guard participants != typingParticipants else { return }
        typingParticipants = participants
        let names = participants.compactMap(\.name)
        if names != typingNames { typingNames = names }
        let active = !participants.isEmpty || !names.isEmpty
        if !typingIsActive && active { applyFollow(followPolicy.handle(.typingShown)) }
        typingIsActive = active
        if ProbeLog.isEnabled, !participants.isEmpty, let tapID = lastTapID, !tapTypingShown {
            tapTypingShown = true; ProbeLog.mark(.typingShown, id: tapID)
        }
        guard let controller else { return }
        Task { [weak self] in
            guard let self, self.controller === controller, self.typingParticipants == participants else { return }
            await controller.setTyping(participants)
        }
    }

    private func sourceTypingChanged(_ userIDs: [String]) {
        let others = TypingNames.others(userIDs, ownUserID: info.context.ownUserID, isJoined: info.context.isJoined)
        typingChanged(TypingNames.participants(others, kind: kind, roomTitle: title, name: {
            MobileSenderLabelPolicy.label(senderID: $0, profileDisplayName: nil, knownNames: info.knownNames)
        }, isAgent: { info.context.transientAgentUserIDs.contains($0) }))
    }

    private func timelineFailed() {
        LiveFlowLog.timeline(outcome: "rebuild_after_failure", roomID: roomID, count: rebuildsAfterFailure)
        guard rebuildsAfterFailure < 2, let room else {
            if initialTimelineState == .waiting { attachFailed(outcome: "initial_publication_failed") }
            return
        }
        rebuildsAfterFailure += 1; detach()
        let expected = generation, isCurrent = roomIsCurrent ?? { true }
        Task { guard expected == generation else { return }; await attach(room: room, isCurrent: isCurrent) }
    }

    // MARK: Send Queue & Consent Fence

    private func dispatchPending(_ pending: [DraftState.PendingSend]) {
        for item in pending { enqueueSend(text: item.text, replyToEventID: item.isBotReply ? nil : item.replyToEventID, isBotReply: item.isBotReply) }
    }

    private func enqueueSend(text: String, replyToEventID: String?, isBotReply: Bool = false, memoryGate: NativeDispatchGate? = nil) {
        let token = beginSendHandoff()
        let previous = sendTail, roomID = roomID, roomKind = info.context.kind.rawValue
        sendTail = Task { @MainActor [self] in
            var handedOff = false
            defer { if !handedOff { endSendHandoff(token) } }
            await previous?.value
            @MainActor func botAudienceStillValid() -> Bool {
                guard !isBotReply || confirmedOneToOneBotUserID != nil else {
                    LiveFlowLog.send(outcome: "bot_reply_audience_changed", roomKind: info.context.kind.rawValue, roomID: roomID)
                    if draftState.sendRefused(text: text) { publishLocalChange() }
                    return false
                }
                return true
            }
            guard botAudienceStillValid() else { return }
            if aiConsentDispatch != nil, controller ?? closingController != nil {
                let decision: AIProviderConsentDispatch = (isClosed || !isAttached || draftState.pendingSends.isEmpty)
                    ? await dispatchDecision() : .hold
                switch decision {
                case .admit: break
                case .restore:
                    LiveFlowLog.send(outcome: "consent_held", roomKind: roomKind, roomID: roomID)
                    sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply); return
                case .hold:
                    guard !isClosed, memoryGate == nil else {
                        sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply); return
                    }
                    LiveFlowLog.send(outcome: "consent_unresolved_held", roomKind: roomKind, roomID: roomID)
                    draftState.holdSend(text: text, replyToEventID: replyToEventID, isBotReply: isBotReply, isAppBot: kind == .appBot, now: clock())
                    publishLocalChange(); scheduleHeldRetry(); return
                }
                if draftState.pendingSends.isEmpty { heldRetryAttempt = 0 }
            }
            guard botAudienceStillValid() else { return }
            guard (memoryGate ?? allowsOrdinarySend)?() != false, memoryGate == nil || (controller ?? closingController) != nil else {
                sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply); return
            }
            guard let controller = controller ?? closingController else {
                sendLostTimeline(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply); return
            }
            let people = mentionPicks.mentions(for: text)
            let mentions = OutgoingMentions(userIDs: people.userIDs, formattedHTML: people.formattedHTML,
                                            room: RoomMentionRules.requested(in: text, scope: roomMentionScope))
            do {
                sendHandoff.dispatch(token, rows: snapshot.rows)
                try await controller.send(text: text, replyToEventID: replyToEventID, mentions: mentions)
                handedOff = true; awaitSendEcho(token); mentionPicks.delivered(text: text); onMessageSent?()
                LiveFlowLog.send(outcome: replyToEventID == nil ? "queued" : "queued_reply", roomKind: roomKind, roomID: roomID)
            } catch {
                if memoryGate == nil, !isClosed, self.controller !== controller {
                    sendLostTimeline(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                } else {
                    sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                }
            }
        }
    }

    private func enqueueAttachments(_ attachments: [OutgoingChatAttachment], caption: String?,
                                    replyToEventID: String?, memoryGate: NativeDispatchGate?) {
        let tokens = attachments.map { _ in beginSendHandoff() }
        let previous = sendTail, roomID = roomID, roomKind = info.context.kind.rawValue
        sendTail = Task { @MainActor [self] in
            var submitted = 0
            defer { tokens.dropFirst(submitted).forEach(endSendHandoff) }
            await previous?.value
            for (index, attachment) in attachments.enumerated() {
                // Every upload can suspend while room membership or consent changes.
                guard await admitsQueuedDispatch() else {
                    restoreAttachments(Array(attachments[index...]), caption: index == 0 ? caption : nil,
                                       replyToEventID: index == 0 ? replyToEventID : nil, outcome: "media_consent_held")
                    return
                }
                // The catalog may have reclassified this room during the
                // consent check or while the previous attachment was joining.
                let cap = attachmentCapability?() ?? .resolve(kind: kind, isConversation: false, appTransport: nil)
                if let refusal = cap.sendRefusal(for: [attachment]) {
                    restoreAttachments(Array(attachments[index...]), caption: index == 0 ? caption : nil,
                                       replyToEventID: index == 0 ? replyToEventID : nil, outcome: "media_refused")
                    if !isClosed { mediaComposer.showSendRefusal(refusal) }
                    return
                }
                do {
                    guard (memoryGate ?? allowsOrdinarySend)?() != false,
                          let controller = controller ?? closingController else { throw CancellationError() }
                    localMediaDraft.append([attachment])
                    sendHandoff.dispatch(tokens[index], rows: snapshot.rows)
                    try await controller.send(attachment: attachment, caption: index == 0 ? caption : nil,
                                              replyToEventID: index == 0 ? replyToEventID : nil)
                    localMediaDraft.didJoin(attachment)
                    submitted += 1; awaitSendEcho(tokens[index])
                } catch {
                    restoreAttachments(Array(attachments[index...]), caption: index == 0 ? caption : nil,
                                       replyToEventID: index == 0 ? replyToEventID : nil, outcome: "media_refused")
                    return
                }
            }
            onMessageSent?()
            LiveFlowLog.send(outcome: "media_queued", roomKind: roomKind, roomID: roomID)
        }
    }

    private func restoreAttachments(_ attachments: [OutgoingChatAttachment], caption: String?, replyToEventID: String?, outcome: String) {
        let item = UnsentSend(text: caption ?? "", replyToEventID: replyToEventID, attachments: attachments)
        if isClosed {
            localMediaDraft.removePending(ids: Set(attachments.map(\.id)))
            if let keep = onUnsentAfterClose { keep(item) } else { item.discardAttachments() }
            LiveFlowLog.send(outcome: outcome + "_after_close", roomKind: info.context.kind.rawValue, roomID: roomID)
            return
        }
        restoreUnsent(item)
        LiveFlowLog.send(outcome: outcome, roomKind: info.context.kind.rawValue, roomID: roomID)
    }

    private func sendLostTimeline(_ text: String, replyToEventID: String?, roomKind: String, isBotReply: Bool = false) {
        guard !isClosed else { sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply); return }
        LiveFlowLog.send(outcome: "held_after_renewal", roomKind: roomKind, roomID: roomID)
        if isAttached {
            if !isBotReply || kind == .appBot { enqueueSend(text: text, replyToEventID: isBotReply ? nil : replyToEventID, isBotReply: isBotReply) }
            else if draftState.sendRefused(text: text) { publishLocalChange() }
            return
        }
        draftState.holdSend(text: text, replyToEventID: replyToEventID, isBotReply: isBotReply, requeueFront: true, isAppBot: kind == .appBot, now: clock())
        publishLocalChange()
    }

    private func sendRefused(_ text: String, replyToEventID: String?, roomKind: String, isBotReply: Bool = false) {
        if isBotReply && confirmedOneToOneBotUserID == nil {
            LiveFlowLog.send(outcome: "bot_reply_refused_dropped", roomKind: info.context.kind.rawValue, roomID: roomID)
            if draftState.sendRefused(text: text) { publishLocalChange() }
            return
        }
        guard !isClosed else {
            LiveFlowLog.send(outcome: "refused_kept_in_draft", roomKind: roomKind, roomID: roomID)
            onUnsentAfterClose?(UnsentSend(text: text, replyToEventID: replyToEventID))
            return
        }
        let outcome = MobileComposerDraftPolicy.draftAfterRefusedSend(currentDraft: draftValue, sentBody: text, sameRoomOpen: true)
        LiveFlowLog.send(outcome: "refused_restored", roomKind: roomKind, roomID: roomID)
        if draftState.sendRefused(text: text) { publishLocalChange() }
        restoreDraft(outcome.draft)
        if replyTargetValue == nil, editTarget == nil, let replyToEventID { draftState.setReplyTarget(replyToEventID); syncDraftMirrors() }
        mentionPicks.refused(text: text, draft: draftValue)
    }

    // MARK: Receipts & Timers

    private func runReadStep(now: Date) {
        let s = Self.seconds(now)
        read.setBottomVisible(bottomVisibleValue && isAttached, now: s)
        read.latestEventChanged(ReadPolicy.latestSettledEventID(in: displayRows.lazy.map(\.item), mainOnly: info.context.showsGroupThreads), now: s)
        runReadDue(now: now)
    }

    private func runReadDue(now: Date) {
        guard let deadline = read.nextDeadline else { return }
        let s = Self.seconds(now)
        guard s >= deadline else {
            readWake?.cancel()
            readWake = Task { @MainActor [weak self, clock] in
                try? await Task.sleep(for: .seconds(max(0, Date(timeIntervalSinceReferenceDate: deadline).timeIntervalSince(clock()))))
                guard !Task.isCancelled, let self else { return }
                self.runReadStep(now: self.clock())
            }
            return
        }
        guard case let .privateReceipt(eventID, _)? = read.tick(now: s) else { return }
        sendReceipt(mainEventID: info.context.showsGroupThreads ? eventID : nil)
    }

    private func sendReceipt(mainEventID: String? = nil) {
        guard let controller else {
            let now = clock(); read.finished(succeeded: false, clearedUnreadFlag: false, now: Self.seconds(now)); runReadDue(now: now); return
        }
        let roomID = roomID, roomKind = info.context.kind.rawValue, needsReceipt = read.inFlight != read.acknowledgedEventID, generation = generation
        let receipt = mainEventID.map { ChatReceipt.readMain(eventID: $0, isPrivate: !shareActivity) } ?? ShareActivityPreference.receipt(sharing: shareActivity)
        Task { @MainActor [weak self] in
            var succeeded = true
            do { if needsReceipt { try await controller.sendReceipt(receipt) } }
            catch { succeeded = false; LiveFlowLog.send(outcome: "read_failed", roomKind: roomKind, roomID: roomID) }
            guard let self else { return }
            var cleared = false
            if succeeded, generation == self.generation, self.roomIsCurrent?() != false, self.read.shouldClearUnreadAfterReceipt {
                do { try await controller.clearUnreadFlag(); cleared = true }
                catch { LiveFlowLog.send(outcome: "unread_clear_failed", roomKind: roomKind, roomID: roomID) }
            }
            let now = self.clock()
            self.read.finished(succeeded: succeeded, clearedUnreadFlag: cleared && generation == self.generation, now: Self.seconds(now))
            self.runReadDue(now: now)
        }
    }

    private func act(_ name: String, _ call: @escaping @MainActor (RoomTimelineController) async throws -> Void) {
        guard let controller else { LiveFlowLog.send(outcome: name + "_no_timeline", roomKind: info.context.kind.rawValue, roomID: roomID); return }
        let roomID = roomID, roomKind = info.context.kind.rawValue
        Task { @MainActor in
            do { try await call(controller) }
            catch { LiveFlowLog.send(outcome: name + "_failed", roomKind: roomKind, roomID: roomID) }
        }
    }

    private func scheduleNoAnswer(_ deadline: Date?) {
        guard deadline != noAnswerDeadline else { return }
        noAnswerDeadline = deadline; noAnswerWake?.cancel()
        guard let deadline, let controller else { return }
        noAnswerWake = Task { [weak self, clock] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSince(clock()))))
            guard !Task.isCancelled, let self, self.noAnswerDeadline == deadline else { return }
            self.noAnswerDeadline = nil
            await controller.tick()
        }
    }

    private func closeTimeline() {
        roomMembershipHandle?.cancel(); roomMembershipHandle = nil; stopChatChipsSignals()
        searchPage?.cancel(); searchPage = nil; controller?.close(); controller = nil
        readWake?.cancel(); pageWake?.cancel(); noAnswerWake?.cancel(); noAnswerDeadline = nil
    }

    // MARK: Snapshot Publication (Zero O(N) MainActor Equality Comparisons)

    private func publishLocalChange() { localChange = .inPlace; publishSnapshot() }

    private func composedSnapshot() -> Snapshot {
        let base = projected?.snapshot ?? .empty
        let held = draftState.heldRows(ownUserID: ownUserID)
        var rows = mergedRows ?? base.rows
        let generation = replacesIdentityProjection ? Snapshot.empty.generation : base.generation
        let hasStaleCompanyFooter = replacesIdentityProjection && rows.last?.id == Projection.typingRowID && rows.last?.item.companyTurn != nil
        guard generation != base.generation || mergedRows != nil || !held.isEmpty || localChange != nil
                || !retryingIDs.isEmpty || hasStaleCompanyFooter else { return base }
        if hasStaleCompanyFooter { rows.removeLast() }
        if !retryingIDs.isEmpty {
            for i in rows.indices where retryingIDs.contains(rows[i].id) && rows[i].delivery == .failed { rows[i].delivery = .sending }
        }
        if !held.isEmpty {
            let end = (rows.last?.item.kind).map { if case .typing = $0 { true } else { false } } == true ? rows.count - 1 : rows.count
            rows.insert(contentsOf: held, at: end)
        }
        if mergedRows != nil || !held.isEmpty { rows = Grouping.apply(to: rows, context: info.context, groupsRuns: false) }
        return Snapshot(rows: rows, change: localChange ?? (mergedRows != nil || hasStaleCompanyFooter ? .inPlace : base.change), generation: generation)
    }

    private func publishSnapshot(incrementalChangedIDs: Set<String>? = nil) {
        let isIncremental = incrementalChangedIDs != nil && !replacesIdentityProjection && mergedRows == nil
            && draftState.pendingSends.isEmpty && draftState.handing.isEmpty && retryingIDs.isEmpty
            && localChange == nil && projected?.snapshot.rows.count == snapshot.rows.count
        let next = isIncremental ? (projected?.snapshot ?? .empty) : composedSnapshot()
        if !isClosed, kind == .assistant,
           hasTurnStopSnapshot || next.rows.contains(where: { $0.item.kind.isEventContent || $0.item.progress?.isScheduled == true }) {
            turnStop.observe(AssistantTurnSignal.read(next.rows, kind: kind))
            if !hasTurnStopSnapshot { hasTurnStopSnapshot = true }
        }
        snapshot = next; snapshotRevision &+= 1
        rowsSendInFlight = VoiceNotePresentation.sendInFlight(next.rows)
        sendHandoff.observe(next.rows)
        refreshSendInFlight(); refreshAwaitingAnswer(); refreshLatestAnswerFallback()
        refreshRowMirrors(inPlace: isIncremental, changedRowIDs: isIncremental ? incrementalChangedIDs : nil)
    }

    private func refreshRowMirrors(inPlace: Bool, changedRowIDs: Set<String>? = nil) {
        refreshTranscript(inPlace: inPlace, changedRowIDs: changedRowIDs); refreshEmptyChat()
        let working = ChatScreen.agentWorking(snapshot.rows)
        if working != agentWorking { agentWorking = working; AtumDiagnostics.replyStreaming(started: working) }
        let completed = agentUserIDs.count == 1
            && FirstWinCompanionBridgePolicy.hasCompletedFirstReply(snapshot.rows.lazy.map(\.item), agent: agentUserIDs.first)
        if completed != hasCompletedFirstAssistantReply { hasCompletedFirstAssistantReply = completed }
        snapshotHasOwnMessage = snapshot.rows.contains { $0.item.isOwn }
        refreshChatChipsMirrors(forceRowScan: true)
    }

    private func refreshChatChipsMirrors(forceRowScan: Bool = false) {
        let zeroOwn = !isClosed && hasCurrentHistory && draftState.pendingSends.isEmpty && !sendHandoff.isPending && !snapshotHasOwnMessage
        if zeroOwn != confirmedZeroOwnMessages { confirmedZeroOwnMessages = zeroOwn }
        let bot = isClosed || !isAttached ? nil : confirmedOneToOneBotUserID
        if forceRowScan || bot != cachedChatChipsBotUserID {
            cachedChatChipsBotUserID = bot
            let botRowID = bot.flatMap { id in
                snapshot.rows.last { !$0.item.isOwn && !$0.item.isRedacted && $0.item.kind.isEventContent && $0.item.sender == id }?.id
            }
            if botRowID != latestChatChipsBotRowID { latestChatChipsBotRowID = botRowID }
        }
    }

    private func refreshTranscript(inPlace: Bool, changedRowIDs: Set<String>? = nil) {
        var next = inPlace
            ? TranscriptDerived(inPlaceFrom: transcript, rows: snapshot.rows, kind: kind,
                                botReplyRowID: { self.botReplyRowID(in: $0) },
                                changedRowIDs: changedRowIDs, rowOrderRevision: rowOrderRevision)
            : TranscriptDerived(rows: snapshot.rows, kind: kind,
                                botReplyRowID: { self.botReplyRowID(in: $0) },
                                rowOrderRevision: rowOrderRevision)
        if next.rowIDs != transcript.rowIDs {
            rowOrderRevision &+= 1
            next.rowOrderRevision = rowOrderRevision
        }
        next.contentRevision = transcript.contentRevision &+ 1
        transcript = next
    }

    private func refreshEmptyChat() {
        let empty = ChatScreen.isEmptyChat(rows: snapshot.rows, pagination: pagination)
        if empty != isEmptyChat { isEmptyChat = empty }
    }

    private func refreshLatestAnswerFallback() {
        let next = agentUserIDs.count == 1 ? ChatSubscriptionFallback.latestAnswer(snapshot.rows.lazy.map(\.item), agent: agentUserIDs.first) : nil
        if next != latestAnswerFallback { latestAnswerFallback = next }
    }

    private func refreshAwaitingAnswer() {
        let awaiting = !isClosed && VoiceNotePresentation.awaitingAnswer(snapshot.rows, context: info.context)
        if awaiting != isAwaitingAnswer { isAwaitingAnswer = awaiting }
    }

    private func refreshSendInFlight() {
        let inFlight = !isClosed && (rowsSendInFlight || sendHandoff.isPending)
        if inFlight != hasSendInFlight { hasSendInFlight = inFlight; refreshChatChipsMirrors() }
    }

    private func beginSendHandoff() -> UUID { let token = sendHandoff.began(); refreshSendInFlight(); return token }
    private func endSendHandoff(_ token: UUID) { sendHandoff.finish(token); refreshSendInFlight() }

    private func awaitSendEcho(_ token: UUID) {
        guard sendHandoff.contains(token) else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ConversationCore.handingGrace))
            guard let self, !self.isClosed, self.sendHandoff.contains(token) else { return }
            let hadHanding = !self.draftState.handing.isEmpty
            self.draftState.expireHanding(now: self.clock())
            self.endSendHandoff(token)
            if hadHanding && self.draftState.handing.isEmpty { self.publishSnapshot() }
        }
    }

    private func markProbes(_ snapshot: Snapshot) {
        guard ProbeLog.isEnabled else { return }
        if !publishedFirstSnapshot { publishedFirstSnapshot = true; ProbeLog.mark(.firstSnapshot, id: LiveFlowLog.fingerprint(roomID)) }
        guard let tapID = lastTapID else { return }
        if !tapRowShown {
            switch snapshot.change {
            case .appendedAtEnd(_, true), .mixed(_, true): tapRowShown = true; ProbeLog.mark(.sendRowShown, id: tapID)
            default: break
            }
        }
        if !tapSeenShown, snapshot.rows.contains(where: { if case .seen = $0.delivery { true } else { false } }) {
            tapSeenShown = true; ProbeLog.mark(.seenShown, id: tapID)
        }
    }

    private static func seconds(_ date: Date) -> TimeInterval { date.timeIntervalSinceReferenceDate }
}

private final class ChatChipsSignalListener: RoomMessageLikeEventsListener {
    struct Signal: Sendable { let sender: String; let encrypted: Bool; let contentJSON: String }
    let continuation: AsyncStream<Signal>.Continuation
    init(continuation: AsyncStream<Signal>.Continuation) { self.continuation = continuation }
    func onEvent(event: RoomMessageLikeEvent) {
        continuation.yield(.init(sender: event.sender, encrypted: event.encryptionInfo != nil, contentJSON: event.contentJson))
    }
}

private final class ConversationRoomListener: RoomInfoListener {
    private let update: @MainActor @Sendable (Bool?) async -> Void
    init(_ update: @escaping @MainActor @Sendable (Bool?) async -> Void) { self.update = update }
    func call(roomInfo: RoomInfo) {
        let encrypted: Bool? = switch roomInfo.encryptionState { case .encrypted: true; case .notEncrypted: false; case .unknown: nil }
        Task { @MainActor in await update(encrypted) }
    }
}
