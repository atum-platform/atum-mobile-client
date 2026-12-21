import AtumChat
import SwiftUI

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u, audit F4 §3.2): the pre-transmission
/// disclosure shown before a source is turned on, from Settings › Connections
/// or the in-chat card's Allow. It names the source, says what is read on
/// this iPhone goes through OpenRouter to the assistant's AI provider, that it
/// stays in chat history, that it is used only while Atum is open when the
/// person asks (never in scheduled runs), and where to turn it off.
///
/// When third-party AI consent is off, the existing `AIProviderConsentCard`
/// (with `consent.needsAIConsent` above it) shows first, so no iOS permission
/// dialog can appear while it is off: `allow` is only called once consent is
/// on (`AppleConsentFlow`). Layout follows `AIProviderConsentCard(.sheet)`.
struct AppleConsentSheet: View {
    let design: LiveDesign
    let source: AppleSource
    /// The disclosure's Allow, called only while third-party AI consent is on.
    let allow: @MainActor () -> Void
    /// Not now. `declinedAIConsent` is true when the person declined the AI
    /// prerequisite rather than this source.
    let notNow: @MainActor (_ declinedAIConsent: Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.atumAIProviderConsentAllowed) private var aiConsentAllowed
    @Environment(\.atumAllowAIProviderConsent) private var allowAIProviderConsent
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                LiveEclipseMark()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                    .padding(.top, kit.space(.s6))
                switch AppleConsentFlow.step(aiConsentGranted: aiConsentAllowed) {
                case .aiConsent:
                    aiConsentStep
                case .disclosure:
                    disclosure
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("apple.consent.sheet")
    }

    /// The prerequisite: why, then the existing third-party AI question.
    private var aiConsentStep: some View {
        VStack(spacing: kit.space(.s3)) {
            line(AppleSourcesText.text(design, .consentNeedsAIConsent), identifier: "apple.consent.needs-ai")
                .padding(.horizontal, kit.space(.s6))
                .padding(.top, kit.space(.s4))
            AIProviderConsentCard(design: design, placement: .sheet,
                                  allow: allowAIProviderConsent,
                                  notNow: { notNow(true) })
        }
    }

    private var disclosure: some View {
        VStack(spacing: kit.space(.s3)) {
            Text(AppleSourcesText.text(design, AppleSourcesPendingCopy.consentTitle(source)))
                .font(.title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(AppleSourcesText.text(design, AppleSourcesPendingCopy.consentBody(source)))
                .font(.body)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("apple.consent.body")
            line(AppleSourcesText.text(design, .consentRetention), identifier: "apple.consent.retention")
            line(AppleSourcesText.text(design, .consentScope), identifier: "apple.consent.scope")
            line(AppleSourcesText.text(design, .consentWithdraw), identifier: "apple.consent.turn-off")
            Button {
                guard AppleConsentFlow.allowOutcome(aiConsentGranted: aiConsentAllowed) != nil else { return }
                allow()
            } label: {
                Text(AppleSourcesText.text(design, .consentAllow))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
            .accessibilityIdentifier("apple.consent.allow")
            Button(AppleSourcesText.text(design, .consentNotNow)) { notNow(false) }
                .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("apple.consent.not-now")
        }
        .padding(kit.space(.s6))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func line(_ text: String, identifier: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier)
    }
}

/// The in-chat contextual card (C0 section D): compact, in the composer's
/// stack like `AIProviderConsentCard(.chat)`. Allow opens the disclosure
/// sheet; Not now starts the 30-day quiet period for this source.
struct AppleContextCard: View {
    let design: LiveDesign
    let source: AppleSource
    let allow: @MainActor () -> Void
    let notNow: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(spacing: kit.space(.s3)) {
            Text(AppleSourcesText.text(design, AppleSourcesPendingCopy.cardTitle(source)))
                .font(.headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(AppleSourcesText.text(design, AppleSourcesPendingCopy.cardBody(source)))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: allow) {
                Text(AppleSourcesText.text(design, .cardAllow))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
            .accessibilityIdentifier("chat.apple-consent.allow")
            Button(AppleSourcesText.text(design, .cardNotNow), action: notNow)
                .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("chat.apple-consent.not-now")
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
        .accessibilityIdentifier("chat.apple-consent")
    }
}

/// The in-chat OS-denied recovery card (`card.denied`, C0 section D): shown
/// non-blockingly when a source switch is on in Atum but iOS permission is
/// denied, giving one-tap access to iOS Settings.
struct AppleDeniedCard: View {
    let design: LiveDesign
    let source: AppleSource
    let openSettings: @MainActor () -> Void
    let dismiss: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(spacing: kit.space(.s3)) {
            Text(AppleSourcesText.denied(design, source))
                .font(.footnote)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: openSettings) {
                Text(AppleSourcesText.text(design, .actionOpenSettings))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
            .accessibilityIdentifier("chat.apple-denied.open-settings")
            Button(AppleSourcesText.text(design, .cardNotNow), action: dismiss)
                .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("chat.apple-denied.dismiss")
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
        .accessibilityIdentifier("chat.apple-denied")
    }
}
