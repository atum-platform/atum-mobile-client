import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit

// MARK: - Approval card

/// An inline approval: the verified evidence rows (never the raw wire), the truthful
/// three-layer status line, and Allow once / Deny gated by `approvalActions`.
/// Evidence that fails the byte-exact check shows no command and never offers Allow once.
struct WorkApprovalCard: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let item: MobileWorkRequestItem
    let phase: P.ApprovalPhase
    let decideGranted: Bool
    let online: Bool
    let onAllow: () -> Void
    let onDeny: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    var body: some View {
        let evidence = WorkProjection.verifiedEvidence(item)
        let actions = P.approvalActions(pending: item.status == .pending, remoteAllow: item.remote.allow,
                                        remoteDeny: item.remote.deny, decideGranted: decideGranted,
                                        evidenceVerified: evidence != nil, online: online, phase: phase)
        let shape = RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous)
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            WorkCardHeading(design: design, glyph: .shield, title: copy.pending(.approvalCardTitle))
            if let evidence {
                WorkEvidenceRows(design: design, rows: WorkProjection.evidenceRows(evidence))
            }
            if let notice = P.approvalNotice(phase) {
                WorkNoticeView(design: design, notice: notice,
                               identifier: P.AccessibilityID.approval(item.id) + ".status")
            } else if let restriction = actions.restriction {
                WorkNoticeView(design: design, notice: restriction,
                               identifier: P.AccessibilityID.approval(item.id) + ".restriction")
            }
            if actions.showsAllow || actions.showsDeny {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: kit.space(.s2)) { buttons(actions) }
                    VStack(alignment: .leading, spacing: kit.space(.s2)) { buttons(actions) }
                }
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kit.color(.surface, scheme: scheme), in: shape)
        .atumKitElevation(.one, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(P.AccessibilityID.approval(item.id))
    }

    @ViewBuilder private func buttons(_ actions: P.ApprovalActions) -> some View {
        if actions.showsAllow {
            Button(action: onAllow) {
                HStack(spacing: kit.space(.s2)) {
                    if phase.isInFlight { ProgressView().controlSize(.small) }
                    Text(copy.pending(.approvalAllowOnceAction))
                }
            }
            .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
            .disabled(!actions.allowEnabled)
            .accessibilityIdentifier(P.AccessibilityID.approvalAllow(item.id))
        }
        if actions.showsDeny {
            Button(copy.pending(.approvalDenyAction), action: onDeny)
                .buttonStyle(AtumKitButtonStyle(kind: .danger, height: .regular))
                .disabled(!actions.denyEnabled)
                .accessibilityIdentifier(P.AccessibilityID.approvalDeny(item.id))
        }
    }
}

/// A card's glyph and heading.
struct WorkCardHeading: View {
    let design: LiveDesign
    let glyph: AtumGlyph
    let title: String

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
            Image(design.symbol(glyph.rawValue))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .accessibilityHidden(true)
            Text(title)
                .font(kit.font(.headline))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The verified evidence, one labelled row each; commands in monospace, selectable.
struct WorkEvidenceRows: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let rows: [P.EvidenceRow]

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(copy(row.label))
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    value(row)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private func value(_ row: P.EvidenceRow) -> some View {
        switch row {
        case let .command(command):
            code(command)
        case let .arguments(arguments):
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                ForEach(Array(arguments.enumerated()), id: \.offset) { _, argument in code(argument) }
            }
        case let .workingFolder(folder):
            code(folder)
        case let .timeout(seconds):
            plain(copy.pending(.approvalTimeoutValue, .count(Int(seconds))))
        case .background:
            plain(copy.pending(.approvalBackgroundYes))
        case let .reason(reason):
            plain(reason)
        }
    }

    private func code(_ text: String) -> some View {
        Text(verbatim: text)
            .font(kit.font(.callout).monospaced())
            .foregroundStyle(kit.color(.ink, scheme: scheme))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, kit.space(.s2))
            .padding(.vertical, kit.space(.s1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(kit.color(.sunk, scheme: scheme),
                        in: RoundedRectangle(cornerRadius: kit.radius(.sm), style: .continuous))
    }

    private func plain(_ text: String) -> some View {
        Text(verbatim: text)
            .font(kit.font(.body))
            .foregroundStyle(kit.color(.ink, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Approval confirmation

/// What the person is about to confirm.
struct WorkApprovalConfirmation: Identifiable, Equatable {
    let requestID: String
    let decision: MobileWorkDecision
    var id: String { requestID + "." + decision.rawValue }
}

/// Allow once: the exact verified command again, then Face ID or passcode (the
/// store prompts; this sheet only states it). Re-verifies the evidence on display, so
/// a request that changed or failed verification shows no Confirm.
struct WorkApprovalConfirmSheet: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let item: MobileWorkRequestItem
    let canConfirm: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    var body: some View {
        let evidence = WorkProjection.verifiedEvidence(item)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: kit.space(.s4)) {
                    Text(copy.pending(.approvalAllowConfirmBody))
                        .font(kit.font(.body))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    if let evidence {
                        WorkEvidenceRows(design: design, rows: WorkProjection.evidenceRows(evidence))
                    } else {
                        WorkNoticeView(design: design, notice: P.Notice(.pending(.approvalDenyOnlyNotice),
                                                                        tone: .attention))
                    }
                }
                .padding(kit.space(.s4))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(kit.color(.ground, scheme: scheme))
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: kit.space(.s2)) {
                    Button(copy.pending(.approvalAllowOnceAction), action: onConfirm)
                        .buttonStyle(AtumKitButtonStyle(kind: .primary))
                        .disabled(evidence == nil || item.status != .pending || !canConfirm)
                        .accessibilityIdentifier(P.AccessibilityID.approvalSheet + ".confirm")
                    Button(copy.pinned(.cancel), action: onCancel)
                        .buttonStyle(AtumKitButtonStyle(kind: .plain))
                }
                .padding(kit.space(.s4))
            }
            .navigationTitle(copy.pending(.approvalAllowConfirmTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.pinned(.close), action: onCancel)
                }
            }
        }
        .accessibilityIdentifier(P.AccessibilityID.approvalSheet)
    }
}

