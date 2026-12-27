import AtumChat
import AtumNativeAPI
import AtumRichText
import Foundation
import MatrixRustSDK

protocol UnreadFlagTimelineSource: ChatTimelineSource {
    func clearUnreadFlag() async throws
}

enum ParsedBodiesUpdate: Sendable {
    case full([String: ParsedBody])
    case delta(updated: [String: ParsedBody], removed: [String])
}

struct TimelinePublication: Sendable {
    let projected: ProjectedTimeline
    let parsedBodiesUpdate: ParsedBodiesUpdate
    var parsedRevision: UInt64 = 0
    let echoAliases: [String: String]
    let agentScreenAskEventID: String?
    let companyTurnScope: RoomContext.CompanyTurnScope?
    let mappedSenderIDs: Set<String>
    var channelTurnItems: [ChatItem] = []
    var followsChanges = true
    var rowsChanged = true
    var workConsentNotice: WorkConsentNotice? = nil
    var macCompanionNotice: MacCompanionBridgeNotice? = nil

    var parsedBodies: [String: ParsedBody] {
        switch parsedBodiesUpdate {
        case let .full(all): all
        case let .delta(updated, _): updated
        }
    }
}

struct ParsedBody: Equatable, Sendable {
    let body: String
    let markdownBody: String
    let botAPIFormattedBody: String?
    let isBotAPI: Bool
    let formattedHTML: String?
    let attributed: AttributedString
    let blocks: [MarkdownBlocks.Block]
    let links: [(text: String, url: URL)]

    init(body: String, markdownBody: String, botAPIFormattedBody: String?, isBotAPI: Bool,
         formattedHTML: String? = nil, attributed: AttributedString) {
        self.body = body; self.markdownBody = markdownBody
        self.botAPIFormattedBody = botAPIFormattedBody; self.isBotAPI = isBotAPI
        self.formattedHTML = formattedHTML; self.attributed = attributed
        blocks = MarkdownBlocks.blocks(attributed)
        links = MarkdownBlocks.links(in: attributed)
    }

    func matches(_ item: ChatItem) -> Bool {
        body == item.body && markdownBody == item.markdownBody
            && botAPIFormattedBody == item.botAPI?.displayHTML && isBotAPI == (item.botAPI != nil)
            && formattedHTML == item.bubbleHTML
    }

    static func == (lhs: ParsedBody, rhs: ParsedBody) -> Bool {
        lhs.body == rhs.body && lhs.markdownBody == rhs.markdownBody
            && lhs.botAPIFormattedBody == rhs.botAPIFormattedBody && lhs.isBotAPI == rhs.isBotAPI
            && lhs.formattedHTML == rhs.formattedHTML && lhs.attributed == rhs.attributed
    }
}

