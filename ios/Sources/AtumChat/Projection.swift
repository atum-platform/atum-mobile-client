import Foundation

public struct ProjectionOptions: Equatable, Sendable {
    public var showsDayDividers: Bool
    public var showsReadMarker: Bool
    public var showsTimelineStart: Bool
    public var marksSeen: Bool
    public var groupsRuns: Bool
    public var noAnswerAfter: TimeInterval?

    public init(showsDayDividers: Bool, showsReadMarker: Bool, showsTimelineStart: Bool,
                marksSeen: Bool = false, groupsRuns: Bool = false,
                noAnswerAfter: TimeInterval? = nil) {
        self.showsDayDividers = showsDayDividers
        self.showsReadMarker = showsReadMarker
        self.showsTimelineStart = showsTimelineStart
        self.marksSeen = marksSeen
        self.groupsRuns = groupsRuns
        self.noAnswerAfter = noAnswerAfter
    }

    public static let s1a = ProjectionOptions(showsDayDividers: false, showsReadMarker: false,
                                              showsTimelineStart: false)

    public static let s1 = ProjectionOptions(showsDayDividers: true, showsReadMarker: true,
                                             showsTimelineStart: true, marksSeen: true,
                                             groupsRuns: true, noAnswerAfter: Delivery.noAnswerAfter)
}

public struct ChatRow: Identifiable, Equatable, Hashable, Sendable {
    public var item: ChatItem
    public var showsSender: Bool
    public var showsQuote: Bool
    public var delivery: DeliveryMark
    public var isLatest: Bool
    public var showsNoAnswer: Bool
    public var grouping: RowGrouping
    public var replyDetails: ChatReplyDetails?
    public var readers: [ChatReader]
    public var typingParticipants: [TypingParticipant]
    public var showsTypingDots: Bool

    public var typingAccessibilityLine: TypingLine {
        guard showsTypingDots, case let .typing(names) = item.kind else { return .nobody }
        if typingParticipants.count > names.count { return .many }
        return TypingNames.line(names)
    }

    public var typingCompactNames: String {
        guard showsTypingDots, case let .typing(names) = item.kind else { return "" }
        return TypingNames.compactVisibleNames(names)
    }

    public init(item: ChatItem, showsSender: Bool = false, showsQuote: Bool = false,
                delivery: DeliveryMark = .none, isLatest: Bool = false, showsNoAnswer: Bool = false,
                grouping: RowGrouping = .none, replyDetails: ChatReplyDetails? = nil,
                readers: [ChatReader] = [], typingParticipants: [TypingParticipant] = [],
                showsTypingDots: Bool = false) {
        self.item = item
        self.showsSender = showsSender
        self.showsQuote = showsQuote
        self.delivery = delivery
        self.isLatest = isLatest
        self.showsNoAnswer = showsNoAnswer
        self.grouping = grouping
        self.replyDetails = replyDetails
        self.readers = readers
        self.typingParticipants = typingParticipants
        self.showsTypingDots = showsTypingDots
    }

    public var id: String { item.id }
    public var accessibilityID: String { AccessibilityID.row(self) }
}

public struct Snapshot: Equatable, Sendable {
    public var rows: [ChatRow]
    public var change: SnapshotChange
    public var generation: UInt64

    public init(rows: [ChatRow], change: SnapshotChange, generation: UInt64) {
        self.rows = rows
        self.change = change
        self.generation = generation
    }

    public static let empty = Snapshot(rows: [], change: .reset, generation: 0)
}

public enum Projection {
    public static let typingRowID = "atum.typing"
    public static let loadingEarlierRowID = "atum.loading-earlier"

    public static func snapshot(buffer: TimelineBuffer, change: SnapshotChange, generation: UInt64,
                                context: RoomContext, typingNames: [String] = [],
                                typingParticipants: [TypingParticipant] = [],
                                isLoadingEarlier: Bool = false,
                                replyDetails: [String: ChatReplyDetails] = [:],
                                options: ProjectionOptions = .s1a, now: Date? = nil,
                                calendar: Calendar = .current) -> Snapshot {
        Snapshot(rows: rows(buffer.items, context: context, typingNames: typingNames,
                            typingParticipants: typingParticipants,
                            isLoadingEarlier: isLoadingEarlier, replyDetails: replyDetails,
                            options: options, now: now, calendar: calendar),
                 change: change, generation: generation)
    }

