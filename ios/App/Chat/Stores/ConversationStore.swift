import AtumChat
import AtumNativeAPI
import AtumVoiceNote
import Foundation
import MatrixRustSDK
import Observation
import os.signpost
import UIKit

// One open chat (plan §2.6): the frozen `ConversationStore` protocol on the
// SDK. The decisions live in `AtumChat.ConversationCore` (tested); this
// class mirrors its state for SwiftUI, owns the room's `TimelineController`
// and runs the core's effects. It holds its own `Room`, so a chat no longer
// depends on the roster rows, and it survives the session renewal that
// rebuilds the client every few minutes (`detach` / `attach`).

/// The facts the store needs to open a chat, decided by the app's room
/// classification (§2.7) when the person taps the row.
struct ConversationRoomInfo: Sendable {
    let roomID: String
    let title: String
    var context: RoomContext
    /// Server-authored names for agents and catalog bots (sender labels).
    let knownNames: [String: String]
    /// Catalog bot identities remain explicit even in a group room, where
    /// `RoomContext.agentUserIDs` is intentionally empty.
    let catalogBotUserIDs: Set<String>
    /// The app's copy language (`LiveDesign.locale`): a catalog bot's
    /// two-language notice shows the line in it (§4.2 item 3).
    let languageCode: String
    /// The authoritative encryption fact used by both the SDK mapper and the
    /// final app-bot action projection. Unknown fails closed.
    var roomIsEncrypted: Bool? = nil
    /// `RoomInfo.isMarkedUnread` when the chat opens. Subsequent room-list
    /// publications feed the store through `markedUnreadChanged`.
    var isMarkedUnread = false
    /// The owner's `io.atum.desktop.share_activity` at open (default true):
    /// public receipts and typing, or private receipts and no typing.
    var shareActivity = true
    /// TS-6b: the thread this store shows (its root's event ID); nil for the
    /// room's own timeline.
    var threadRootID: String? = nil
    /// Immutable directory claim for a focused Company channel thread.
    var companyChannelClaim: CompanyRoomClaim? = nil
    /// Decision 7: the platform authority desktop's `mentionRoom` asks for
    /// (channel owner or company owner/admin). Only read in a company channel.
    var roomMentionAuthority = false
    /// The roster's confirmed members. Keep directory decisions conservative
    /// while membership is unknown, and also consider senders in loaded history.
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

/// Builds the room's typing controller (WS3's `TypingController`, B10–B12)
/// on each session's `Room`: a token renewal replaces the client, so the
/// store makes a new one on every attach. Real signals only: the names come
/// from the room's typing listener.
typealias ConversationTypingFactory = @MainActor (Room) -> any TypingControlling

/// Correlates tap, route and first usable rows in Instruments. The signpost
/// carries only the generated ID, without room, account or event details.
@MainActor
final class ChatOpenTrace {
    private static let log = OSLog(subsystem: "com.atum.mobile", category: .pointsOfInterest)
    private let id = OSSignpostID(log: ChatOpenTrace.log)
    private var navigated = false
    private var projectedRows = false

    init() {
        os_signpost(.event, log: Self.log, name: "Chat Open Requested", signpostID: id)
    }

    func markNavigation() {
        guard !navigated else { return }
        navigated = true
        os_signpost(.event, log: Self.log, name: "Chat Navigation", signpostID: id)
    }

    fileprivate func markFirstRows() {
        guard !projectedRows else { return }
        projectedRows = true
        os_signpost(.event, log: Self.log, name: "Chat First Usable Rows", signpostID: id)
    }
}

enum PendingComposerAction: Equatable {
    case focus(UUID)
}

enum InitialChatTimelineState: Equatable {
    case waiting, cacheHit, cacheMiss, unavailable
}

/// Per-room local media identity that survives closing and reopening the
/// screen while SDK local echoes are still converging. It matches on the
/// attachment facts the echo carries; ambiguous same-kind items are never
/// paired by kind alone.
@MainActor
final class ConversationLocalMediaDraft {
    private var pending = [OutgoingChatAttachment]()
    private(set) var filesByDisplayID = [String: URL]()

    func append(_ values: [OutgoingChatAttachment]) { pending.append(contentsOf: values) }

    func removePending(ids: Set<String>) {
        pending.removeAll { ids.contains($0.id) }
    }

    func match(rows: [ChatRow]) -> [String: URL] {
        for row in rows where row.item.isLocalEcho && row.item.media != nil
            && filesByDisplayID[row.id] == nil {
            let candidates = pending.indices.filter { kindMatches(pending[$0], row: row) }
            let exact = candidates.filter { factsMatch(pending[$0], row: row) }
            let index: Int? = if exact.count == 1 {
                exact[0]
            } else if candidates.count == 1 {
                candidates[0]
            } else if !exact.isEmpty {
                // Exact duplicates render the same bytes; deterministic queue
                // order is safe while kind-only ambiguity is not.
                exact[0]
            } else {
                nil
            }
            guard let index else { continue }
            let value = pending.remove(at: index)
            filesByDisplayID[row.id] = URL(fileURLWithPath: value.filePath)
        }
        // A newly rebuilt timeline may publish an empty loading snapshot
        // before cached rows arrive. Do not erase the navigation handoff in
        // that gap; a real non-empty publication performs normal pruning.
        if !rows.isEmpty {
            let live = Set(rows.map(\.id))
            filesByDisplayID = filesByDisplayID.filter { live.contains($0.key) }
        }
        return filesByDisplayID
    }

    private func kindMatches(_ pending: OutgoingChatAttachment, row: ChatRow) -> Bool {
        switch (pending.kind, row.item.kind) {
        case (.image, .image), (.file, .file): true
        default: false
        }
    }

    private func factsMatch(_ pending: OutgoingChatAttachment, row: ChatRow) -> Bool {
        guard let media = row.item.media else { return false }
        var compared = false
        if let filename = media.filename, !filename.isEmpty {
            compared = true
            if filename != pending.filename { return false }
        }
        if let mimetype = media.mimetype, !mimetype.isEmpty {
            compared = true
            if mimetype != pending.mimetype { return false }
        }
        if let byteSize = media.byteSize {
            compared = true
            if byteSize != pending.byteSize { return false }
        }
        return compared
    }
}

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
    /// R17 VN2: a message from this device is still on its way (desktop's
    /// `sending`, which hides Record). Kept with the snapshot in `sync()`,
    /// from the tap (`sendHandoff`) until the server accepts it.
    private(set) var hasSendInFlight = false
    /// Anti-blip (2026-12-14): my assistant has not answered my newest
    /// question yet (`VoiceNotePresentation.awaitingAnswer`), so the mic
    /// stays away from the send to the answer instead of popping in between
    /// the server's accept and the agent's first typing signal.
    private(set) var isAwaitingAnswer = false
    /// The tap → local echo gap that `sendInFlight(rows)` cannot see.
    @ObservationIgnored private var sendHandoff = ComposerSendHandoff()
    @ObservationIgnored private var rowsSendInFlight = false

    var allowsVoiceNoteComposer: Bool {
        !isClosed && info.threadRootID == nil && info.context.companyTurnScope == nil
            && !info.context.isCompanyPrivateCos && kind != .appBot && editTarget == nil
    }

    /// REQ-VOICE-RETRY-LOST-ACK-01: the send goes through the account- and
    /// room-scoped journal, so a retry after a lost acknowledgement settles
    /// on the event already in history instead of starting a second turn.
    /// Consent (`admit`, then the REL-B2 fence) runs first on every call.
    func sendVoiceNote(_ draft: VoiceNoteDraft, journal: VoiceNoteSendJournal, room: Room,
                       matrix: LiveMatrixSession,
                       recoveryScope: VoiceNoteRecoveryScope,
                       protectedGeneration: @escaping @MainActor () -> Int64?,
                       admit: @escaping @MainActor (@escaping @MainActor () -> Bool) async throws -> VoiceNoteDeliveryAdmission,
                       isCurrent: @escaping @MainActor () -> Bool) async throws -> VoiceNoteSendResult {
        guard allowsVoiceNoteComposer, let controller, roomIsCurrent?() == true, isCurrent(),
              let note = draft.outgoing(filename: "Voice note.ogg")
        else { throw VoiceNoteMatrixError.unavailable }
        let opened = generation, epoch = matrix.sessionEpoch
        let current: @MainActor () -> Bool = { [weak self, weak controller] in
            guard let self, let controller else { return false }
            return self.allowsVoiceNoteComposer && self.controller === controller && self.generation == opened
                && matrix.sessionEpoch == epoch && matrix.runtime.ticket.session.userID == self.ownUserID
                && room.id() == self.roomID && room.ownUserId() == self.ownUserID && room.membership() == .joined
                && (self.kind != .assistant || room.activeMembersCount() == 2)
                && self.roomIsCurrent?() == true && isCurrent()
        }
        let roomID = roomID, sender = ownUserID
        let key = VoiceNoteSendKey(accountID: sender, roomID: roomID, draftID: draft.id)
        let outcome = try await VoiceNoteDeliveryCoordinator(journal: journal).deliver(draft, key: key, operations: .init(
            admit: { [weak self] in
                let admission = try await admit(current)
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                guard case .admitted = admission else { return admission }
                // REL-B2: a voice note meets the same dispatch fence as text.
                guard let self else { throw VoiceNoteMatrixError.unavailable }
                if let fence = self.aiConsentDispatch, await fence(self.info.context) != .admit {
                    throw VoiceNoteMatrixError.unavailable
                }
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                return admission
            },
            prepare: {
                let prepared = try VoiceNoteMatrixSend.prepare(note)
                return .init(ciphertext: prepared.ciphertext, descriptorJSON: try JSONEncoder().encode(prepared.descriptor))
            },
            upload: { bytes in
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                return try await matrix.uploadVoiceNoteMedia(bytes)
            },
            latestEvent: {
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                return try await matrix.captureHistory(roomID: roomID, from: nil, limit: 1).chunk.first?.event_id
            },
            reconcile: { boundary, id in
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                switch try await matrix.captureReconcile(roomID: roomID, sender: sender, match: .voiceNote(id),
                                                         boundary: boundary, isCurrent: current) {
                case let .found(eventID): return .found(eventID)
                case .absent: return .absent
                case .incomplete: return .incomplete
                }
            },
            isCurrent: current, recoveryScope: recoveryScope, protectedGeneration: protectedGeneration,
            submit: { media, provider, verifiedEncrypted, extra, observeEncryption, willSubmit in
                let descriptor = try JSONDecoder().decode(VoiceNoteMatrixSend.Descriptor.self, from: media.descriptorJSON)
                return try await VoiceNoteMatrixSend.send(
                    prepared: descriptor, metadata: note.metadata, filename: note.filename, provider: provider,
                    url: media.url, extra: extra, room: room, verifiedEncrypted: verifiedEncrypted,
                    isCurrent: current, readEncryption: {
                        let finalEncryption = try await matrix.voiceNoteEncryption(room)
                        try observeEncryption(finalEncryption)
                        return finalEncryption
                    },
                    willSubmit: willSubmit
                )
            }
        ))
        guard let eventID = outcome.eventID else { return outcome.sendResult }
        guard current() else { return .sent }
        // A direct send already told the Apple bridge (`sendMessage`).
        if case .reconciled = outcome { VoiceNoteMatrixSend.onRawSendCompleted?(roomID, eventID) }
        if !isClosed, kind == .assistant {
            let token = sendHandoff.sentRaw(eventID: eventID, rows: snapshot.rows)
            refreshSendInFlight()
            awaitSendEcho(token)
        }
        typing?.messageSent()
        return .sent
    }

