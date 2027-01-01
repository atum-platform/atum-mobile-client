import Foundation

/// Pure, `Sendable` presentation for RD-7 Mobile Work v1 (`ios/App/Work/*`).
///
/// `AtumChat` sits below `AtumNativeAPI` in the package graph, so this file never
/// sees `MobileWorkStore` types. The app maps store state onto the small mirror
/// enums here (`HostPhase`, `ApprovalPhase`, …) and this file decides which copy
/// a state shows, which actions it allows and how values are formatted. Every
/// user-facing word is a `Text` token: a net-new `WorkPendingCopy` key, or one of
/// the 40 pinned export keys (`PinnedKey`) the app resolves through `LiveDesign`.
/// Nothing here holds thread content; it only projects values it is handed.
public enum MobileWorkPresentation {

    // MARK: - Copy tokens

    /// The pinned design-export keys RD-7 reuses verbatim (copy lock §0A).
    public enum PinnedKey: String, CaseIterable, Sendable {
        case work = "src.matrix.settings-index-copy.copies.sections.work"
        case personal = "shared.matrix-company-copy.copy.personal"
        case recent = "src.matrix.thread-copy.copy.recent"
        case running = "desktop.atum.managedModel.turnStatus.dispatched"
        case paused = "desktop.atum.awareness.states.paused"
        case completed = "src.matrix.assistant-card.copy.assistantCardCopies.routineCompleted"
        case failed = "desktop.common.failed"
        case stopped = "src.matrix.assistant-card.copy.assistantCardCopies.routineStopped"
        case unknown = "desktop.atum.awareness.epistemic.unknown"
        case expired = "desktop.atum.managedModel.turnStatus.expired"
        case done = "desktop.common.done"
        case waiting = "src.matrix.assistant-card.copy.assistantCardCopies.routineWaiting"
        case offline = "desktop.atum.awareness.states.offline"
        case unavailable = "desktop.atum.awareness.states.error"
        case reconnecting = "desktop.atum.offline.reconnecting"
        /// `{duration}` (`%1$@`).
        case workedFor = "desktop.atum.chat.workedFor"
        case justNow = "src.matrix.mobile-copy.mobileChatCopy.home.justNow"
        case cloud = "src.matrix.model-picker-copy.COPY.cloud"
        case search = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiSearch"
        case clearSearch = "src.matrix.model-picker-copy.COPY.clearSearch"
        case filterAll = "src.matrix.roster-create-copy.copies.filterAll"
        case filterMenu = "src.matrix.roster-create-copy.copies.filterMenu"
        case refresh = "desktop.common.refresh"
        case loading = "desktop.common.loading"
        case loadMore = "src.matrix.person-info-copy.copy.loadMore"
        case send = "desktop.common.send"
        case skip = "desktop.common.skip"
        case stop = "desktop.atum.browser.stop"
        case cancel = "desktop.common.cancel"
        case confirm = "desktop.common.confirm"
        case close = "desktop.common.close"
        case dismiss = "src.matrix.chat-copy.copies.dismiss"
        case retry = "desktop.common.retry"
        case tryAgain = "src.matrix.drive-copy.matrixDriveCopy.retry"
        case copy = "desktop.common.copy"
        case copied = "desktop.common.copied"
        case notNow = "src.matrix.mobile-copy.mobilePhoneCopy.notNow"
        case signInAgain = "src.matrix.drive-copy.matrixDriveCopy.signInAgain"
        case sessionExpiredTitle = "desktop.atum.auth.expiredTitle"
        case rateLimited = "desktop.atum.appView.rateLimited"
        // REQ-T3-MOBILE-LITERAL-GRAFT-01 (P1-E): reused pinned exports for the graft's native states.
        case reconnect = "src.matrix.launch-copy.copies.reconnect"
        case signOutPendingTitle = "src.matrix.sign-in-copy.copies.signOutPendingTitle"
        case linkHeld = "src.matrix.mobile-copy.mobileChatCopy.linkHeld"
    }

    /// One argument of a copy token.
    public enum Argument: Equatable, Sendable {
        case text(String)
        case count(Int)
    }

    /// One piece of user-facing copy, resolved by the app (`WorkCopyResolver`).
    public enum Text: Equatable, Sendable {
        case pending(WorkPendingCopy.Key, Argument? = nil)
        case pinned(PinnedKey, Argument? = nil)
        /// `diffSummary`, whose `{files}` is itself `diffFilesOne` / `diffFilesCount`.
        case diffSummary(files: Int, additions: Int, deletions: Int)

        /// The string for a token made only of net-new keys; nil for a pinned key,
        /// which only the app's `LiveDesign` can resolve.
        public func pendingString(locale: String) -> String? {
            switch self {
            case let .pending(key, argument):
                return MobileWorkPresentation.fill(WorkPendingCopy.template(key, locale: locale), argument)
            case let .diffSummary(files, additions, deletions):
                let filesText = MobileWorkPresentation.diffFiles(files).pendingString(locale: locale) ?? ""
                return WorkPendingCopy.diffSummary(files: filesText, additions: additions,
                                                   deletions: deletions, locale: locale)
            case .pinned:
                return nil
            }
        }
    }

    /// Fills a template's first positional argument (`%1$@` or `%1$lld`).
    public static func fill(_ template: String, _ argument: Argument?) -> String {
        switch argument {
        case nil: return template
        case let .text(value): return template.replacingOccurrences(of: "%1$@", with: value)
        case let .count(value): return template.replacingOccurrences(of: "%1$lld", with: String(value))
        }
    }

