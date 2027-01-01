import Foundation

// REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01 Track B (B-S2, B-S3): the pure
// presentation of Settings › Connections › Google and of the in-chat Gmail /
// Google Calendar write-proposal cards. The views in `ios/App` only draw what
// this decides, so every state is covered by `swift test`.
//
// Every phrase is an existing, already-vendored 5-locale key; none is new copy.

/// The exported words of the Google connection row and the proposal cards.
public enum GoogleCopy {
    public typealias Phrase = AccountConnectionsCopy.Phrase

    // MARK: Settings › Connections › Google

    /// "Google" (the row's title and the section header).
    public static let google = Phrase("shared.matrix-settings-revamp-copy.copies.google")
    public static let connected = Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.state.connected")
    public static let needsAttention = Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.state.needsAttention")
    public static let checking = Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.state.loading")
    public static let notConnected = AccountConnectionsCopy.notConnected
    /// The server's `revoking` state: Atum is still closing its Google grant.
    public static let revoking = Phrase("src.matrix.app-copy.matrixAppCopy.disconnectCleanupPending")
    public static let connect = AccountConnectionsCopy.connect
    public static let reconnect = Phrase("shared.matrix-agent-screen-copy.copy.reconnect")
    public static let disconnect = Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.disconnect.action")
    public static let confirmDisconnect = Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.disconnect.confirmAction")
    public static let cancel = Phrase("desktop.common.cancel")
    public static let tryAgain = AccountConnectionsCopy.tryAgain
    /// The status read failed: the page has nothing to say about Google.
    public static let readFailed = AccountConnectionsCopy.readFailed
    /// A connect (or any non-disconnect) call failed.
    public static let unreachable = Phrase("src.matrix.google-write-card-copy.copies.retry")

    /// "Disconnect Google?"
    public static func disconnectTitle(_ name: String) -> Phrase {
        Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.disconnect.confirmTitle", [name])
    }

    /// "Atum will end its connection to your Google account and start closing the sessions Atum holds for it."
    public static func disconnectBody(_ name: String) -> Phrase {
        Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.disconnect.confirmBody", [name])
    }

    /// "Atum couldn’t confirm the disconnect, and Google still shows as connected. You can try again."
    public static func disconnectFailed(_ name: String) -> Phrase {
        Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.disconnect.notDone", [name])
    }

    /// "Atum couldn’t confirm the disconnect. Check again to see where it stands."
    public static let disconnectUnknown = Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.disconnect.unknown")

    /// "Atum couldn’t confirm that Google was told about the disconnect."
    public static func disconnectIncomplete(_ name: String) -> Phrase {
        Phrase("src.matrix.app-bots.panel-copy.manageCopy.account.state.cleanupUnconfirmed", [name])
    }

    // MARK: Proposal cards

    private static let write = "shared.matrix-google-write-copy.MATRIX_GOOGLE_WRITE_COPY."
    private static let card = "src.matrix.google-write-card-copy.copies."

    public static let approve = Phrase(card + "approve")
    public static let decline = Phrase(card + "decline")
    public static let approving = Phrase(card + "approving")
    public static let declining = Phrase(card + "declining")
    public static let approved = Phrase(card + "approved")
    public static let declined = Phrase(card + "declined")
    public static let changed = Phrase(card + "changed")
    public static let closed = Phrase(card + "closed")
    public static let superseded = Phrase(card + "superseded")
    public static let retry = Phrase(card + "retry")
    public static let showMore = Phrase("shared.matrix-agent-desk-copy.matrixAgentDeskCopy.more")
    public static let showLess = Phrase("shared.matrix-agent-desk-copy.matrixAgentDeskCopy.less")

    public static let sendEmail = Phrase(write + "message.send-email")
    public static let createDraft = Phrase(card + "question.create_draft")
    public static let updateDraft = Phrase(card + "question.update_draft")
    public static let createEvent = Phrase(write + "message.create-event")
    public static let updateEvent = Phrase(write + "message.update-event")
    public static let createLabel = Phrase(card + "question.create_label")