    public static func rows(_ items: [ChatItem], context: RoomContext, typingNames: [String] = [],
                            typingParticipants: [TypingParticipant] = [],
                            isLoadingEarlier: Bool = false,
                            replyDetails: [String: ChatReplyDetails] = [:],
                            options: ProjectionOptions = .s1a, now: Date? = nil,
                            calendar: Calendar = .current) -> [ChatRow] {
        var companyTurns = CompanyTurnMemory()
        return projectedRows(companyTurns.prepare(items, context: context, now: now).items,
                             context: context, typingNames: typingNames, typingParticipants: typingParticipants,
                             isLoadingEarlier: isLoadingEarlier,
                             replyDetails: replyDetails, options: options, now: now, calendar: calendar).rows
    }

    fileprivate static func projectedRows(_ items: [ChatItem], context: RoomContext, typingNames: [String],
                                          typingParticipants: [TypingParticipant],
                                          isLoadingEarlier: Bool, replyDetails: [String: ChatReplyDetails],
                                          options: ProjectionOptions, now: Date?, calendar: Calendar,
                                          settledSchedules: Set<ChatScheduleExecution> = [])
        -> (rows: [ChatRow], scheduleExpires: Date?, profiles: [String: ChatReader], hadDuplicates: Bool) {
        let companyAgent = context.activeCompanyBinding?.agentUserID
        let agents = context.companyView ? Set([companyAgent].compactMap { $0 }) : context.transientAgentUserIDs
        let shownItems = TransientLines.visibleItems(items, agents: agents, now: now,
                                                     settledSchedules: settledSchedules)
        let working = shownItems.last { item in
            guard TransientLines.isTransientLine(item, agents: agents) else { return false }
            if context.companyView { return item.companyTurn != nil && item.sender == companyAgent }
            return context.kind == .assistant
                && (context.workingLineSenderID == nil || item.sender == context.workingLineSenderID)
                && item.threadRoot == nil
        }
        var visible = shownItems
        visible.removeAll { item in
            if item.isSuppressedVoiceTranscript || item.voiceTranscriptNotice != nil { return false }
            if context.showsGroupThreads, item.isGroupThreadReply { return true }
            if TransientLines.isTransientLine(item, agents: agents) { return true }
            switch item.kind {
            case .dayDivider: return !options.showsDayDividers
            case .readMarker: return !options.showsReadMarker
            case .timelineStart: return !options.showsTimelineStart
            case .typing, .loadingEarlier, .roomState: return true
            case .notice, .message, .image, .file, .placeholder: return false
            }
        }
        visible = VoiceTranscriptContract.fold(visible, allBufferItems: shownItems)
        visible = ChatSubscriptionFallback.fold(visible)
        var seenIDs = Set<String>()
        var hadDuplicates = false
        visible.removeAll {
            if seenIDs.insert($0.id).inserted { return false }
            hadDuplicates = true
            return true
        }
        if options.showsDayDividers { visible = dropEmptyDays(visible) }
        if case .readMarker? = visible.last?.kind { visible.removeLast() }

        let latestIndex = visible.lastIndex(where: { $0.kind.isEventContent })
        let marks = options.marksSeen ? Delivery.marks(for: items, context: context) : nil
        let personalAssistant = context.kind == .assistant && !context.companyView
        let retryActive: Bool = if let latestIndex, visible[latestIndex].isOwn,
                                   case .failed = visible[latestIndex].delivery { true } else { false }
        let hasActivity = working != nil || !typingNames.isEmpty || !typingParticipants.isEmpty
        let noAnswerID: String? = if context.isJoined, personalAssistant, !hasActivity,
                                    let after = options.noAnswerAfter, let now {
            Delivery.noAnswerItemID(items, context: context, now: now, after: after)
        } else {
            nil
        }
        var rows: [ChatRow] = []
        rows.reserveCapacity(visible.count + 2)
        if isLoadingEarlier {
            rows.append(ChatRow(item: ChatItem(id: loadingEarlierRowID, kind: .loadingEarlier)))
        }
        var previousForSender: ChatItem?
        var previousForQuote: ChatItem?
        var profileIndex: [String: ChatReader]?
        func senderProfileIndex() -> [String: ChatReader] {
            if let profileIndex { return profileIndex }
            let index = Delivery.senderProfiles(items)
            profileIndex = index
            return index
        }
        for (index, item) in visible.enumerated() {
            guard item.kind.isEventContent else {
                if case .dayDivider = item.kind { previousForSender = nil }
                rows.append(ChatRow(item: item))
                continue
            }
            var showsSender = false
            if item.kind != .notice {
                showsSender = context.kind.showsSenderLine && !item.isOwn
                    && previousForSender?.sender != item.sender
                previousForSender = item
            }
            let delivery = marks.map { $0[item.id] ?? .none } ?? Delivery.mark(for: item)
            let readers: [ChatReader] = if case .seen = delivery {
                Delivery.readers(of: item, profiles: senderProfileIndex(), context: context)
            } else {
                []
            }
            rows.append(ChatRow(item: item, showsSender: showsSender,
                                showsQuote: showsQuote(item, previous: previousForQuote, context: context),
                                delivery: delivery,
                                isLatest: index == latestIndex,
                                showsNoAnswer: item.id == noAnswerID,
                                replyDetails: item.replyTo == nil ? nil : replyDetails[item.id],
                                readers: readers))
            previousForQuote = item
        }
        let showsDots = !retryActive && noAnswerID == nil
        if context.isJoined, working != nil || (hasActivity && showsDots) {
            let participants = showsDots ? typingParticipants : []
            let names = participants.isEmpty && showsDots ? typingNames : participants.compactMap(\.name)
            var footer = ChatItem(id: typingRowID, kind: .typing(names: names), body: working?.body ?? "",
                                  progress: working?.progress)
            footer.companyTurn = working?.companyTurn
            if let working, footer.progress?.isScheduled == true {
                switch working.delivery {
                case .remote, .sent:
                    if working.eventID?.hasPrefix("$") != true || working.sender != context.workingLineSenderID {
                        footer.progress?.schedule = nil
                    } else {
                        footer.timestamp = working.timestamp
                    }
                case .sending, .failed:
                    footer.progress?.schedule = nil
                }
            }
            rows.append(ChatRow(item: footer, typingParticipants: participants, showsTypingDots: showsDots))
        }
        return (Grouping.apply(to: rows, context: context, groupsRuns: options.groupsRuns, calendar: calendar),
                working.flatMap(TransientLines.scheduleExpiry),
                profileIndex ?? Delivery.senderProfiles(items),
                hadDuplicates)
    }

