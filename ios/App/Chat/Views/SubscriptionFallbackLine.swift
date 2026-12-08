import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

/// The one faint line under an answer a fallback model gave (agent-turns/1.7,
/// desktop `apps/desktop/src/matrix/subscription-fallback-line.tsx`): "Answered
/// with a fallback", in the reader's words. Desktop names which plan could not
/// answer in a hover tip; the phone shows the same words in a popover on tap,
/// and VoiceOver reads them as the line's value. Never the model that answered
/// (`servedBy`), a cost or a price (owner, 2026-11-11).
///
/// REQ-WORK-CONSENT-UX-01: when the plan fell back only because Mac plan
/// access is off (`Why.consentOff`) and the owner's private assistant chat
/// installs `workConsentActions`, a quiet Allow sits beside the line and in
/// its popover. One tap allows Work across the account (scheduled routines
/// included) and resumes this plan if it was paused.
struct SubscriptionFallbackLine: View {
    let fallback: ChatSubscriptionFallback
    let rowID: String

    @Environment(\.chatTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workConsentActions) private var workConsent
    @State private var showsWhy = false
    /// Shared by the Allow beside the line and the one in its popover.
    @State private var allowPhase = WorkConsentAllowPhase.idle

    var body: some View {
        if let theme {
            let words = Self.words(fallback, design: theme.design)
            // The popover hangs off this stable container, never off a
            // `ViewThatFits` branch: a wider Allow (its error, say) swaps the
            // branch and would tear the popover down mid-retry.
            Group {
                if let allow = allowActions {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: theme.design.kit.space(.s1)) { line(words, theme: theme); allowButton(allow, theme) }
                        VStack(alignment: .leading, spacing: 0) { line(words, theme: theme); allowButton(allow, theme) }
                    }
                } else {
                    line(words, theme: theme)
                }
            }
            .popover(isPresented: $showsWhy, arrowEdge: .top) { why(words, theme: theme) }
        }
    }

    private func why(_ words: (line: String, why: String), theme: ChatTheme) -> some View {
        VStack(alignment: .leading, spacing: theme.design.kit.space(.s2)) {
            Text(verbatim: words.why)
                .font(.footnote)
                .foregroundStyle(theme.design.kit.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("fallback.why.\(rowID)")
            if let allow = allowActions {
                WorkConsentAllowOnce(design: theme.design, plan: fallback.plan, actions: allow,
                                     phase: $allowPhase, identifier: "fallback.allow-once.popover.\(rowID)")
            }
        }
        .padding(.horizontal, theme.design.kit.space(.s3))
        .padding(.vertical, theme.design.kit.space(.s2))
        .presentationCompactAdaptation(.popover)
    }

    private func line(_ words: (line: String, why: String), theme: ChatTheme) -> some View {
        Button { showsWhy = true } label: {
            Text(verbatim: words.line)
                .font(.caption)
                .foregroundStyle(theme.quiet(scheme))
                .multilineTextAlignment(.leading)
                .padding(.vertical, ReaderAvatarMarks.hitSlop.top)
                .padding(.horizontal, theme.design.kit.space(.s1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The line keeps its quiet height; the hit area reaches into the
        // space around it (as the Seen faces do, `DeliveryLine`).
        .padding(.vertical, -ReaderAvatarMarks.hitSlop.top)
        .accessibilityLabel(words.line)
        .accessibilityValue(words.why)
        .accessibilityIdentifier("fallback.line.\(rowID)")
    }

    private func allowButton(_ allow: WorkConsentActions, _ theme: ChatTheme) -> some View {
        WorkConsentAllowOnce(design: theme.design, plan: fallback.plan, actions: allow,
                             phase: $allowPhase, identifier: "fallback.allow-once.\(rowID)", compact: true)
    }

    /// Only for a consent fallback, only where the host wired the action, and
    /// not once this plan is known to be allowed (a write in flight or its
    /// brief confirmation keeps its place until it settles).
    private var allowActions: WorkConsentActions? {
        guard fallback.why == .consentOff, let workConsent else { return nil }
        if allowPhase == .saving || allowPhase == .allowed { return workConsent }
        return workConsent.known()?.allows(fallback.plan) == true ? nil : workConsent
    }

    /// The line and its reason from the pinned catalog
    /// (`COPY.fallbackAnswer`, `COPY.fallbackWhy.*`).
    @MainActor static func words(_ fallback: ChatSubscriptionFallback, design: LiveDesign) -> (line: String, why: String) {
        let phrases = RelayTurnLine.answeredByFallback(fallback)
        let text: (String, [RelayTurnLine.Phrase.Argument]) -> String = { key, arguments in
            design.text(key, arguments: arguments.map { argument -> AtumCopy.Argument in
                switch argument {
                case let .text(value): .text(value)
                case let .number(value): .number(value)
                case let .phrase(inner): .text(inner.resolve { key, _ in design.text(key) })
                }
            })
        }
        return (phrases.line.resolve(text), phrases.why.resolve(text))
    }
}

// MARK: - Work account consent (REQ-WORK-CONSENT-UX-01)

/// The owner's account-wide Work consent, as the open private assistant chat
/// uses it (`LiveAppModel.workConsentActions`). Each call returns the server's
/// record, or nil when it failed; nothing here guesses a state.
struct WorkConsentActions {
    let read: @MainActor () async -> WorkAccountConsentRecord?
    /// On for every plan and Mac, scheduled routines included; resumes `plan` when given.
    let allow: @MainActor (_ resumePlan: WorkAccountConsentRecord.Plan?) async -> WorkAccountConsentRecord?
    /// The last record this account scope saw, if any.
    let known: @MainActor () -> WorkAccountConsentRecord?
    /// A notice answered or dismissed this session.
    let isResolved: @MainActor (_ eventID: String) -> Bool
    let resolve: @MainActor (_ eventID: String) -> Void
}

extension EnvironmentValues {
    /// Installed by `ChatScreen` in the owner's private assistant chat only.
    @Entry var workConsentActions: WorkConsentActions? = nil
}

/// The consent words: the pinned export's value once it carries the key,
/// else `WorkConsentPendingCopy` (five locales).
@MainActor
enum WorkConsentText {
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.titleAll
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.titleScheduled
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.titlePlanPaused
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.bodyRoutine
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.bodyChat
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.allowAndContinue
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.allowing
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.allowed
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.allowFailed
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.allowOnce
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.allowedShort
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.settingsTitle
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.settingsSubtitle
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.settingsReadFailed
    // PENDING-COPY:src.matrix.work-consent-copy.COPY.resume
    static func text(_ design: LiveDesign, _ key: WorkConsentPendingCopy.Key,
                     plan: WorkAccountConsentRecord.Plan? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return WorkConsentPendingCopy.fill(design.text(key.exportKey), plan: plan?.productName)
        }
        return WorkConsentPendingCopy.text(key, locale: design.locale, plan: plan?.productName)
    }

    static func notNow(_ design: LiveDesign) -> String { design.text("src.matrix.mobile-copy.mobilePhoneCopy.notNow") }
}

/// The one-tap card above the composer for the latest Work consent notice
/// from this chat's own assistant (blueprint §2.3 Flow 2): a question, one
/// plain line, Allow & Continue and Not now. No checkbox: the tap is the whole
/// action. It appears only after the account record says the notice still
/// needs an answer (a failed read shows it: a silent failure is worse than
/// one tap); Allow waits for the server's On before the brief confirmation,
/// and a failure stays on the card with the button still there.
struct WorkConsentCard: View {
    let design: LiveDesign
    let notice: WorkConsentNotice
    let actions: WorkConsentActions
    /// Reports whether the consent card currently claims the single composer
    /// card slot (`true` while checking, visible, or showing its confirmation
    /// beat; `false` once `.gone`).
    var onSlotOccupiedChanged: (@MainActor (Bool) -> Void)? = nil

    private enum Visibility { case checking, shown, gone }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibility = Visibility.checking
    @State private var phase = WorkConsentAllowPhase.idle

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var prompt: WorkConsentPrompt { notice.prompt }

    var body: some View {
        // The container stays so its task outlives the card it decides on.
        VStack(spacing: 0) {
            if visibility == .shown { card.motionTransition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .task(id: notice.eventID) { await check() }
        .onChange(of: visibility, initial: true) { _, next in
            onSlotOccupiedChanged?(next != .gone)
        }
    }

    private var card: some View {
        VStack(spacing: kit.space(.s3)) {
            Text(WorkConsentText.text(design, WorkConsentPendingCopy.titleKey(prompt), plan: prompt.plan))
                .font(.headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("work.consent.title")
            Text(WorkConsentText.text(design, WorkConsentPendingCopy.bodyKey(prompt), plan: prompt.plan))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("work.consent.body")
            if phase == .allowed {
                confirmation
            } else {
                if phase == .failed {
                    Text(WorkConsentText.text(design, .allowFailed))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("work.consent.error")
                }
                Button(action: allow) {
                    ZStack {
                        Text(WorkConsentText.text(design, .allowAndContinue))
                            .opacity(phase == .saving ? 0 : 1)
                        if phase == .saving {
                            AtomWait()
                                .frame(width: 20, height: 20)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                .disabled(phase == .saving)
                .accessibilityLabel(WorkConsentText.text(design, .allowAndContinue))
                .accessibilityValue(phase == .saving ? WorkConsentText.text(design, .allowing) : "")
                .accessibilityIdentifier("work.consent.allow")
                Button(WorkConsentText.notNow(design), action: notNow)
                    .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                    .disabled(phase == .saving)
                    .accessibilityIdentifier("work.consent.dismiss")
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                .fill(atum.color(.cell, scheme: scheme))
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.consent.card")
    }

    private var confirmation: some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
            Image(atum.symbol(.check))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .accessibilityHidden(true)
            Text(WorkConsentText.text(design, .allowed))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.consent.allowed")
    }

    /// Answered or dismissed this session, or already satisfied on the
    /// account: no card. Otherwise it shows (a failed read included). The
    /// server is always asked (`WorkConsentCardCheck`): a record cached
    /// earlier never hides a new notice. No card shows while it answers, and
    /// the read refreshes the cached record for the fallback line's Allow.
    private func check() async {
        let outcome = await WorkConsentCardCheck.run(eventID: notice.eventID, prompt: prompt,
                                                     isResolved: actions.isResolved, read: actions.read)
        guard !Task.isCancelled, visibility == .checking else { return }
        switch outcome {
        case .handled: visibility = .gone
        case .satisfied: retire()
        case .show: withMotion(.standard, reduceMotion: reduceMotion) { visibility = .shown }
        }
    }

    private func allow() {
        guard phase.begin() else { return }
        Task { @MainActor in
            let record = await actions.allow(prompt.resumePlan)
            // Only a receipt that gives what the notice asked counts as allowed.
            withMotion(.quick, reduceMotion: reduceMotion) { phase.finish(allowed: record?.satisfies(prompt) == true) }
            guard phase == .allowed else { return }
            // The notice is answered now, whatever the card does next.
            actions.resolve(notice.eventID)
            UIAccessibility.post(notification: .announcement, argument: WorkConsentText.text(design, .allowed))
            try? await Task.sleep(for: WorkConsentAllowPhase.confirmationBeat)
            withMotion(.standard, reduceMotion: reduceMotion) { visibility = .gone }
        }
    }

    private func notNow() {
        guard phase != .saving else { return }
        retire()
    }

    private func retire() {
        actions.resolve(notice.eventID)
        withMotion(.standard, reduceMotion: reduceMotion) { visibility = .gone }
    }
}

/// The fallback line's quiet Allow (blueprint §2.3 Flow 2): the same write
/// as the card, for the plan that fell back. Saving shows the wait mark, the
/// server's On a brief "Allowed" (then the line drops its Allow), and a
/// failure the retryable error in the button's place.
struct WorkConsentAllowOnce: View {
    let design: LiveDesign
    let plan: WorkAccountConsentRecord.Plan
    let actions: WorkConsentActions
    @Binding var phase: WorkConsentAllowPhase
    let identifier: String
    /// Beside the faint fallback caption: the 44 pt hit area reaches into the
    /// space around the line instead of pushing it apart (as the line does).
    var compact = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Button(action: allow) {
            HStack(spacing: design.kit.space(.s1)) {
                switch phase {
                case .saving:
                    AtomWait()
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                case .allowed:
                    Image(atum.symbol(.check)).accessibilityHidden(true)
                    Text(WorkConsentText.text(design, .allowedShort))
                case .failed:
                    Text(WorkConsentText.text(design, .allowFailed))
                case .idle:
                    Text(WorkConsentText.text(design, .allowOnce))
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, design.kit.space(.s1))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, compact ? -ReaderAvatarMarks.hitSlop.top : 0)
        .disabled(!phase.acceptsTap)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var label: String {
        switch phase {
        case .idle: WorkConsentText.text(design, .allowOnce) + ", " + plan.productName
        case .saving: WorkConsentText.text(design, .allowing)
        case .allowed: WorkConsentText.text(design, .allowed)
        case .failed: WorkConsentText.text(design, .allowFailed)
        }
    }

    private func allow() {
        guard phase.begin() else { return }
        Task { @MainActor in
            let record = await actions.allow(plan)
            withMotion(.quick, reduceMotion: reduceMotion) { phase.finish(allowed: record?.state == .on) }
            guard phase == .allowed else { return }
            UIAccessibility.post(notification: .announcement, argument: WorkConsentText.text(design, .allowed))
            try? await Task.sleep(for: WorkConsentAllowPhase.confirmationBeat)
            // Settled: the known record now allows the plan, so the line drops its Allow.
            withMotion(.standard, reduceMotion: reduceMotion) { phase = .idle }
        }
    }
}