    let turnStop: AssistantTurnStopController
    /// The reopened store has read a transcript that can identify the turn.
    private var hasTurnStopSnapshot = false
    var canPresentTurnStop: Bool { !isClosed && kind == .assistant && hasTurnStopSnapshot }
    /// The room's agent or bot users; the environment uses it for faces and
    /// the transient-line rule.
    private(set) var agentUserIDs: Set<String>
    /// Desktop `matrixLatestAnswerFallback(messages, roomAgent.userId)`
    /// (`app.tsx` :4142): the fallback that answered the room's assistant's
    /// latest reply, for the composer chip's warning. Nil in a room without
    /// exactly one assistant, and once a later reply came from the plan.
    /// A mirror set in `sync()` only when it changes, so the composer's model
    /// chip never re-renders for a streaming token.
    private(set) var latestAnswerFallback: ChatSubscriptionFallback?
    /// Surface 4: my first question has a finished answer from this chat's one
    /// assistant and it is no longer working (`FirstWinCompanionBridgePolicy`).
    /// A mirror set with the snapshot (`refreshRowMirrors()`), so the chat
    /// screen never re-renders for a streaming token that keeps it.
    private(set) var hasCompletedFirstAssistantReply = false
    /// Bot API 1.3 starter chips: positive evidence that the timeline is
    /// attached, loaded back to the start of history, has no pending sends,
    /// and contains no messages written by me. Stored mirror updated on change
    /// so `AppBotChatChipsStrip` never subscribes to `snapshot`.
    private(set) var confirmedZeroOwnMessages = false
    /// Bot API 1.3: the newest loaded row from the confirmed bot; stored mirror
    /// updated on change so chips lifecycle never subscribes to `snapshot`.
    private(set) var latestChatChipsBotRowID: String?
    @ObservationIgnored private var snapshotHasOwnMessage = false
    @ObservationIgnored private var cachedChatChipsBotUserID: String?
    /// The owner's activity switch (§9.1); changes while the chat is open.
    private(set) var shareActivity: Bool

    // MARK: Published state (mirrors of the core, set only on change)

    private(set) var snapshot = Snapshot.empty
    /// Bumped each time `snapshot` is replaced (never on geometry alone), so
    /// views key `.onChange` on a counter instead of comparing every row.
    private(set) var snapshotRevision: UInt64 = 0
    /// What the transcript draws from `snapshot` (`TranscriptDerived`), worked
    /// out once per change here instead of on every transcript pass.
    private(set) var transcript = TranscriptDerived.empty
    /// Bumped only when `transcript.rowIDs` changes (rows added, removed or
    /// reordered), never for an in-place streaming edit.
    private(set) var rowOrderRevision: UInt64 = 0
    /// The empty-chat state (`ChatScreen.isEmptyChat`): no event content, and
    /// the start of history reached.
    private(set) var isEmptyChat = false
    /// W4-AG2: the agent is typing or has a live working line
    /// (`ChatScreen.agentWorking`).
    private(set) var agentWorking = false
    private(set) var agentScreenAskEventID: String?
    /// The latest Work consent notice from this private chat's own assistant
    /// (`WorkConsentNotice.latest`), for the card above the composer.
    private(set) var workConsentNotice: WorkConsentNotice?
    /// The latest "needs Atum on your Mac" notice from this private chat's own
    /// assistant (`MacCompanionBridgeNotice.latest`), for the bridge card.
    private(set) var macCompanionNotice: MacCompanionBridgeNotice?
    private(set) var channelTurnRefreshRevision: UInt64 = 0
    @ObservationIgnored private var channelTurnRefresh = CompanyTurnBindingRefresh()
    /// Set only when its state or pill changes (`publishFollow()`).
    private(set) var follow = FollowPolicy()
    private(set) var scrollRequest = ScrollRequest.initial
    private(set) var typingNames = [String]()
    @ObservationIgnored private var typingParticipants = [TypingParticipant]()
    private(set) var pagination = PaginationState.idle(hitTimelineStart: false)
    private(set) var actions = ChatActions.none
    /// B20: the row "Sửa" loaded into the composer.
    private(set) var editTarget: String?
    /// Parsed markdown by row ID; `parsedBody(for:)` checks the body.
    private(set) var parsedBodies = [String: ParsedBody]()
    /// The pipeline's `parsedRevision` (with the timeline generation it
    /// counts in) that `parsedBodies` holds.
    @ObservationIgnored private var parsedBodiesSource: ParsedBodiesSource?
    private struct ParsedBodiesSource: Equatable {
        let generation: UInt64
        let revision: UInt64
    }
    private(set) var localMediaFiles = [String: URL]()
    private(set) var mediaRetryGeneration: UInt64 = 0
    private var draftValue: String
    /// Mirrors of the draft for everything but the field itself, each set only
    /// when it changes (`draftDidChange()`), so a keystroke re-renders the
    /// field alone. `draftHasText`: there is text to send (Send, the voice-note
    /// start, the first-run greeting). `draftIsEmpty`: not even a space (the
    /// app bot's chips). `mentionQuery`: the `@word` being typed at the end of
    /// the draft, where the room offers mentions and no edit is open.
    private(set) var draftHasText = false
    private(set) var draftIsEmpty = true
    private(set) var mentionQuery: String?
    private var replyTargetValue: String?
    private var bottomVisibleValue = false

    /// The composer's text. Setting it is the person editing (B12: the only
    /// thing that sends a typing notice); the store's own restores go through
    /// `restoreDraft(_:)`.
    var draft: String {
        get { draftValue }
        set {
            guard newValue != draftValue else { return }
            draftValue = newValue
            core.draft = newValue
            draftDidChange()
            mentionPicks.draftChanged(to: newValue)
            mediaComposer.draftDidChange()
            lastDraftEditAt = ProcessInfo.processInfo.systemUptime
            typing?.draftChanged(newValue)
        }
    }

    /// HC-4: a starter chip was picked in the empty assistant chat. Its words
    /// fill the composer (desktop `composer.edit`), the keyboard comes up, and
    /// nothing is sent.
    private(set) var composerFocusRequest: UInt64 = 0
    var pendingComposerAction: PendingComposerAction?

    func consumeComposerAction(_ action: PendingComposerAction) -> Bool {
        guard info.threadRootID == nil, pendingComposerAction == action else { return false }
        pendingComposerAction = nil
        return true
    }
    /// The exact event selected in Team Space search, scoped to this open chat.
    var searchTargetEventID: String?

    func pickStarter(_ text: String) {
        draft = text
        composerFocusRequest &+= 1
    }

    // MARK: Mentions

    /// People the composer can mention here: the room's joined members, with
    /// the company roster's names in a company channel. Set by the app once
    /// the members are known; empty until then and in rooms that offer no
    /// mention picker.
    private var roomCandidates = [MentionCandidate]()
    // The profile and Matrix members can arrive in either order. Re-project
    // from the original members on rename, demotion or scope teardown.
    var mentionCandidates: [MentionCandidate] { companyBot.decorate(roomCandidates) }
    private(set) var canMentionRoom = false
    @ObservationIgnored private var roomMentionPowerTask: Task<Void, Never>?
    /// The picks of the draft being typed, and of each message on its way.
    /// A pick lives only while its text is in the draft; a sent message takes
    /// its picks with it (a refused send gives them back), so a name typed by
    /// hand later mentions nobody.
    @ObservationIgnored private var mentionPicks = MentionLedger()

    func setMentionCandidates(_ candidates: [MentionCandidate]) {
        guard candidates != roomCandidates else { return }
        roomCandidates = candidates
    }

    /// The suggestions for the `@word` being typed at the end of the draft.
    var mentionSuggestions: [MentionCandidate] {
        guard let mentionQuery else { return [] }
        return MentionRules.suggestions(for: mentionQuery, in: mentionCandidates)
    }

    /// Decision 7: desktop's `@channel` scope. Only a company channel (its
    /// room timeline or one of its threads) can ever allow it.
    private var isCompanyChannel: Bool {
        if case .channel = info.context.companyTurnScope { return true }
        return false
    }

    /// Desktop counts the joined humans other than the sender. Unknown until
    /// the member list arrives, which keeps `@channel` closed.
    private var roomMentionAudience: Int? {
        guard !mentionCandidates.isEmpty else { return nil }
        let machines = (info.context.knownAgentUserIDs ?? []).union(info.catalogBotUserIDs)
            .union(info.context.agentUserIDs)
        return mentionCandidates.count { !machines.contains($0.userID) }
    }

    var roomMentionScope: RoomMentionRules.Scope {
        #if DEBUG
        if scriptedChannelMention {
            return RoomMentionRules.Scope(isCompanyChannel: true, hasAuthority: true,
                                          canNotifyRoom: canMentionRoom, audience: roomMentionAudience)
        }
        #endif
        return RoomMentionRules.Scope(isCompanyChannel: isCompanyChannel, hasAuthority: info.roomMentionAuthority,
                                      canNotifyRoom: canMentionRoom, audience: roomMentionAudience)
    }

    var offersRoomMention: Bool {
        guard let mentionQuery else { return false }
        return RoomMentionRules.offersSuggestion(for: mentionQuery, scope: roomMentionScope)
    }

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

    /// Refresh on open and on room power or membership updates.
    private func refreshRoomMentionPermission() async {
        let opened = generation
        let available: Bool
        if core.isAttached, let room, ComposerRules.offersMentions(kind: kind), isCompanyChannel,
           info.roomMentionAuthority {
            available = await RoomMentionMatrix.canNotify(in: room)
        } else {
            available = false
        }
        guard generation == opened, !isClosed, !Task.isCancelled else { return }
        canMentionRoom = available
    }

    /// Recheck power on selection as well as on send, because a sheet can
    /// outlive the permission snapshot it opened with.
    func pickRoomMention() async {
        let original = draftValue
        let opened = generation
        await refreshRoomMentionPermission()
        guard generation == opened, !isClosed, !Task.isCancelled, draftValue == original, offersRoomMention,
              let inserted = RoomMentionRules.insert(into: original, scope: roomMentionScope)
        else { return }
        draft = inserted
    }

    #if DEBUG
    /// `-AtumScriptedChatActions mention` only: a scripted room has no power
    /// levels or channel directory, so it stands in for an authorized channel.
    @ObservationIgnored private var scriptedChannelMention = false
    func scriptRoomMentionPermission(_ allowed: Bool) {
        scriptedChannelMention = allowed
        canMentionRoom = allowed
    }
    #endif

    /// Puts the pick into the draft (an edit by the person) and remembers who
    /// the inserted text stands for.
    func pickMention(_ candidate: MentionCandidate) {
        guard let inserted = MentionRules.insert(candidate, among: mentionCandidates, into: draftValue)
        else { return }
        draft = inserted.draft
        mentionPicks.register(token: inserted.token, userID: candidate.userID)
    }

    /// Restore saved or refused text without emitting a typing notice.
    func restoreDraft(_ text: String) {
        guard text != draftValue else { return }
        draftValue = text
        core.draft = text
        draftDidChange()
        mentionPicks.draftChanged(to: text)
    }

    /// Brings the draft's mirrors up to date after any write to the draft or
    /// to what gates mentions (`editTarget`, `kind`). Each is written only
    /// when its value changes, so its readers are not invalidated per key.
    private func draftDidChange() {
        let hasText = ComposerRules.canSend(draftValue)
        if hasText != draftHasText { draftHasText = hasText }
        let isEmpty = draftValue.isEmpty
        if isEmpty != draftIsEmpty { draftIsEmpty = isEmpty }
        let query = editTarget == nil && ComposerRules.offersMentions(kind: kind)
            ? MentionRules.activeQuery(in: draftValue) : nil
        if query != mentionQuery { mentionQuery = query }
    }