    static func showsQuote(_ item: ChatItem, previous: ChatItem?, context: RoomContext) -> Bool {
        guard let replyTo = item.replyTo else { return false }
        switch item.kind {
        case .placeholder(.redacted), .placeholder(.undecryptable), .placeholder(.undecryptableOldHistory):
            return false
        default:
            break
        }
        let consecutiveReply = previous?.eventID == replyTo
        let fromAgent = !item.isOwn && context.agentUserIDs.contains(item.sender)
        return !consecutiveReply || item.threadRoot != nil || (!fromAgent && item.resultFor == nil)
    }

    private static func dropEmptyDays(_ items: [ChatItem]) -> [ChatItem] {
        var emptyDividers = IndexSet()
        var dayHasEvent = false
        for index in items.indices.reversed() {
            if case .dayDivider = items[index].kind {
                if !dayHasEvent { emptyDividers.insert(index) }
                dayHasEvent = false
            } else if items[index].kind.isEventContent {
                dayHasEvent = true
            }
        }
        guard !emptyDividers.isEmpty else { return items }
        return items.enumerated().compactMap { emptyDividers.contains($0.offset) ? nil : $0.element }
    }
}

public struct ProjectedTimeline: Equatable, Sendable {
    public var snapshot: Snapshot
    public var nextNoAnswerChange: Date?
    public var sequence: UInt64
    public var touchedItemIDs: Set<String>
    /// Non-nil when the pass updated only these existing row IDs in place (row order unchanged).
    public var changedRowIDs: Set<String>?

    public init(snapshot: Snapshot, nextNoAnswerChange: Date?, sequence: UInt64,
                touchedItemIDs: Set<String> = [], changedRowIDs: Set<String>? = nil) {
        self.snapshot = snapshot
        self.nextNoAnswerChange = nextNoAnswerChange
        self.sequence = sequence
        self.touchedItemIDs = touchedItemIDs
        self.changedRowIDs = changedRowIDs
    }
}