    public static let to = Phrase(write + "labels.to")
    public static let cc = Phrase(write + "labels.cc")
    public static let bcc = Phrase(write + "labels.bcc")
    public static let subject = Phrase(write + "labels.subject")
    public static let attachments = Phrase(write + "labels.attachments")
    public static let forwarded = Phrase(write + "labels.forwarded")
    public static let inReplyTo = Phrase(write + "labels.inReplyTo")
    public static let title = Phrase(write + "labels.title")
    public static let start = Phrase(write + "labels.start")
    public static let end = Phrase(write + "labels.end")
    public static let location = Phrase(write + "labels.location")
    public static let quote = Phrase(card + "labels.quote")
    public static let truncated = Phrase(card + "labels.truncated")
    public static let appliesTo = Phrase(card + "labels.appliesTo")
    public static let wholeConversation = Phrase(card + "labels.conversation")
    public static let oneEmail = Phrase(card + "labels.oneEmail")
    public static let labels = Phrase(card + "labels.labels")
    public static let name = Phrase(card + "labels.name")
    /// Calendar attendees ("People").
    public static let people = Phrase("src.matrix.roster-create-copy.copies.people")

    /// The brand name the disconnect phrases take as their one argument; it reads
    /// "Google" in every shipped locale (`google` above).
    public static let brand = "Google"

    /// The Gmail mailbox operations the vendored copy names, one question each.
    public static let mailboxOperations: [String] = [
        "add_labels", "archive", "mark_read", "mark_unread", "remove_labels",
        "star", "trash", "unarchive", "unstar", "untrash",
    ]

    public static func mailbox(_ operation: String) -> Phrase? {
        mailboxOperations.contains(operation) ? Phrase(card + "mailbox." + operation) : nil
    }

    /// Every fixed key above, for the copy-pin test.
    public static var allFixedPhrases: [Phrase] {
        [google, connected, needsAttention, checking, notConnected, revoking, connect, reconnect, disconnect,
         confirmDisconnect, cancel, tryAgain, readFailed, unreachable, disconnectUnknown,
         approve, decline, approving, declining, approved, declined, changed, closed, superseded, retry,
         showMore, showLess, sendEmail, createDraft, updateDraft, createEvent, updateEvent, createLabel,
         to, cc, bcc, subject, attachments, forwarded, inReplyTo, title, start, end, location, quote,
         truncated, appliesTo, wholeConversation, oneEmail, labels, name, people]
            + mailboxOperations.compactMap(mailbox)
    }
}

// MARK: - Settings › Connections › Google

/// The last Google call the Settings row started, so a failure names what failed.
public enum GoogleConnectionAttempt: Equatable, Sendable {
    case read
    case connect
    case disconnect
}

/// What the one Google row in Settings › Connections shows.
public struct GoogleConnectionRow: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// No status yet: the first read is in flight.
        case checking
        /// The first read failed: only Try again.
        case readFailed
        case connected
        case attention
        case notConnected
        /// Disconnect is in flight, or the server is still closing the grant (`revoking`).
        case disconnecting
    }

    public enum Action: Equatable, Hashable, Sendable {
        case connect
        case reconnect
        case disconnect
        case retry
    }

    public let phase: Phase
    /// The row's quiet line. `email` replaces it when the server names the account.
    public let line: GoogleCopy.Phrase
    /// The connected Google account, shown verbatim.
    public let email: String?
    /// The short status word at the row's end (Connected / Needs attention).
    public let status: GoogleCopy.Phrase?
    /// The row's actions, the primary first.
    public let actions: [Action]
    /// A call is in flight: show progress and accept no second tap.
    public let busy: Bool
    /// The calm error line under the row, with Try again when `actions` has `.retry`.
    public let failure: GoogleCopy.Phrase?
}