    /// The mirrors derived from the rows (`transcript`, the empty state, the
    /// working agent, the first finished reply, app-bot chips facts), each
    /// written only when its value changes. Runs when the snapshot or the
    /// room's agents change.
    private func refreshRowMirrors() {
        refreshTranscript()
        refreshEmptyChat()
        let working = ChatScreen.agentWorking(snapshot.rows)
        if working != agentWorking {
            agentWorking = working
            AtumDiagnostics.replyStreaming(started: working)
        }
        let completed = agentUserIDs.count == 1
            && FirstWinCompanionBridgePolicy.hasCompletedFirstReply(snapshot.rows.lazy.map(\.item),
                                                                    agent: agentUserIDs.first)
        if completed != hasCompletedFirstAssistantReply { hasCompletedFirstAssistantReply = completed }
        snapshotHasOwnMessage = snapshot.rows.contains { $0.item.isOwn }
        refreshChatChipsMirrors(forceRowScan: true)
    }

    /// Updates `confirmedZeroOwnMessages` and `latestChatChipsBotRowID` only
    /// when their values change, keeping `ChatComposer` and chips lifecycle
    /// isolated from per-token `snapshot` mutations.
    private func refreshChatChipsMirrors(forceRowScan: Bool = false) {
        let zeroOwn = !isClosed && core.hasCurrentHistory
            && core.pendingSends.isEmpty && !sendHandoff.isPending && !snapshotHasOwnMessage
        if zeroOwn != confirmedZeroOwnMessages { confirmedZeroOwnMessages = zeroOwn }
        let bot = isClosed || !core.isAttached ? nil : confirmedOneToOneBotUserID
        if forceRowScan || bot != cachedChatChipsBotUserID {
            cachedChatChipsBotUserID = bot
            let botRowID = bot.flatMap { botID in
                snapshot.rows.last {
                    !$0.item.isOwn && !$0.item.isRedacted && $0.item.kind.isEventContent && $0.item.sender == botID
                }?.id
            }
            if botRowID != latestChatChipsBotRowID { latestChatChipsBotRowID = botRowID }
        }
    }

    private func refreshTranscript() {
        let next = TranscriptDerived(rows: snapshot.rows, kind: kind, botReplyRowID: { self.botReplyRowID(in: $0) })
        guard next != transcript else { return }
        if next.rowIDs != transcript.rowIDs { rowOrderRevision &+= 1 }
        transcript = next
    }

    private func refreshEmptyChat() {
        let empty = ChatScreen.isEmptyChat(rows: snapshot.rows, pagination: pagination)
        if empty != isEmptyChat { isEmptyChat = empty }
    }

    /// `latestAnswerFallback`, recomputed from the rows and the room's agents.
    private func refreshLatestAnswerFallback() {
        let next = agentUserIDs.count == 1
            ? ChatSubscriptionFallback.latestAnswer(snapshot.rows.lazy.map(\.item), agent: agentUserIDs.first)
            : nil
        if next != latestAnswerFallback { latestAnswerFallback = next }
    }

    var replyTarget: String? {
        get { replyTargetValue }
        set {
            core.setReplyTarget(newValue)
            sync()
        }
    }

    var bottomVisible: Bool {
        get { bottomVisibleValue }
        set {
            guard newValue != bottomVisibleValue else { return }
            bottomVisibleValue = newValue
            run(core.setBottomVisible(newValue, now: clock()))
        }
    }

    /// A room-list publication from this same live session. The read policy
    /// owns the in-flight race and schedules a follow-up receipt when the Mac
    /// marks the room unread while this phone is reading at the bottom.
    func markedUnreadChanged(_ marked: Bool) {
        guard info.threadRootID == nil else { return }
        run(core.markedUnreadChanged(marked, now: clock()))
    }

    /// R19 consent round 2 (F6): one outgoing item that did not reach the
    /// SDK, whole: its text (or caption), reply target and media.
    struct UnsentSend: Equatable {
        var text: String
        var replyToEventID: String?
        var attachments: [OutgoingChatAttachment] = []

        func discardAttachments() {
            for attachment in attachments {
                Task { await AttachmentPreparer.shared.remove(attachment) }
            }
        }
    }

    /// A send refused (or held) after the chat closed: the app keeps the
    /// whole item for the room's or thread's next composer (B8: never lost).
    /// If no draft owner remains, discard the staging files.
    @ObservationIgnored var onUnsentAfterClose: (@MainActor (UnsentSend) -> Void)?
    /// Live attachment capability for this room, re-read at send admission so
    /// media staged before catalog refresh reclassified the room as an app bot
    /// cannot bypass `.photosOnly` or `.none`.
    @ObservationIgnored var attachmentCapability: (@MainActor () -> ChatAttachmentCapability)?
    /// One accepted send, for the app's first-message product event.
    @ObservationIgnored var onRosterTimeline: (@MainActor (Timeline) -> Void)?
    @ObservationIgnored var onMessageSent: (@MainActor () -> Void)?
    /// REL-B2 (R19 fix round), the dispatch fence: asked with this store's
    /// own context (a focused thread's company binding included) right
    /// before a send, an edit, a failed send's retry, a token-parked retry
    /// or a queue wake reaches the SDK (`LiveAppModel.aiConsentDispatch`).
    /// `.restore` puts the whole item back in the composer; `.hold` keeps a
    /// text as a held row, retried when the app's consent inputs change
    /// (`retryHeldDispatch`) and on a backoff; a refused retry does nothing;
    /// an abort still removes its request but leaves a disabled queue
    /// asleep. Nil: no fence (scripted hosts).
    @ObservationIgnored var aiConsentDispatch: (@MainActor (RoomContext) async -> AIProviderConsentDispatch)?
    @ObservationIgnored var allowsOrdinarySend: NativeDispatchGate?
    /// This store's own room context, for the consent card's gate: a focused
    /// Team Space thread's company binding lives here, not in the room's.
    /// Observable through `contextRevision`.
    var aiConsentContext: RoomContext {
        _ = contextRevision
        return info.context
    }
    private var contextRevision: UInt64 = 0

    /// REQ-WORK-CONSENT-UX-01: the owner's private assistant chat
    /// (`RoomContext.admitsWorkConsent`), never a company room or the Chief
    /// of Staff room. Observable through `kind` and `contextRevision`.
    var admitsWorkConsent: Bool {
        _ = contextRevision
        return kind == .assistant && info.context.admitsWorkConsent
    }

    #if DEBUG
    /// Scripted hosts replace only the final report transport, after the real
    /// store has resolved and rechecked the row. Never used with a live room.
    @ObservationIgnored var scriptedReport: (@MainActor (ReportPolicy.Request) -> Bool)?
    #endif

    // MARK: Private

    @ObservationIgnored private var core: ConversationCore
    @ObservationIgnored private var info: ConversationRoomInfo
    @ObservationIgnored private var makeTyping: ConversationTypingFactory?
    @ObservationIgnored private let localMediaDraft: ConversationLocalMediaDraft
    /// The room's typing controller on the current session; nil while
    /// detached and on a scripted source (its typing comes as outputs).
    @ObservationIgnored private var typing: (any TypingControlling)?
    /// The owner changed Settings › Privacy while this chat was open.
    func setShareActivity(_ sharing: Bool) {
        shareActivity = sharing
        typing?.setShareActivity(sharing)
    }
    /// The person's last edit of the draft (monotonic seconds), for B12's
    /// replay into a new session's typing controller.
    @ObservationIgnored private var lastDraftEditAt: TimeInterval?
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var scrollReasonHint: (reason: AtumDiagnostics.ScrollReason, at: Date)?
    @ObservationIgnored private var controller: TimelineController?
    @ObservationIgnored private var mapperInfo: ConversationRoomInfo
    @ObservationIgnored private var mappedSenderIDs = Set<String>()
    /// The store owns a requested page through publication. Replacing a
    /// query cancels its walk, not the shared page or its projection barrier.
    @ObservationIgnored private var searchPage: Task<ChatHistorySearch.Page, Never>?
    /// The timeline of a closed chat, kept until the sends tapped before
    /// Back reach the SDK.
    @ObservationIgnored private var closingController: TimelineController?
    /// Display IDs of my phone-sent messages, handed from each timeline to
    /// the next (`DisplayIdentityTable`).
    @ObservationIgnored private var identityAliases = [String: String]()
    @ObservationIgnored private var room: Room?
    @ObservationIgnored private var roomIsCurrent: (@MainActor () -> Bool)?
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
    /// R19 consent round 2 (F4): the backoff retry of sends the fence held.
    @ObservationIgnored private var heldRetry: Task<Void, Never>?
    @ObservationIgnored private var heldRetryAttempt = 0
    @ObservationIgnored private var readWake: Task<Void, Never>?
    @ObservationIgnored private var pageWake: Task<Void, Never>?
    @ObservationIgnored private var noAnswerWake: Task<Void, Never>?
    @ObservationIgnored private var noAnswerDeadline: Date?
    @ObservationIgnored private var rebuildsAfterFailure = 0
    // Probe log (Debug builds only record): the last send tap's ID.
    @ObservationIgnored private var lastTapID: String?
    @ObservationIgnored private var tapRowShown = false
    @ObservationIgnored private var tapTypingShown = false
    @ObservationIgnored private var tapSeenShown = false
    @ObservationIgnored private var publishedFirstSnapshot = false

    /// `history`: `.onScroll` needs a transcript that holds the row being
    /// read when rows are added above (WS2's `TranscriptView`); the interim
    /// host passes `.whileFollowing`. Read and pagination follow WS3's
    /// `ReadPolicy` and `PaginationPolicy`, run by the core.
    init(info: ConversationRoomInfo, draft: String = "", history: HistoryLoading = .onScroll,
         mediaComposer: ChatMediaComposerState = ChatMediaComposerState(),
         localMediaDraft: ConversationLocalMediaDraft = ConversationLocalMediaDraft(),
         turnStop: AssistantTurnStopController = AssistantTurnStopController(),
         makeTyping: ConversationTypingFactory? = nil,
         clock: @escaping @Sendable () -> Date = { Date() }) {
        roomID = info.roomID
        kind = info.context.kind
        originalTitle = info.title
        ownUserID = info.context.ownUserID
        // Roster rows can carry forward a previous session's plain flag.
        roomIsEncrypted = info.roomIsEncrypted == true ? true : nil
        agentUserIDs = info.context.agentUserIDs
        shareActivity = info.shareActivity
        self.info = info
        mapperInfo = info
        self.mediaComposer = mediaComposer
        self.localMediaDraft = localMediaDraft
        self.turnStop = turnStop
        self.makeTyping = makeTyping
        self.clock = clock
        draftValue = draft
        localMediaFiles = localMediaDraft.filesByDisplayID
        core = ConversationCore(context: info.context, draft: draft, history: history)
        if info.threadRootID == nil { _ = core.markedUnreadChanged(info.isMarkedUnread, now: clock()) }
        actions = ChatActions(
            retrySend: { [weak self] id in self?.retrySend(id) },
            deleteSend: { [weak self] id in self?.deleteSend(id) },
            copy: { [weak self] id in self?.copy(id) },
            reply: { [weak self] id in self?.reply(to: id) },
            toggleReaction: { [weak self] id, key in self?.toggleReaction(id, key: key) },
            // Link taps (B17) are the chat screen's: `ChatLinkRouter` puts
            // its `LinkPolicy` gate into the actions the rows read.
            delete: { [weak self] id in self?.delete(id) },
            edit: { [weak self] id in self?.beginEdit(id) },
            report: { [weak self] id, reason in await self?.report(id, reason: reason) ?? false },
            sendBotReply: { [weak self] text in self?.sendBotReply(text) }
        )
        turnStop.onScheduleSettled = { [weak self] execution in
            guard let controller = self?.controller else { return }
            Task { await controller.settleSchedule(execution) }
        }
        draftDidChange()
        ProbeLog.mark(.chatOpened, id: LiveFlowLog.fingerprint(info.roomID))
    }

