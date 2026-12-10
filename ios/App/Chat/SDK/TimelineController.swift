import AtumChat
import AtumNativeAPI
import AtumRichText
import Foundation
import MatrixRustSDK

protocol UnreadFlagTimelineSource: ChatTimelineSource {
    func clearUnreadFlag() async throws
}

// One open room's timeline as the store uses it (plan §2.2, §2.3), over any
// `ChatTimelineSource`: the SDK's (`SDKTimelineSource`) in the app, the
// scripted one in Debug UI tests. Everything here is the same for both, so a
// U test against the scripted source exercises the real pipeline and the
// hotfix's send-queue rules.
//
// Data flow (§2.3):
//   source outputs, in order (mapped batches, pagination, scripted typing)
//     → `TimelinePipeline` actor (off main): TimelineProjector (buffer +
//       projection), reply details, the markdown parse cache
//     → main actor: `onPublication`, awaited before the next output, so
//       publications arrive in SDK order.

/// What one projector pass hands the main actor.
struct TimelinePublication: Sendable {
    /// The rows carry their run layout and quote details (`ChatRow`).
    let projected: ProjectedTimeline
    /// Parsed markdown keyed by row ID, with the body it was parsed from
    /// (the contract's parse cache: once per `(id, body)`, off the main
    /// actor). Only rows whose text renders as markdown or Matrix HTML:
    /// everything but my own plain messages, which show literally.
    let parsedBodies: [String: ParsedBody]
    /// Bumped by the pipeline only when `parsedBodies` changed (an entry
    /// parsed, replaced or dropped), so the store assigns the map on a new
    /// revision instead of comparing every `AttributedString` on the main
    /// actor. Counts per timeline: the store pairs it with the generation.
    var parsedRevision: UInt64 = 0
    /// Event ID → display ID of my phone-sent messages. The store hands it
    /// to the next timeline, so a renewal keeps their rows' IDs.
    let echoAliases: [String: String]
    let agentScreenAskEventID: String?
    let companyTurnScope: RoomContext.CompanyTurnScope?
    let mappedSenderIDs: Set<String>
    var channelTurnItems: [ChatItem] = []
    var followsChanges = true
    /// The latest admitted Work consent notice in the raw buffer (the
    /// projection folds it out of the rows), for the card above the composer.
    var workConsentNotice: WorkConsentNotice? = nil
    /// The latest admitted Mac companion notice, for its card (Surface 3).
    var macCompanionNotice: MacCompanionBridgeNotice? = nil
}

struct ParsedBody: Equatable, Sendable {
    let body: String
    /// What was parsed: `ChatItem.markdownBody` (the greeting's projection or the body).
    let markdownBody: String
    let botAPIFormattedBody: String?
    let isBotAPI: Bool
    /// `ChatItem.bubbleHTML` when it was parsed (people's and agents'
    /// Matrix HTML), else nil.
    let formattedHTML: String?
    let attributed: AttributedString
    /// `MarkdownBlocks.blocks(attributed)`, made off the main actor with the
    /// parse, so a bubble lays out without walking the text again.
    let blocks: [MarkdownBlocks.Block]
    /// `MarkdownBlocks.links(in: attributed)`, for VoiceOver's link actions.
    let links: [(text: String, url: URL)]

    init(body: String, markdownBody: String, botAPIFormattedBody: String?, isBotAPI: Bool,
         formattedHTML: String? = nil, attributed: AttributedString) {
        self.body = body
        self.markdownBody = markdownBody
        self.botAPIFormattedBody = botAPIFormattedBody
        self.isBotAPI = isBotAPI
        self.formattedHTML = formattedHTML
        self.attributed = attributed
        blocks = MarkdownBlocks.blocks(attributed)
        links = MarkdownBlocks.links(in: attributed)
    }

    func matches(_ item: ChatItem) -> Bool {
        body == item.body && markdownBody == item.markdownBody
            && botAPIFormattedBody == item.botAPI?.displayHTML && isBotAPI == (item.botAPI != nil)
            && formattedHTML == item.bubbleHTML
    }

    /// `blocks` and `links` are pure functions of `attributed`, so equal
    /// sources and text mean equal values; they are not compared again.
    static func == (lhs: ParsedBody, rhs: ParsedBody) -> Bool {
        lhs.body == rhs.body && lhs.markdownBody == rhs.markdownBody
            && lhs.botAPIFormattedBody == rhs.botAPIFormattedBody && lhs.isBotAPI == rhs.isBotAPI
            && lhs.formattedHTML == rhs.formattedHTML && lhs.attributed == rhs.attributed
    }
}