/// Incremental projector of one open timeline: applies hot-path `.set` and `.pushBack`
/// diffs in O(1) with neighbor-only `Grouping` and falls back to full projection on
/// structural or folding-sensitive batches.
public struct TimelineProjector: Sendable {
    public private(set) var buffer = TimelineBuffer()
    private var companyTurns = CompanyTurnMemory()
    public let generation: UInt64
    public var context: RoomContext {
        didSet { if oldValue != context { invalidateCache() } }
    }
    public var options: ProjectionOptions {
        didSet { if oldValue != options { invalidateCache() } }
    }
    public var calendar: Calendar {
        didSet { if oldValue != calendar { invalidateCache() } }
    }
    public var typingNames: [String] = [] { didSet { invalidateCache() } }
    public var typingParticipants: [TypingParticipant] = [] { didSet { invalidateCache() } }
    public var settledSchedules = Set<ChatScheduleExecution>() { didSet { invalidateCache() } }
    public var isLoadingEarlier = false { didSet { invalidateCache() } }
    public var replyDetails = [String: ChatReplyDetails]() { didSet { invalidateCache() } }
    public private(set) var sequence: UInt64 = 0

    private var cachedRows = [ChatRow]()
    private var rowIndexByID = [String: Int]()
    private var cachedProfiles = [String: ChatReader]()
    private var cachedRefresh: Date?
    private var hadDuplicates = false
    private var bufferIDs = Set<String>()
    private var interimSources = Set<String>()
    private var hasSidecars = false
    private var hasCache = false

    public init(generation: UInt64, context: RoomContext, options: ProjectionOptions = .s1,
                calendar: Calendar = .current) {
        self.generation = generation
        self.context = context
        self.options = options
        self.calendar = calendar
    }

    public mutating func apply(_ diffs: [ChatDiff], now: Date) throws -> ProjectedTimeline {
        if hasCache, !hadDuplicates, !context.companyView, diffs.count == 1, cachedRefresh.map({ now < $0 }) ?? true {
            if let incremental = try applyIncremental(diffs[0], now: now) {
                return incremental
            }
        }
        let change = try buffer.apply(diffs, hidesGroupThreadReplies: context.showsGroupThreads)
        var projected = project(change: change, now: now)
        projected.touchedItemIDs = Set(diffs.lazy.flatMap(\.carriedItems).map(\.id))
        return projected
    }

    public mutating func project(change: SnapshotChange = .inPlace, now: Date) -> ProjectedTimeline {
        sequence &+= 1
        let company = companyTurns.prepare(buffer.items, context: context, now: now)
        let (rows, scheduleExpires, profiles, duplicates) = Projection.projectedRows(
            company.items, context: context, typingNames: typingNames, typingParticipants: typingParticipants,
            isLoadingEarlier: isLoadingEarlier,
            replyDetails: replyDetails, options: options, now: now, calendar: calendar,
            settledSchedules: settledSchedules)
        let deadline: Date? = if context.isJoined, rows.last?.id != Projection.typingRowID,
                                 let after = options.noAnswerAfter {
            Delivery.noAnswerDeadline(buffer.items, context: context, now: now, after: after)
        } else {
            nil
        }
        let refresh = [deadline, company.expires, scheduleExpires].compactMap { $0 }.min()
        cachedRows = rows
        cachedProfiles = profiles
        cachedRefresh = refresh
        // A hidden echo can share the visible row's ID. Index the raw buffer,
        // including sidecars and thread replies removed before visible deduplication.
        bufferIDs.removeAll(keepingCapacity: true)
        interimSources.removeAll(keepingCapacity: true)
        hasSidecars = false
        for item in buffer.items {
            bufferIDs.insert(item.id)
            if item.interim, let source = item.replyTo { interimSources.insert(source) }
            if item.voiceTranscriptNotice != nil || item.subscriptionFallback != nil { hasSidecars = true }
        }
        hadDuplicates = duplicates || bufferIDs.count != buffer.items.count
        hasCache = true
        rowIndexByID = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
        return ProjectedTimeline(snapshot: Snapshot(rows: rows, change: change, generation: generation),
                                 nextNoAnswerChange: refresh, sequence: sequence)
    }

    private mutating func invalidateCache() {
        hasCache = false
        rowIndexByID.removeAll(keepingCapacity: false)
    }