    /// Reconcile late account/room identity without replacing the store or
    /// dropping its draft and send state. Reattach only if the raw mapping
    /// for this room can change. Names and company proof project over the buffer.
    @discardableResult
    func updateRoomInfo(_ updated: ConversationRoomInfo,
                        makeTyping: ConversationTypingFactory? = nil) -> Bool {
        guard !isClosed, updated.roomID == roomID,
              updated.context.ownUserID == ownUserID else { return false }
        let scopeChanged = info.context.companyTurnScope != updated.context.companyTurnScope
        let namesChanged = info.knownNames != updated.knownNames
        let changedSenders = mapperInfo.mappingAgentUserIDs.symmetricDifference(updated.mappingAgentUserIDs)
            .union(mapperInfo.catalogBotUserIDs.symmetricDifference(updated.catalogBotUserIDs))
        let relevantSenders = updated.confirmedMemberUserIDs?.union(mappedSenderIDs)
        // Positive evidence is permanent for this room. A roster update
        // cannot grant plain privileges or overrule a live SDK check.
        let encrypted = roomIsEncrypted == true || updated.roomIsEncrypted == true
            || room.map { TimelineController.cachedEncryption(of: $0) == true } == true
        let effectiveUpdatedEncryption: Bool? = encrypted ? true
            : (room == nil ? updated.roomIsEncrypted : roomIsEncrypted)
        let mappingChanged = mapperInfo.mappingContext != updated.mappingContext
            || mapperInfo.confirmedBot != updated.confirmedBot
            || (mapperInfo.roomIsEncrypted == false) != (effectiveUpdatedEncryption == false)
            || (mapperInfo.languageCode != updated.languageCode
                && updated.context.kind == .appBot)
            || (relevantSenders.map { !$0.isDisjoint(with: changedSenders) } ?? !changedSenders.isEmpty)
        if info.confirmedMemberUserIDs != updated.confirmedMemberUserIDs
            || info.context.agentUserIDs != updated.context.agentUserIDs
            || info.catalogBotUserIDs != updated.catalogBotUserIDs
            || info.context.kind != updated.context.kind {
            chatChipsFactsRevision &+= 1
        }
        // Positive encryption evidence applies at once (fail closed): the
        // chips strip and its cache must not wait for a reattach.
        if encrypted, roomIsEncrypted != true { roomIsEncrypted = true }
        info = updated
        if encrypted { info.roomIsEncrypted = true }
        if scopeChanged || mappingChanged { refreshAwaitingAnswer() }
        if scopeChanged || mappingChanged { contextRevision &+= 1 }
        if let makeTyping { self.makeTyping = makeTyping }
        // The bot reply row depends on the room's confirmed members.
        if botReplyRowID(in: transcript.contentRows) != transcript.botReplyRowID { refreshTranscript() }
        refreshChatChipsMirrors()
        if !mappingChanged {
            if scopeChanged {
                core.updateCompanyTurnScope(updated.context.companyTurnScope)
                sync()
            }
            if namesChanged || scopeChanged, let typing = typing as? TypingController {
                typing.updateLabels(knownNames: updated.knownNames, agentUserIDs: updated.context.transientAgentUserIDs)
            }
            if scopeChanged || namesChanged { updateTimelinePresentation() }
            return false
        }
        // Withdraw protected rows before retaining anything for handover.
        core.updateContext(updated.context, replacingMapping: true)
        detach()
        mapperInfo = info
        mapperInfo.roomIsEncrypted = effectiveUpdatedEncryption
        if kind != updated.context.kind { hasTurnStopSnapshot = false }
        kind = updated.context.kind
        agentUserIDs = updated.context.agentUserIDs
        draftDidChange()
        refreshLatestAnswerFallback()
        refreshRowMirrors()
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
        info.context.companyTurnScope = scope
        contextRevision &+= 1
        core.updateCompanyTurnScope(scope)
        sync()
        updateTimelinePresentation()
    }

    private func updateTimelinePresentation() {
        guard let controller else { return }
        Task { @MainActor [weak self] in
            guard let self, self.controller === controller else { return }
            await controller.updatePresentation(scope: self.info.context.companyTurnScope,
                                                knownNames: self.info.knownNames)
        }
    }

    // MARK: Protocol

    func handle(_ input: FollowInput) {
        if case .jumpTapped = input { searchTargetEventID = nil }
        if case .jumpTapped = input { noteScrollReason(.jump) }
        if case .opened = input { noteScrollReason(.open) }
        run(core.handle(input, now: clock()))
        // Follow state and scroll requests change on geometry alone (the
        // pill); the rows do not, so only these two are mirrored here.
        publishFollow()
        publishScrollRequest()
    }

    /// `follow` is republished only when what a view shows from it changes
    /// (the state or the pill), never for the raw distances a geometry update
    /// carries: the transcript sends geometry from inside a layout pass, and a
    /// write there to a value it read laid the screen out again, forever
    /// (`FollowPolicy.needsPublishing(over:)`). Its distances may lag; views
    /// read only its state and pill.
    private func publishFollow() {
        guard core.follow.needsPublishing(over: follow) else { return }
        let wasFollowing = follow.isFollowing
        follow = core.follow
        if follow.isFollowing != wasFollowing { AtumDiagnostics.transcriptFollowChanged(follow.isFollowing) }
    }

    /// Mirrors the core's scroll request; an automatic scroll-to-bottom is a
    /// crash breadcrumb (a runaway follow loop shows as a burst of them).
    private func publishScrollRequest() {
        guard core.scrollRequest != scrollRequest else { return }
        scrollRequest = core.scrollRequest
        if case let .scrollToBottom(animated) = scrollRequest.command {
            var reason = AtumDiagnostics.ScrollReason.follow
            if let hint = scrollReasonHint, clock().timeIntervalSince(hint.at) < 2 { reason = hint.reason }
            scrollReasonHint = nil
            AtumDiagnostics.transcriptScrollToBottom(animated: animated, reason: reason)
        }
    }

    /// The cause of the next scroll-to-bottom request, for its breadcrumb
    /// only; a hint older than two seconds is ignored.
    private func noteScrollReason(_ reason: AtumDiagnostics.ScrollReason) {
        scrollReasonHint = (reason, clock())
    }

    private func currentAttachmentCapability() -> ChatAttachmentCapability {
        attachmentCapability?()
            ?? ChatAttachmentCapability.resolve(kind: kind, isConversation: false, appTransport: nil)
    }

    /// B6: the draft clears in the same frame; the SDK queues the text.
    func send() {
        send(memoryGate: nil)
    }

    func send(memoryGate: NativeDispatchGate?) {
        // Detached text is normally queued with no authorization metadata.
        // Keep a protected draft here until a timeline can accept it.
        guard (memoryGate ?? allowsOrdinarySend)?() != false,
              memoryGate == nil || core.isAttached else { return }
        if editTarget == nil, !mediaComposer.items.isEmpty {
            let capability = currentAttachmentCapability()
            if let refusal = mediaComposer.sendRefusal(for: capability) {
                mediaComposer.showSendRefusal(refusal)
                return
            }
            if let attachments = mediaComposer.takeReadyAttachments(),
               let payload = core.takeMediaCaption() {
                typing?.messageSent()
                sync()
                enqueueAttachments(attachments, caption: payload.caption,
                                   replyToEventID: payload.replyToEventID, memoryGate: memoryGate)
                AtumDiagnostics.sendTapped(media: true, following: follow.isFollowing)
                noteScrollReason(.send)
                return
            }
            if mediaComposer.isPreparing { return }
        }
        let outgoing = core.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !outgoing.isEmpty else { return }
        let isEdit = editTarget != nil
        let effects = core.send(now: clock())
        if !isEdit { mentionPicks.stage(text: outgoing) }
        typing?.messageSent()
        if ProbeLog.isEnabled {
            let tapID = UUID().uuidString
            lastTapID = tapID
            tapRowShown = false
            tapTypingShown = false
            tapSeenShown = false
            ProbeLog.mark(.sendTapped, id: tapID)
        }
        AtumDiagnostics.sendTapped(media: false, following: follow.isFollowing)
        noteScrollReason(.send)
        sync()
        run(effects, memoryGate: memoryGate)
    }

    // MARK: Composer and row actions (the protocol's, and `ChatActions`')

    /// The catalog bot user ID when this store has confirmed one-to-one
    /// membership with exactly that catalog bot (non-thread `.appBot` room).
    private var confirmedOneToOneBotUserID: String? {
        roomIsEncrypted == false ? info.confirmedBot : nil
    }

    /// Bot API 1.3 composer chips: the catalog bot this open, non-thread
    /// room is a confirmed one-to-one chat with (nil otherwise, and once the
    /// store is closed or the active timeline lacks plain-room proof).
    var chatChipsBotUserID: String? {
        _ = chatChipsFactsRevision
        return isClosed ? nil : confirmedOneToOneBotUserID
    }

    /// Bumped when the room facts behind `chatChipsBotUserID` change (its
    /// confirmed members, bot or kind live in the unobserved `info`).
    private var chatChipsFactsRevision: UInt64 = 0

    /// Bot API 1.3 chips: what the live facts say about this room for the
    /// app's expected bot (`AppBotChatChipsPolicy.roomEvidence`). Cached
    /// chips require `.verified` to render. `.disproven` drops them.
    func chatChipsRoomEvidence(expectedBotUserID: String) -> AppBotChatChipsPolicy.RoomEvidence {
        _ = chatChipsFactsRevision
        return AppBotChatChipsPolicy.roomEvidence(
            isOpen: !isClosed && info.threadRootID == nil, ownUserID: ownUserID,
            expectedBotUserID: expectedBotUserID, confirmedMemberUserIDs: info.confirmedMemberUserIDs,
            liveBotUserID: chatChipsBotUserID, roomIsEncrypted: roomIsEncrypted)
    }

    /// Bot API 1.3 chips signals heard since this chat opened, the highest
    /// revision per sender (`AppBotChatChipsSignalLedger`). Held from the
    /// moment the subscription starts, before the room is verified, so the
    /// chips lifecycle can replay the app bot's revision once it is.
    private(set) var chatChipsSignals = AppBotChatChipsSignalLedger()

    /// The highest `io.atum.chat_chips` revision the app's declared bot
    /// announced in this chat (matched by user ID, never by slug).
    func chatChipsSignalRevision(from botUserID: String) -> Int64? {
        chatChipsSignals.revision(from: botUserID)
    }

    /// One `io.atum.chat_chips` event from the SDK's sync handler: plain
    /// events in a room not known to be encrypted, from anyone but me, and
    /// only a higher revision than that sender's last one.
    func receiveChatChipsSignal(sender: String, eventIsEncrypted: Bool, contentJSON: String) {
        guard !isClosed else { return }
        var ledger = chatChipsSignals
        guard ledger.record(sender: sender, ownUserID: ownUserID, eventIsEncrypted: eventIsEncrypted,
                            roomIsEncrypted: roomIsEncrypted, contentJSON: contentJSON) else { return }
        chatChipsSignals = ledger
    }

    /// The SDK drops custom message-like events from every timeline
    /// (`default_event_filter`), so the signal is heard through the room's
    /// sync event handler (`Room.subscribeToMessageLikeEvents`), like the
    /// typing controller's `m.room.message` watch. Never a row, preview or
    /// unread count. Started at the top of `attach(room:)`, before the
    /// timeline is built and before any chips read can finish, on every
    /// non-thread chat (its kind may still be settling); stopped by
    /// `closeTimeline()` and `close()`.
    private func observeChatChipsSignals(in room: Room, generation: UInt64) {
        stopChatChipsSignals()
        guard info.threadRootID == nil else { return }
        let (signals, continuation) = AsyncStream.makeStream(of: ChatChipsSignalListener.Signal.self,
                                                             bufferingPolicy: .bufferingNewest(16))
        chatChipsSignalHandle = room.subscribeToMessageLikeEvents(
            eventType: messageLikeEventTypeFromString(s: AppBotChatChipsSignal.eventType),
            listener: ChatChipsSignalListener(continuation: continuation))
        chatChipsSignalTask = Task { [weak self] in
            for await signal in signals {
                guard !Task.isCancelled, let self, self.generation == generation, !self.isClosed else { return }
                self.receiveChatChipsSignal(sender: signal.sender, eventIsEncrypted: signal.encrypted,
                                            contentJSON: signal.contentJSON)
            }
        }
    }