/// The projector task's state for one timeline, whatever its source.
actor TimelinePipeline {
    private let roomID: String
    private var projector: TimelineProjector
    private var parsedBodies = [String: ParsedBody]()
    private var parsedRevision: UInt64 = 0
    private var echoAliases = [String: String]()
    private var mappedSenderIDs = Set<String>()
    private var knownNames = [String: String]()
    private var lastPublishedRows = [ChatRow]()

    init(roomID: String, context: RoomContext, generation: UInt64, calendar: Calendar,
         echoAliases: [String: String]) {
        self.roomID = roomID
        self.echoAliases = echoAliases
        projector = TimelineProjector(generation: generation, context: context, options: .s1, calendar: calendar)
    }

    /// Applies one source batch. Throws (state unchanged) on an index error.
    func apply(_ batch: ChatTimelineBatch, now: Date) throws -> TimelinePublication {
        let touched = batch.diffs.flatMap(\.carriedItems)
        let detailsBefore = projector.replyDetails
        for item in touched { projector.replyDetails[item.id] = batch.replyDetails[item.id] }
        let before = projector.buffer.items.count
        let projected: ProjectedTimeline
        do {
            projected = try projector.apply(batch.diffs, now: now)
        } catch {
            projector.replyDetails = detailsBefore
            throw error
        }
        echoAliases = batch.echoAliases.isEmpty ? echoAliases : batch.echoAliases
        let acceptedCompanyItems: [String: ChatItem] = Dictionary(uniqueKeysWithValues: projected.snapshot.rows.compactMap {
            $0.item.companyTurn != nil && $0.item.interim ? ($0.id, $0.item) : nil
        })
        absorb(touched.map { acceptedCompanyItems[$0.id] ?? $0 })
        if ProbeLog.isEnabled, touched.contains(where: \.isLocalEcho) {
            ProbeLog.mark(.timelineBatch, id: LiveFlowLog.fingerprint(roomID),
                          fields: ["ops": ChatDiff.probeShape(batch.diffs), "before": String(before),
                                   "change": String(describing: projected.snapshot.change)])
        }
        var next = publication(projected)
        if case .channel(.some, _) = projector.context.companyTurnScope {
            next.channelTurnItems = touched.filter { $0.companyTurn != nil }
        }
        return next
    }

    func setTyping(_ names: [String], participants: [TypingParticipant] = [], now: Date) -> TimelinePublication? {
        guard projector.typingNames != names || projector.typingParticipants != participants else { return nil }
        projector.typingNames = names
        projector.typingParticipants = participants
        return publication(projector.project(now: now))
    }

    func updatePresentation(scope: RoomContext.CompanyTurnScope?, knownNames: [String: String],
                            now: Date) -> TimelinePublication? {
        let scopeChanged = projector.context.companyTurnScope != scope
        guard scopeChanged || self.knownNames != knownNames else { return nil }
        projector.context.companyTurnScope = scope
        self.knownNames = knownNames
        guard projector.sequence > 0 else { return nil }
        let projected = projector.project(now: now)
        if scopeChanged { absorb(projected.snapshot.rows.map(\.item)) }
        let previousRows = lastPublishedRows
        var publication = publication(projected)
        guard scopeChanged || publication.projected.snapshot.rows != previousRows else { return nil }
        publication.followsChanges = scopeChanged
        return publication
    }

    func setLoadingEarlier(_ loading: Bool, now: Date) -> TimelinePublication? {
        guard projector.isLoadingEarlier != loading else { return nil }
        projector.isLoadingEarlier = loading
        return publication(projector.project(now: now))
    }

    func suppressSchedules(_ executions: Set<ChatScheduleExecution>) {
        projector.settledSchedules.formUnion(executions)
    }

    func settleSchedule(_ execution: ChatScheduleExecution, now: Date) -> TimelinePublication {
        projector.settledSchedules.insert(execution)
        return publication(projector.project(now: now))
    }

    /// The clock moved past a transcript deadline.
    func tick(now: Date) -> TimelinePublication {
        publication(projector.project(now: now))
    }

    /// The parse cache for the items a batch carried, then forget rows that
    /// left the buffer (one pass over plain values). Reply details left
    /// behind for a gone row are dropped here too; the pass that just ran
    /// never looked them up.
    private func absorb(_ touched: [ChatItem]) {
        var changed = false
        for item in touched {
            // My own messages show literally (B6) unless they carry Matrix
            // HTML (sent from desktop, or the phone's own mention links).
            if (item.isOwn && item.bubbleHTML == nil) || !Self.rendersMarkdown(item.kind) {
                if parsedBodies.removeValue(forKey: item.id) != nil { changed = true }
            } else if parsedBodies[item.id]?.matches(item) != true {
                let attributed: AttributedString?
                if let botAPI = item.botAPI {
                    // R7: a rich block's clean `text_html` or its plain body,
                    // never the v1 fallback tail that repeats its cards.
                    attributed = botAPI.displayHTML.map {
                        MatrixHTML.parseBotAPI($0, fallback: item.body)
                    } ?? MessageMarkup.parsePlain(item.body)
                } else if let html = item.bubbleHTML, let rich = MatrixHTML.parse(html) {
                    attributed = rich
                } else {
                    // HTML past its bounds or unparseable: the body, as today.
                    attributed = item.isOwn ? nil : MessageMarkup.parse(item.markdownBody)
                }
                if let attributed {
                    changed = true
                    parsedBodies[item.id] = ParsedBody(
                        body: item.body,
                        markdownBody: item.markdownBody,
                        botAPIFormattedBody: item.botAPI?.displayHTML,
                        isBotAPI: item.botAPI != nil,
                        formattedHTML: item.bubbleHTML,
                        attributed: attributed
                    )
                } else if parsedBodies.removeValue(forKey: item.id) != nil {
                    changed = true
                }
            }
        }
        let live = Set(projector.buffer.items.lazy.map(\.id))
        mappedSenderIDs = Set(projector.buffer.items.lazy.map(\.sender))
        let parsedCount = parsedBodies.count
        parsedBodies = parsedBodies.filter { live.contains($0.key) }
        if parsedBodies.count != parsedCount { changed = true }
        projector.replyDetails = projector.replyDetails.filter { live.contains($0.key) }
        if changed { parsedRevision &+= 1 }
    }

    private func publication(_ projected: ProjectedTimeline) -> TimelinePublication {
        let context = projector.context
        let ask: String? = if context.kind == .assistant, !context.isCompanyPrivateCos,
                     context.agentUserIDs.count == 1, let agent = context.agentUserIDs.first {
            AgentScreenAsk.eventID(in: projector.buffer.items, agentUserID: agent)
        } else { nil }
        var projected = projected
        for index in projected.snapshot.rows.indices where !knownNames.isEmpty {
            var row = projected.snapshot.rows[index]
            if row.item.kind.isEventContent {
                row.item.senderName = MobileSenderLabelPolicy.label(senderID: row.item.sender,
                    profileDisplayName: row.item.senderName, knownNames: knownNames)
            }
            if var details = row.replyDetails, case let .ready(sender, profile, preview) = details.state {
                details.state = .ready(sender: sender, senderName: MobileSenderLabelPolicy.label(
                    senderID: sender, profileDisplayName: profile, knownNames: knownNames), preview: preview)
                row.replyDetails = details
            }
            for reader in row.readers.indices {
                row.readers[reader].name = MobileSenderLabelPolicy.label(senderID: row.readers[reader].userID,
                    profileDisplayName: row.readers[reader].name, knownNames: knownNames)
            }
            projected.snapshot.rows[index] = row
        }
        lastPublishedRows = projected.snapshot.rows
        return TimelinePublication(projected: projected, parsedBodies: parsedBodies,
                                   parsedRevision: parsedRevision, echoAliases: echoAliases,
                                   agentScreenAskEventID: ask, companyTurnScope: context.companyTurnScope,
                                   mappedSenderIDs: mappedSenderIDs,
                                   workConsentNotice: WorkConsentNotice.latest(projector.buffer.items,
                                                                               context: context),
                                   macCompanionNotice: MacCompanionBridgeNotice.latest(projector.buffer.items,
                                                                                       context: context))
    }

    private static func rendersMarkdown(_ kind: ChatItem.Kind) -> Bool {
        switch kind {
        case .message, .notice, .image, .file: true
        default: false
        }
    }
}