    /// How a status reads: the tone the app paints its dot or icon with.
    public enum Tone: Equatable, Sendable {
        case neutral, attention, active, success, danger
    }

    /// A notice: a title, an optional body and its tone.
    public struct Notice: Equatable, Sendable {
        public let title: Text
        public let body: Text?
        public let tone: Tone

        public init(_ title: Text, body: Text? = nil, tone: Tone = .neutral) {
            self.title = title
            self.body = body
            self.tone = tone
        }
    }

    // MARK: - Locale & time

    /// The `Locale` identifier for an app language (`zh` is Simplified Chinese).
    public static func localeIdentifier(_ language: String) -> String {
        switch WorkPendingCopy.normalized(language) {
        case "zh": return "zh-Hans"
        case "zh-Hant": return "zh-Hant"
        case let other: return other
        }
    }

    /// Parses an RFC 3339 wire timestamp, with or without fractional seconds.
    public static func parseTimestamp(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    /// A locale-formatted relative phrase ("5 min ago"); never in the future.
    public static func relativePhrase(for date: Date, now: Date, language: String) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: localeIdentifier(language))
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .named
        let interval = min(0, date.timeIntervalSince(now))
        return formatter.localizedString(fromTimeInterval: interval)
    }

    /// A row's "Updated …": `Just now` under a minute, else `Updated {time}`.
    public static func updated(_ timestamp: String?, now: Date, language: String) -> Text? {
        guard let date = parseTimestamp(timestamp) else { return nil }
        if now.timeIntervalSince(date) < 60 { return .pinned(.justNow) }
        return .pending(.updatedRelative, .text(relativePhrase(for: date, now: now, language: language)))
    }

    /// A Mac's "Last seen {time}" (offline and asleep Macs show only name and this).
    public static func lastSeen(_ timestamp: String?, now: Date, language: String) -> Text? {
        guard let date = parseTimestamp(timestamp) else { return nil }
        return .pending(.hostLastSeen, .text(relativePhrase(for: date, now: now, language: language)))
    }

    /// The detail header's "Last updated {time}".
    public static func lastUpdated(_ timestamp: String?, now: Date, language: String) -> Text? {
        guard let date = parseTimestamp(timestamp) else { return nil }
        return .pending(.detailLastUpdated, .text(relativePhrase(for: date, now: now, language: language)))
    }

    /// A locale-formatted duration ("1h 5m"), or nil for no elapsed time.
    public static func durationPhrase(milliseconds: Int64, language: String) -> String? {
        guard milliseconds >= 1000 else { return nil }
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: localeIdentifier(language))
        formatter.calendar = calendar
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = milliseconds >= 3_600_000 ? [.hour, .minute] : [.minute, .second]
        return formatter.string(from: TimeInterval(milliseconds) / 1000)
    }

    /// "Worked for {duration}".
    public static func workedFor(milliseconds: Int64, language: String) -> Text? {
        durationPhrase(milliseconds: milliseconds, language: language).map { .pinned(.workedFor, .text($0)) }
    }

    // MARK: - Counts

    public static func steps(_ count: Int64) -> Text? {
        guard count > 0 else { return nil }
        return count == 1 ? .pending(.stepsOne) : .pending(.stepsCount, .count(Int(count)))
    }

    public static func diffFiles(_ count: Int) -> Text {
        count == 1 ? .pending(.diffFilesOne) : .pending(.diffFilesCount, .count(count))
    }

    public static func diff(files: Int64, additions: Int64, deletions: Int64) -> Text? {
        guard files > 0 else { return nil }
        return .diffSummary(files: Int(files), additions: Int(additions), deletions: Int(deletions))
    }

    public static func pendingCount(_ count: Int64) -> Text? {
        guard count > 0 else { return nil }
        return count == 1 ? .pending(.pendingCountOne) : .pending(.pendingCountMany, .count(Int(count)))
    }

    /// The Needs you badge's spoken label (blocking items waiting).
    public static func badgeAccessibility(_ count: Int64) -> Text? {
        guard count > 0 else { return nil }
        return count == 1 ? .pending(.tabBadgeApprovalsOne) : .pending(.tabBadgeApprovalsCount, .count(Int(count)))
    }

    /// The badge's visible number, capped for the chip.
    public static func badgeNumber(_ count: Int64) -> String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : String(count)
    }

    // MARK: - Pairing code

    /// `123456` → `123 456`; nil unless exactly six ASCII digits.
    public static func groupedPairingCode(_ code: String?) -> String? {
        guard let digits = pairingDigits(code) else { return nil }
        return String(digits.prefix(3)) + " " + String(digits.suffix(3))
    }

    /// `123456` → `1 2 3 4 5 6`, so VoiceOver reads each digit.
    public static func spokenPairingCode(_ code: String?) -> String? {
        guard let digits = pairingDigits(code) else { return nil }
        return digits.map(String.init).joined(separator: " ")
    }

    private static func pairingDigits(_ code: String?) -> String? {
        guard let code else { return nil }
        let trimmed = code.filter { $0 != " " }
        guard trimmed.count == 6, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return trimmed
    }

    // MARK: - Groups & thread rows

    public enum Group: String, CaseIterable, Sendable {
        case needsYou, running, recent

        public var title: Text {
            switch self {
            case .needsYou: return .pending(.groupNeedsYou)
            case .running: return .pinned(.running)
            case .recent: return .pinned(.recent)
            }
        }
    }

    public enum RowState: Equatable, Sendable {
        case needsYou, running, failed, idle
    }

    public enum RequestKind: Equatable, Sendable {
        case approval, question
    }

    /// What a thread row carries, already lifted off the wire.
    public struct ThreadFacts: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let project: String
        public let branch: String?
        public let state: RowState
        public let pendingKind: RequestKind?

        public init(id: String, title: String, project: String, branch: String?, state: RowState,
                    pendingKind: RequestKind?) {
            self.id = id
            self.title = title
            self.project = project
            self.branch = branch
            self.state = state
            self.pendingKind = pendingKind
        }
    }

    /// A row's title, or `Untitled thread`.
    public static func title(_ title: String) -> Text? {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .pending(.untitledThread) : nil
    }

    /// A row's project, or `Personal project`.
    public static func project(_ project: String) -> Text? {
        project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .pending(.untitledProject) : nil
    }

    /// A row's status badge.
    public static func status(_ state: RowState, pendingKind: RequestKind?) -> (text: Text, tone: Tone) {
        switch state {
        case .needsYou:
            switch pendingKind {
            case .approval: return (.pending(.statusWaitingApproval), .attention)
            case .question: return (.pending(.statusWaitingQuestion), .attention)
            case nil: return (.pending(.groupNeedsYou), .attention)
            }
        case .running: return (.pinned(.running), .active)
        case .failed: return (.pinned(.failed), .danger)
        case .idle: return (.pending(.statusIdle), .neutral)
        }
    }

    /// The status filter in the header menu.
    public enum StatusFilter: String, CaseIterable, Sendable {
        case all, needsYou, running, failed, idle

        public var title: Text {
            switch self {
            case .all: return .pinned(.filterAll)
            case .needsYou: return .pending(.groupNeedsYou)
            case .running: return .pinned(.running)
            case .failed: return .pinned(.failed)
            case .idle: return .pending(.statusIdle)
            }
        }

        public func admits(_ state: RowState) -> Bool {
            switch self {
            case .all: return true
            case .needsYou: return state == .needsYou
            case .running: return state == .running
            case .failed: return state == .failed
            case .idle: return state == .idle
            }
        }
    }

    /// Case-, width- and diacritic-insensitive folding for search.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "đ", with: "d")
    }

    /// Whether a row matches every whitespace-separated term in `query`
    /// (title, project or branch).
    public static func matches(_ row: ThreadFacts, query: String) -> Bool {
        let terms = fold(query).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = fold([row.title, row.project, row.branch ?? ""].joined(separator: " "))
        return terms.allSatisfy { haystack.contains($0) }
    }

    /// The rows that pass the search and status filter, in their order.
    public static func filter(_ rows: [ThreadFacts], query: String, status: StatusFilter) -> [ThreadFacts] {
        rows.filter { status.admits($0.state) && matches($0, query: query) }
    }

    /// Whether any filter narrows the list (drives `Clear filters`).
    public static func isFiltering(query: String, status: StatusFilter) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || status != .all
    }

    // MARK: - Hosts

    public enum HostPhase: Equatable, Sendable {
        case ready
        case needsSetupOnMac(pairingCode: String?)
        case workNotSetUp
        case needsWorkUpdate
        case restricted
        case offline(lastSeenAt: String?)
        case sleeping(lastSeenAt: String?)
        case unavailable
        case removed
    }

    /// A Mac card's compact status chip.
    public static func hostBadge(_ phase: HostPhase) -> (text: Text, tone: Tone) {
        switch phase {
        case .ready: return (.pending(.hostOnline), .success)
        case .needsSetupOnMac: return (.pending(.hostNeedsSetupBadge), .attention)
        case .workNotSetUp: return (.pending(.hostWorkNotEnabledBadge), .neutral)
        case .needsWorkUpdate: return (.pending(.hostUpdateRequiredBadge), .attention)
        case .restricted: return (.pending(.hostRestrictedBadge), .neutral)
        case .offline: return (.pinned(.offline), .neutral)
        case .sleeping: return (.pending(.hostAsleep), .neutral)
        case .unavailable, .removed: return (.pinned(.unavailable), .danger)
        }
    }

    /// What the list area shows for a Mac that can't list threads (nil when ready).
    public static func hostNotice(_ phase: HostPhase, host: String) -> Notice? {
        switch phase {
        case .ready:
            return nil
        case .needsSetupOnMac:
            return Notice(.pending(.pairingSheetTitle, .text(host)), body: .pending(.pairingCodeHint), tone: .attention)
        case .workNotSetUp:
            return Notice(.pending(.hostWorkNotEnabledTitle, .text(host)), body: .pending(.hostWorkNotEnabledBody))
        case .needsWorkUpdate:
            return Notice(.pending(.hostUpdateRequiredTitle, .text(host)), body: .pending(.hostUpdateRequiredBody),
                          tone: .attention)
        case .restricted:
            return Notice(.pending(.hostRestrictedTitle, .text(host)), body: .pending(.hostRestrictedBody))
        case .offline:
            return Notice(.pending(.emptyMacOfflineTitle, .text(host)), body: .pending(.emptyMacOfflineBody))
        case .sleeping:
            return Notice(.pending(.emptyMacAsleepTitle, .text(host)), body: .pending(.emptyMacAsleepBody))
        case .unavailable:
            return Notice(.pending(.errorMacUnreachableTitle, .text(host)), body: .pending(.errorMacUnreachableBody),
                          tone: .danger)
        case .removed:
            return Notice(.pending(.hostRemovedNotice), tone: .danger)
        }
    }

    /// Whether a Mac card opens the pairing sheet when tapped.
    public static func opensPairing(_ phase: HostPhase) -> Bool {
        if case .needsSetupOnMac = phase { return true }
        return false
    }

    /// Whether threads can be listed for this Mac.
    public static func canList(_ phase: HostPhase) -> Bool { phase == .ready }

    // MARK: - Root & list states

    public enum ListPhase: Equatable, Sendable {
        case idle, loading, empty, noProjectsShared, live, refreshing, unavailable, offline, asleep, denied,
             updateRequired
    }

    /// The whole-screen state, in precedence order (phone first, then account,
    /// then Macs, then the selected Mac, then its list).
    public enum RootState: Equatable, Sendable {
        case loading
        case phoneOffline
        case featureUnavailable
        case hostsFailed
        case noMac
        case host(HostPhase)
        case list(ListPhase)
    }

    public static func rootState(isOffline: Bool, capabilityKnown: Bool, entitled: Bool, hostsLoaded: Bool,
                                 hostsFailed: Bool, hostCount: Int, selectedHost: HostPhase?,
                                 list: ListPhase) -> RootState {
        if isOffline { return .phoneOffline }
        if !capabilityKnown { return .loading }
        if !entitled { return .featureUnavailable }
        if hostCount == 0 {
            if hostsFailed { return .hostsFailed }
            return hostsLoaded ? .noMac : .loading
        }
        guard let selectedHost else { return .loading }
        if selectedHost != .ready { return .host(selectedHost) }
        return .list(list)
    }

    /// What an empty list area says, with the action it offers.
    public enum EmptyAction: Equatable, Sendable {
        case none, retry, sendMacLink, clearFilters, signInAgain, showPairingCode
    }

    public struct EmptyContent: Equatable, Sendable {
        public let notice: Notice
        public let action: EmptyAction

        public init(_ notice: Notice, action: EmptyAction = .none) {
            self.notice = notice
            self.action = action
        }
    }

    /// The empty-area content for a root state (nil when rows show, or while loading).
    public static func emptyContent(_ state: RootState, host: String, filtering: Bool,
                                    visibleRows: Int) -> EmptyContent? {
        switch state {
        case .loading:
            return nil
        case .phoneOffline:
            return EmptyContent(Notice(.pending(.errorPhoneOfflineTitle), body: .pending(.errorPhoneOfflineBody)))
        case .featureUnavailable:
            return EmptyContent(Notice(.pending(.errorFeatureUnavailableTitle),
                                       body: .pending(.errorFeatureUnavailableBody)))
        case .hostsFailed:
            return EmptyContent(Notice(.pending(.errorGenericTitle), body: .pending(.errorGenericBody), tone: .danger),
                                action: .retry)
        case .noMac:
            return EmptyContent(Notice(.pending(.emptyNoMacTitle), body: .pending(.emptyNoMacBody)),
                                action: .sendMacLink)
        case let .host(phase):
            guard let notice = hostNotice(phase, host: host) else { return nil }
            return EmptyContent(notice, action: opensPairing(phase) ? .showPairingCode : .none)
        case let .list(list):
            switch list {
            case .idle, .loading:
                return nil
            case .live, .refreshing:
                guard visibleRows == 0 else { return nil }
                if filtering {
                    return EmptyContent(Notice(.pending(.emptyFilteredTitle), body: .pending(.emptyFilteredBody)),
                                        action: .clearFilters)
                }
                return list == .refreshing ? nil
                    : EmptyContent(Notice(.pending(.emptyNoTasksTitle), body: .pending(.emptyNoTasksBody)))
            case .empty:
                return EmptyContent(Notice(.pending(.emptyNoTasksTitle), body: .pending(.emptyNoTasksBody)))
            case .noProjectsShared:
                return EmptyContent(Notice(.pending(.emptyNoProjectsTitle), body: .pending(.emptyNoProjectsBody)))
            case .unavailable:
                return EmptyContent(Notice(.pending(.errorVisibilityUnavailableTitle),
                                           body: .pending(.errorVisibilityUnavailableBody)), action: .retry)
            case .offline:
                return EmptyContent(Notice(.pending(.errorMacUnreachableTitle, .text(host)),
                                           body: .pending(.errorMacUnreachableBody)), action: .retry)
            case .asleep:
                return EmptyContent(Notice(.pending(.emptyMacAsleepTitle, .text(host)),
                                           body: .pending(.emptyMacAsleepBody)), action: .retry)
            case .denied:
                return EmptyContent(Notice(.pending(.errorAccessRemovedTitle), body: .pending(.errorAccessRemovedBody),
                                           tone: .danger))
            case .updateRequired:
                return EmptyContent(Notice(.pending(.hostUpdateRequiredTitle, .text(host)),
                                           body: .pending(.hostUpdateRequiredBody), tone: .attention))
            }
        }
    }

    // MARK: - Detail

    public enum DetailPhase: Equatable, Sendable {
        case idle, loading, live, refreshing, replaced, withdrawn, offline, unavailable, denied
    }

    /// The banner over a thread's content (nil while live or idle).
    public static func detailBanner(_ phase: DetailPhase, phoneOffline: Bool, host: String) -> Notice? {
        switch phase {
        case .idle, .live, .loading:
            return nil
        case .refreshing:
            return Notice(.pending(.detailRefreshing))
        case .replaced:
            return Notice(.pending(.detailReplacedNotice), tone: .attention)
        case .withdrawn:
            return Notice(.pending(.detailWithdrawnTitle), body: .pending(.detailWithdrawnBody))
        case .offline:
            return phoneOffline
                ? Notice(.pending(.detailOfflineNotice), tone: .attention)
                : Notice(.pending(.detailMacDisconnectedNotice, .text(host)), tone: .attention)
        case .unavailable:
            return Notice(.pending(.errorMacUnreachableTitle, .text(host)), body: .pending(.errorMacUnreachableBody),
                          tone: .danger)
        case .denied:
            return Notice(.pending(.errorAccessRemovedTitle), body: .pending(.errorAccessRemovedBody), tone: .danger)
        }
    }

    /// Whether a detail state reloads itself (expiry, skipped events, view change).
    public static func detailReloads(_ phase: DetailPhase) -> Bool {
        phase == .refreshing || phase == .replaced
    }

    /// The read-only banner when this iPhone may neither reply nor decide.
    public static func readOnlyBanner(replyGranted: Bool, decideGranted: Bool) -> Notice? {
        replyGranted || decideGranted ? nil : Notice(.pending(.detailReadOnlyBanner))
    }

    // MARK: - Work-log items (kind-only)

    public enum WorkKind: String, CaseIterable, Sendable {
        case command, fileChange, fileRead, search, tool, plan, subagent, other
    }

    public enum WorkStatus: Equatable, Sendable {
        case running, done, failed
    }

    /// A kind-only work-log card's line; never invents output.
    public static func workItem(_ kind: WorkKind, status: WorkStatus) -> Text {
        let running = status == .running
        switch kind {
        case .command: return .pending(running ? .workItemCommandRunning : .workItemCommand)
        case .fileChange: return .pending(running ? .workItemFileChangeRunning : .workItemFileChange)
        case .fileRead: return .pending(running ? .workItemFileReadRunning : .workItemFileRead)
        case .search: return .pending(running ? .workItemSearchRunning : .workItemSearch)
        case .tool: return .pending(running ? .workItemToolRunning : .workItemTool)
        case .plan: return .pending(running ? .workItemPlanRunning : .workItemPlan)
        case .subagent: return .pending(running ? .workItemSubagentRunning : .workItemSubagent)
        case .other: return .pending(running ? .workItemOtherRunning : .workItemOther)
        }
    }

    /// The status chip beside a work-log card (nil while running: the line says it).
    public static func workItemBadge(_ status: WorkStatus) -> (text: Text, tone: Tone)? {
        switch status {
        case .running: return nil
        case .done: return (.pinned(.done), .success)
        case .failed: return (.pinned(.failed), .danger)
        }
    }

    public static func role(owner: Bool) -> Text {
        .pending(owner ? .roleOwner : .roleAssistant)
    }

    // MARK: - Action outcomes

    /// Why the Mac or the platform refused an action, lifted off the client failure.
    public enum Refusal: Equatable, Sendable {
        case notGranted
        case evidenceChanged
        case evidenceRequired
        case challengeExpired
        case invalidAnswer
        case answerUnsupported
        case tooLong
        case conflict
        case rateLimited
        case offline
        case sessionExpired
        case visibilityUnavailable
        case updateRequired
        case other
    }

    public enum Decision: Equatable, Sendable {
        case allowOnce, deny
    }

    public enum ItemDecision: Equatable, Sendable {
        case allowOnce, deny, other
    }

    /// The store's approval outcome, mirrored.
    public enum ApprovalPhase: Equatable, Sendable {
        case idle
        case confirming
        case submitting
        case recordedPending(Decision, promptCancelled: Bool)
        case delivered(ItemDecision)
        case deliveryFailed
        case deliveryUnknown
        case resolvedThisPhone(ItemDecision)
        case resolvedElsewhere(ItemDecision)
        case actionOutcomeUnknown
        case actionRejected(Refusal)
        case expired
        case cancelled

        /// Mirrors `MobileWorkApprovalOutcome.allowsRetry`.
        public var allowsRetry: Bool {
            switch self {
            case .idle, .deliveryFailed, .deliveryUnknown, .actionRejected: return true
            default: return false
            }
        }

        public var isInFlight: Bool { self == .confirming || self == .submitting }
    }

    /// The truthful three-layer status line for an approval (nil while idle).
    public static func approvalNotice(_ phase: ApprovalPhase) -> Notice? {
        switch phase {
        case .idle, .confirming, .submitting:
            return nil
        case let .recordedPending(decision, promptCancelled):
            if promptCancelled {
                return Notice(.pending(.approvalPromptCancelledNotice), body: .pending(.approvalRecordedDenyPending))
            }
            return Notice(.pending(decision == .allowOnce ? .approvalRecordedAllowPending : .approvalRecordedDenyPending),
                          tone: .active)
        case let .delivered(decision):
            switch decision {
            case .allowOnce: return Notice(.pending(.approvalDeliveredAllow), tone: .success)
            case .deny: return Notice(.pending(.approvalDeliveredDeny), tone: .success)
            case .other: return Notice(.pending(.requestResolvedElsewhere))
            }
        case .deliveryFailed:
            return Notice(.pending(.approvalDeliveryFailed), tone: .danger)
        case .deliveryUnknown:
            return Notice(.pending(.approvalDeliveryUnknown), tone: .attention)
        case .resolvedThisPhone:
            return Notice(.pending(.requestResolvedThisPhone), tone: .success)
        case let .resolvedElsewhere(decision):
            return Notice(.pending(decision == .allowOnce ? .approvalResolvedOtherDecision : .requestResolvedElsewhere))
        case .actionOutcomeUnknown:
            return Notice(.pending(.actionOutcomeUnknownTitle), body: .pending(.actionOutcomeUnknownBody),
                          tone: .attention)
        case let .actionRejected(refusal):
            switch refusal {
            case .evidenceChanged: return Notice(.pending(.approvalEvidenceChangedNotice), tone: .attention)
            case .challengeExpired: return Notice(.pending(.approvalChallengeExpiredNotice), tone: .attention)
            case .evidenceRequired: return Notice(.pending(.approvalDenyOnlyNotice), tone: .attention)
            case .notGranted: return Notice(.pending(.approvalNotGrantedNotice))
            default: return refusalNotice(refusal)
            }
        case .expired:
            return Notice(.pending(.approvalExpiredNotice))
        case .cancelled:
            return Notice(.pending(.approvalCancelledNotice))
        }
    }

    /// Refusals every action shares.
    static func refusalNotice(_ refusal: Refusal) -> Notice {
        switch refusal {
        case .rateLimited: return Notice(.pinned(.rateLimited), tone: .attention)
        case .offline: return Notice(.pending(.errorPhoneOfflineTitle), body: .pending(.errorPhoneOfflineBody))
        case .sessionExpired:
            return Notice(.pinned(.sessionExpiredTitle), body: .pending(.errorSessionExpiredBody), tone: .attention)
        case .visibilityUnavailable:
            return Notice(.pending(.errorVisibilityUnavailableTitle), body: .pending(.errorVisibilityUnavailableBody))
        case .updateRequired:
            return Notice(.pending(.errorAppUpdateRequiredTitle), body: .pending(.errorAppUpdateRequiredBody),
                          tone: .attention)
        default:
            return Notice(.pending(.actionRejectedTitle), body: .pending(.actionRejectedBody), tone: .danger)
        }
    }

    /// An approval's Allow once / Deny availability.
    public struct ApprovalActions: Equatable, Sendable {
        public let showsAllow: Bool
        public let allowEnabled: Bool
        public let showsDeny: Bool
        public let denyEnabled: Bool
        /// The honest reason Allow once can't be offered (deny-only or not granted).
        public let restriction: Notice?
    }

    /// Allow once needs a pending request, the Mac's `allow`, the decide grant and
    /// locally verified evidence; Deny needs the Mac's `deny` and the grant. Both stay
    /// off while the outcome does not allow a retry (in flight, recorded, unknown, terminal).
    public static func approvalActions(pending: Bool, remoteAllow: Bool, remoteDeny: Bool, decideGranted: Bool,
                                       evidenceVerified: Bool, online: Bool, phase: ApprovalPhase) -> ApprovalActions {
        guard pending else {
            return ApprovalActions(showsAllow: false, allowEnabled: false, showsDeny: false, denyEnabled: false,
                                   restriction: nil)
        }
        guard decideGranted, remoteAllow || remoteDeny else {
            return ApprovalActions(showsAllow: false, allowEnabled: false, showsDeny: false, denyEnabled: false,
                                   restriction: Notice(.pending(.approvalNotGrantedNotice)))
        }
        let open = phase.allowsRetry && online
        let canAllow = remoteAllow && evidenceVerified
        return ApprovalActions(
            showsAllow: canAllow,
            allowEnabled: canAllow && open,
            showsDeny: remoteDeny,
            denyEnabled: remoteDeny && open,
            restriction: canAllow ? nil : Notice(.pending(.approvalDenyOnlyNotice))
        )
    }

    /// The store's question outcome, mirrored.
    public enum QuestionPhase: Equatable, Sendable {
        case idle
        case submitting
        case recordedPending
        case delivered
        case deliveryFailed
        case deliveryUnknown
        case resolvedThisPhone
        case resolvedElsewhere
        case actionOutcomeUnknown
        case actionRejected(Refusal)
        case expired
        case cancelled

        /// Mirrors `MobileWorkQuestionOutcome.allowsRetry`.
        public var allowsRetry: Bool {
            switch self {
            case .idle, .deliveryFailed, .deliveryUnknown, .actionRejected: return true
            default: return false
            }
        }
    }

    /// A question's status line (nil while idle or submitting).
    ///
    /// There is no locked "answer delivery unknown" string: an unknown delivery
    /// reports the truthful recorded-but-unconfirmed state instead.
    public static func questionNotice(_ phase: QuestionPhase) -> Notice? {
        switch phase {
        case .idle, .submitting: return nil
        case .recordedPending, .deliveryUnknown: return Notice(.pending(.questionRecordedPending), tone: .active)
        case .delivered: return Notice(.pending(.questionDelivered), tone: .success)
        case .deliveryFailed: return Notice(.pending(.questionDeliveryFailed), tone: .danger)
        case .resolvedThisPhone: return Notice(.pending(.requestResolvedThisPhone), tone: .success)
        case .resolvedElsewhere: return Notice(.pending(.requestResolvedElsewhere))
        case .actionOutcomeUnknown:
            return Notice(.pending(.actionOutcomeUnknownTitle), body: .pending(.actionOutcomeUnknownBody),
                          tone: .attention)
        case let .actionRejected(refusal):
            switch refusal {
            case .invalidAnswer: return Notice(.pending(.questionInvalidAnswerNotice), tone: .attention)
            case .answerUnsupported, .notGranted:
                return Notice(.pending(.questionReviewOnMacBadge), body: .pending(.questionReviewOnMacBody))
            default: return refusalNotice(refusal)
            }
        case .expired: return Notice(.pinned(.expired))
        case .cancelled: return Notice(.pending(.statusCancelled))
        }
    }

    /// Whether a question shows inputs: only when the Mac allows answering here and sent the questions.
    public static func questionIsInteractive(remoteAnswer: Bool, hasQuestions: Bool, pending: Bool) -> Bool {
        remoteAnswer && hasQuestions && pending
    }

    /// One question's spec, mirrored.
    public struct QuestionSpec: Equatable, Sendable, Identifiable {
        public let id: String
        public let multiSelect: Bool
        public let required: Bool
        public let allowCustom: Bool
        public let optionIndices: [Int]

        public init(id: String, multiSelect: Bool, required: Bool, allowCustom: Bool, optionIndices: [Int]) {
            self.id = id
            self.multiSelect = multiSelect
            self.required = required
            self.allowCustom = allowCustom
            self.optionIndices = optionIndices
        }

        public var hint: Text {
            .pending(multiSelect ? .questionMultiSelectHint : .questionSingleSelectHint)
        }

        /// Pinned contract (`work-phone/v1` §1.6): `skipped: true` is permitted ONLY
        /// when `required == false` and `options` is empty.
        public var allowsSkip: Bool {
            !required && optionIndices.isEmpty
        }
    }

    /// The answer being drafted for one question.
    public struct AnswerDraft: Equatable, Sendable {
        public var selected: [Int] = []
        public var custom: String = ""
        public var skipped: Bool = false

        public init(selected: [Int] = [], custom: String = "", skipped: Bool = false) {
            self.selected = selected
            self.custom = custom
            self.skipped = skipped
        }
    }

    /// The validated answer for one question.
    public enum ValidAnswer: Equatable, Sendable {
        case selected([Int])
        case custom(String)
        case skipped
    }

    /// Toggles an option, honouring single versus multi select and preserving exact tap order.
    public static func toggle(_ index: Int, in draft: AnswerDraft, spec: QuestionSpec) -> AnswerDraft {
        var next = draft
        next.skipped = false
        if spec.multiSelect {
            if let position = next.selected.firstIndex(of: index) {
                next.selected.remove(at: position)
            } else {
                next.selected.append(index)
            }
            if !next.selected.isEmpty { next.custom = "" }
        } else {
            next.selected = next.selected == [index] ? [] : [index]
            if !next.selected.isEmpty { next.custom = "" }
        }
        return next
    }

    /// Validates one question's draft; nil when it cannot be sent as an explicit entry.
    /// Per `work-phone/v1` §1.6:
    /// - Unique option indices stay in exact tap order.
    /// - Mixed `{ selected, custom }` is rejected (`nil`).
    /// - `.skipped` is emitted ONLY when `spec.allowsSkip` (`!required && options.isEmpty`).
    public static func validate(_ draft: AnswerDraft, spec: QuestionSpec) -> ValidAnswer? {
        let custom = draft.custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.skipped { return spec.allowsSkip ? .skipped : nil }
        if !custom.isEmpty && !draft.selected.isEmpty { return nil }
        if spec.allowCustom, !custom.isEmpty { return .custom(custom) }
        let known = Set(spec.optionIndices)
        var seen: Set<Int> = []
        let selected = draft.selected.filter { known.contains($0) && seen.insert($0).inserted }
        if !selected.isEmpty, selected.count == draft.selected.count {
            if !spec.multiSelect, selected.count != 1 { return nil }
            return .selected(selected)
        }
        if draft.selected.isEmpty, custom.isEmpty, spec.allowsSkip { return .skipped }
        return nil
    }

    /// Every answered question's validated entry, or nil if any required question is
    /// incomplete, any draft is invalid, or no answer is present (`work-phone/v1` requires >= 1).
    /// Optional questions with options left blank are omitted rather than sent as `.skipped`.
    public static func validateAll(_ drafts: [String: AnswerDraft], specs: [QuestionSpec]) -> [String: ValidAnswer]? {
        var answers: [String: ValidAnswer] = [:]
        for spec in specs {
            let draft = drafts[spec.id] ?? AnswerDraft()
            if let answer = validate(draft, spec: spec) {
                answers[spec.id] = answer
            } else if !spec.required, !spec.allowsSkip,
                      draft.selected.isEmpty,
                      draft.custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !draft.skipped {
                continue
            } else {
                return nil
            }
        }
        return answers.isEmpty ? nil : answers
    }

    /// The store's reply outcome, mirrored.
    public enum ReplyPhase: Equatable, Sendable {
        case idle
        case sending
        case started
        case queued
        case actionOutcomeUnknown
        case failed(Refusal)
        case notGranted
    }

    /// The composer's status line (nil while idle).
    public static func replyNotice(_ phase: ReplyPhase) -> Notice? {
        switch phase {
        case .idle: return nil
        case .sending: return Notice(.pending(.replySending), tone: .active)
        case .started: return Notice(.pending(.replyStartedNotice), tone: .success)
        case .queued: return Notice(.pending(.replyQueuedNotice), tone: .active)
        case .actionOutcomeUnknown:
            return Notice(.pending(.actionOutcomeUnknownTitle), body: .pending(.actionOutcomeUnknownBody),
                          tone: .attention)
        case .notGranted: return Notice(.pending(.replyNotGrantedNotice))
        case let .failed(refusal):
            switch refusal {
            case .tooLong: return Notice(.pending(.replyTooLongNotice), tone: .attention)
            case .conflict: return Notice(.pending(.replyConflictNotice), tone: .attention)
            case .notGranted: return Notice(.pending(.replyNotGrantedNotice))
            case .rateLimited, .sessionExpired, .updateRequired: return refusalNotice(refusal)
            default: return Notice(.pending(.replyFailedNotice), tone: .danger)
            }
        }
    }

    /// Whether Send is live: online, granted, not already sending or unconfirmed,
    /// non-blank text within the UTF-8 byte limit.
    public static func canSendReply(text: String, phase: ReplyPhase, replyGranted: Bool, online: Bool,
                                    detailLive: Bool, maxUTF8Bytes: Int) -> Bool {
        guard online, replyGranted, detailLive else { return false }
        switch phase {
        case .sending, .actionOutcomeUnknown: return false
        default: break
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && text.utf8.count <= maxUTF8Bytes
    }

    // MARK: - D-3 draft discipline

    /// What a view's local drafts (reply text, question answers) are bound to.
    public struct DraftContext: Equatable, Sendable {
        public let isOffline: Bool
        public let inBackground: Bool
        public let hostID: String?
        public let threadID: String?
        public let detail: DetailPhase

        public init(isOffline: Bool, inBackground: Bool, hostID: String?, threadID: String?, detail: DetailPhase) {
            self.isOffline = isOffline
            self.inBackground = inBackground
            self.hostID = hostID
            self.threadID = threadID
            self.detail = detail
        }
    }

    /// Whether drafts must be wiped now (Plan D-3): offline, background, another
    /// thread or Mac, leaving a verified `.live` detail (including 90s expiry to `.refreshing`),
    /// or any detail state that dropped the content.
    public static func mustClearDrafts(from previous: DraftContext, to current: DraftContext) -> Bool {
        if current.isOffline || current.inBackground { return true }
        if previous.hostID != current.hostID || previous.threadID != current.threadID { return true }
        if previous.detail == .live && current.detail != .live { return true }
        return wipesDrafts(current.detail)
    }

    /// Detail states that drop thread content (including 90-second expiry `.refreshing`),
    /// and with it any draft or open confirmation sheet.
    public static func wipesDrafts(_ phase: DetailPhase) -> Bool {
        switch phase {
        case .refreshing, .offline, .denied, .withdrawn, .replaced, .unavailable: return true
        default: return false
        }
    }

    /// Whether the store's reply outcome reset to idle from a failure (a D-3 wipe
    /// cleared the preserved text), so the composer drops it too.
    public static func replyWipeClearsDraft(previous: ReplyPhase, current: ReplyPhase) -> Bool {
        guard current == .idle else { return false }
        if case .failed = previous { return true }
        return false
    }

    // MARK: - Approval evidence

    /// The verified evidence's rows, in display order.
    public enum EvidenceRow: Equatable, Sendable {
        case command(String)
        case arguments([String])
        case workingFolder(String)
        case timeout(seconds: Int64)
        case background
        case reason(String)

        public var label: Text {
            switch self {
            case .command: return .pending(.approvalCommandLabel)
            case .arguments: return .pending(.approvalArgumentsLabel)
            case .workingFolder: return .pending(.approvalWorkingFolderLabel)
            case .timeout: return .pending(.approvalTimeoutLabel)
            case .background: return .pending(.approvalBackgroundLabel)
            case .reason: return .pending(.approvalAgentReasonLabel)
            }
        }
    }

    /// Rows from verified evidence only: a line command, or argv (first item as the
    /// command, the rest as arguments), then folder, timeout, background and the
    /// agent's reason (labelled as the agent's).
    public static func evidenceRows(line: String?, argv: [String]?, cwd: String?, timeoutMs: Int64?,
                                    background: Bool?, reason: String?) -> [EvidenceRow] {
        var rows: [EvidenceRow] = []
        if let line, !line.isEmpty {
            rows.append(.command(line))
        } else if let argv, let first = argv.first {
            rows.append(.command(first))
            if argv.count > 1 { rows.append(.arguments(Array(argv.dropFirst()))) }
        }
        if let cwd, !cwd.isEmpty { rows.append(.workingFolder(cwd)) }
        if let timeoutMs, timeoutMs > 0 { rows.append(.timeout(seconds: max(1, (timeoutMs + 999) / 1000))) }
        if background == true { rows.append(.background) }
        if let reason, !reason.isEmpty { rows.append(.reason(reason)) }
        return rows
    }

    // MARK: - Accessibility identifiers

    /// `work.*` identifiers for UI tests and VoiceOver audits.
    public enum AccessibilityID {
        public static let root = "work.root"
        public static let search = "work.search"
        public static let filter = "work.filter"
        public static let hosts = "work.hosts"
        public static let list = "work.list"
        public static let loadMore = "work.list.loadMore"
        public static let empty = "work.empty"
        public static let emptyAction = "work.empty.action"
        public static let clearFilters = "work.clearFilters"
        public static let sendMacLink = "work.macLink.send"
        public static let copyMacLink = "work.macLink.copy"
        public static let detail = "work.detail"
        public static let detailBanner = "work.detail.banner"
        public static let detailOlder = "work.detail.older"
        public static let composerField = "work.reply.field"
        public static let composerSend = "work.reply.send"
        public static let composerStatus = "work.reply.status"
        public static let pairingSheet = "work.pairing"
        public static let pairingCode = "work.pairing.code"
        public static let pairingCopy = "work.pairing.copy"
        public static let approvalSheet = "work.approval.confirm"
        public static let questionSubmit = "work.question.submit"

        public static func host(_ id: String) -> String { "work.host." + id }
        public static func group(_ group: Group) -> String { "work.group." + group.rawValue }
        public static func row(_ id: String) -> String { "work.row." + id }
        public static func item(_ id: String) -> String { "work.item." + id }
        public static func approval(_ id: String) -> String { "work.approval." + id }
        public static func approvalAllow(_ id: String) -> String { "work.approval." + id + ".allow" }
        public static func approvalDeny(_ id: String) -> String { "work.approval." + id + ".deny" }
        public static func question(_ id: String) -> String { "work.question." + id }
        public static func statusFilter(_ filter: StatusFilter) -> String { "work.filter.status." + filter.rawValue }
    }
}