    private func stopChatChipsSignals() {
        chatChipsSignalHandle?.cancel()
        chatChipsSignalHandle = nil
        chatChipsSignalTask?.cancel()
        chatChipsSignalTask = nil
    }

    func botReplyRowID(in rows: [ChatRow]) -> String? {
        guard let bot = confirmedOneToOneBotUserID else { return nil }
        return BotAPIRichMessage.replyRowID(
            in: rows,
            kind: kind,
            ownUserID: info.context.ownUserID,
            expectedBotUserID: bot,
            confirmedMemberUserIDs: info.confirmedMemberUserIDs,
            isThread: info.threadRootID != nil
        )
    }

    /// A Bot API reply button (bot API 1.2 `reply`): its text goes out as my
    /// ordinary message through the same send effect as the composer (held
    /// while detached, then the store's consent fence and SDK queue), strictly
    /// in a confirmed one-to-one catalog-bot chat. The draft, reply chip and
    /// edit stay as they are.
    func sendBotReply(_ text: String) {
        guard !isClosed, botReplyRowID(in: core.snapshot.rows) != nil else { return }
        let effects = core.sendBotReply(text, now: clock())
        sync()
        run(effects)
    }

    func reply(to itemID: String) {
        core.reply(to: itemID)
        sync()
    }

    func cancelReply() {
        core.cancelReply()
        sync()
    }

    /// B20 "Sửa" (people chats).
    func beginEdit(_ itemID: String) {
        guard core.beginEdit(itemID) else { return }
        sync()
    }

    func cancelEdit() {
        core.cancelEdit()
        sync()
    }

    /// B8 "Thử lại". A recoverable failure shows the clock again until the
    /// source's next state for it (U5, decision 9: `ConversationCore.retry`).
    func retrySend(_ itemID: String) {
        run(core.retry(itemID))
        sync()
    }

    /// B8 "Xóa" on a failed send, or on a held one.
    func deleteSend(_ itemID: String) {
        run(core.abort(itemID))
        sync()
    }

    /// B20 "Xóa" on my message.
    func delete(_ itemID: String) {
        run(core.delete(itemID))
        sync()
    }

    /// B22.
    func toggleReaction(_ itemID: String, key: String) { run(core.toggleReaction(itemID, key: key)) }

    /// A send refused after a previous visit closed, while this one is open
    /// (or kept for this room's next composer): text, reply target and media
    /// come back, nothing twice.
    func restoreUnsent(_ item: UnsentSend) {
        guard !isClosed else {
            if let keep = onUnsentAfterClose {
                keep(item)
            } else {
                item.discardAttachments()
            }
            return
        }
        if !item.text.isEmpty {
            restoreDraft(MobileComposerDraftPolicy.draftAfterRefusedSend(currentDraft: draftValue,
                                                                         sentBody: item.text,
                                                                         sameRoomOpen: true).draft)
        }
        if replyTargetValue == nil, editTarget == nil, let reply = item.replyToEventID {
            core.setReplyTarget(reply)
        }
        if !item.attachments.isEmpty {
            localMediaDraft.removePending(ids: Set(item.attachments.map(\.id)))
            mediaComposer.restore(item.attachments)
        }
        sync()
    }

    /// R19 consent round 2 (F4): the app's consent inputs changed (the
    /// answer, a member list, the agent roster), or the backoff came: held
    /// sends meet the fence again, in tap order.
    func retryHeldDispatch() {
        guard !isClosed, core.isAttached, !core.pendingSends.isEmpty else { return }
        run(core.releaseHeldSends(now: clock()))
    }

    /// The fence's answer for a request already in the SDK's queue (the
    /// token-parked retry): only `.admit` lets it go.
    func admitsQueuedDispatch() async -> Bool {
        guard let fence = aiConsentDispatch else { return true }
        return await fence(info.context) == .admit
    }