public enum GoogleConnectionPresentation {
    public static func row(status: GoogleConnectionStatus?,
                           isLoading: Bool,
                           isConnecting: Bool,
                           isDisconnecting: Bool,
                           lastError: GoogleConnectionFailure?,
                           lastAttempt: GoogleConnectionAttempt?) -> GoogleConnectionRow {
        // A cancelled sheet or a superseded call is never an error the person sees.
        let error = lastError == .cancelled ? nil : lastError
        let busy = isLoading || isConnecting || isDisconnecting

        if isDisconnecting {
            return GoogleConnectionRow(phase: .disconnecting, line: lineFor(status), email: status?.googleEmail,
                                       status: nil, actions: [], busy: true, failure: nil)
        }
        guard let status else {
            if let error, !isLoading, !isConnecting {
                // Connect can fail before any status loaded, and a disconnect can
                // end with none; Try again reads first.
                let failure: GoogleCopy.Phrase
                switch (error, lastAttempt) {
                case (.unauthenticated, _), (.accessDenied, _): failure = GoogleCopy.readFailed
                case (_, .connect?): failure = GoogleCopy.unreachable
                case (_, .disconnect?): failure = GoogleCopy.disconnectUnknown
                default: failure = GoogleCopy.readFailed
                }
                return GoogleConnectionRow(phase: .readFailed, line: failure, email: nil, status: nil,
                                           actions: [.retry], busy: false, failure: nil)
            }
            return GoogleConnectionRow(phase: .checking, line: GoogleCopy.checking, email: nil, status: nil,
                                       actions: [], busy: true, failure: nil)
        }

        let phase: GoogleConnectionRow.Phase
        let statusWord: GoogleCopy.Phrase?
        let actions: [GoogleConnectionRow.Action]
        switch status.state {
        case .ready:
            phase = .connected
            statusWord = GoogleCopy.connected
            actions = [.disconnect]
        case .attention, .unknown:
            // An additive server state is offered the same way back as attention.
            phase = .attention
            statusWord = GoogleCopy.needsAttention
            // An unconfirmed disconnect can only be finished, not connected over.
            actions = status.disconnectIncomplete ? [.disconnect] : [.reconnect, .disconnect]
        case .disconnected, .authorizationRequired:
            phase = .notConnected
            statusWord = nil
            actions = [.connect]
        case .revoking:
            phase = .disconnecting
            statusWord = nil
            actions = []
        }

        let failure: GoogleCopy.Phrase?
        switch (error, lastAttempt) {
        case (nil, _): failure = nil
        // "Still shows as connected" is only true while it does.
        case (_?, .disconnect?) where phase == .notConnected: failure = nil
        case (_?, .disconnect?) where !status.disconnectIncomplete:
            failure = GoogleCopy.disconnectFailed(GoogleCopy.brand)
        case (_?, .read?): failure = GoogleCopy.readFailed
        case (_?, _): failure = GoogleCopy.unreachable
        }
        return GoogleConnectionRow(phase: phase, line: lineFor(status), email: phase == .connected
                                       ? status.googleEmail.flatMap { $0.isEmpty ? nil : $0 } : nil,
                                   status: statusWord, actions: failure != nil && lastAttempt == .read
                                       ? actions + [.retry] : actions,
                                   busy: busy || phase == .disconnecting, failure: failure)
    }

    private static func lineFor(_ status: GoogleConnectionStatus?) -> GoogleCopy.Phrase {
        switch status?.state {
        case .ready?: GoogleCopy.connected
        case .attention? where status?.disconnectIncomplete == true:
            GoogleCopy.disconnectIncomplete(GoogleCopy.brand)
        case .attention?, .unknown?: GoogleCopy.needsAttention
        case .revoking?: GoogleCopy.revoking
        case .disconnected?, .authorizationRequired?: GoogleCopy.notConnected
        case nil: GoogleCopy.checking
        }
    }

    /// After an `ASWebAuthenticationSession` ends: a callback is verified against
    /// the operation shown; a dismissed or failed sheet only re-reads the status.
    public enum CallbackStep: Equatable, Sendable {
        case verifyCallback(URL)
        case refreshOnly
    }

    public static func callbackStep(for callback: URL?) -> CallbackStep {
        guard let callback else { return .refreshOnly }
        return .verifyCallback(callback)
    }

