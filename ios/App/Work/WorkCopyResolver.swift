import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

/// RD-7 Work words for `ios/App/Work/*`: the pinned export's value once it carries a
/// key, else `WorkPendingCopy` (Neon's locked five-locale copy, 174 keys). The 40
/// reused pinned keys go straight to `LiveDesign`; the NF-4b bridge and phone-approval
/// keys go through their own pending tables (`CompanionBridgeText`, `PhoneApprovalCopy`).
@MainActor
struct WorkCopyResolver {
    typealias P = MobileWorkPresentation

    let design: LiveDesign

    /// The app language every formatter and pending table follows.
    var language: String { design.locale }

    // PENDING-COPY:src.matrix.mobile-work.copy.copies.<Key.rawValue>
    func pending(_ key: WorkPendingCopy.Key, _ argument: P.Argument? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, arguments: argument.map(Self.exportArgument).map { [$0] } ?? [])
        }
        return P.fill(WorkPendingCopy.template(key, locale: language), argument)
    }

    func pinned(_ key: P.PinnedKey, _ argument: P.Argument? = nil) -> String {
        design.text(key.rawValue, arguments: argument.map(Self.exportArgument).map { [$0] } ?? [])
    }

    func callAsFunction(_ text: P.Text) -> String {
        switch text {
        case let .pending(key, argument):
            return pending(key, argument)
        case let .pinned(key, argument):
            return pinned(key, argument)
        case let .diffSummary(files, additions, deletions):
            let filesText = callAsFunction(P.diffFiles(files))
            if design.copy.contains(WorkPendingCopy.Key.diffSummary.exportKey) {
                return design.text(WorkPendingCopy.Key.diffSummary.exportKey,
                                   arguments: [.text(filesText), .number(Int64(additions)), .number(Int64(deletions))])
            }
            return WorkPendingCopy.diffSummary(files: filesText, additions: additions, deletions: deletions,
                                               locale: language)
        }
    }

    func callAsFunction(_ text: P.Text?) -> String? {
        text.map { callAsFunction($0) }
    }

    /// The phone-approval setup words RD-7 reuses (§0B 53–57).
    func approvalSetup(_ key: PhoneApprovalPendingCopy.Key) -> String {
        PhoneApprovalCopy.text(key, design: design)
    }

    private static func exportArgument(_ argument: P.Argument) -> AtumCopy.Argument {
        switch argument {
        case let .text(value): return .text(value)
        case let .count(value): return .number(Int64(value))
        }
    }
}

// MARK: - Store → presentation

/// Lifts `MobileWorkStore` state onto `MobileWorkPresentation`'s mirrors. Pure mapping:
/// it copies no thread content anywhere.
enum WorkProjection {
    typealias P = MobileWorkPresentation

    static func host(_ state: MobileWorkHostRowState) -> P.HostPhase {
        switch state {
        case .ready: return .ready
        case let .needsSetupOnMac(code): return .needsSetupOnMac(pairingCode: code)
        case .workNotSetUp: return .workNotSetUp
        case .needsWorkUpdate: return .needsWorkUpdate
        case .restricted: return .restricted
        case let .offline(lastSeenAt): return .offline(lastSeenAt: lastSeenAt)
        case let .sleeping(lastSeenAt): return .sleeping(lastSeenAt: lastSeenAt)
        case .unavailable: return .unavailable
        case .removed: return .removed
        }
    }

    static func list(_ state: MobileWorkListState) -> P.ListPhase {
        switch state {
        case .idle: return .idle
        case .loading: return .loading
        case .empty: return .empty
        case .noProjectsShared: return .noProjectsShared
        case .live: return .live
        case .refreshing: return .refreshing
        case .unavailable: return .unavailable
        case .offline: return .offline
        case .asleep: return .asleep
        case .denied: return .denied
        case .updateRequired: return .updateRequired
        }
    }

    static func detail(_ state: MobileWorkDetailState) -> P.DetailPhase {
        switch state {
        case .idle: return .idle
        case .loading: return .loading
        case .live: return .live
        case .refreshing: return .refreshing
        case .replaced: return .replaced
        case .withdrawn: return .withdrawn
        case .offline: return .offline
        case .unavailable: return .unavailable
        case .denied: return .denied
        }
    }

    static func group(_ group: P.Group) -> MobileWorkThreadGroup {
        switch group {
        case .needsYou: return .needsYou
        case .running: return .running
        case .recent: return .recent
        }
    }

    static func rowState(_ state: MobileWorkRowState) -> P.RowState {
        switch state {
        case .needsYou: return .needsYou
        case .running: return .running
        case .failed: return .failed
        case .idle: return .idle
        }
    }