/// One room's timeline on one session. Closing it (or replacing the
/// session) ends it; the store builds a new one on the next session.
@MainActor
final class TimelineController {
    let roomID: String
    let generation: UInt64
    private let source: any ChatTimelineSource
    var rosterTimeline: Timeline? { (source as? SDKTimelineSource)?.rosterTimeline }
    private let pipeline: TimelinePipeline
    private let clock: @Sendable () -> Date
    private var consumer: Task<Void, Never>?
    private var isClosed = false
    private var initialBatchApplied: AsyncStream<Void>.Continuation?
    private enum PageSignal { case boundary, idle, timeout }
    /// Installed on the main actor before invoking the source. Its consumer
    /// cannot observe this call's early statuses before tracking exists.
    private var pagePublication: (id: UUID, started: Bool, idle: Bool,
                                  completion: AsyncStream<PageSignal>.Continuation)?
    private var pageRequest: Task<Bool, Error>?
    private var outputEnded = false
    private var paginationState = PaginationState.idle(hitTimelineStart: false)
    private var projectionTail: Task<Void, Never>?
    private let pagePublicationTimeout: Duration

    /// Called on the main actor, in source order.
    var onPublication: ((TimelinePublication) -> Void)?
    var onInitialBatch: ((TimelinePublication) -> Void)?
    var onPaginationStatus: ((PaginationState) -> Void)?
    /// Typing user IDs from a source that also stands in for the room's
    /// typing listener (the scripted one). The SDK source never sends them:
    /// live typing comes from `TypingController`.
    var onTypingUserIDs: (([String]) -> Void)?
    /// The timeline is unusable (an out-of-order batch); rebuild it.
    var onFailure: (() -> Void)?