    private func scheduleHeldRetry() {
        guard heldRetry == nil, !isClosed else { return }
        let delay = AIProviderConsentPolicy.heldRetryDelay(attempt: heldRetryAttempt)
        heldRetryAttempt += 1
        heldRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.heldRetry = nil
            self.retryHeldDispatch()
        }
    }

    /// B20 "Sao chép": the raw text, as sent; a voice note's ready
    /// transcript as literal plain text (V2b).
    func copy(_ itemID: String) {
        guard let item = core.row(itemID)?.item else { return }
        let text = VoiceTranscriptPresentation.copyText(item) ?? item.body
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
    }

    // MARK: Report (HC-2)

    /// Every assistant and app bot this chat knows: the room's agent or bot,
    /// the account's agents and the catalog apps' bots (by user ID). These
    /// identities get no Report person; their messages can still be reported.
    var nonPersonSenders: Set<String> {
        agentUserIDs.union(info.knownNames.keys).union(info.catalogBotUserIDs)
    }

    /// "Báo cáo" on someone else's message: `Room.reportContent` with the
    /// event's ID and the person's reason, never its text. The row is checked
    /// again here, so a stale menu never reports my own or an unavailable message.
    func report(_ itemID: String, reason: String?) async -> Bool {
        guard let item = core.row(itemID)?.item,
              let request = ReportPolicy.messageRequest(roomID: roomID, item: item, reason: reason, in: kind) else {
            return false
        }
        return await send(request)
    }

    /// Report person, from the panel or a group's Members page: the latest
    /// message they sent here (or, in a person chat with none loaded, the
    /// chat), as `ReportPolicy.personRequest` decides.
    func reportPerson(_ userID: String, reason: String?) async -> Bool {
        guard !nonPersonSenders.contains(userID),
              let request = ReportPolicy.personRequest(roomID: roomID, userID: userID, ownUserID: ownUserID,
                                                       kind: kind, items: core.snapshot.rows.map(\.item),
                                                       reason: reason) else {
            return false
        }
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
            case let .event(eventID): try await room.reportContent(eventId: eventID, reason: request.reason)
            case .room: try await room.reportRoom(reason: request.reason)
            }
            return true
        } catch {
            return false
        }
    }

    /// Changes as soon as a timeline is detached, even before its replacement projects.
    var timelineGeneration: UInt64 { generation }

    /// HC-6: join an existing search page, or claim one after the current
    /// scroll/background page finishes. Query cancellation never opens a
    /// second page slot while the first page is still reaching the rows.
    func loadOlderPageForSearch() async -> ChatHistorySearch.Page {
        guard !Task.isCancelled, !isClosed else { return .failed }
        let generation = generation
        let page: Task<ChatHistorySearch.Page, Never>
        if let searchPage {
            page = searchPage
        } else {
            page = Task { [weak self] in
                guard let self else { return ChatHistorySearch.Page.failed }
                let result = await self.performSearchPage(generation: generation)
                // Clear before releasing any waiter. A joined walk can resume before
                // the original caller and immediately request its next page.
                if generation == self.generation { self.searchPage = nil }
                return result
            }
            searchPage = page
        }
        let result = await page.value
        guard !isClosed else { return .failed }
        // A detached timeline's result is stale for every waiter. The same walk
        // can claim its next page as soon as the replacement is attached.
        return generation == self.generation ? result : .timelineReplaced
    }

    private func performSearchPage(generation: UInt64) async -> ChatHistorySearch.Page {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while true {
            guard generation == self.generation, !isClosed, !Task.isCancelled,
                  ContinuousClock.now < deadline else { return .failed }
            if controller != nil, core.reachedTimelineStart { return .loaded(hasMore: false) }
            if core.startSearchPage(now: clock()) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let hitStart: Bool?
        if let controller {
            hitStart = try? await controller.paginateBackwards(events: ChatHistorySearch.pageEvents)
        } else {
            hitStart = nil
        }
        guard generation == self.generation, !isClosed else { return .failed }
        run(core.paginationFinished(hitTimelineStart: hitStart, now: clock()))
        sync()
        guard let hitStart else { return .failed }
        return .loaded(hasMore: !hitStart)
    }

    /// The parsed markdown for a row, if its body has not changed since.
    func parsedBody(for row: ChatRow) -> AttributedString? {
        parsed(for: row)?.attributed
    }

    /// The whole parse for a row (text, blocks and links), if its body has
    /// not changed since.
    func parsed(for row: ChatRow) -> ParsedBody? {
        guard let parsed = parsedBodies[row.id], parsed.matches(row.item) else { return nil }
        return parsed
    }

    // MARK: Lifecycle

    func setTurnStopAnnouncement(_ announce: (@MainActor (AssistantTurnStopController.Announcement) -> Void)?) {
        guard !isClosed else { return }
        turnStop.announce = announce
    }

    /// A positive signal always wins. A historical roster negative never
    /// authorizes a mapper. Verify app chats before creating the timeline.
    static func resolveInitialEncryption(
        kind: RoomKind,
        cachedEncryption: Bool?,
        infoEncryption: Bool?,
        loadLatestEncryption: () async -> Bool?
    ) async -> Bool? {
        if cachedEncryption == true || infoEncryption == true { return true }
        guard kind == .appBot else { return cachedEncryption }
        return await loadLatestEncryption()
    }

    /// Opens the room's timeline on the current session. Called on open and
    /// after every session renewal; a previous timeline is closed first.
    func attach(room: Room, isCurrent: @escaping @MainActor () -> Bool = { true }) async {
        await attachVerifiedRoom(room, isCurrent: isCurrent, verifiedPlain: false)
    }

    private func attachVerifiedRoom(_ room: Room, isCurrent: @escaping @MainActor () -> Bool,
                                    verifiedPlain: Bool) async {
        guard !isClosed, !Task.isCancelled, room.membership() == .joined, isCurrent() else { return }
        if initialTimelineState == .unavailable { initialTimelineState = .waiting }
        detach()
        self.room = room
        roomIsCurrent = isCurrent
        mapperInfo = info
        mapperInfo.roomIsEncrypted = roomIsEncrypted
        generation &+= 1
        let generation = generation
        // Before the timeline (and before the chips read can land), so a
        // chips signal sent while the chat opens is never missed.
        observeChatChipsSignals(in: room, generation: generation)
        let resolved = verifiedPlain ? false : await Self.resolveInitialEncryption(
            kind: info.context.kind,
            cachedEncryption: TimelineController.cachedEncryption(of: room),
            infoEncryption: info.roomIsEncrypted,
            loadLatestEncryption: { await TimelineController.encryption(of: room) }
        )
        guard generation == self.generation, !isClosed, !Task.isCancelled, isCurrent(),
              room.membership() == .joined else { return }
        // Re-check after suspension. An encryption update may have landed
        // before this task resumed, even when the old mapper was unknown.
        let isEncrypted = roomIsEncrypted == true || info.roomIsEncrypted == true
            || TimelineController.cachedEncryption(of: room) == true ? true : resolved
        roomIsEncrypted = isEncrypted
        if isEncrypted == true { info.roomIsEncrypted = true }
        mapperInfo = info
        mapperInfo.roomIsEncrypted = isEncrypted
        // Keep SDK profile labels as fallbacks in the buffer. Account names
        // are applied by the existing controller to every projection.
        let mapperRoom = ItemMapperRoom(roomID: roomID, context: info.context, isEncrypted: isEncrypted,
                                        knownNames: [:],
                                        catalogBotUserIDs: info.catalogBotUserIDs,
                                        languageCode: info.languageCode,
                                        confirmedAppBot: info.confirmedBot)
        do {
            let controller = try await TimelineController.make(room: room, mapperRoom: mapperRoom,
                                                               generation: generation, aliases: identityAliases,
                                                               threadRootID: info.threadRootID,
                                                               parkedRetryAdmits: { [weak self] in
                                                                   await self?.admitsQueuedDispatch() ?? false
                                                               },
                                                               clock: clock)
            guard generation == self.generation, !isClosed, isCurrent(), !Task.isCancelled else {
                controller.close()
                return
            }
            let initialSDKState = TimelineController.cachedEncryption(of: room)
            roomMembershipHandle = room.subscribeToRoomInfoUpdates(listener: ConversationRoomListener {
                [weak self] encrypted in
                guard let self, self.generation == generation, !self.isClosed else { return }
                guard room.membership() == .joined else { self.detach(); return }
                guard isCurrent(), self.roomIsEncrypted != true else { return }
                if encrypted == true {
                    self.info.roomIsEncrypted = true
                    self.roomIsEncrypted = true
                    guard isEncrypted == false else { return }
                } else if encrypted == nil {
                    guard isEncrypted == false, initialSDKState == false,
                          TimelineController.cachedEncryption(of: room) == nil else { return }
                } else {
                    // An immediate replay of a cached negative cannot restart
                    // a failed latest-state check on every subscription.
                    guard isEncrypted == nil, initialSDKState == nil,
                          TimelineController.cachedEncryption(of: room) == false else { return }
                }
                await self.attach(room: room, isCurrent: isCurrent)
            })
            guard room.membership() == .joined else {
                controller.close()
                detach()
                return
            }
            // The room may have encrypted while TimelineController.make suspended.
            if isEncrypted == false, initialSDKState == true {
                controller.close()
                info.roomIsEncrypted = true
                await attach(room: room, isCurrent: isCurrent)
                return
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

    private func refreshUnknownEncryption(in room: Room, generation: UInt64,
                                          isCurrent: @escaping @MainActor () -> Bool) {
        let task = Task { @MainActor [weak self] in
            let encryption = await TimelineController.encryption(of: room)
            guard let self, !Task.isCancelled, self.generation == generation,
                  !self.isClosed, isCurrent(), let encryption else { return }
            self.encryptionRefresh = nil
            guard self.roomIsEncrypted != true, self.info.roomIsEncrypted != true else { return }
            if encryption {
                self.roomIsEncrypted = true
                self.info.roomIsEncrypted = true
            }
            // Unknown and encrypted both use the same mapping rule. Only a
            // positively plain room needs to replay the SDK's reset.
            if !encryption {
                await self.attachVerifiedRoom(room, isCurrent: isCurrent, verifiedPlain: true)
            }
        }
        encryptionRefresh = task
    }

    /// Opens the chat on any timeline source: the scripted one in Debug UI
    /// tests (`-AtumScripted`), so they run this store, its core and the real
    /// pipeline unchanged. There is no room behind it, so a failed timeline
    /// is not rebuilt.
    func attach(source: any ChatTimelineSource) async {
        guard !isClosed else { return }
        detach()
        room = nil
        roomIsCurrent = nil
        // Scripted sources supply their own trusted fixture facts.
        roomIsEncrypted = info.roomIsEncrypted
        mapperInfo = info
        generation &+= 1
        let controller = TimelineController(source: source, roomID: roomID, context: info.context,
                                            generation: generation, echoAliases: identityAliases, clock: clock)
        await install(controller, generation: generation)
    }

    private func install(_ controller: TimelineController, generation: UInt64,
                         awaitingInitialBatch: Bool = false) async {
        guard generation == self.generation, !isClosed else {
            controller.close()
            return
        }
        self.controller = controller
        lastSequence = 0
        await controller.updatePresentation(scope: info.context.companyTurnScope, knownNames: info.knownNames)
        guard generation == self.generation, !isClosed else { return }
        controller.onPublication = { [weak self] publication in self?.receive(publication) }
        controller.onInitialBatch = { [weak self] publication in
            guard let self, self.generation == generation, !self.isClosed,
                  self.roomIsCurrent?() != false, self.initialTimelineState == .waiting else { return }
            self.initialTimelineState = Self.hasUsableRows(publication.projected.snapshot) ? .cacheHit : .cacheMiss
        }
        controller.onPaginationStatus = { [weak self] state in self?.paginationChanged(state) }
        controller.onTypingUserIDs = { [weak self] userIDs in self?.sourceTypingChanged(userIDs) }
        controller.onFailure = { [weak self] in self?.timelineFailed() }
        // Attached before listening, so the first batch (the cache) is
        // handled as attached; sends held meanwhile go out now.
        run(core.attached(now: clock()))
        sync()
        await controller.start(settledSchedules: turnStop.settledSchedules,
                               awaitingInitialBatch: awaitingInitialBatch)
        guard generation == self.generation, !isClosed else { return }
        if !typingParticipants.isEmpty { await controller.setTyping(typingParticipants) }
    }

    /// The timeline cannot be opened (the room is missing on this session,
    /// or the SDK refused): held sends go back to the composer instead of
    /// waiting for an attach that may never come. The next session tries
    /// again.
    func attachFailed(outcome: String = "open_no_room") {
        if initialTimelineState == .waiting { initialTimelineState = .unavailable }
        LiveFlowLog.timeline(outcome: outcome, roomID: roomID, count: core.pendingSends.count)
        core.attachFailed()
        sync()
        mentionPicks.restoreStaged(in: draftValue)
    }

    /// After a recovery key opened old history: rebuild the timeline so
    /// undecryptable rows are mapped again. (Rule 10 prefers
    /// `Timeline.retryDecryption(sessionIds:)`; a rebuild needs no session
    /// IDs and recovery is rare. Follow-up if it proves slow.)
    func reloadAfterRecovery() async {
        guard let room else { return }
        await attach(room: room, isCurrent: roomIsCurrent ?? { true })
    }

    /// The session is being replaced: keep the rows on screen, drop the
    /// timeline. Sends tapped meanwhile wait in the core. A new generation
    /// drops an attach still in flight on the session being suspended. The
    /// typing listener goes with the session's room: the dots clear rather
    /// than linger on a signal nobody is listening to (never faked, B10).
    func detach() {
        agentScreenAskEventID = nil
        // A reclassified room re-reads its notice; a stale card never survives.
        workConsentNotice = nil
        macCompanionNotice = nil
        generation &+= 1
        encryptionRefresh?.cancel()
        encryptionRefresh = nil
        canMentionRoom = false
        roomMentionPowerTask?.cancel()
        roomMentionPowerTask = nil
        closeTimeline()
        stopTyping()
        if mapperInfo.roomIsEncrypted == false { core.withdrawBotMetadata() }
        if roomIsEncrypted == false { roomIsEncrypted = nil }
        core.detached()
        sync()
    }

    /// The network may be back (sync recovered after being offline) or the
    /// app returned to the foreground: earlier history stops backing off
    /// (`PaginationPolicy.resume`).
    func resumeAfterReconnect() {
        mediaRetryGeneration &+= 1
        run(core.resumePagination(now: clock()))
    }

    /// Leaving the chat (B15, B12): `.fullyRead` if the person reached the
    /// bottom, typing out stops, the timeline is freed (§2.3 rule 8).
    /// Held sends go back into `draft` here, so the app keeps them with the
    /// room's draft. Sends already handed over still reach the SDK: the
    /// timeline is closed only after them (B6: Back works while a message
    /// sends; B8: never lost).
    func close() {
        guard !isClosed else { return }
        // F6: a held reply keeps its target in the room's next composer.
        let heldReply = core.pendingSends.lazy.compactMap(\.replyToEventID).first
        let leaving = core.leaving()
        isClosed = true
        chatChipsFactsRevision &+= 1
        roomMembershipHandle?.cancel()
        roomMembershipHandle = nil
        sendHandoff = ComposerSendHandoff()
        isAwaitingAnswer = false
        heldRetry?.cancel()
        heldRetry = nil
        if heldReply != nil, let reply = core.replyTarget, let keep = onUnsentAfterClose {
            keep(UnsentSend(text: "", replyToEventID: reply))
        }
        voiceNoteEngine?.cancel()
        voiceNoteEngine = nil
        // A note scrolled out of view keeps playing while the chat is open;
        // leaving the chat stops it (desktop unmounts the room's players).
        // A thread store closing (Back from a thread, a thread re-made on
        // session re-ready, a failed thread open) leaves the room open, so
        // the room's note keeps playing, as on desktop's thread panel.
        if info.threadRootID == nil {
            VoiceNotePlaybackCoordinator.shared.stopAll()
        }
        encryptionRefresh?.cancel()
        encryptionRefresh = nil
        roomMentionPowerTask?.cancel()
        roomMentionPowerTask = nil
        turnStop.onScheduleSettled = nil
        turnStop.announce = nil
        searchPage?.cancel()
        searchPage = nil
        sync()
        stopTyping()
        stopChatChipsSignals()
        readWake?.cancel()
        pageWake?.cancel()
        noAnswerWake?.cancel()
        let controller = controller
        self.controller = nil
        guard let controller else { return }
        closingController = controller
        let pendingSends = sendTail
        Task { @MainActor [self] in
            await pendingSends?.value
            for case let .markFullyRead(eventID) in leaving {
                try? await controller.sendReceipt(.fullyRead(eventID: eventID))
            }
            controller.close()
            if closingController === controller { closingController = nil }
        }
    }

    // MARK: Timeline callbacks

    private func receive(_ publication: TimelinePublication) {
        let projected = publication.projected
        guard !isClosed, roomIsCurrent?() != false,
              projected.snapshot.generation == generation, projected.sequence > lastSequence else { return }
        lastSequence = projected.sequence
        if !publication.channelTurnItems.isEmpty, let claim = info.companyChannelClaim, let root = info.threadRootID,
           channelTurnRefresh.needsRefresh(for: publication.channelTurnItems, companyID: claim.companyID,
                                           channelID: claim.channelID, roomID: claim.roomID, threadRoot: root) {
            updateChannelThreadBinding(nil)
            channelTurnRefreshRevision &+= 1
        }
        if agentScreenAskEventID != publication.agentScreenAskEventID {
            agentScreenAskEventID = publication.agentScreenAskEventID
        }
        if workConsentNotice != publication.workConsentNotice {
            workConsentNotice = publication.workConsentNotice
        }
        if macCompanionNotice != publication.macCompanionNotice {
            macCompanionNotice = publication.macCompanionNotice
        }
        identityAliases = publication.echoAliases
        mappedSenderIDs = publication.mappedSenderIDs
        rebuildsAfterFailure = 0
        // The pipeline bumps its revision only when the map changed, so a
        // streaming tick that parsed nothing new costs no comparison here.
        let parsedSource = ParsedBodiesSource(generation: projected.snapshot.generation,
                                              revision: publication.parsedRevision)
        if parsedSource != parsedBodiesSource {
            parsedBodiesSource = parsedSource
            parsedBodies = publication.parsedBodies
        }
        let effects = core.receive(projected, now: clock(),
                                   companyTurnScopeIsCurrent: publication.companyTurnScope == info.context.companyTurnScope,
                                   followsChanges: publication.followsChanges)
        matchLocalMedia(in: projected.snapshot.rows)
        sync()
        run(effects)
        scheduleNoAnswer(projected.nextNoAnswerChange)
        if Self.hasUsableRows(projected.snapshot) {
            openTrace?.markFirstRows()
        }
        markProbes(projected.snapshot)
    }

    private static func hasUsableRows(_ snapshot: Snapshot) -> Bool {
        snapshot.rows.contains { $0.item.kind.isEventContent }
    }

    private func paginationChanged(_ state: PaginationState) {
        run(core.paginationChanged(state, now: clock()))
        sync()
    }

    // MARK: Typing (B10–B12)

    /// One typing controller per session's room.
    private func startTyping(on room: Room) {
        stopTyping()
        guard let makeTyping else { return }
        let controller = makeTyping(room)
        controller.setShareActivity(shareActivity)
        controller.onParticipantsChange = { [weak self] participants in self?.typingChanged(participants) }
        typing = controller
        if !controller.participants.isEmpty { typingChanged(controller.participants) }
        // B12: a new session's controller hears the draft only while the
        // person is still typing it; an untouched saved draft sends nothing.
        if DraftTypingReplay.replays(draft: draftValue, lastEditAt: lastDraftEditAt,
                                     now: ProcessInfo.processInfo.systemUptime) {
            controller.draftChanged(draftValue)
        }
    }

    /// Typing out stops and the listener goes; the dots clear.
    private func stopTyping() {
        typing?.onParticipantsChange = nil
        typing?.close()
        typing = nil
        typingChanged([])
    }

    private func typingChanged(_ participants: [TypingParticipant]) {
        let participants = roomIsCurrent?() == false ? [] : participants
        guard participants != typingParticipants else { return }
        typingParticipants = participants
        let names = participants.compactMap(\.name)
        if names != typingNames { typingNames = names }
        core.typingChanged(names, hasParticipants: !participants.isEmpty)
        sync()
        if ProbeLog.isEnabled, !participants.isEmpty, let tapID = lastTapID, !tapTypingShown {
            tapTypingShown = true
            ProbeLog.mark(.typingShown, id: tapID)
        }
        guard let controller else { return }
        Task { [weak self] in
            guard let self, self.controller === controller, self.typingParticipants == participants else { return }
            await controller.setTyping(participants)
        }
    }

    /// Typing user IDs from a scripted source (the live source never sends
    /// them), named with the chat's own rule.
    private func sourceTypingChanged(_ userIDs: [String]) {
        let others = TypingNames.others(userIDs, ownUserID: info.context.ownUserID,
                                      isJoined: info.context.isJoined)
        typingChanged(TypingNames.participants(others, kind: kind, roomTitle: title, name: { id in
            MobileSenderLabelPolicy.label(senderID: id, profileDisplayName: nil, knownNames: info.knownNames)
        }, isAgent: { info.context.transientAgentUserIDs.contains($0) }))
    }

    /// An out-of-order batch: rebuild the timeline, at most twice in a row.
    private func timelineFailed() {
        LiveFlowLog.timeline(outcome: "rebuild_after_failure", roomID: roomID, count: rebuildsAfterFailure)
        guard rebuildsAfterFailure < 2, let room else {
            if initialTimelineState == .waiting { attachFailed(outcome: "initial_publication_failed") }
            return
        }
        rebuildsAfterFailure += 1
        detach()
        let expectedGeneration = generation
        let isCurrent = roomIsCurrent ?? { true }
        Task {
            guard expectedGeneration == generation else { return }
            await attach(room: room, isCurrent: isCurrent)
        }
    }

    // MARK: Effects

    private func run(_ effects: [ConversationEffect], memoryGate: NativeDispatchGate? = nil) {
        for effect in effects { perform(effect, memoryGate: memoryGate) }
        if !effects.isEmpty { sync() }
    }

    private func perform(_ effect: ConversationEffect, memoryGate: NativeDispatchGate? = nil) {
        switch effect {
        case let .send(text, replyToEventID):
            enqueueSend(text: text, replyToEventID: replyToEventID, isBotReply: false, memoryGate: memoryGate)
        case let .sendBotReply(text):
            enqueueSend(text: text, replyToEventID: nil, isBotReply: true)
        case let .edit(ref, text):
            // F2: an edit reaches whoever reads the room, so it meets the
            // fence too; a refused edit's text goes back to the composer.
            let fence = aiConsentDispatch
            let context = info.context
            let roomID = roomID
            act("edit") { [weak self] controller in
                if let fence, await fence(context) != .admit {
                    LiveFlowLog.send(outcome: "edit_consent_held", roomKind: context.kind.rawValue, roomID: roomID)
                    self?.sendRefused(text, replyToEventID: nil, roomKind: context.kind.rawValue)
                    return
                }
                guard (memoryGate ?? self?.allowsOrdinarySend)?() != false else {
                    self?.sendRefused(text, replyToEventID: nil, roomKind: context.kind.rawValue)
                    return
                }
                try await controller.edit(ref, text: text)
            }
        case let .redact(ref):
            act("redact") { try await $0.redact(ref) }
        case let .toggleReaction(ref, key):
            act("reaction") { try await $0.toggleReaction(ref, key: key) }
        case let .repair(repair):
            let fence = aiConsentDispatch
            let context = info.context
            let roomID = roomID
            act("retry") { controller in
                if let fence, await fence(context) != .admit {
                    LiveFlowLog.send(outcome: "retry_consent_held", roomKind: context.kind.rawValue, roomID: roomID)
                    return
                }
                try await controller.repair(repair)
            }
        case let .abortSend(ref):
            let fence = aiConsentDispatch
            let context = info.context
            act("abort") { controller in
                let wakes = (await fence?(context) ?? .admit) == .admit
                try await controller.abort(ref, wakesQueue: wakes)
            }
        case let .paginateBackwards(events):
            guard let controller else {
                run(core.paginationFinished(hitTimelineStart: nil, now: clock()))
                return
            }
            let generation = generation
            Task { [weak self] in
                let hitStart = try? await controller.paginateBackwards(events: events)
                guard let self, generation == self.generation else { return }
                self.run(self.core.paginationFinished(hitTimelineStart: hitStart, now: self.clock()))
                self.sync()
            }
        case let .wakePagination(at):
            pageWake?.cancel()
            pageWake = Task { [weak self, clock] in
                try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSince(clock()))))
                guard !Task.isCancelled, let self else { return }
                self.run(self.core.paginationWakeDue(now: self.clock()))
            }
        case .markReadPrivate:
            receipt()
        case let .markMainRead(eventID):
            receipt(mainEventID: eventID)
        case let .markFullyRead(eventID):
            act("fully_read") { try await $0.sendReceipt(.fullyRead(eventID: eventID)) }
        case let .wakeReadGate(at):
            readWake?.cancel()
            readWake = Task { [weak self, clock] in
                let delay = max(0, at.timeIntervalSince(clock()))
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.run(self.core.readWakeDue(now: self.clock()))
            }
        case let .fetchReplyDetails(eventID):
            guard let controller else { return }
            Task { await controller.fetchReplyDetails(eventID: eventID) }
        }
    }

    /// Sends run one after another in tap order; each only hands the text to
    /// the SDK's persistent per-room queue. The tail holds the store until
    /// it is done, so Back never cancels a send. A send whose timeline went
    /// away (a session renewal) is held again in the core and goes out on
    /// the next timeline; one the SDK refused puts its text back in the
    /// composer (the hotfix rule), or in the room's draft after Back.
    private func enqueueSend(text: String, replyToEventID: String?, isBotReply: Bool = false,
                             memoryGate: NativeDispatchGate? = nil) {
        let token = beginSendHandoff()
        let previous = sendTail
        let roomID = roomID
        let roomKind = info.context.kind.rawValue
        let fence = aiConsentDispatch
        sendTail = Task { @MainActor [self] in
            var handedOff = false
            defer { if !handedOff { endSendHandoff(token) } }
            await previous?.value
            if isBotReply && confirmedOneToOneBotUserID == nil {
                LiveFlowLog.send(outcome: "bot_reply_audience_changed", roomKind: info.context.kind.rawValue, roomID: roomID)
                core.sendRefused(text: text)
                sync()
                return
            }
            // A send whose timeline went away is held for the next one,
            // where it meets the fence again.
            if let fence, controller ?? closingController != nil {
                // F4: a send never overtakes one the fence still holds.
                var decision = AIProviderConsentDispatch.hold
                if isClosed || !core.isAttached || core.pendingSends.isEmpty { decision = await fence(info.context) }
                switch decision {
                case .admit:
                    break
                case .restore:
                    LiveFlowLog.send(outcome: "consent_held", roomKind: roomKind, roomID: roomID)
                    sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                    return
                case .hold:
                    guard !isClosed, memoryGate == nil else {
                        sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                        return
                    }
                    LiveFlowLog.send(outcome: "consent_unresolved_held", roomKind: roomKind, roomID: roomID)
                    core.holdSend(text: text, replyToEventID: replyToEventID, isBotReply: isBotReply, now: clock())
                    sync()
                    scheduleHeldRetry()
                    return
                }
                if core.pendingSends.isEmpty { heldRetryAttempt = 0 }
            }
            if isBotReply && confirmedOneToOneBotUserID == nil {
                LiveFlowLog.send(outcome: "bot_reply_audience_changed", roomKind: info.context.kind.rawValue, roomID: roomID)
                core.sendRefused(text: text)
                sync()
                return
            }
            guard (memoryGate ?? allowsOrdinarySend)?() != false,
                  memoryGate == nil || (controller ?? closingController) != nil else {
                sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                return
            }
            guard let controller = controller ?? closingController else {
                sendLostTimeline(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                return
            }
            // Desktop decides room intent from the sent text and the channel's
            // scope at send time; the SDK seam rechecks Matrix power after this.
            let people = mentionPicks.mentions(for: text)
            let mentions = OutgoingMentions(userIDs: people.userIDs, formattedHTML: people.formattedHTML,
                                            room: RoomMentionRules.requested(in: text, scope: roomMentionScope))
            do {
                sendHandoff.dispatch(token, rows: snapshot.rows)
                try await controller.send(text: text, replyToEventID: replyToEventID, mentions: mentions)
                handedOff = true
                awaitSendEcho(token)
                mentionPicks.delivered(text: text)
                onMessageSent?()
                LiveFlowLog.send(outcome: replyToEventID == nil ? "queued" : "queued_reply", roomKind: roomKind,
                                 roomID: roomID)
            } catch {
                if memoryGate == nil, !isClosed, self.controller !== controller {
                    sendLostTimeline(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                } else {
                    sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
                }
            }
        }
    }

    private func enqueueAttachments(_ attachments: [OutgoingChatAttachment],
                                    caption: String?, replyToEventID: String?, memoryGate: NativeDispatchGate?) {
        localMediaDraft.append(attachments)
        let tokens = attachments.map { _ in beginSendHandoff() }
        let previous = sendTail
        let roomID = roomID
        let roomKind = info.context.kind.rawValue
        let fence = aiConsentDispatch
        let context = info.context
        sendTail = Task { @MainActor [self] in
            var submitted = 0
            defer {
                for token in tokens.dropFirst(submitted) { endSendHandoff(token) }
            }
            await previous?.value
            if let fence {
                switch await fence(context) {
                case .admit:
                    break
                case .restore:
                    restoreAttachments(attachments, caption: caption,
                                       replyToEventID: replyToEventID, outcome: "media_consent_held")
                    return
                case .hold:
                    // Media has no held row: it waits in the composer, whole.
                    restoreAttachments(attachments, caption: caption,
                                       replyToEventID: replyToEventID, outcome: "media_consent_unresolved")
                    return
                }
            }
            guard let controller = controller ?? closingController else {
                restoreAttachments(attachments, caption: caption,
                                   replyToEventID: replyToEventID, outcome: "media_no_timeline")
                return
            }
            for (index, attachment) in attachments.enumerated() {
                do {
                    guard (memoryGate ?? allowsOrdinarySend)?() != false else { throw CancellationError() }
                    sendHandoff.dispatch(tokens[index], rows: snapshot.rows)
                    try await controller.send(attachment: attachment,
                                              caption: index == 0 ? caption : nil,
                                              replyToEventID: index == 0 ? replyToEventID : nil)
                    submitted += 1
                    awaitSendEcho(tokens[index])
                } catch {
                    restoreAttachments(Array(attachments[index...]),
                                       caption: index == 0 ? caption : nil,
                                       replyToEventID: index == 0 ? replyToEventID : nil,
                                       outcome: "media_refused")
                    return
                }
            }
            onMessageSent?()
            LiveFlowLog.send(outcome: "media_queued", roomKind: roomKind,
                             roomID: roomID)
        }
    }

    private func matchLocalMedia(in rows: [ChatRow]) {
        let next = localMediaDraft.match(rows: rows)
        if next != localMediaFiles { localMediaFiles = next }
    }

    private func restoreAttachments(_ attachments: [OutgoingChatAttachment],
                                    caption: String?, replyToEventID: String?, outcome: String) {
        let item = UnsentSend(text: caption ?? "", replyToEventID: replyToEventID, attachments: attachments)
        if isClosed {
            localMediaDraft.removePending(ids: Set(attachments.map(\.id)))
            if let keep = onUnsentAfterClose {
                keep(item)
            } else {
                item.discardAttachments()
            }
            LiveFlowLog.send(outcome: outcome + "_after_close", roomKind: info.context.kind.rawValue, roomID: roomID)
            return
        }
        restoreUnsent(item)
        LiveFlowLog.send(outcome: outcome, roomKind: info.context.kind.rawValue,
                         roomID: roomID)
    }

    private func sendLostTimeline(_ text: String, replyToEventID: String?, roomKind: String,
                                  isBotReply: Bool = false) {
        guard !isClosed else {
            sendRefused(text, replyToEventID: replyToEventID, roomKind: roomKind, isBotReply: isBotReply)
            return
        }
        LiveFlowLog.send(outcome: "held_after_renewal", roomKind: roomKind, roomID: roomID)
        run(core.requeue(text: text, replyToEventID: replyToEventID, isBotReply: isBotReply, now: clock()))
        sync()
    }

    private func sendRefused(_ text: String, replyToEventID: String?, roomKind: String,
                             isBotReply: Bool = false) {
        if isBotReply && confirmedOneToOneBotUserID == nil {
            LiveFlowLog.send(outcome: "bot_reply_refused_dropped", roomKind: info.context.kind.rawValue, roomID: roomID)
            core.sendRefused(text: text)
            sync()
            return
        }
        guard !isClosed else {
            LiveFlowLog.send(outcome: "refused_kept_in_draft", roomKind: roomKind, roomID: roomID)
            onUnsentAfterClose?(UnsentSend(text: text, replyToEventID: replyToEventID))
            return
        }
        let outcome = MobileComposerDraftPolicy.draftAfterRefusedSend(currentDraft: draftValue, sentBody: text,
                                                                     sameRoomOpen: true)
        LiveFlowLog.send(outcome: "refused_restored", roomKind: roomKind, roomID: roomID)
        core.sendRefused(text: text)
        restoreDraft(outcome.draft)
        // F6: the reply target comes back with its text.
        if replyTargetValue == nil, editTarget == nil, let replyToEventID { core.setReplyTarget(replyToEventID) }
        mentionPicks.refused(text: text, draft: draftValue)
        sync()
    }

    /// B13: the owner's receipt (public by default, private when sharing is
    /// off); `ReadPolicy` hears how it went (a failure is retried after 1 s,
    /// 4 s and 15 s).
    private func receipt(mainEventID: String? = nil) {
        guard let controller else {
            run(core.receiptFinished(succeeded: false, now: clock()))
            return
        }
        let roomID = roomID
        let roomKind = info.context.kind.rawValue
        let receipt = mainEventID.map { ChatReceipt.readMain(eventID: $0, isPrivate: !shareActivity) }
            ?? ShareActivityPreference.receipt(sharing: shareActivity)
        let needsReceipt = core.read.inFlight != core.read.acknowledgedEventID
        let generation = generation
        Task { @MainActor [weak self] in
            var succeeded = true
            do {
                if needsReceipt { try await controller.sendReceipt(receipt) }
            } catch {
                succeeded = false
                LiveFlowLog.send(outcome: "read_failed", roomKind: roomKind, roomID: roomID)
            }
            // Always reported, also after a renewal replaced the timeline:
            // the policy holds one request in flight until it hears back.
            guard let self else { return }
            var cleared = false
            if succeeded, generation == self.generation, self.roomIsCurrent?() != false,
               self.core.read.shouldClearUnreadAfterReceipt {
                do {
                    try await controller.clearUnreadFlag()
                    cleared = true
                } catch {
                    LiveFlowLog.send(outcome: "unread_clear_failed", roomKind: roomKind, roomID: roomID)
                }
            }
            self.run(self.core.receiptFinished(succeeded: succeeded,
                                              clearedUnreadFlag: cleared && generation == self.generation,
                                              now: self.clock()))
        }
    }

    /// One SDK call on the attached timeline; failures are logged by class.
    private func act(_ name: String, onFailure: (@MainActor () -> Void)? = nil,
                     _ call: @escaping @MainActor (TimelineController) async throws -> Void) {
        guard let controller else {
            LiveFlowLog.send(outcome: name + "_no_timeline", roomKind: info.context.kind.rawValue, roomID: roomID)
            onFailure?()
            return
        }
        let roomID = roomID
        let roomKind = info.context.kind.rawValue
        Task { @MainActor in
            do {
                try await call(controller)
            } catch {
                LiveFlowLog.send(outcome: name + "_failed", roomKind: roomKind, roomID: roomID)
                onFailure?()
            }
        }
    }

    private func scheduleNoAnswer(_ deadline: Date?) {
        guard deadline != noAnswerDeadline else { return }
        noAnswerDeadline = deadline
        noAnswerWake?.cancel()
        guard let deadline, let controller else { return }
        noAnswerWake = Task { [weak self, clock] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSince(clock()))))
            guard !Task.isCancelled, let self, self.noAnswerDeadline == deadline else { return }
            // Allow the projector to request the same deadline again if
            // wall time moved back while the monotonic sleep was running.
            self.noAnswerDeadline = nil
            await controller.tick()
        }
    }

    private func closeTimeline() {
        roomMembershipHandle?.cancel()
        roomMembershipHandle = nil
        stopChatChipsSignals()
        searchPage?.cancel()
        searchPage = nil
        controller?.close()
        controller = nil
        readWake?.cancel()
        pageWake?.cancel()
        noAnswerWake?.cancel()
        noAnswerDeadline = nil
    }

    // MARK: Mirrors

    /// Copies the core's state into the observed properties that changed, so
    /// a keystroke never re-renders the transcript.
    /// The core composes the rows: the projection, the renewal handover's
    /// older rows (`SessionHandover`) and held sends.
    private func sync() {
        let next = core.snapshot
        if next != snapshot {
            if !isClosed, kind == .assistant,
               hasTurnStopSnapshot || next.rows.contains(where: {
                   $0.item.kind.isEventContent || $0.item.progress?.isScheduled == true
               }) {
                // An empty loading snapshot cannot invalidate a retained
                // attempt. Once the transcript arrives, reconcile it before
                // a request can resume against an older selection.
                turnStop.observe(AssistantTurnSignal.read(next.rows, kind: kind))
                if !hasTurnStopSnapshot { hasTurnStopSnapshot = true }
            }
            snapshot = next
            snapshotRevision &+= 1
            rowsSendInFlight = VoiceNotePresentation.sendInFlight(next.rows)
            sendHandoff.observe(next.rows)
            refreshAwaitingAnswer()
            refreshLatestAnswerFallback()
            refreshRowMirrors()
        }
        refreshSendInFlight()
        publishFollow()
        publishScrollRequest()
        if core.pagination != pagination {
            pagination = core.pagination
            refreshEmptyChat()
        }
        refreshChatChipsMirrors()
        // The draft's mirrors follow the draft and an edit opening or closing
        // (the mention query depends on it).
        var draftInputsChanged = false
        if core.editTarget != editTarget {
            editTarget = core.editTarget
            draftInputsChanged = true
        }
        if core.replyTarget != replyTargetValue { replyTargetValue = core.replyTarget }
        if core.draft != draftValue {
            draftValue = core.draft
            mentionPicks.draftChanged(to: core.draft)
            draftInputsChanged = true
        }
        if draftInputsChanged { draftDidChange() }
        if core.bottomVisible != bottomVisibleValue { bottomVisibleValue = core.bottomVisible }
    }

    private func refreshAwaitingAnswer() {
        let awaiting = !isClosed && VoiceNotePresentation.awaitingAnswer(snapshot.rows, context: info.context)
        if awaiting != isAwaitingAnswer { isAwaitingAnswer = awaiting }
    }

    private func refreshSendInFlight() {
        let inFlight = !isClosed && (rowsSendInFlight || sendHandoff.isPending)
        if inFlight != hasSendInFlight {
            hasSendInFlight = inFlight
            refreshChatChipsMirrors()
        }
    }

    /// A send leaves the composer: `sending` holds until its row lands.
    private func beginSendHandoff() -> UUID {
        let token = sendHandoff.began()
        refreshSendInFlight()
        return token
    }

    /// A timeline reset may skip the local echo altogether. Use the core's
    /// existing grace after SDK acceptance, never while waiting for consent.
    private func awaitSendEcho(_ token: UUID) {
        guard sendHandoff.contains(token) else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ConversationCore.handingGrace))
            guard let self, !self.isClosed, self.sendHandoff.contains(token) else { return }
            self.core.expireHanding(now: self.clock())
            self.endSendHandoff(token)
            self.sync()
        }
    }

    private func endSendHandoff(_ token: UUID) {
        sendHandoff.finish(token)
        refreshSendInFlight()
    }

    private func markProbes(_ snapshot: Snapshot) {
        guard ProbeLog.isEnabled else { return }
        if !publishedFirstSnapshot {
            publishedFirstSnapshot = true
            ProbeLog.mark(.firstSnapshot, id: LiveFlowLog.fingerprint(roomID))
        }
        guard let tapID = lastTapID else { return }
        if !tapRowShown {
            switch snapshot.change {
            case .appendedAtEnd(_, true), .mixed(_, true):
                tapRowShown = true
                ProbeLog.mark(.sendRowShown, id: tapID)
            default:
                break
            }
        }
        if !tapSeenShown, snapshot.rows.contains(where: { if case .seen = $0.delivery { true } else { false } }) {
            tapSeenShown = true
            ProbeLog.mark(.seenShown, id: tapID)
        }
    }
}