    static func requestKind(_ kind: MobileWorkRequestKind) -> P.RequestKind {
        kind == .approval ? .approval : .question
    }

    static func facts(_ row: MobileWorkThreadRow) -> P.ThreadFacts {
        P.ThreadFacts(id: row.id, title: row.title, project: row.project, branch: row.branch,
                      state: rowState(row.state), pendingKind: row.pending.map { requestKind($0.kind) })
    }

    static func workKind(_ kind: MobileWorkKind) -> P.WorkKind {
        switch kind {
        case .command: return .command
        case .fileChange: return .fileChange
        case .fileRead: return .fileRead
        case .search: return .search
        case .tool: return .tool
        case .plan: return .plan
        case .subagent: return .subagent
        case .other: return .other
        }
    }

    static func workStatus(_ status: MobileWorkStatus) -> P.WorkStatus {
        switch status {
        case .running: return .running
        case .done: return .done
        case .failed: return .failed
        }
    }

    static func decision(_ decision: MobileWorkDecision) -> P.Decision {
        decision == .allowOnce ? .allowOnce : .deny
    }

    static func itemDecision(_ decision: MobileWorkItemDecision) -> P.ItemDecision {
        switch decision {
        case .allowOnce: return .allowOnce
        case .deny: return .deny
        case .other: return .other
        }
    }

    static func refusal(_ failure: MobileWorkClientFailure) -> P.Refusal {
        switch failure {
        case let .door(.simple(code)):
            switch code {
            case .grantRevoked, .purposeDenied: return .notGranted
            case .evidenceChanged: return .evidenceChanged
            case .evidenceRequired: return .evidenceRequired
            case .challengeExpired: return .challengeExpired
            case .invalidAnswer: return .invalidAnswer
            case .answerUnsupported: return .answerUnsupported
            case .bodyTooLarge: return .tooLong
            case .idempotencyConflict: return .conflict
            case .visibilityUnavailable: return .visibilityUnavailable
            case .contractUnsupported: return .updateRequired
            case .notAvailable, .cursorStale, .viewChanged, .badSignature, .unavailable: return .other
            }
        case .door(.alreadyResolved):
            return .other
        case let .platform(error):
            switch error.error {
            case .rateLimited: return .rateLimited
            case .contractUnsupported: return .updateRequired
            default: return .other
            }
        case .authenticationRefused: return .sessionExpired
        case .transportUnavailable: return .offline
        case .requestTooLarge: return .tooLong
        case .invalidEndpoint, .responseTooLarge, .redirectRefused, .invalidResponse, .cancelled: return .other
        }
    }

    static func approval(_ outcome: MobileWorkApprovalOutcome) -> P.ApprovalPhase {
        switch outcome {
        case .idle: return .idle
        case .confirming: return .confirming
        case .submitting: return .submitting
        case let .recordedPending(decision, _, promptCancelled):
            return .recordedPending(self.decision(decision), promptCancelled: promptCancelled)
        case let .delivered(decision): return .delivered(itemDecision(decision))
        case .deliveryFailed: return .deliveryFailed
        case .deliveryUnknown: return .deliveryUnknown
        case let .resolvedThisPhone(decision): return .resolvedThisPhone(itemDecision(decision))
        case let .resolvedElsewhere(decision): return .resolvedElsewhere(itemDecision(decision))
        case .actionOutcomeUnknown: return .actionOutcomeUnknown
        case let .actionRejected(failure): return .actionRejected(refusal(failure))
        case .expired: return .expired
        case .cancelled: return .cancelled
        }
    }

    static func question(_ outcome: MobileWorkQuestionOutcome) -> P.QuestionPhase {
        switch outcome {
        case .idle: return .idle
        case .submitting: return .submitting
        case .recordedPending: return .recordedPending
        case .delivered: return .delivered
        case .deliveryFailed: return .deliveryFailed
        case .deliveryUnknown: return .deliveryUnknown
        case .resolvedThisPhone: return .resolvedThisPhone
        case .resolvedElsewhere: return .resolvedElsewhere
        case .actionOutcomeUnknown: return .actionOutcomeUnknown
        case let .actionRejected(failure): return .actionRejected(refusal(failure))
        case .expired: return .expired
        case .cancelled: return .cancelled
        }
    }