    private mutating func applyIncremental(_ diff: ChatDiff, now: Date) throws -> ProjectedTimeline? {
        let companyAgent = context.activeCompanyBinding?.agentUserID
        let agents = context.companyView ? Set([companyAgent].compactMap { $0 }) : context.transientAgentUserIDs
        switch diff {
        case let .set(bufIndex, newItem):
            guard buffer.items.indices.contains(bufIndex) else {
                throw TimelineReducerError.indexOutOfRange(diffIndex: 0)
            }
            let oldItem = buffer.items[bufIndex]
            guard oldItem.id == newItem.id,
                  let rowIdx = rowIndexByID[newItem.id],
                  cachedRows.indices.contains(rowIdx),
                  cachedRows[rowIdx].item == oldItem,
                  isIncrementalSimpleEvent(oldItem, agents: agents),
                  isIncrementalSimpleEvent(newItem, agents: agents),
                  oldItem.sender == newItem.sender,
                  oldItem.isOwn == newItem.isOwn,
                  oldItem.threadRoot == newItem.threadRoot,
                  oldItem.timestamp == newItem.timestamp,
                  oldItem.senderName == newItem.senderName,
                  oldItem.senderAvatarURI == newItem.senderAvatarURI,
                  oldItem.kind == newItem.kind,
                  oldItem.replyTo == newItem.replyTo,
                  oldItem.isAudioMessage == newItem.isAudioMessage,
                  oldItem.body == newItem.body || !affectsInterim(newItem, agents: agents) else {
                return nil
            }
            // A new event ID can bind an existing notice. Delivery changes
            // can settle progress or hide/reveal a previously suppressed footer.
            if oldItem.eventID != newItem.eventID && (hasSidecars || context.kind == .assistant)
                || oldItem.delivery != newItem.delivery && (context.kind == .assistant || agents.contains(newItem.sender)
                    || !typingNames.isEmpty || !typingParticipants.isEmpty) {
                return nil
            }
            _ = try buffer.apply([diff], hidesGroupThreadReplies: context.showsGroupThreads)
            let delivery = deliveryMark(for: newItem)
            let readers = deliveryReaders(for: newItem, delivery: delivery)
            var row = cachedRows[rowIdx]
            row.item = newItem
            row.delivery = delivery
            row.readers = readers
            row.replyDetails = newItem.replyTo == nil ? nil : replyDetails[newItem.id]
            row.showsQuote = Projection.showsQuote(newItem, previous: previousEventItem(before: rowIdx), context: context)
            if !options.groupsRuns {
                row.showsSender = showsSenderUnGrouped(newItem, at: rowIdx)
            }
            cachedRows[rowIdx] = row
            var changedIDs: Set<String> = [newItem.id]
            for idx in Grouping.updateNeighbors(in: &cachedRows, around: rowIdx, context: context,
                                                groupsRuns: options.groupsRuns, calendar: calendar) {
                changedIDs.insert(cachedRows[idx].id)
            }
            if oldItem.eventID != newItem.eventID, let nextIdx = nextEventRowIndex(after: rowIdx) {
                let updated = Projection.showsQuote(cachedRows[nextIdx].item, previous: newItem, context: context)
                if cachedRows[nextIdx].showsQuote != updated {
                    cachedRows[nextIdx].showsQuote = updated
                    changedIDs.insert(cachedRows[nextIdx].id)
                }
            }
            sequence &+= 1
            return ProjectedTimeline(
                snapshot: Snapshot(rows: cachedRows, change: .inPlace, generation: generation),
                nextNoAnswerChange: cachedRefresh,
                sequence: sequence,
                touchedItemIDs: [newItem.id],
                changedRowIDs: changedIDs
            )

        case let .pushBack(newItem):
            guard !bufferIDs.contains(newItem.id), rowIndexByID[newItem.id] == nil,
                  !hasSidecars, !affectsInterim(newItem, agents: agents),
                  typingNames.isEmpty, typingParticipants.isEmpty,
                  buffer.items.isEmpty || (buffer.items.last?.id == cachedRows.last?.id
                    && cachedRows.last?.item.kind.isEventContent == true),
                  !(context.kind == .assistant && !context.companyView && options.noAnswerAfter != nil),
                  cachedRows.last?.id != Projection.typingRowID,
                  cachedRows.last?.item.kind != .readMarker,
                  newItem.kind != .notice,
                  isIncrementalSimpleEvent(newItem, agents: agents),
                  profileMatchesCache(newItem) else {
                return nil
            }
            bufferIDs.insert(newItem.id)
            let change = buffer.appendUniqueEvent(newItem)
            if let prevLatest = previousEventRowIndex(before: cachedRows.count) {
                cachedRows[prevLatest].isLatest = false
            }
            let prevForQuote = previousEventItem(before: cachedRows.count)
            let delivery = deliveryMark(for: newItem)
            let readers = deliveryReaders(for: newItem, delivery: delivery)
            let newIndex = cachedRows.count
            let newRow = ChatRow(
                item: newItem,
                showsSender: options.groupsRuns ? false : showsSenderUnGrouped(newItem, at: newIndex),
                showsQuote: Projection.showsQuote(newItem, previous: prevForQuote, context: context),
                delivery: delivery,
                isLatest: true,
                showsNoAnswer: false,
                replyDetails: newItem.replyTo == nil ? nil : replyDetails[newItem.id],
                readers: readers
            )
            cachedRows.append(newRow)
            rowIndexByID[newItem.id] = newIndex
            Grouping.updateNeighbors(in: &cachedRows, around: newIndex, context: context,
                                     groupsRuns: options.groupsRuns, calendar: calendar)
            sequence &+= 1
            return ProjectedTimeline(
                snapshot: Snapshot(rows: cachedRows, change: change, generation: generation),
                nextNoAnswerChange: cachedRefresh,
                sequence: sequence,
                touchedItemIDs: [newItem.id]
            )

        default:
            return nil
        }
    }