    /// `revoking` settles on the server; the row reads again after this long.
    public static let revokingRecheck: Duration = .seconds(3)
}

// MARK: - In-chat proposal cards

/// One labelled line of a proposal's structured preview.
public struct GoogleProposalField: Equatable, Hashable, Sendable {
    public enum Value: Equatable, Hashable, Sendable {
        /// The person's own data (an address, a subject, a body), shown verbatim.
        case verbatim(String)
        /// A fixed exported phrase ("One email").
        case phrase(GoogleCopy.Phrase)
    }

    /// Nil for the email body or event description, which read as plain text.
    public let label: GoogleCopy.Phrase?
    public let value: Value
    /// The email body, a quote or an event description: drawn line-limited with Show more.
    public let isLong: Bool

    public init(label: GoogleCopy.Phrase?, value: Value, isLong: Bool = false) {
        self.label = label
        self.value = value
        self.isLong = isLong
    }
}

extension AccountConnectionsCopy.Phrase: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(arguments)
    }
}

/// What one proposal card shows before the person answers.
public struct GoogleProposalCard: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case email
        case calendar
        case mailbox
        case label
        case unknown
    }

    public let proposalID: String
    public let kind: Kind
    /// The card's question ("Send this email?"); nil for a draft the phone can't read.
    public let question: GoogleCopy.Phrase?
    public let fields: [GoogleProposalField]
    /// Quiet notes under the fields ("Replies in the same conversation.").
    public let notes: [GoogleCopy.Phrase]
    /// Only a fully read draft may be approved; anything else offers Decline alone.
    public let canApprove: Bool
}

/// The card's answer state, from the store's in-flight and resolved maps.
public enum GoogleProposalCardPhase: Equatable, Sendable {
    case awaiting
    case approving
    case declining
    case failed
    case confirmed
    case declined
    /// 404/409: the request closed, was replaced, or no longer matches the draft.
    case closed(GoogleCopy.Phrase)

    /// The calm line the card (or its settled banner) reads.
    public var message: GoogleCopy.Phrase? {
        switch self {
        case .awaiting: nil
        case .approving: GoogleCopy.approving
        case .declining: GoogleCopy.declining
        case .failed: GoogleCopy.retry
        case .confirmed: GoogleCopy.approved
        case .declined: GoogleCopy.declined
        case let .closed(phrase): phrase
        }
    }

    public var isInFlight: Bool { self == .approving || self == .declining }
    public var isSettled: Bool {
        switch self {
        case .confirmed, .declined, .closed: true
        case .awaiting, .approving, .declining, .failed: false
        }
    }
}

public enum GoogleProposalPresentation {
    /// The longest email body or description the card shows before Show more.
    public static let collapsedLineLimit = 4
    /// How long a settled answer stays above the composer.
    public static let settledVisibleFor: Duration = .seconds(4)
    /// A burst of assistant messages asks for one list read, this long after the last.
    public static let refreshDebounce: Duration = .milliseconds(1_200)
    /// No two list reads closer than this, unless the chat just opened or came back.
    public static let minimumRefreshInterval: TimeInterval = 5

    /// The one proposal this room's card shows: the first pending one in server order.
    public static func visibleProposal(_ proposals: [GoogleWriteProposal], roomID: String) -> GoogleWriteProposal? {
        guard !roomID.isEmpty else { return nil }
        return proposals.first { $0.room == roomID && $0.status == .awaitingOwner }
    }

    /// Whether a debounced list read may go out now.
    public static func shouldRefresh(now: Date, lastRefresh: Date?, forced: Bool) -> Bool {
        forced || remainingThrottle(now: now, lastRefresh: lastRefresh) == 0
    }

    public static func remainingThrottle(now: Date, lastRefresh: Date?) -> TimeInterval {
        guard let lastRefresh else { return 0 }
        return max(0, minimumRefreshInterval - max(0, now.timeIntervalSince(lastRefresh)))
    }