    /// The room's SDK timeline. The caller sets the callbacks, then calls
    /// `start()`, so the first batch (the SDK's cache) cannot be published
    /// to nobody. `aliases`: the previous timeline's `echoAliases`.
    static func make(room: Room, mapperRoom: ItemMapperRoom, generation: UInt64,
                     aliases: [String: String], calendar: Calendar = .current, threadRootID: String? = nil,
                     parkedRetryAdmits: @escaping @Sendable () async -> Bool = { true },
                     clock: @escaping @Sendable () -> Date) async throws -> TimelineController {
        let source = try await SDKTimelineSource.make(room: room, mapperRoom: mapperRoom, aliases: aliases,
                                                      calendar: calendar, threadRootID: threadRootID,
                                                      parkedRetryAdmits: parkedRetryAdmits)
        return TimelineController(source: source, roomID: mapperRoom.roomID, context: mapperRoom.context,
                                  generation: generation, echoAliases: aliases, calendar: calendar, clock: clock)
    }

    /// The room's encryption state for the mapper (rule 10).
    static func encryption(of room: Room) async -> Bool? {
        await SDKTimelineSource.encryption(of: room)
    }

    static func cachedEncryption(of room: Room) -> Bool? {
        SDKTimelineSource.cachedEncryption(of: room)
    }

    /// Any source: the scripted one in Debug UI tests, the SDK's via `make`.
    init(source: any ChatTimelineSource, roomID: String, context: RoomContext, generation: UInt64,
         echoAliases: [String: String] = [:], calendar: Calendar = .current,
         clock: @escaping @Sendable () -> Date,
         pagePublicationTimeout: Duration = .seconds(5)) {
        self.pagePublicationTimeout = pagePublicationTimeout
        self.roomID = roomID
        self.generation = generation
        self.source = source
        self.clock = clock
        pipeline = TimelinePipeline(roomID: roomID, context: context, generation: generation, calendar: calendar,
                                    echoAliases: echoAliases)
    }

    /// Starts the source and consumes its outputs in order.
    func start(settledSchedules: Set<ChatScheduleExecution> = [], awaitingInitialBatch: Bool = false) async {
        if !settledSchedules.isEmpty { await pipeline.suppressSchedules(settledSchedules) }
        guard !isClosed, consumer == nil else { return }
        let (initialBatch, completion) = AsyncStream<Void>.makeStream()
        if awaitingInitialBatch { initialBatchApplied = completion }
        let outputs = source.outputs
        consumer = Task { [weak self] in
            for await output in outputs {
                guard let self, !self.isClosed else { return }
                switch output {
                case let .batch(batch):
                    await self.projectInOrder { controller in
                        await controller.consume(batch)
                    }
                    if self.outputEnded { return }
                case let .pagination(state):
                    await self.projectInOrder { controller in
                        if state == .paginating {
                            controller.pagePublication?.started = true
                            controller.pagePublication?.idle = false
                        }
                        await controller.publishPagination(state)
                        if state != .paginating {
                            controller.pagePublication?.idle = true
                            controller.pagePublication?.completion.yield(.idle)
                        }
                    }
                case let .outputBoundary(id):
                    if id == self.pagePublication?.id {
                        self.pagePublication?.completion.yield(.boundary)
                    }
                case let .typing(userIDs):
                    self.onTypingUserIDs?(userIDs)
                }
            }
            self?.outputEnded = true
            self?.finishInitialBatch()
            self?.pagePublication?.completion.finish()
        }
        await source.start()
        if awaitingInitialBatch {
            var iterator = initialBatch.makeAsyncIterator()
            _ = await iterator.next()
            finishInitialBatch()
        }
    }