    static func reply(_ outcome: MobileWorkReplyOutcome) -> P.ReplyPhase {
        switch outcome {
        case .idle: return .idle
        case .sending: return .sending
        case .started: return .started
        case .queued: return .queued
        case .actionOutcomeUnknown: return .actionOutcomeUnknown
        case let .failed(failure, _): return .failed(refusal(failure))
        case .notGranted: return .notGranted
        }
    }

    /// An approval's outcome: the store's, else what the request item itself records
    /// (a request settled before this iPhone acted on it).
    static func approval(for item: MobileWorkRequestItem, outcome: MobileWorkApprovalOutcome?) -> P.ApprovalPhase {
        if let outcome, outcome != .idle { return approval(outcome) }
        switch item.status {
        case .pending: return .idle
        case .expired: return .expired
        case .cancelled: return .cancelled
        case .resolved:
            let decision = item.decision.map(itemDecision) ?? .other
            return item.resolver == .thisPhone ? .resolvedThisPhone(decision) : .resolvedElsewhere(decision)
        }
    }

    /// A question's outcome: the store's, else the request item's own record.
    static func question(for item: MobileWorkRequestItem, outcome: MobileWorkQuestionOutcome?) -> P.QuestionPhase {
        if let outcome, outcome != .idle { return question(outcome) }
        switch item.status {
        case .pending: return .idle
        case .expired: return .expired
        case .cancelled: return .cancelled
        case .resolved: return item.resolver == .thisPhone ? .resolvedThisPhone : .resolvedElsewhere
        }
    }

    static func questionSpec(_ question: MobileWorkQuestion) -> P.QuestionSpec {
        P.QuestionSpec(id: question.id, multiSelect: question.multiSelect, required: question.required,
                       allowCustom: question.allowCustom, optionIndices: question.options.map(\.index))
    }

    static func answerValue(_ answer: P.ValidAnswer) -> MobileWorkQuestionAnswerValue {
        switch answer {
        case let .selected(indices): return .selected(indices)
        case let .custom(text): return .custom(text)
        case .skipped: return .skipped
        }
    }

    /// Verified evidence for an approval, or nil when it is missing or fails the
    /// byte-exact check (then Allow once is never offered).
    static func verifiedEvidence(_ item: MobileWorkRequestItem) -> MobileWorkApprovalEvidence? {
        guard let wire = item.evidence else { return nil }
        return try? MobileWorkApprovalEvidence.decodeAndVerify(wire: wire)
    }

    static func evidenceRows(_ evidence: MobileWorkApprovalEvidence) -> [P.EvidenceRow] {
        P.evidenceRows(line: evidence.form == .line ? evidence.line : nil,
                       argv: evidence.form == .argv ? evidence.argv : nil,
                       cwd: evidence.cwd, timeoutMs: evidence.timeoutMs, background: evidence.background,
                       reason: evidence.reason)
    }
}

// MARK: - Shared Work chrome

/// Tone → Kit colour role.
extension MobileWorkPresentation.Tone {
    var kitRole: AtumKit.ColorRole {
        switch self {
        case .neutral: return .ink3
        case .attention: return .warn
        case .active: return .ink
        case .success: return .ok
        case .danger: return .danger
        }
    }

    var noticeTone: AtumNoticeTone {
        switch self {
        case .danger: return .danger
        case .attention: return .warning
        default: return .neutral
        }
    }

    var glyph: AtumGlyph {
        switch self {
        case .danger, .attention: return .alertCircle
        case .success: return .checkCircle
        case .active: return .clock
        case .neutral: return .info
        }
    }
}

/// A compact status chip: a tone dot and a caption label.
struct WorkStatusChip: View {
    let design: LiveDesign
    let text: String
    let tone: MobileWorkPresentation.Tone

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        HStack(spacing: kit.space(.s1)) {
            Circle()
                .fill(kit.color(tone.kitRole, scheme: scheme))
                .frame(width: 6, height: 6) // design-lint: allow: status dot geometry, not spacing
                .accessibilityHidden(true)
            Text(text)
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .lineLimit(2)
        }
        .padding(.horizontal, kit.space(.s2))
        .padding(.vertical, kit.space(.s1))
        .background(kit.color(.fillQuiet, scheme: scheme), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A `MobileWorkPresentation.Notice` as the Kit's inline notice.
struct WorkNoticeView: View {
    let design: LiveDesign
    let notice: MobileWorkPresentation.Notice
    var identifier: String?

    var body: some View {
        let copy = WorkCopyResolver(design: design)
        AtumNotice(glyph: notice.tone.glyph, title: copy(notice.title), message: copy(notice.body),
                   tone: notice.tone.noticeTone)
            .accessibilityIdentifier(identifier ?? "work.notice")
    }
}
