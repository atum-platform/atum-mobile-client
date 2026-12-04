import AtumChat
import Foundation
import SwiftUI

struct S6BootWait: View {
    let design: LiveDesign
    var revealAfter: Date?
    @State private var showsMark = false
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ZStack {
            atum.color(.ground, scheme: scheme).ignoresSafeArea()
            if showsMark {
                VStack(spacing: kit.space(.s6)) {
                    LiveEclipseMark().frame(width: 76, height: 76)
                    AtomWait()
                        .frame(width: 28, height: 28)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(copy("src.matrix.mobile-copy.mobilePhoneCopy.opening"))
                .transition(.opacity)
            }
        }
        .task {
            let deadline = revealAfter?.addingTimeInterval(1)
                ?? Date().addingTimeInterval(1)
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            withMotion(.quick) { showsMark = true }
        }
        .accessibilityIdentifier("boot.wait")
    }

    private func copy(_ key: String) -> String { design.text(key) }

    init(design: LiveDesign, revealAfter: Date? = nil) {
        self.design = design
        self.revealAfter = revealAfter
    }
}

struct S6WelcomeScreen: View {
    let design: LiveDesign
    let presentation: WelcomePresentation
    let onContinue: () -> Void
    let onOpenLegal: (URL) -> Void
    /// REL-B6: the "Share usage data" switch the privacy policy places on the
    /// sign-in screen (on for a fresh install, `TelemetryConsent`), the same
    /// install-wide value as Settings › Privacy › Reporting. Nil draws no
    /// switch (previews and fixtures that predate it).
    var usageDataEnabled: Bool? = nil
    var setUsageDataEnabled: @MainActor (Bool) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 24)
                    LiveEclipseMark()
                        .frame(width: 112, height: 112)
                        .accessibilityHidden(true)
                    Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeTitle"))
                        .font(.system(.largeTitle, weight: .semibold))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, kit.space(.s6))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("welcome.title")
                    Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"))
                        .font(.body)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 320)
                        .padding(.top, kit.space(.s3))
                    notice
                    Spacer(minLength: 24)
                    Button(action: onContinue) {
                        Group {
                            if presentation == .busy {
                                AtomWait().frame(width: 20, height: 20)
                            } else {
                                Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeActionsSignInLabel"))
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                    .disabled(!presentation.acceptsSignInTap)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(presentation == .busy
                        ? copy("src.matrix.mobile-copy.mobilePhoneCopy.signingIn")
                        : copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeActionsSignInLabel"))
                    .accessibilityIdentifier("live-sign-in")
                    Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.signInCloudConsentText"))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, kit.space(.s4))
                        .accessibilityIdentifier("welcome.cloud-consent")
                    Text(legalText)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .tint(atum.color(.ink, scheme: scheme))
                        .padding(.top, kit.space(.s4))
                        .environment(\.openURL, OpenURLAction { url in
                            onOpenLegal(url)
                            return .handled
                        })
                    usageData
                    Spacer(minLength: 16)
                }
                .padding(.horizontal, kit.space(.s6))
                .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .interactiveDismissDisabled()
        .accessibilityIdentifier("welcome.screen")
    }

    /// One quiet row under the legal line, like the desktop's documented
    /// sign-in footer switch (`MatrixUsageSharing`): the label, its help, and
    /// the switch. Turning it off stops usage reporting at once.
    @ViewBuilder private var usageData: some View {
        if let usageDataEnabled {
            Toggle(isOn: Binding(get: { usageDataEnabled }, set: { setUsageDataEnabled($0) })) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(AccountSettingsCopy.text(.shareUsageData, design: design))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(AIConsentText.text(design, .usageDataHelp))
                        .font(.caption)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(atum.color(.ink, scheme: scheme))
            .frame(maxWidth: 360)
            .padding(.top, kit.space(.s4))
            .accessibilityIdentifier("welcome.usage-data")
        }
    }

    @ViewBuilder private var notice: some View {
        switch presentation {
        case .idle:
            EmptyView()
        case .busy:
            // The disabled primary control owns the busy words. Repeating
            // them here creates a second VoiceOver element for one state.
            EmptyView()
        case .cancelled:
            noticeText(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.signInStatesCancelledText"))
        case .registrationClosed:
            noticeText(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.signInStatesRegistrationClosedText"))
        case .failed:
            noticeText(copy("src.matrix.chat-copy.copies.errorGeneric"))
        case .expired:
            VStack(spacing: kit.space(.s2)) {
                Text(copy("desktop.atum.auth.expiredTitle"))
                    .font(.headline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Text(copy("desktop.atum.auth.expiredBody"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, kit.space(.s4))
        }
    }

    private func noticeText(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, kit.space(.s4))
    }

    private var legalText: AttributedString {
        var result = AttributedString(copy("src.matrix.sign-in-copy.copies.legal"))
        replace("{terms}", with: copy("src.matrix.sign-in-copy.copies.terms"),
                url: URL(string: "https://atumplatform.com/terms")!, in: &result)
        replace("{privacy}", with: copy("src.matrix.sign-in-copy.copies.privacy"),
                url: URL(string: "https://atumplatform.com/privacy")!, in: &result)
        result.foregroundColor = atum.color(.soft, scheme: scheme)
        for run in result.runs where run.link != nil {
            result[run.range].foregroundColor = atum.color(.ink, scheme: scheme)
            result[run.range].underlineStyle = nil
        }
        return result
    }

    private func replace(_ placeholder: String, with text: String, url: URL,
                         in value: inout AttributedString) {
        guard let range = value.range(of: placeholder) else { return }
        var replacement = AttributedString(text)
        replacement.link = url
        value.replaceSubrange(range, with: replacement)
    }

    private func copy(_ key: String) -> String { design.text(key) }
}

struct S6StatusScreen: View {
    enum Kind: Equatable {
        case cannotConnect
        case domain(LiveSignInNotice)
        case expired
    }

    let design: LiveDesign
    let kind: Kind
    let busy: Bool
    let retry: () -> Void
    let signOut: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            LiveEclipseMark().frame(width: 76, height: 76)
                .accessibilityHidden(true)
            Text(message)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, kit.space(.s5))
            Button(action: retry) {
                Group {
                    if busy { AtomWait().frame(width: 20, height: 20) }
                    else { Text(primaryLabel) }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
            .disabled(busy)
            .padding(.top, kit.space(.s8))
            if let signOut {
                Button(copy("desktop.dm.signOut"), action: signOut)
                    .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                    .padding(.top, kit.space(.s2))
            }
            Spacer().frame(maxHeight: .infinity).layoutPriority(1.3)
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, kit.space(.s6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .accessibilityIdentifier("status.screen")
    }

    private var message: String {
        if busy {
            return copy("src.matrix.mobile-copy.mobilePhoneCopy.signingIn")
        }
        return switch kind {
        case .cannotConnect:
            copy("src.matrix.sign-in-copy.copies.notConnected")
        case .expired:
            copy("desktop.atum.auth.expiredBody")
        case let .domain(notice):
            switch notice {
            case .subjectMismatch:
                copy("src.matrix.mobile-device-copy.mobileDeviceCopy.browserSignInStatesSubjectMismatchText")
            case .cancelled:
                copy("src.matrix.mobile-device-copy.mobileDeviceCopy.signInStatesCancelledText")
            case .failed:
                copy("src.matrix.chat-copy.copies.errorGeneric")
            case .phoneApprovalCleanupRequired:
                // PENDING-COPY:src.matrix.mobile-copy.mobilePhoneCopy.phoneApprovalSignOutBlocked
                SignOutPendingCopy.phoneApprovalSignOutBlocked(design)
            case .domainUnavailable, .refused, .rateLimited, .network, .schema, .storage:
                copy("src.matrix.mobile-device-copy.mobileDeviceCopy.browserSignInStatesDomainUnavailableText")
            }
        }
    }

    private var primaryLabel: String {
        switch kind {
        case .cannotConnect: copy("src.matrix.chat-copy.copies.retry")
        case .domain, .expired: copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeActionsSignInLabel")
        }
    }

    private func copy(_ key: String) -> String { design.text(key) }
}

/// Five-locale fallback for sign-out cleanup copy until the design export pins it.
private enum SignOutPendingCopy {
    private static let exportKey = "src.matrix.mobile-copy.mobilePhoneCopy.phoneApprovalSignOutBlocked"

    private static let tables: [String: String] = [
        "en": "Unlock this iPhone and try signing out again, or sign in to finish turning off phone approvals.",
        "vi": "Hãy mở khóa iPhone này rồi thử đăng xuất lại, hoặc đăng nhập để hoàn tất việc tắt phê duyệt trên điện thoại.",
        "ja": "この iPhone のロックを解除してもう一度ログアウトを試すか、ログインしてスマートフォン承認のオフを完了してください。",
        "zh": "请解锁此 iPhone 后重试退出登录，或重新登录以完成关闭手机审批。",
        "zh-Hant": "請解鎖此 iPhone 後重試登出，或重新登入以完成關閉手機核准。",
    ]

    @MainActor
    static func phoneApprovalSignOutBlocked(_ design: LiveDesign) -> String {
        if design.copy.contains(exportKey) { return design.text(exportKey) }
        return tables[PhoneApprovalPendingCopy.normalized(design.locale)] ?? tables["en"]!
    }
}

/// REL-B4/B2 finalize: the consent and usage-data words
/// (`AIConsentPendingCopy`, five locales) until the export pins their keys;
/// then the pinned value wins.
@MainActor
enum AIConsentText {
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.title
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.body
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.declineNote
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.chatBody
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.settingsTitle
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.settingsHelp
    // PENDING-COPY:shared.matrix-phone-ai-consent-copy.copy.usageDataHelp
    static func text(_ design: LiveDesign, _ key: AIConsentPendingCopy.Key) -> String {
        if design.copy.contains(key.exportKey) { return design.text(key.exportKey) }
        return AIConsentPendingCopy.text(key, locale: design.locale)
    }
}

extension EnvironmentValues {
    /// REL-B2 / OPT-3: whether third-party AI providers are allowed for this
    /// signed-in account, installed by `AppRoot`. Defaults to `true` so
    /// standalone scripted UI tests and previews stay open when no root
    /// installs a gate.
    @Entry var atumAIProviderConsentAllowed: Bool = true
    /// Grants third-party AI provider consent from any gated assistant surface
    /// (`AIProviderConsentCard`), installed by `AppRoot`.
    @Entry var atumAllowAIProviderConsent: (@MainActor () -> Void)? = nil
}

/// REL-B2 (App Store guideline 5.1.2(i)), finalized: "Allow third-party AI
/// for assistants?", who processes what (the model's provider, through
/// OpenRouter), where it applies (assistant, group and team chats), Allow
/// and, in the sheet, Not now with the promise that chats with people keep
/// working. Allow and Not now are the export's (`mobilePhoneCopy.allow`,
/// `notNow`); the rest is `AIConsentText`. The desktop asks nothing
/// comparable; the export's `ai-consent` screen is this card.
struct AIProviderConsentCard: View {
    enum Placement: Equatable { case sheet, chat }

    let design: LiveDesign
    let placement: Placement
    let allow: (@MainActor () -> Void)?
    var notNow: (@MainActor () -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(spacing: kit.space(.s3)) {
            Text(AIConsentText.text(design, .title))
                .font(placement == .sheet ? .title3.weight(.semibold) : .headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(AIConsentText.text(design, placement == .sheet ? .body : .chatBody))
                .font(placement == .sheet ? .body : .footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ai-consent.body")
            if placement == .sheet {
                Text(AIConsentText.text(design, .declineNote))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ai-consent.decline-note")
            }
            if let allow {
                Button(action: allow) {
                    Text(copy("src.matrix.mobile-copy.mobilePhoneCopy.allow"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("ai-consent.allow")
            }
            if let notNow {
                Button(copy("src.matrix.mobile-copy.mobilePhoneCopy.notNow"), action: notNow)
                    .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                    .accessibilityIdentifier("ai-consent.not-now")
            }
        }
        .padding(placement == .chat ? kit.space(.s4) : kit.space(.s6))
        .frame(maxWidth: .infinity)
        .background {
            if placement == .chat {
                RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                    .fill(atum.color(.cell, scheme: scheme))
            }
        }
        .padding(.horizontal, placement == .chat ? kit.space(.s3) : 0)
        .padding(.vertical, placement == .chat ? kit.space(.s2) : 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(placement == .chat ? "chat.ai-consent" : "ai-consent.card")
    }

    private func copy(_ key: String) -> String { design.text(key) }
}

/// REL-B2: the one question after sign-in succeeds (`AppRoot`), never on the
/// sign-in path itself. Both answers close it and are local writes that
/// cannot fail; the signed-in app behind it is the normal shell, so chat
/// with people, Settings and Sign out stay reachable whatever the answer.
struct AIProviderConsentSheet: View {
    let design: LiveDesign
    let answer: @MainActor (AIProviderConsentChoice) -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                LiveEclipseMark()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                    .padding(.top, kit.space(.s6))
                AIProviderConsentCard(design: design, placement: .sheet,
                                      allow: { answer(.allowed) },
                                      notNow: { answer(.declined) })
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .interactiveDismissDisabled()
        .accessibilityIdentifier("ai-consent.sheet")
    }
}