/// Off-main incremental projector, markdown/HTML memoization cache, and per-row label applicator.
actor TimelinePipeline {
    private let roomID: String
    private var projector: TimelineProjector
    private var parsedBodies = [String: ParsedBody]()
    private var parsedRevision: UInt64 = 0
    private var echoAliases: [String: String]
    private var mappedSenderIDs = Set<String>()
    private var knownNames = [String: String]()
    private var lastPublishedRows = [ChatRow]()
    private var publishedIndexByID = [String: Int]()
    private var lastAgentScreenAskEventID: String?
    private var lastWorkConsentNotice: WorkConsentNotice?
    private var lastMacCompanionNotice: MacCompanionBridgeNotice?

    init(roomID: String, context: RoomContext, generation: UInt64, calendar: Calendar,
         echoAliases: [String: String], knownNames: [String: String] = [:]) {
        self.roomID = roomID
        self.echoAliases = echoAliases
        self.knownNames = knownNames
        projector = TimelineProjector(generation: generation, context: context, options: .s1, calendar: calendar)
    }

    func apply(_ batch: ChatTimelineBatch, now: Date) throws -> TimelinePublication {
        let touched = batch.diffs.flatMap(\.carriedItems)
        let detailsBefore = projector.replyDetails
        for item in touched where projector.replyDetails[item.id] != batch.replyDetails[item.id] {
            projector.replyDetails[item.id] = batch.replyDetails[item.id]
        }
        let before = projector.buffer.items.count
        let projected: ProjectedTimeline
        do { projected = try projector.apply(batch.diffs, now: now) }
        catch { projector.replyDetails = detailsBefore; throw error }
        echoAliases = batch.echoAliases.isEmpty ? echoAliases : batch.echoAliases

        var next: TimelinePublication
        if let changedIDs = projected.changedRowIDs, projected.snapshot.rows.count == lastPublishedRows.count {
            let parsedUpdate = absorb(touched, pruneMissing: false)
            next = incrementalPublication(projected, changedIDs: changedIDs, touched: touched, parsedUpdate: parsedUpdate)
        } else {
            // The visible winner for an echo ID can change on removal without
            // a carried item. Parse the projected body, including company edits.
            let parsedUpdate = absorb(projected.snapshot.rows.lazy.map(\.item), pruneMissing: true)
            next = fullPublication(projected, parsedUpdate: parsedUpdate)
        }
        if ProbeLog.isEnabled, touched.contains(where: \.isLocalEcho) {
            ProbeLog.mark(.timelineBatch, id: LiveFlowLog.fingerprint(roomID),
                          fields: ["ops": ChatDiff.probeShape(batch.diffs), "before": String(before),
                                   "change": String(describing: projected.snapshot.change)])
        }
        if case .channel(.some, _) = projector.context.companyTurnScope {
            next.channelTurnItems = touched.filter { $0.companyTurn != nil }
        }
        return next
    }

    func setTyping(_ names: [String], participants: [TypingParticipant] = [], now: Date) -> TimelinePublication? {
        guard projector.typingNames != names || projector.typingParticipants != participants else { return nil }
        projector.typingNames = names; projector.typingParticipants = participants
        return fullPublication(projector.project(now: now))
    }

    func updatePresentation(scope: RoomContext.CompanyTurnScope?, knownNames: [String: String], now: Date) -> TimelinePublication? {
        let scopeChanged = projector.context.companyTurnScope != scope
        guard scopeChanged || self.knownNames != knownNames else { return nil }
        projector.context.companyTurnScope = scope; self.knownNames = knownNames
        guard projector.sequence > 0 else { return nil }
        let projected = projector.project(now: now)
        let parsedUpdate: ParsedBodiesUpdate? = scopeChanged
            ? absorb(projected.snapshot.rows.map(\.item), pruneMissing: true) : nil
        var publication = fullPublication(projected, parsedUpdate: parsedUpdate)
        guard scopeChanged || publication.rowsChanged else { return nil }
        publication.followsChanges = scopeChanged
        return publication
    }

    func setLoadingEarlier(_ loading: Bool, now: Date) -> TimelinePublication? {
        guard projector.isLoadingEarlier != loading else { return nil }
        projector.isLoadingEarlier = loading
        return fullPublication(projector.project(now: now))
    }

    func suppressSchedules(_ executions: Set<ChatScheduleExecution>) { projector.settledSchedules.formUnion(executions) }

    func settleSchedule(_ execution: ChatScheduleExecution, now: Date) -> TimelinePublication {
        projector.settledSchedules.insert(execution)
        return fullPublication(projector.project(now: now))
    }

    func tick(now: Date) -> TimelinePublication { fullPublication(projector.project(now: now)) }

    private func absorb(_ touched: some Sequence<ChatItem>, pruneMissing: Bool) -> ParsedBodiesUpdate {
        var changed = false
        var deltaUpdated = [String: ParsedBody]()
        var deltaRemoved = [String]()
        for item in touched {
            mappedSenderIDs.insert(item.sender)
            if (item.isOwn && item.bubbleHTML == nil) || !Self.rendersMarkdown(item.kind) {
                if parsedBodies.removeValue(forKey: item.id) != nil {
                    changed = true
                    if !pruneMissing { deltaRemoved.append(item.id) }
                }
            } else if parsedBodies[item.id]?.matches(item) != true {
                let attributed: AttributedString? = if let botAPI = item.botAPI {
                    botAPI.displayHTML.map { MatrixHTML.parseBotAPI($0, fallback: item.body) } ?? MessageMarkup.parsePlain(item.body)
                } else if let html = item.bubbleHTML, let rich = MatrixHTML.parse(html) {
                    rich
                } else {
                    item.isOwn ? nil : MessageMarkup.parse(item.markdownBody)
                }
                if let attributed {
                    changed = true
                    let parsed = ParsedBody(
                        body: item.body, markdownBody: item.markdownBody, botAPIFormattedBody: item.botAPI?.displayHTML,
                        isBotAPI: item.botAPI != nil, formattedHTML: item.bubbleHTML, attributed: attributed)
                    parsedBodies[item.id] = parsed
                    if !pruneMissing { deltaUpdated[item.id] = parsed }
                } else if parsedBodies.removeValue(forKey: item.id) != nil {
                    changed = true
                    if !pruneMissing { deltaRemoved.append(item.id) }
                }
            }
        }
        if pruneMissing {
            let live = Set(projector.buffer.items.lazy.map(\.id))
            mappedSenderIDs = Set(projector.buffer.items.lazy.map(\.sender))
            let before = parsedBodies.count
            parsedBodies = parsedBodies.filter { live.contains($0.key) }
            if parsedBodies.count != before { changed = true }
            if projector.replyDetails.keys.contains(where: { !live.contains($0) }) {
                projector.replyDetails = projector.replyDetails.filter { live.contains($0.key) }
            }
        }
        if changed { parsedRevision &+= 1 }
        return pruneMissing ? .full(parsedBodies) : .delta(updated: deltaUpdated, removed: deltaRemoved)
    }

    private func incrementalPublication(_ projected: ProjectedTimeline, changedIDs: Set<String>, touched: [ChatItem],
                                        parsedUpdate: ParsedBodiesUpdate) -> TimelinePublication {
        var projected = projected, changed = false
        for id in changedIDs {
            guard let idx = publishedIndexByID[id], projected.snapshot.rows.indices.contains(idx) else {
                return fullPublication(projected, parsedUpdate: .full(parsedBodies))
            }
            var row = projected.snapshot.rows[idx]
            if !knownNames.isEmpty { applyKnownNames(to: &row) }
            if lastPublishedRows[idx] != row { lastPublishedRows[idx] = row; changed = true }
        }
        projected.snapshot.rows = lastPublishedRows
        let context = projector.context
        if context.kind == .assistant, !context.isCompanyPrivateCos, context.agentUserIDs.count == 1,
           let agent = context.agentUserIDs.first, touched.contains(where: { $0.sender == agent || $0.isOwn }) {
            lastAgentScreenAskEventID = AgentScreenAsk.eventID(in: projector.buffer.items, agentUserID: agent)
        }
        return makePublication(projected, rowsChanged: changed, parsedUpdate: parsedUpdate)
    }

    private func fullPublication(_ projected: ProjectedTimeline,
                                 parsedUpdate: ParsedBodiesUpdate? = nil) -> TimelinePublication {
        let context = projector.context
        lastAgentScreenAskEventID = (context.kind == .assistant && !context.isCompanyPrivateCos && context.agentUserIDs.count == 1)
            ? context.agentUserIDs.first.flatMap { AgentScreenAsk.eventID(in: projector.buffer.items, agentUserID: $0) } : nil
        lastWorkConsentNotice = WorkConsentNotice.latest(projector.buffer.items, context: context)
        lastMacCompanionNotice = MacCompanionBridgeNotice.latest(projector.buffer.items, context: context)
        var projected = projected
        if !knownNames.isEmpty {
            for index in projected.snapshot.rows.indices { applyKnownNames(to: &projected.snapshot.rows[index]) }
        }
        let changed = projected.snapshot.rows != lastPublishedRows
        lastPublishedRows = projected.snapshot.rows
        publishedIndexByID = Dictionary(uniqueKeysWithValues: lastPublishedRows.enumerated().map { ($0.element.id, $0.offset) })
        return makePublication(projected, rowsChanged: changed, parsedUpdate: parsedUpdate ?? .delta(updated: [:], removed: []))
    }

    private func makePublication(_ projected: ProjectedTimeline, rowsChanged: Bool,
                                 parsedUpdate: ParsedBodiesUpdate) -> TimelinePublication {
        TimelinePublication(
            projected: projected, parsedBodiesUpdate: parsedUpdate, parsedRevision: parsedRevision, echoAliases: echoAliases,
            agentScreenAskEventID: lastAgentScreenAskEventID, companyTurnScope: projector.context.companyTurnScope,
            mappedSenderIDs: mappedSenderIDs, rowsChanged: rowsChanged,
            workConsentNotice: lastWorkConsentNotice, macCompanionNotice: lastMacCompanionNotice)
    }

    private func applyKnownNames(to row: inout ChatRow) {
        if row.item.kind.isEventContent {
            row.item.senderName = MobileSenderLabelPolicy.label(senderID: row.item.sender, profileDisplayName: row.item.senderName, knownNames: knownNames)
        }
        if var details = row.replyDetails, case let .ready(sender, profile, preview) = details.state {
            details.state = .ready(sender: sender, senderName: MobileSenderLabelPolicy.label(
                senderID: sender, profileDisplayName: profile, knownNames: knownNames), preview: preview)
            row.replyDetails = details
        }
        for i in row.readers.indices {
            row.readers[i].name = MobileSenderLabelPolicy.label(senderID: row.readers[i].userID, profileDisplayName: row.readers[i].name, knownNames: knownNames)
        }
    }

    private static func rendersMarkdown(_ kind: ChatItem.Kind) -> Bool {
        switch kind { case .message, .notice, .image, .file: true; default: false }
    }
}