/// Bridges the SDK's `io.atum.chat_chips` sync callbacks to the store's
/// main-actor stream. Carries only what the signal rule needs.
private final class ChatChipsSignalListener: RoomMessageLikeEventsListener {
    struct Signal: Sendable {
        let sender: String
        let encrypted: Bool
        let contentJSON: String
    }

    let continuation: AsyncStream<Signal>.Continuation

    init(continuation: AsyncStream<Signal>.Continuation) {
        self.continuation = continuation
    }

    func onEvent(event: RoomMessageLikeEvent) {
        continuation.yield(Signal(sender: event.sender, encrypted: event.encryptionInfo != nil,
                                  contentJSON: event.contentJson))
    }
}

/// Observe encryption on the open Room itself, including when roster delivery
/// lags behind the timeline. Main-actor work is fenced by attach generation.
private final class ConversationRoomListener: RoomInfoListener {
    private let update: @MainActor @Sendable (Bool?) async -> Void

    init(_ update: @escaping @MainActor @Sendable (Bool?) async -> Void) {
        self.update = update
    }

    func call(roomInfo: RoomInfo) {
        let encrypted: Bool? = switch roomInfo.encryptionState {
        case .encrypted: true
        case .notEncrypted: false
        case .unknown: nil
        }
        Task { @MainActor in await update(encrypted) }
    }
}