    public static func phase(inFlight: GoogleProposalDecision?, resolution: GoogleProposalResolution?,
                             failed: Bool) -> GoogleProposalCardPhase {
        if let resolution { return phase(resolution) }
        switch inFlight {
        case .approve?: return .approving
        case .decline?: return .declining
        case nil: return failed ? .failed : .awaiting
        }
    }

    public static func phase(_ resolution: GoogleProposalResolution) -> GoogleProposalCardPhase {
        switch resolution {
        case .confirmed: .confirmed
        case .declined: .declined
        case let .conflict(statusCode, reason): .closed(conflictPhrase(statusCode: statusCode, reason: reason))
        }
    }

    public static func phase(_ outcome: GoogleProposalDecisionOutcome) -> GoogleProposalCardPhase? {
        switch outcome {
        case .confirmed: .confirmed
        case .declined: .declined
        case let .conflict(statusCode, reason): .closed(conflictPhrase(statusCode: statusCode, reason: reason))
        case .proposalNotFound: .closed(GoogleCopy.closed)
        case .failed: .failed
        case .alreadyInFlight, .cancelled: nil
        }
    }

    /// 409 names why when the platform says; everything else is "no longer waiting".
    public static func conflictPhrase(statusCode: Int, reason: String?) -> GoogleCopy.Phrase {
        let reason = reason?.lowercased() ?? ""
        if reason.contains("supersed") || reason.contains("replaced") { return GoogleCopy.superseded }
        if statusCode == 409, reason.contains("digest") || reason.contains("mismatch") || reason.contains("changed") {
            return GoogleCopy.changed
        }
        return GoogleCopy.closed
    }

    public static func card(_ proposal: GoogleWriteProposal,
                            formatTime: (String) -> String = { $0 }) -> GoogleProposalCard {
        switch proposal.draft.preview {
        case let .email(email):
            return emailCard(proposal.proposalId, email)
        case let .calendarEvent(event):
            var fields = [GoogleProposalField(label: GoogleCopy.title, value: .verbatim(event.title)),
                          GoogleProposalField(label: GoogleCopy.start, value: .verbatim(formatTime(event.start))),
                          GoogleProposalField(label: GoogleCopy.end, value: .verbatim(formatTime(event.end)))]
            if let location = nonEmpty(event.location) {
                fields.append(GoogleProposalField(label: GoogleCopy.location, value: .verbatim(location)))
            }
            if let attendees = attendeeLine(proposal.draft.rawFields) {
                fields.append(GoogleProposalField(label: GoogleCopy.people, value: .verbatim(attendees)))
            } else if let raw = proposal.draft.rawFields["attendees"], raw != .array([]), raw != .null {
                // An invitation must never be approved with hidden recipients.
                return unknownCard(proposal)
            }
            if let description = nonEmpty(event.description) {
                fields.append(GoogleProposalField(label: nil, value: .verbatim(description), isLong: true))
            }
            return GoogleProposalCard(proposalID: proposal.proposalId, kind: .calendar,
                                      question: event.mode == .updateEvent ? GoogleCopy.updateEvent
                                                                           : GoogleCopy.createEvent,
                                      fields: fields, notes: [], canApprove: true)
        case let .mailbox(mailbox):
            guard let question = GoogleCopy.mailbox(mailbox.operation) else { return unknownCard(proposal) }
            var fields = [GoogleProposalField(
                label: GoogleCopy.appliesTo,
                value: .phrase(mailbox.threadId != nil ? GoogleCopy.wholeConversation : GoogleCopy.oneEmail))]
            if !mailbox.labels.isEmpty {
                fields.append(GoogleProposalField(label: GoogleCopy.labels,
                                                  value: .verbatim(mailbox.labels.joined(separator: ", "))))
            }
            return GoogleProposalCard(proposalID: proposal.proposalId, kind: .mailbox, question: question,
                                      fields: fields, notes: [], canApprove: true)
        case let .createLabel(label):
            return GoogleProposalCard(proposalID: proposal.proposalId, kind: .label, question: GoogleCopy.createLabel,
                                      fields: [GoogleProposalField(label: GoogleCopy.name, value: .verbatim(label.name))],
                                      notes: [], canApprove: true)
        case .unknown:
            return unknownCard(proposal)
        }
    }