/// Element X–style incremental room timeline controller.
@MainActor
final class RoomTimelineController {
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
    private var pagePublication: (id: UUID, started: Bool, idle: Bool, completion: AsyncStream<PageSignal>.Continuation)?
    private var pageRequest: Task<Bool, Error>?
    private var outputEnded = false
    private var paginationState = PaginationState.idle(hitTimelineStart: false)
    private var projectionTail: Task<Void, Never>?
    private let pagePublicationTimeout: Duration

    var onPublication: ((TimelinePublication) -> Void)?
    var onInitialBatch: ((TimelinePublication) -> Void)?
    var onPaginationStatus: ((PaginationState) -> Void)?
    var onTypingUserIDs: (([String]) -> Void)?
    var onFailure: (() -> Void)?

    static func make(room: Room, mapperRoom: ItemMapperRoom, generation: UInt64, aliases: [String: String],
                     knownNames: [String: String] = [:],
                     calendar: Calendar = .current, threadRootID: String? = nil,
                     parkedRetryAdmits: @escaping @Sendable () async -> Bool = { true },
                     clock: @escaping @Sendable () -> Date) async throws -> RoomTimelineController {
        let source = try await SDKTimelineSource.make(room: room, mapperRoom: mapperRoom, aliases: aliases,
                                                      calendar: calendar, threadRootID: threadRootID, parkedRetryAdmits: parkedRetryAdmits)
        return RoomTimelineController(source: source, roomID: mapperRoom.roomID, context: mapperRoom.context,
                                      generation: generation, echoAliases: aliases, knownNames: knownNames,
                                      calendar: calendar, clock: clock)
    }