// MARK: - Question card

/// A question from the assistant. Inputs appear only when the Mac allows answering
/// here (`remote.answer`) and sent the questions; otherwise an honest Mac-only notice
/// with the Mac's reason, and never a Submit button.
struct WorkQuestionCard: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let item: MobileWorkRequestItem
    let phase: P.QuestionPhase
    let online: Bool
    @Binding var drafts: [String: P.AnswerDraft]
    let onSubmit: ([String: P.ValidAnswer]) -> Void

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    private var interactive: Bool {
        P.questionIsInteractive(remoteAnswer: item.remote.answer, hasQuestions: item.questions?.isEmpty == false,
                                pending: item.status == .pending)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous)
        let questions = item.questions ?? []
        let specs = questions.map(WorkProjection.questionSpec)
        let answers = P.validateAll(drafts, specs: specs)
        let editable = interactive && phase.allowsRetry && online
        VStack(alignment: .leading, spacing: kit.space(.s4)) {
            WorkCardHeading(design: design, glyph: .helpCircle, title: copy.pending(.questionCardTitle))
            ForEach(questions) { question in
                questionBlock(question, spec: WorkProjection.questionSpec(question), editable: editable)
            }
            if let notice = P.questionNotice(phase) {
                WorkNoticeView(design: design, notice: notice,
                               identifier: P.AccessibilityID.question(item.id) + ".status")
            }
            if interactive {
                Button {
                    if let answers { onSubmit(answers) }
                } label: {
                    HStack(spacing: kit.space(.s2)) {
                        if phase == .submitting { ProgressView().controlSize(.small) }
                        Text(copy.pending(.questionSubmitAction))
                    }
                }
                .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
                .disabled(!editable || answers == nil)
                .accessibilityIdentifier(P.AccessibilityID.questionSubmit)
            } else if item.status == .pending {
                macOnlyNotice
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kit.color(.surface, scheme: scheme), in: shape)
        .atumKitElevation(.one, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(P.AccessibilityID.question(item.id))
    }

    /// The Mac's own reason: review on Mac, or not granted on this iPhone.
    private var macOnlyNotice: some View {
        let body: P.Text = item.remote.reason == .notGranted ? .pending(.detailReadOnlyBanner)
            : .pending(.questionReviewOnMacBody)
        return WorkNoticeView(design: design, notice: P.Notice(.pending(.questionReviewOnMacBadge), body: body),
                              identifier: P.AccessibilityID.question(item.id) + ".macOnly")
    }

    @ViewBuilder
    private func questionBlock(_ question: MobileWorkQuestion, spec: P.QuestionSpec, editable: Bool) -> some View {
        let draft = drafts[question.id] ?? P.AnswerDraft()
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            if !question.header.isEmpty {
                Text(verbatim: question.header)
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
            }
            Text(verbatim: question.prompt)
                .font(kit.font(.bodyStrong))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if interactive {
                Text(copy(spec.hint))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
            }
            ForEach(question.options, id: \.index) { option in
                optionRow(option, selected: draft.selected.contains(option.index), multi: question.multiSelect,
                          editable: editable) {
                    drafts[question.id] = P.toggle(option.index, in: draft, spec: spec)
                }
            }
            if interactive && question.allowCustom {
                TextField(copy.pending(.questionCustomAnswerPlaceholder),
                          text: Binding(get: { drafts[question.id]?.custom ?? "" }, set: { value in
                              var next = drafts[question.id] ?? P.AnswerDraft()
                              next.custom = value
                              next.skipped = false
                              if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                  next.selected = []
                              }
                              drafts[question.id] = next
                          }), axis: .vertical)
                    .lineLimit(1...4)
                    .font(kit.font(.body))
                    .textFieldStyle(.roundedBorder)
                    .disabled(!editable)
                    .accessibilityIdentifier(P.AccessibilityID.question(item.id) + "." + question.id + ".custom")
            }
            if interactive && spec.allowsSkip {
                Button(copy.pinned(.skip)) {
                    drafts[question.id] = P.AnswerDraft(skipped: true)
                }
                .buttonStyle(.atumPlain)
                .disabled(!editable)
                .accessibilityAddTraits(draft.skipped ? .isSelected : [])
            }
        }
    }

    private func optionRow(_ option: MobileWorkQuestionOption, selected: Bool, multi: Bool, editable: Bool,
                           toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: kit.space(.s3)) {
                Image(design.symbol((selected ? AtumGlyph.checkCircle : AtumGlyph.circle).rawValue))
                    .font(kit.font(.body))
                    .foregroundStyle(kit.color(selected ? .ink : .ink3, scheme: scheme))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: option.label)
                        .font(kit.font(.body))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                    if !option.description.isEmpty {
                        Text(verbatim: option.description)
                            .font(kit.font(.caption))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(kit.space(.s3))
            .background(kit.color(selected ? .fillSelected : .fillQuiet, scheme: scheme),
                        in: RoundedRectangle(cornerRadius: kit.radius(.lg), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!interactive || !editable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(P.AccessibilityID.question(item.id) + ".option." + String(option.index))
    }
}

// MARK: - Mac pairing

/// The six-digit comparison code for a Mac waiting for setup (`needsSetupOnMac`).
/// The code comes from `store.pairingCode(for:)`; without one (the approval key is
/// missing after a restore), the reused phone-approval setup words explain why.
/// While open it re-reads the Macs every few seconds and closes once the Mac is set up.
struct WorkPairingSheet: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let store: MobileWorkStore
    let hostID: NativeID
    let onDone: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    private var host: MobileWorkHostSummary? { store.hosts.first { $0.deviceServiceId == hostID } }

    var body: some View {
        let code = host.flatMap { store.pairingCode(for: $0) }
        let grouped = P.groupedPairingCode(code)
        NavigationStack {
            ScrollView {
                VStack(spacing: kit.space(.s4)) {
                    if let grouped, let code {
                        Text(copy.pending(.pairingCodeHeading))
                            .font(kit.font(.headline))
                            .foregroundStyle(kit.color(.ink, scheme: scheme))
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text(verbatim: grouped)
                            .font(kit.font(.display).monospacedDigit())
                            .foregroundStyle(kit.color(.ink, scheme: scheme))
                            .minimumScaleFactor(0.5)
                            .lineLimit(1)
                            .textSelection(.enabled)
                            .accessibilityLabel(copy.pending(.pairingCodeAccessibilityLabel,
                                                             .text(P.spokenPairingCode(code) ?? grouped)))
                            .accessibilityIdentifier(P.AccessibilityID.pairingCode)
                        Button {
                            UIPasteboard.general.string = code
                            withMotion(.quick, reduceMotion: reduceMotion) { copied = true }
                            UIAccessibility.post(notification: .announcement, argument: copy.pinned(.copied))
                        } label: {
                            Label(copy.pinned(copied ? .copied : .copy), image: design.symbol(AtumGlyph.copy.rawValue))
                        }
                        .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                        .accessibilityIdentifier(P.AccessibilityID.pairingCopy)
                        Text(copy.pending(.pairingCodeHint))
                            .font(kit.font(.body))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: kit.space(.s2)) {
                            ProgressView().controlSize(.small)
                            Text(copy.pending(.pairingWaitingNotice))
                                .font(kit.font(.callout))
                                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        AtumNotice(glyph: .keyRound, title: copy.approvalSetup(.keyMissing),
                                   message: copy.approvalSetup(.keyMissingHelp), tone: .warning)
                    }
                }
                .padding(kit.space(.s4))
                .frame(maxWidth: .infinity)
            }
            .background(kit.color(.ground, scheme: scheme))
            .navigationTitle(copy.pending(.pairingSheetTitle, .text(host?.displayName ?? "")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy.pinned(.done), action: onDone)
                }
            }
        }
        .accessibilityIdentifier(P.AccessibilityID.pairingSheet)
        .task(id: hostID) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                await store.refreshHosts()
                if let host, !P.opensPairing(WorkProjection.host(store.hostRowState(for: host))) {
                    onDone()
                    return
                }
            }
        }
    }
}