    private static func emailCard(_ id: String, _ email: GoogleEmailDraftPreview) -> GoogleProposalCard {
        let question: GoogleCopy.Phrase = switch email.mode {
        case .sendEmail: GoogleCopy.sendEmail
        case .createDraft: GoogleCopy.createDraft
        case .updateDraft: GoogleCopy.updateDraft
        }
        var fields = [GoogleProposalField(label: GoogleCopy.to, value: .verbatim(email.to.joined(separator: ", ")))]
        if !email.cc.isEmpty {
            fields.append(GoogleProposalField(label: GoogleCopy.cc, value: .verbatim(email.cc.joined(separator: ", "))))
        }
        if !email.bcc.isEmpty {
            fields.append(GoogleProposalField(label: GoogleCopy.bcc, value: .verbatim(email.bcc.joined(separator: ", "))))
        }
        fields.append(GoogleProposalField(label: GoogleCopy.subject, value: .verbatim(email.subject)))
        if let body = nonEmpty(email.body) {
            fields.append(GoogleProposalField(label: nil, value: .verbatim(body), isLong: true))
        }
        var notes: [GoogleCopy.Phrase] = []
        if let forwarded = email.forwarded {
            let line = [forwarded.from, forwarded.subject].filter { !$0.isEmpty }.joined(separator: " · ")
            fields.append(GoogleProposalField(label: GoogleCopy.forwarded, value: .verbatim(line)))
            if let preview = nonEmpty(forwarded.quotePreview) {
                fields.append(GoogleProposalField(label: GoogleCopy.quote, value: .verbatim(preview), isLong: true))
            }
            if forwarded.truncated { notes.append(GoogleCopy.truncated) }
        } else if let quote = nonEmpty(email.quote) {
            fields.append(GoogleProposalField(label: GoogleCopy.quote, value: .verbatim(quote), isLong: true))
        }
        if !email.attachments.isEmpty {
            fields.append(GoogleProposalField(label: GoogleCopy.attachments,
                                              value: .verbatim(email.attachments.map(\.filename).joined(separator: ", "))))
        }
        if email.inReplyTo != nil || email.threadId != nil { notes.append(GoogleCopy.inReplyTo) }
        return GoogleProposalCard(proposalID: id, kind: .email, question: question, fields: fields, notes: notes,
                                  canApprove: email.mode != .sendEmail || email.to.contains { nonEmpty($0) != nil })
    }

    /// A draft the phone can't read whole is never shown as safe to approve.
    private static func unknownCard(_ proposal: GoogleWriteProposal) -> GoogleProposalCard {
        GoogleProposalCard(proposalID: proposal.proposalId, kind: .unknown, question: nil, fields: [],
                           notes: [GoogleCopy.changed], canApprove: false)
    }

    /// Calendar attendees are additive wire fields: shown only when every entry reads.
    static func attendeeLine(_ raw: [String: GoogleJSONValue]) -> String? {
        guard let entries = raw["attendees"]?.arrayValue, !entries.isEmpty else { return nil }
        var names: [String] = []
        for entry in entries {
            if let value = nonEmpty(entry.stringValue) {
                names.append(value)
            } else if let email = nonEmpty(entry.objectValue?["email"]?.stringValue) {
                names.append(email)
            } else {
                return nil
            }
        }
        return names.joined(separator: ", ")
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    /// Event times as the person reads them: an RFC 3339 instant or an all-day
    /// date, in their locale and zone; anything else verbatim.
    public static func eventTime(_ raw: String, locale: Locale, timeZone: TimeZone = .current) -> String {
        if let date = AtumISO8601.parse(raw) {
            var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
            style.timeZone = timeZone
            return date.formatted(style)
        }
        if let date = AtumISO8601.parseFullDate(raw) {
            var style = Date.FormatStyle(date: .complete, time: .omitted, locale: locale)
            style.timeZone = TimeZone(identifier: "UTC")!
            return date.formatted(style)
        }
        return raw
    }
}