    static func encryption(of room: Room) async -> Bool? { await SDKTimelineSource.encryption(of: room) }
    static func cachedEncryption(of room: Room) -> Bool? { SDKTimelineSource.cachedEncryption(of: room) }

    /// Updates `isEncrypted` in place on the live `SDKTimelineSource`.
    /// A reload restores hidden plaintext, bot metadata and plain-room link previews.
    func updateEncryption(_ isEncrypted: Bool?) async -> Bool {
        guard let sdk = source as? SDKTimelineSource else { return false }
        return await sdk.updateEncryption(isEncrypted)
    }

    init(source: any ChatTimelineSource, roomID: String, context: RoomContext, generation: UInt64,
         echoAliases: [String: String] = [:], knownNames: [String: String] = [:],
         calendar: Calendar = .current,
         clock: @escaping @Sendable () -> Date, pagePublicationTimeout: Duration = .seconds(5)) {
        self.pagePublicationTimeout = pagePublicationTimeout
        self.roomID = roomID; self.generation = generation; self.source = source; self.clock = clock
        pipeline = TimelinePipeline(roomID: roomID, context: context, generation: generation,
                                    calendar: calendar, echoAliases: echoAliases, knownNames: knownNames)
    }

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
                    await self.projectInOrder { await $0.consume(batch) }
                    if self.outputEnded { return }
                case let .pagination(state):
                    await self.projectInOrder { controller in
                        if state == .paginating { controller.pagePublication?.started = true; controller.pagePublication?.idle = false }
                        await controller.publishPagination(state)
                        if state != .paginating { controller.pagePublication?.idle = true; controller.pagePublication?.completion.yield(.idle) }
                    }
                case let .outputBoundary(id):
                    if id == self.pagePublication?.id { self.pagePublication?.completion.yield(.boundary) }
                case let .typing(userIDs):
                    self.onTypingUserIDs?(userIDs)
                }
            }
            self?.outputEnded = true; self?.finishInitialBatch(); self?.pagePublication?.completion.finish()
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
            let initial = onInitialBatch; onInitialBatch = nil; initial?(publication)
            finishInitialBatch()
        } catch {
            guard !isClosed else { return }
            outputEnded = true; finishInitialBatch(); pagePublication?.completion.finish(); onFailure?()
        }
    }

    private func projectInOrder(_ update: @escaping @MainActor @Sendable (RoomTimelineController) async -> Void) async {
        let previous = projectionTail
        let next = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !self.isClosed else { return }
            await update(self)
        }
        projectionTail = next
        await next.value
    }

    private func finishInitialBatch() { initialBatchApplied?.finish(); initialBatchApplied = nil }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        finishInitialBatch(); pageRequest?.cancel(); pagePublication?.completion.finish()
        consumer?.cancel(); consumer = nil
        onPublication = nil; onInitialBatch = nil; onPaginationStatus = nil; onTypingUserIDs = nil; onFailure = nil
        let source = source; Task { await source.stop() }
    }

    func updatePresentation(scope: RoomContext.CompanyTurnScope?, knownNames: [String: String]) async {
        await projectInOrder { $0.publish(await $0.pipeline.updatePresentation(scope: scope, knownNames: knownNames, now: $0.clock())) }
    }

    func clearUnreadFlag() async throws {
        guard !isClosed, let live = source as? any UnreadFlagTimelineSource else { throw CancellationError() }
        try await live.clearUnreadFlag()
    }

    func setTyping(_ participants: [TypingParticipant]) async {
        await projectInOrder { $0.publish(await $0.pipeline.setTyping(participants.compactMap(\.name), participants: participants, now: $0.clock())) }
    }

    func settleSchedule(_ execution: ChatScheduleExecution) async {
        await projectInOrder { $0.publish(await $0.pipeline.settleSchedule(execution, now: $0.clock())) }
    }

    func tick() async { await projectInOrder { $0.publish(await $0.pipeline.tick(now: $0.clock())) } }

    private func publish(_ publication: TimelinePublication?) {
        guard !isClosed, let publication else { return }
        onPublication?(publication)
    }

    func send(text: String, replyToEventID: String?, mentions: OutgoingMentions = .none) async throws {
        try await SendQueueRules.send(text: text, replyTo: replyToEventID, mentions: mentions, on: source, woke: logWake)
    }

    func send(attachment: OutgoingChatAttachment, caption: String?, replyToEventID: String?) async throws {
        try await SendQueueRules.send(attachment: attachment, caption: caption, replyTo: replyToEventID, on: source, woke: logWake)
    }

    // Keep the final account, consent and encryption checks, room wake and
    // SDK handoff in one MainActor turn. The join can safely suspend afterwards.
    func enqueueVoice(_ attachment: OutgoingChatAttachment, room: Room,
                      isCurrent: @MainActor () -> Bool) throws -> SendAttachmentJoinHandle {
        try Task.checkCancellation()
        guard !isClosed, let timeline = rosterTimeline, isCurrent() else {
            throw VoiceNoteMatrixError.unavailable
        }
        SendQueueRules.wakeIfDisabled(room, woke: logWake)
        return try timeline.sendPreparedAttachment(attachment, caption: nil, mentions: nil, replyTo: nil)
    }

    func edit(_ ref: ChatEventRef, text: String) async throws { try await source.edit(ref, text: text) }
    func redact(_ ref: ChatEventRef) async throws { try await source.redact(ref) }
    func toggleReaction(_ ref: ChatEventRef, key: String) async throws { try await source.toggleReaction(ref, key: key) }
    func repair(_ repair: SendRepair) async throws { try await SendQueueRules.repair(repair, on: source, woke: logWake) }
    func abort(_ ref: ChatEventRef, wakesQueue: Bool = true) async throws {
        try await SendQueueRules.abort(ref, on: source, wakesQueue: wakesQueue, woke: logWake)
    }
    func sendReceipt(_ receipt: ChatReceipt) async throws { try await source.sendReceipt(receipt) }
    func fetchReplyDetails(eventID: String) async { await source.fetchReplyDetails(eventID: eventID) }

    func paginateBackwards(events: UInt16) async throws -> Bool {
        guard !isClosed else { throw CancellationError() }
        if let pageRequest { return try await pageRequest.value }
        let request = Task { defer { self.pageRequest = nil }; return try await self.performPage(events: events) }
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
            let marker = Task { [source] in if !(await source.markOutputBoundary(id)), self.outputEnded { completion.finish() } }
            let timeout = Task { [pagePublicationTimeout] in
                do { try await Task.sleep(for: pagePublicationTimeout) } catch { return }
                completion.yield(.timeout); completion.finish()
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
                    UITestProbe.append("search.page.timeout bound=\(pagePublicationTimeout)", to: "search-placement.txt")
                    #endif
                    await finishPageStatusIfNeeded(hitStart: hitStart)
                    return hitStart
                }
                if (pagePublication?.started == true && pagePublication?.idle == true) || (flushed && pagePublication?.started == false) { break }
            }
        }
        guard !isClosed, !Task.isCancelled else { throw CancellationError() }
        await finishPageStatusIfNeeded(hitStart: hitStart)
        return hitStart
    }

    private func finishPageStatusIfNeeded(hitStart: Bool) async {
        await projectInOrder { controller in
            guard controller.paginationState == .paginating else { return }
            await controller.publishPagination(.idle(hitTimelineStart: hitStart))
        }
    }

    private func publishPagination(_ state: PaginationState) async {
        paginationState = state; onPaginationStatus?(state)
        publish(await pipeline.setLoadingEarlier(state == .paginating, now: clock()))
    }

    private var logWake: @Sendable (SendQueueRules.Wake) -> Void {
        let roomID = roomID
        return { LiveFlowLog.sendQueue(.roomEnabled, outcome: $0.rawValue, roomID: roomID) }
    }
}

