import AtumChat
import AtumNativeAPI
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

/// The signed-out front door (REQ-AUTH-UNIFIED-WELCOME-01): the three ways
/// in sit right here, so there is no "Continue" step before MAS asks how.
/// Apple comes first and is never smaller than the others (App Store Review
/// Guideline 4.8, HIG Sign in with Apple). It is a custom button that starts
/// the MAS flow: MAS 1.24 cannot redeem a native `ASAuthorization` token, so
/// `SignInWithAppleButton` is not used. Each button sends its `SignInEntry`.
struct S6WelcomeScreen: View {
    let design: LiveDesign
    let presentation: WelcomePresentation
    /// The way in that is signing in now: its button keeps its frame and shows
    /// the wait, the other two stay in place, disabled. Nil while busy (a
    /// sign-in started elsewhere) puts the wait in the notice slot instead.
    var busyEntry: SignInEntry? = nil
    let onSignIn: (SignInEntry) -> Void
    let onOpenLegal: (URL) -> Void
    /// REL-B6: the "Share usage data" switch the privacy policy places on the
    /// sign-in screen (on for a fresh install, `TelemetryConsent`), the same
    /// install-wide value as Settings › Privacy › Reporting. Nil draws no
    /// switch (previews and fixtures that predate it).
    var usageDataEnabled: Bool? = nil
    var setUsageDataEnabled: @MainActor (Bool) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var markSide: CGFloat = 18
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    /// Below this height (iPhone SE, landscape) the mark, title and gaps
    /// shrink so the whole screen fits at the default text size without
    /// scrolling. Larger text still scrolls.
    static let compactHeight: CGFloat = 700

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < Self.compactHeight || verticalSizeClass == .compact
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: compact ? 16 : 24)
                    LiveEclipseMark()
                        .frame(width: compact ? 72 : 112, height: compact ? 72 : 112)
                        .accessibilityHidden(true)
                    Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeTitle"))
                        .font(.system(compact ? .title : .largeTitle, weight: .semibold))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, kit.space(compact ? .s4 : .s6))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("welcome.title")
                    Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"))
                        .font(.body)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 320)
                        .padding(.top, kit.space(.s3))
                    // Above the flexible space: a notice coming or going
                    // takes from the space, so the buttons never move.
                    notice
                    Spacer(minLength: compact ? 16 : 24)
                    VStack(spacing: kit.space(.s3)) {
                        ForEach(SignInEntry.allCases, id: \.self) { entry in
                            signInButton(entry)
                        }
                    }
                    .frame(maxWidth: 400)
                    Text(copy("src.matrix.mobile-device-copy.mobileDeviceCopy.signInCloudConsentText"))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, kit.space(compact ? .s3 : .s4))
                        .accessibilityIdentifier("welcome.cloud-consent")
                    Text(legalText)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .tint(atum.color(.ink, scheme: scheme))
                        .padding(.top, kit.space(compact ? .s3 : .s4))
                        .environment(\.openURL, OpenURLAction { url in
                            onOpenLegal(url)
                            return .handled
                        })
                    usageData(compact: compact)
                    Spacer(minLength: 16)
                }
                .padding(.horizontal, kit.space(.s6))
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .motion(.quick, value: presentation)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .interactiveDismissDisabled()
        .accessibilityIdentifier("welcome.screen")
    }

    /// One way in. Busy, the tapped button keeps its label laid out (hidden)
    /// under the wait, so its frame is exactly the idle frame at every text
    /// size; the other two stay where they are, dimmed and disabled.
    private func signInButton(_ entry: SignInEntry) -> some View {
        let busy = presentation == .busy
        let waiting = busy && busyEntry == entry
        let label = signInLabel(entry)
        return Button { onSignIn(entry) } label: {
            ZStack {
                HStack(spacing: kit.space(.s2)) {
                    // Capped so AX5 leaves the label room to wrap, not truncate.
                    signInMark(entry)
                        .frame(width: min(markSide, 32), height: min(markSide, 32))
                        .accessibilityHidden(true)
                    Text(label)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .opacity(waiting ? 0 : 1)
                if waiting {
                    AtomWait().frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(WelcomeSignInButtonStyle(
            look: look(entry), inset: kit.space(.s4), verticalInset: kit.space(.s2)))
        .disabled(!presentation.acceptsSignInTap)
        // Dimmed as one layer (text not blended through its fill), so the
        // label stays above 4.5:1 on the ground: the audit reads them.
        .compositingGroup()
        .opacity(busy && !waiting ? 0.65 : 1)
        // On the Button itself: replaces the spoken label in both states
        // while keeping the native button and not-enabled traits.
        .accessibilityLabel(waiting ? copy("src.matrix.mobile-copy.mobilePhoneCopy.signingIn") : label)
        .accessibilityIdentifier("live-sign-in-\(entry.rawValue)")
    }

    private func signInLabel(_ entry: SignInEntry) -> String {
        switch entry {
        case .apple: copy("src.matrix.mobile-copy.mobilePhoneCopy.signInWithApple")
        case .google: copy("src.matrix.mobile-device-copy.mobileDeviceCopy.signInActionsBrowserSignInLabel")
        case .email: copy("src.matrix.sign-in-copy.copies.continueWithEmail")
        }
    }

    @ViewBuilder private func signInMark(_ entry: SignInEntry) -> some View {
        switch entry {
        case .apple:
            // Apple's own logo artwork, which HIG requires on a Sign in with
            // Apple button. Phosphor has no Apple mark of Apple's drawing,
            // so this is the one place the app names an SF Symbol (STYLE §8).
            Image(systemName: "apple.logo")
                .resizable()
                .scaledToFit()
        case .google:
            // Google's four-colour "G", as its sign-in branding requires
            // (ProviderMarks-NOTICE.txt).
            Image("provider.google")
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        case .email:
            Image(atum.symbol(.mail))
                .resizable()
                .scaledToFit()
        }
    }

    /// Apple: black on light, white on dark (HIG). Google: white with a grey
    /// edge in both, its brand colours (Google sign-in branding guidelines,
    /// as the desktop's `GoogleMark` button). Email: Atum's own outline.
    private func look(_ entry: SignInEntry) -> WelcomeSignInButtonStyle.Look {
        switch entry {
        case .apple:
            scheme == .dark
                ? .init(fill: .white, ink: .black, edge: nil)
                : .init(fill: .black, ink: .white, edge: nil)
        case .google:
            .init(fill: .white, ink: Self.googleInk, edge: Self.googleEdge)
        case .email:
            .init(fill: atum.color(.ground, scheme: scheme), ink: atum.color(.ink, scheme: scheme),
                  edge: atum.color(.muted, scheme: scheme))
        }
    }

    /// Google's light-theme button text (#1F1F1F) and stroke (#747775).
    private static let googleInk = Color(red: 0x1F / 255, green: 0x1F / 255, blue: 0x1F / 255)
    private static let googleEdge = Color(red: 0x74 / 255, green: 0x77 / 255, blue: 0x75 / 255)

    /// One quiet row under the legal line, like the desktop's documented
    /// sign-in footer switch (`MatrixUsageSharing`): the label, its help, and
    /// the switch. Turning it off stops usage reporting at once.
    @ViewBuilder private func usageData(compact: Bool) -> some View {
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
            .padding(.top, kit.space(compact ? .s3 : .s4))
            .accessibilityIdentifier("welcome.usage-data")
        }
    }

    @ViewBuilder private var notice: some View {
        switch presentation {
        case .idle:
            EmptyView()
        case .busy:
            if busyEntry == nil {
                // No button started this sign-in, so none owns the wait.
                AtomWait()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .padding(.top, kit.space(.s4))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(copy("src.matrix.mobile-copy.mobilePhoneCopy.signingIn"))
                    .motionTransition(.opacity)
            } else {
                // The tapped button owns the busy words. Repeating them here
                // creates a second VoiceOver element for one state.
                EmptyView()
            }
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
            .motionTransition(.opacity)
        }
    }

    private func noticeText(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, kit.space(.s4))
            .motionTransition(.opacity)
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

/// A Welcome way-in button: a capsule at least 50 pt tall that grows with
/// Dynamic Type (never a fixed height or a scaled-down label).
private struct WelcomeSignInButtonStyle: ButtonStyle {
    struct Look {
        let fill: Color
        let ink: Color
        /// A 1 pt edge, or none.
        let edge: Color?
    }

    let look: Look
    let inset: CGFloat
    /// Keeps a two-line AX3–AX5 label off the capsule edge.
    let verticalInset: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(look.ink)
            .padding(.horizontal, inset)
            .padding(.vertical, verticalInset)
            // After the inset, so a one-line label stays 50 pt and only a
            // two-line AX3–AX5 label grows past it.
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Capsule().fill(look.fill))
            .overlay {
                if let edge = look.edge {
                    Capsule().strokeBorder(edge, lineWidth: 1)
                }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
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