    private func affectsInterim(_ item: ChatItem, agents: Set<String>) -> Bool {
        !item.isOwn && agents.contains(item.sender) && item.replyTo.map(interimSources.contains) == true
    }

    private func isIncrementalSimpleEvent(_ item: ChatItem, agents: Set<String>) -> Bool {
        guard item.kind.isEventContent, item.kind != .roomState,
              !item.isSuppressedVoiceTranscript, item.voiceTranscriptNotice == nil,
              item.subscriptionFallback == nil, item.companyTurn == nil,
              !item.interim, item.progress == nil, item.turnStatus == nil,
              item.workConsentPrompt == nil, item.macCompanionPrompt == nil,
              !item.isRedacted,
              !(context.showsGroupThreads && item.isGroupThreadReply),
              !TransientLines.isTransientLine(item, agents: agents) else {
            return false
        }
        return true
    }

    private func profileMatchesCache(_ item: ChatItem) -> Bool {
        let name = item.senderName.flatMap { $0.isEmpty ? nil : $0 }
        let avatar = item.senderAvatarURI.flatMap { $0.isEmpty ? nil : $0 }
        guard name != nil || avatar != nil else { return true }
        guard let existing = cachedProfiles[item.sender] else { return !options.marksSeen }
        return existing.name == name && existing.avatarURI == avatar
    }

    private func deliveryMark(for item: ChatItem) -> DeliveryMark {
        var mark = Delivery.mark(for: item)
        guard options.marksSeen, item.isOwn else { return mark }
        switch item.kind {
        case .message, .image, .file:
            var readers = Set(item.receiptUserIDs)
            readers.remove(context.ownUserID)
            if !readers.isEmpty { mark = .seen(readerCount: readers.count) }
        default:
            break
        }
        return mark
    }

    private func deliveryReaders(for item: ChatItem, delivery: DeliveryMark) -> [ChatReader] {
        guard case .seen = delivery else { return [] }
        return Delivery.readers(of: item, profiles: cachedProfiles, context: context)
    }

    private func previousEventRowIndex(before index: Int) -> Int? {
        var cursor = index - 1
        while cursor >= 0 {
            if cachedRows[cursor].item.kind.isEventContent { return cursor }
            cursor -= 1
        }
        return nil
    }

    private func nextEventRowIndex(after index: Int) -> Int? {
        var cursor = index + 1
        while cursor < cachedRows.count {
            if cachedRows[cursor].item.kind.isEventContent { return cursor }
            cursor += 1
        }
        return nil
    }

    private func previousEventItem(before index: Int) -> ChatItem? {
        previousEventRowIndex(before: index).map { cachedRows[$0].item }
    }

    private func showsSenderUnGrouped(_ item: ChatItem, at index: Int) -> Bool {
        guard item.kind != .notice, context.kind.showsSenderLine, !item.isOwn else { return false }
        var cursor = index - 1
        while cursor >= 0 {
            let prior = cachedRows[cursor].item
            if case .dayDivider = prior.kind { return true }
            if prior.kind.isEventContent, prior.kind != .notice { return prior.sender != item.sender }
            cursor -= 1
        }
        return true
    }
}