// MARK: - MatrixRustSDK Timeline Source

extension SendQueueRules {
    /// Synchronous counterpart for a registered SDK room with a live timeline.
    static func wakeIfDisabled(_ room: Room, woke: (Wake) -> Void) {
        guard !room.isSendQueueEnabled() else { return }
        room.enableSendQueue(enable: true)
        woke(.beforeSend)
    }
}

private enum SDKTimelineInput: Sendable {
    case diffs([TimelineDiff]), pagination(PaginationState), outputBoundary(UUID)
}

actor SDKTimelineSource: UnreadFlagTimelineSource {
    static let configuration = TimelineConfiguration(
        focus: .live(hideThreadedEvents: false),
        filter: .eventFilter(filter: .exclude([
            .membershipChange(.any), .profileChange,
            .eventType(timelineEventTypeFromString(s: AppBotChatChipsSignal.eventType)),
        ])),
        internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .messageLikeEvents, reportUtds: false
    )

    static func threadConfiguration(rootEventID: String) -> TimelineConfiguration {
        TimelineConfiguration(focus: .thread(rootEventId: rootEventID), filter: configuration.filter,
                              internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .messageLikeEvents, reportUtds: false)
    }

    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    nonisolated var rosterTimeline: Timeline? { threadRootID == nil ? timeline : nil }

    private let roomID: String
    private let room: Room
    private let timeline: Timeline
    private let threadRootID: String?
    private let mapper: ItemMapper
    private let outputContinuation: AsyncStream<ChatTimelineOutput>.Continuation
    private let inputs: AsyncStream<SDKTimelineInput>
    private let inputContinuation: AsyncStream<SDKTimelineInput>.Continuation
    private var consumer: Task<Void, Never>?
    private var listenerHandle: TaskHandle?
    private var paginationHandle: TaskHandle?
    private var paginationListener: TimelinePaginationListener?
    private var isStarting = false, isStopped = false
    private var autoRetried = Set<ChatEventRef>()
    private let parkedRetryAdmits: @Sendable () async -> Bool
    private var mappedPlainSensitiveContent = false
    private var hiddenPlaintext = Set<String>(), probedIdentities = [String: String](), loggedFailures = Set<String>()

    static func make(room: Room, mapperRoom: ItemMapperRoom, aliases: [String: String],
                     calendar: Calendar = .current, threadRootID: String? = nil,
                     parkedRetryAdmits: @escaping @Sendable () async -> Bool = { true }) async throws -> SDKTimelineSource {
        let config: TimelineConfiguration
        if let threadRootID {
            guard CompanyThreadAttention.isRootID(threadRootID), room.membership() == .joined else { throw RoomThreadsFailure.unavailable }
            config = threadConfiguration(rootEventID: threadRootID)
        } else {
            config = configuration
        }
        let timeline = try await room.timelineWithConfiguration(configuration: config)
        return SDKTimelineSource(roomID: mapperRoom.roomID, room: room, timeline: timeline,
                                 mapper: ItemMapper(room: mapperRoom, aliases: aliases, calendar: calendar),
                                 threadRootID: threadRootID, parkedRetryAdmits: parkedRetryAdmits)
    }

    static func cachedEncryption(of room: Room) -> Bool? { encryptionValue(room.encryptionState()) }
    static func encryption(of room: Room) async -> Bool? { encryptionValue(try? await room.latestEncryptionState()) }
    private static func encryptionValue(_ state: EncryptionState?) -> Bool? {
        switch state { case .encrypted?: true; case .notEncrypted?: false; case .unknown?, nil: nil }
    }

    private init(roomID: String, room: Room, timeline: Timeline, mapper: ItemMapper, threadRootID: String? = nil,
                 parkedRetryAdmits: @escaping @Sendable () async -> Bool = { true }) {
        self.parkedRetryAdmits = parkedRetryAdmits; self.roomID = roomID; self.room = room
        self.timeline = timeline; self.mapper = mapper; self.threadRootID = threadRootID
        (outputs, outputContinuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
        (inputs, inputContinuation) = AsyncStream.makeStream(of: SDKTimelineInput.self)
    }

    func updateEncryption(_ isEncrypted: Bool?) -> Bool {
        mapper.updateEncryption(isEncrypted)
        return isEncrypted == false && (!hiddenPlaintext.isEmpty || mappedPlainSensitiveContent)
    }

    func start() async {
        guard !isStopped, !isStarting, listenerHandle == nil else { return }
        isStarting = true; defer { isStarting = false }
        let inputs = inputs
        consumer = Task { [weak self] in
            for await input in inputs { guard let self else { return }; await self.handle(input) }
        }
        let handle = await timeline.addListener(listener: TimelineDiffListener(continuation: inputContinuation))
        guard !isStopped else { handle.cancel(); return }
        listenerHandle = handle
        let listener = TimelinePaginationListener(continuation: inputContinuation)
        paginationListener = listener
        let pagination = try? await timeline.subscribeToBackPaginationStatus(listener: listener)
        guard !isStopped else { pagination?.cancel(); return }
        paginationHandle = pagination
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        listenerHandle?.cancel(); listenerHandle = nil
        paginationHandle?.cancel(); paginationHandle = nil; paginationListener = nil
        inputContinuation.finish(); consumer?.cancel(); consumer = nil; outputContinuation.finish()
    }

    private func handle(_ input: SDKTimelineInput) {
        guard !isStopped else { return }
        switch input {
        case let .diffs(diffs): outputContinuation.yield(.batch(map(diffs)))
        case let .pagination(state): outputContinuation.yield(.pagination(state))
        case let .outputBoundary(id): outputContinuation.yield(.outputBoundary(id))
        }
    }

    private func map(_ diffs: [TimelineDiff]) -> ChatTimelineBatch {
        if diffs.contains(where: { if case .reset = $0 { true } else if case .clear = $0 { true } else { false } }) {
            mapper.beginReset()
            mappedPlainSensitiveContent = false
            hiddenPlaintext.removeAll()
        }
        var mapped = [MappedItem]()
        let chatDiffs = diffs.map { ChatDiff($0) { let v = mapper.map($0); mapped.append(v); return v.item } }
        mapper.finishBatch()
        var replyDetails = [String: ChatReplyDetails]()
        for value in mapped {
            if let details = value.replyDetails { replyDetails[value.item.id] = details }
            note(value)
        }
        return ChatTimelineBatch(diffs: chatDiffs, replyDetails: replyDetails, echoAliases: mapper.aliases)
    }

    private func note(_ value: MappedItem) {
        let id = value.item.id
        if value.isTokenParked, let ref = value.item.eventOrTransactionId { retryTokenParked(ref) }
        switch value.item.kind {
        case .message, .notice, .image: mappedPlainSensitiveContent = true
        default: break
        }
        let hiddenBefore = hiddenPlaintext.count
        if value.isHiddenPlaintext { hiddenPlaintext.insert(id) } else { hiddenPlaintext.remove(id) }
        if hiddenPlaintext.count != hiddenBefore {
            LiveFlowLog.timeline(outcome: hiddenPlaintext.isEmpty ? "plaintext_none" : "plaintext_hidden", roomID: roomID, count: hiddenPlaintext.count)
        }
        if let failure = value.sendFailureClass {
            if loggedFailures.insert(id).inserted { LiveFlowLog.sendQueue(.sendFailed, outcome: failure, roomID: roomID) }
        } else { loggedFailures.remove(id) }
        if ProbeLog.isEnabled, value.item.isOwn,
           value.item.isLocalEcho || value.item.isEdited || id.hasPrefix(DisplayIdentityTable.localPrefix) {
            let phase = value.item.isEdited ? "edit" : (value.item.isLocalEcho ? "local" : "remote")
            let ref: String = switch value.item.eventOrTransactionId {
            case let .event(id)?: "event:" + id
            case let .transaction(id)?: "transaction:" + id
            case nil: "none"
            }
            let line = "\(value.uniqueID)|\(ref)|\(phase)"
            if probedIdentities[id] != line {
                probedIdentities[id] = line
                ProbeLog.mark(.itemIdentity, id: LiveFlowLog.fingerprint(roomID),
                              fields: ["uniqueId": value.uniqueID, "eventOrTransactionId": ref, "phase": phase, "displayId": id])
            }
        }
    }

    private func retryTokenParked(_ ref: ChatEventRef) {
        guard MobileSendRecoveryPolicy.autoRetriesAfterRenewal(
            failureIsExpiredToken: true, isRecoverable: false, alreadyRetried: autoRetried.contains(ref)) else { return }
        autoRetried.insert(ref)
        let timeline = timeline, roomID = roomID, admits = parkedRetryAdmits
        Task {
            guard await admits() else { LiveFlowLog.sendQueue(.autoRetry, outcome: "token_parked_consent_held", roomID: roomID); return }
            let retried = (try? await timeline.retrySend(itemId: ref.sdk, target: .event)) ?? false
            LiveFlowLog.sendQueue(.autoRetry, outcome: retried ? "token_parked_retried" : "token_parked_failed", roomID: roomID)
        }
    }

    func send(text: String, replyTo eventID: String?) async throws { try await send(text: text, replyTo: eventID, mentions: .none) }

    func send(text: String, replyTo eventID: String?, mentions: OutgoingMentions) async throws {
        let content = try await RoomMentionMatrix.message(text, mentions: mentions, in: room)
        if let eventID { _ = try await timeline.sendReply(msg: content, eventId: eventID) } else { _ = try await timeline.send(msg: content) }
    }

    func send(attachment: OutgoingChatAttachment, caption: String?, replyTo eventID: String?) async throws {
        let handle = try timeline.sendPreparedAttachment(attachment, caption: caption, mentions: nil, replyTo: eventID)
        // Wait for the SDK's SendQueue to ingest the attachment and emit its local echo.
        // Propagate enqueue errors so ConversationStore restores the unsent item honestly.
        // Remove only the thumbnail file after ingestion; keep `filePath` in the disposable
        // launch-cleaned staging folder so local-echo previews and QuickLook never race ENOENT.
        try await handle.join()
        await AttachmentPreparer.shared.removeThumbnail(attachment)
    }

    func edit(_ item: ChatEventRef, text: String) async throws {
        let plain = try messageEventContentNew(msgtype: .text(content: TextMessageContent(body: text, formatted: nil)))
        try await timeline.edit(eventOrTransactionId: item.sdk, newContent: .roomMessage(content: plain))
    }

    func redact(_ item: ChatEventRef) async throws { try await timeline.redactEvent(eventOrTransactionId: item.sdk, reason: nil) }
    func toggleReaction(_ item: ChatEventRef, key: String) async throws { _ = try await timeline.toggleReaction(itemId: item.sdk, key: key) }
    func isSendQueueEnabled() -> Bool { room.isSendQueueEnabled() }
    func enableSendQueue() { room.enableSendQueue(enable: true) }
    func retrySend(_ item: ChatEventRef) async throws { _ = try await timeline.retrySend(itemId: item.sdk, target: .event) }
    func abortSend(_ item: ChatEventRef) async throws { try await timeline.abortSend(itemId: item.sdk, target: .event) }
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { try await timeline.paginateBackwards(numEvents: numEvents) }
    func fetchReplyDetails(eventID: String) async { try? await timeline.fetchDetailsForEvent(eventId: eventID) }

    func markOutputBoundary(_ id: UUID) -> Bool {
        guard !isStopped else { return false }
        if case .terminated = inputContinuation.yield(.outputBoundary(id)) { return false }
        return true
    }

    func sendReceipt(_ receipt: ChatReceipt) async throws {
        if threadRootID != nil {
            if case .fullyRead = receipt { return }
            try await timeline.markAsRead(receiptType: .readPrivate)
            return
        }
        switch receipt {
        case .readPublic: try await timeline.markAsRead(receiptType: .read)
        case .readPrivate: try await timeline.markAsRead(receiptType: .readPrivate)
        case let .readMain(eventID, isPrivate):
            try await room.sendSingleReceipt(receiptType: isPrivate ? .readPrivate : .read, thread: .main, eventId: eventID)
        case let .fullyRead(eventID): try await timeline.sendReadReceipt(receiptType: .fullyRead, eventId: eventID)
        }
    }

    func clearUnreadFlag() async throws {
        guard threadRootID == nil, !isStopped, room.membership() == .joined else { throw CancellationError() }
        try await room.setUnreadFlag(newValue: false)
    }
}

private extension ChatEventRef {
    var sdk: EventOrTransactionId {
        switch self { case let .event(id): .eventId(eventId: id); case let .transaction(id): .transactionId(transactionId: id) }
    }
}

private final class TimelineDiffListener: TimelineListener {
    private let continuation: AsyncStream<SDKTimelineInput>.Continuation
    init(continuation: AsyncStream<SDKTimelineInput>.Continuation) { self.continuation = continuation }
    func onUpdate(diff: [TimelineDiff]) { continuation.yield(.diffs(diff)) }
}

private final class TimelinePaginationListener: PaginationStatusListener {
    private let continuation: AsyncStream<SDKTimelineInput>.Continuation
    init(continuation: AsyncStream<SDKTimelineInput>.Continuation) { self.continuation = continuation }
    func onUpdate(status: PaginationStatus) {
        let state: PaginationState = switch status { case let .idle(hit): .idle(hitTimelineStart: hit); case .paginating: .paginating }
        continuation.yield(.pagination(state))
    }
}

extension Timeline {
    func sendPreparedAttachment(_ attachment: OutgoingChatAttachment, caption: String?,
                                mentions: Mentions?, replyTo eventID: String?) throws -> SendAttachmentJoinHandle {
        let extraContentJSON: String? = switch attachment.kind {
        case let .voice(_, _, extra): extra
        case .image, .file: nil
        }
        let parameters = UploadParameters(source: .file(filename: attachment.filePath), caption: caption,
                                          formattedCaption: nil, mentions: mentions, inReplyTo: eventID,
                                          extraContentJson: extraContentJSON)
        let kind: AttachmentKind = switch attachment.kind {
        case let .image(width, height, isAnimated):
            .image(
                imageInfo: ImageInfo(
                    height: height, width: width, mimetype: attachment.mimetype, size: attachment.byteSize,
                    thumbnailInfo: attachment.thumbnailPath.flatMap { path in
                        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)
                            .map { ThumbnailInfo(height: attachment.thumbnailHeight, width: attachment.thumbnailWidth,
                                                 mimetype: "image/jpeg", size: $0.uint64Value) }
                    },
                    thumbnailSource: nil, blurhash: nil, isAnimated: isAnimated
                ),
                thumbnailSource: attachment.thumbnailPath.map { .file(filename: $0) }
            )
        case .file:
            .file(fileInfo: FileInfo(mimetype: attachment.mimetype, size: attachment.byteSize, thumbnailInfo: nil, thumbnailSource: nil))
        case let .voice(durationMilliseconds, waveform, _):
            // UniFFI truncates fractional seconds to nanoseconds. Half a
            // nanosecond avoids a rounded-down Double losing a whole wire ms.
            .voice(
                audioInfo: AudioInfo(
                    duration: Double(durationMilliseconds) / 1000 + 0.000_000_000_5,
                    size: attachment.byteSize,
                    mimetype: attachment.mimetype
                ),
                waveform: waveform.map { Float($0) / Float(VoiceNoteFormat.maximumPeak) }
            )
        }
        return try sendAttachment(params: parameters, attachment: kind)
    }
}