    private func consume(_ batch: ChatTimelineBatch) async {
        do {
            let publication = try await pipeline.apply(batch, now: clock())
            guard !isClosed else { return }
            onPublication?(publication)
            let initial = onInitialBatch
            onInitialBatch = nil
            initial?(publication)
            finishInitialBatch()
        } catch {
            guard !isClosed else { return }
            outputEnded = true
            finishInitialBatch()
            pagePublication?.completion.finish()
            onFailure?()
        }
    }

    /// A scope, name or typing update can arrive while a batch is projecting.
    /// Deliver each sequence before its successor so the store still sees
    /// the batch's insert, reply and retry effects.
    private func projectInOrder(_ update: @escaping @MainActor @Sendable (TimelineController) async -> Void) async {
        let previous = projectionTail
        let next = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !self.isClosed else { return }
            await update(self)
        }
        projectionTail = next
        await next.value
    }

    private func finishInitialBatch() {
        initialBatchApplied?.finish()
        initialBatchApplied = nil
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        finishInitialBatch()
        pageRequest?.cancel()
        pagePublication?.completion.finish()
        consumer?.cancel()
        consumer = nil
        onPublication = nil
        onInitialBatch = nil
        onPaginationStatus = nil
        onTypingUserIDs = nil
        onFailure = nil
        let source = source
        Task { await source.stop() }
    }

    // MARK: Non-diff inputs

    func updatePresentation(scope: RoomContext.CompanyTurnScope?, knownNames: [String: String]) async {
        await projectInOrder { controller in
            let publication = await controller.pipeline.updatePresentation(scope: scope, knownNames: knownNames,
                                                                             now: controller.clock())
            controller.publish(publication)
        }
    }

    func clearUnreadFlag() async throws {
        guard !isClosed, let live = source as? any UnreadFlagTimelineSource else { throw CancellationError() }
        try await live.clearUnreadFlag()
    }

    func setTyping(_ participants: [TypingParticipant]) async {
        await projectInOrder { controller in
            controller.publish(await controller.pipeline.setTyping(participants.compactMap(\.name),
                                                                   participants: participants, now: controller.clock()))
        }
    }

    func settleSchedule(_ execution: ChatScheduleExecution) async {
        await projectInOrder { controller in
            controller.publish(await controller.pipeline.settleSchedule(execution, now: controller.clock()))
        }
    }

    func tick() async {
        await projectInOrder { controller in
            controller.publish(await controller.pipeline.tick(now: controller.clock()))
        }
    }

    private func publish(_ publication: TimelinePublication?) {
        guard !isClosed, let publication else { return }
        onPublication?(publication)
    }

    // MARK: Actions

    /// B6. `send` only queues; the local echo arrives as a diff. A queue the
    /// SDK disabled after a recoverable failure is woken first, so it resends
    /// the earlier message before this one and order holds (the hotfix's
    /// `before_send` rule, `SendQueueRules`).
    func send(text: String, replyToEventID: String?, mentions: OutgoingMentions = .none) async throws {
        try await SendQueueRules.send(text: text, replyTo: replyToEventID, mentions: mentions,
                                      on: source, woke: logWake)
    }

    func send(attachment: OutgoingChatAttachment, caption: String?,
              replyToEventID: String?) async throws {
        try await SendQueueRules.send(attachment: attachment, caption: caption,
                                      replyTo: replyToEventID, on: source, woke: logWake)
    }

    /// B20: people chats only (the core checks).
    func edit(_ ref: ChatEventRef, text: String) async throws {
        try await source.edit(ref, text: text)
    }

    func redact(_ ref: ChatEventRef) async throws {
        try await source.redact(ref)
    }

    func toggleReaction(_ ref: ChatEventRef, key: String) async throws {
        try await source.toggleReaction(ref, key: key)
    }

    /// B8 "Thử lại": by the failure kind, then a disabled queue is woken
    /// (`SendQueueRules`).
    func repair(_ repair: SendRepair) async throws {
        try await SendQueueRules.repair(repair, on: source, woke: logWake)
    }

    /// B8 "Xóa": the request never went out; nothing is kept on the phone. A
    /// disabled queue is woken afterwards, or what waited behind the aborted
    /// request would stay sending (`SendQueueRules`).
    func abort(_ ref: ChatEventRef, wakesQueue: Bool = true) async throws {
        try await SendQueueRules.abort(ref, on: source, wakesQueue: wakesQueue, woke: logWake)
    }

    /// B5. The core owns the page slot for search, scrolling and background
    /// loading. Coalesce unexpected concurrent callers instead of converting
    /// a scroll load into a failure or issuing a second SDK request.
    func paginateBackwards(events: UInt16) async throws -> Bool {
        guard !isClosed else { throw CancellationError() }
        if let pageRequest { return try await pageRequest.value }
        let request = Task {
            defer { self.pageRequest = nil }
            return try await self.performPage(events: events)
        }
        pageRequest = request
        return try await request.value
    }

    private func performPage(events: UInt16) async throws -> Bool {
        let id = UUID()
        let (published, completion) = AsyncStream.makeStream(of: PageSignal.self)
        pagePublication = (id, false, false, completion)
        defer { completion.finish(); pagePublication = nil }
        let hitStart = try await source.paginateBackwards(numEvents: events)
        guard !isClosed, !Task.isCancelled else { throw CancellationError() }
        if !outputEnded {
            // Flush queued outputs before deciding whether loading was seen.
            // A published loading-to-idle transition already delivers the rows.
            // Only sources without that transition need the boundary marker.
            let marker = Task { [source] in
                if !(await source.markOutputBoundary(id)), self.outputEnded { completion.finish() }
            }
            let timeout = Task { [pagePublicationTimeout] in
                do { try await Task.sleep(for: pagePublicationTimeout) } catch { return }
                completion.yield(.timeout)
                completion.finish()
            }
            defer { marker.cancel(); timeout.cancel() }
            var flushed = false
            for await signal in published {
                guard !isClosed, !Task.isCancelled else { throw CancellationError() }
                switch signal {
                case .boundary: flushed = true
                case .idle: break
                case .timeout:
                    #if DEBUG
                    UITestProbe.append("search.page.timeout bound=\(pagePublicationTimeout)",
                                       to: "search-placement.txt")
                    #endif
                    await finishPageStatusIfNeeded(hitStart: hitStart)
                    return hitStart
                }
                if pagePublication?.started == true && pagePublication?.idle == true { break }
                if flushed && pagePublication?.started == false { break }
            }
        }
        guard !isClosed, !Task.isCancelled else { throw CancellationError() }
        await finishPageStatusIfNeeded(hitStart: hitStart)
        return hitStart
    }

    /// A missing idle must not leave the core/pager at `.paginating` after
    /// the call completed: that would make the next search wait forever too.
    private func finishPageStatusIfNeeded(hitStart: Bool) async {
        await projectInOrder { controller in
            guard controller.paginationState == .paginating else { return }
            await controller.publishPagination(.idle(hitTimelineStart: hitStart))
        }
    }

    private func publishPagination(_ state: PaginationState) async {
        paginationState = state
        onPaginationStatus?(state)
        publish(await pipeline.setLoadingEarlier(state == .paginating, now: clock()))
    }

    /// B13 (`.readPublic` / `.readPrivate`) and B15 (`.fullyRead(eventID:)`).
    func sendReceipt(_ receipt: ChatReceipt) async throws {
        try await source.sendReceipt(receipt)
    }

    /// B21: loads the original of a reply that is not in the timeline.
    func fetchReplyDetails(eventID: String) async {
        await source.fetchReplyDetails(eventID: eventID)
    }

    // MARK: Private

    /// The hotfix's content-free line for each room queue woken.
    private var logWake: @Sendable (SendQueueRules.Wake) -> Void {
        let roomID = roomID
        return { wake in LiveFlowLog.sendQueue(.roomEnabled, outcome: wake.rawValue, roomID: roomID) }
    }
}
