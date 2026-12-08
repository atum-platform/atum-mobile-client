import AtumDesign
import AtumNativeAPI
import MessageUI
import SwiftUI

/// Settings › Account › Delete account…, as the desktop asks today
/// (`src/matrix/legal-settings.tsx` `MatrixDeleteAccount`): one question, then
/// a draft to Atum's privacy mailbox with the subject, the body and the
/// person's Atum ID filled in. Mail's own composer when a Mail account is set
/// up, else the `mailto:` link for whichever mail app the person uses; if
/// neither opens, the sheet says where to write instead. Deletion itself is
/// done by hand within 30 days. The native flow (`AccountDeletion.swift`)
/// replaces this once `atum.account-deletion/1` is deployed (plan AC-2b).
struct DeleteAccountRequestSheet: View {
    let design: LiveDesign
    /// The Matrix user ID, carried in the email as the Atum ID (never shown here).
    let accountID: String
    let onDone: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @State private var composing = false
    @State private var failed = false
    @State private var detent: PresentationDetent = .medium

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let buttonLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: kit.space(.s3)))
            : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.body)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if failed {
                    AtumNotice(glyph: .mail, title: copy("src.matrix.legal-copy.copy.deleteAccountFailed"),
                               tone: .warning) { EmptyView() }
                        .accessibilityIdentifier("account.delete-account.failed")
                }
                buttonLayout {
                    Button(copy("src.matrix.chat-copy.copies.cancel"), action: onDone)
                        .buttonStyle(.atumSecondary)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("account.delete-account.cancel")
                    Button(confirmLabel, role: .destructive, action: request)
                        .buttonStyle(.atumDestructive)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("account.delete-account.confirm")
                }
                .padding(.top, kit.space(.s2))
            }
            .padding(kit.space(.s5))
            .padding(.top, kit.space(.s2))
        }
        .scrollBounceBehavior(.basedOnSize)
        .atumDesign(design)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onAppear { if dynamicTypeSize.isAccessibilitySize { detent = .large } }
        .onChange(of: dynamicTypeSize) { _, size in
            if size.isAccessibilitySize { detent = .large }
        }
        .atumSheet(isPresented: $composing) {
            DeleteAccountMailComposer(draft: draft) { result in
                composing = false
                switch result {
                case .sent, .saved: onDone()
                case .failed: failed = true
                case .cancelled: break
                @unknown default: break
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: failed) { _, failed in
            if failed {
                AccessibilityNotification.Announcement(copy("src.matrix.legal-copy.copy.deleteAccountFailed")).post()
            }
        }
        .accessibilityIdentifier("account.delete-account.sheet")
    }

    /// The email, in the person's language, as the desktop words it.
    private var draft: AccountDeletionEmailRequest {
        AccountDeletionEmailRequest(subject: copy("src.matrix.legal-copy.copy.deleteAccountSubject"),
                                    body: copy("src.matrix.legal-copy.copy.deleteAccountBody"),
                                    idLabel: copy("src.matrix.copy.copies.userId"),
                                    accountID: accountID)
    }

    private func request() {
        failed = false
        if MFMailComposeViewController.canSendMail() {
            composing = true
            return
        }
        guard let url = draft.mailtoURL else { failed = true; return }
        openURL(url) { accepted in
            if accepted { onDone() } else { failed = true }
        }
    }

    // The desktop dialog's own keys are not in the pinned export yet. Each
    // reads its key once the export carries it, and until then the closest
    // exported wording.

    // PENDING-COPY:src.matrix.legal-copy.copy.deleteAccountDialogTitle
    private var title: String {
        pending("src.matrix.legal-copy.copy.deleteAccountDialogTitle",
                else: "src.matrix.mobile-copy.mobilePhoneCopy.deletionTitle")
    }

    // PENDING-COPY:src.matrix.legal-copy.copy.deleteAccountDialogBody
    private var message: String {
        pending("src.matrix.legal-copy.copy.deleteAccountDialogBody",
                else: "src.matrix.legal-copy.copy.deleteAccountTip")
    }

    // PENDING-COPY:src.matrix.legal-copy.copy.deleteAccountConfirm
    private var confirmLabel: String {
        pending("src.matrix.legal-copy.copy.deleteAccountConfirm",
                else: "src.matrix.legal-copy.copy.deleteAccountAction")
    }

    private func pending(_ key: String, else fallback: String) -> String {
        copy(design.copy.contains(key) ? key : fallback)
    }

    private func copy(_ key: String) -> String { design.text(key) }
}

/// Mail's composer with the deletion request filled in. The person can still
/// edit it or not send it; nothing is sent on their behalf.
private struct DeleteAccountMailComposer: UIViewControllerRepresentable {
    let draft: AccountDeletionEmailRequest
    let onFinish: (MFMailComposeResult) -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.mailComposeDelegate = context.coordinator
        composer.setToRecipients([draft.recipient])
        composer.setSubject(draft.subject)
        composer.setMessageBody(draft.body, isHTML: false)
        return composer
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (MFMailComposeResult) -> Void
        init(onFinish: @escaping (MFMailComposeResult) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: (any Error)?) {
            onFinish(result)
        }
    }
}

// MARK: - REL-DEL native deletion

/// REL-DEL (App Store 5.1.1(v)): Settings › Account › Delete account…, in the
/// app, against `atum.account-deletion/1`. The design export's three screens
/// (`deletion`, `deletion-reauth`, `deletion-progress`) in one sheet:
/// what is deleted and kept → confirm and sign in again → accepted, then the
/// app signs out and the welcome screen keeps the progress.
///
/// The server advertises deletion by answering its status read. While the
/// switch is off (503 `deletion_unavailable`) or the route is missing, the
/// sheet becomes the email request it replaces, so deletion can always be
/// started in the app. Nothing here touches sign-in or chat.
struct AccountDeletionActions {
    /// The live service for this signed-in account; nil falls back to email.
    var makeService: @MainActor () -> AccountDeletionService?
    /// After acceptance: local sign-out (the server already ended every session).
    var signOut: @MainActor () async -> AccountSignOutResult
    /// Opens a URL (blocker action, refund request).
    var open: @MainActor (URL) -> Void
    /// Fix round r19: where a sent request waits for a definite answer, so
    /// closing the sheet or relaunching keeps the replay (Keychain on the
    /// phone; nil keeps it in the sheet only, as scripted hosts do).
    var custody: AccountDeletionPendingCustody? = AccountDeletionPendingKeychain()
    /// Synchronous fence run the instant the server accepts account deletion,
    /// before any async teardown or sign-out begins.
    var onAccepted: @MainActor () -> Void = {}
}

/// The live service: the native domain client's deletion routes, deletion's
/// fresh sign-in, and Keychain custody of the receipt.
@MainActor
final class LiveAccountDeletionService: AccountDeletionService {
    private let domain: NativeDomainClient
    private let reauth: @MainActor (String) async throws -> AccountDeletionReauthProof
    private let receipts = AccountDeletionReceiptKeychain()

    init(domain: NativeDomainClient, reauth: @escaping @MainActor (String) async throws -> AccountDeletionReauthProof) {
        self.domain = domain
        self.reauth = reauth
    }

    func status() async throws -> AccountDeletionHTTPReply { try await domain.accountDeletionStatus() }
    func reauthenticate(nonce: String) async throws -> AccountDeletionReauthProof { try await reauth(nonce) }
    func openSubmission() async throws -> AccountDeletionSubmission { try await domain.accountDeletionSubmission() }
    func keep(_ receipt: AccountDeletionReceipt) throws { try receipts.save(receipt) }
}

@MainActor @Observable
final class AccountDeletionModel {
    private(set) var step: AccountDeletionStep = .loading
    private(set) var canReplay = false
    private(set) var signOutFailed = false
    private(set) var signingOut = false
    let flow: AccountDeletionFlow?

    init(service: AccountDeletionService?, custody: AccountDeletionPendingCustody? = nil, accountID: String? = nil,
         onAccepted: @escaping @MainActor () -> Void = {}) {
        flow = service.map { AccountDeletionFlow(service: $0, custody: custody, accountID: accountID) }
        if flow == nil { step = .unavailable }
        flow?.onChange = { [weak self] step in
            guard let self else { return }
            if case .accepted = step { onAccepted() }
            self.step = step
            self.canReplay = self.flow?.canReplay == true
        }
    }

    func load() async { await flow?.load() }
    func proceed() { flow?.proceed() }
    func confirm() async { await flow?.confirm() }
    func retry() async { await flow?.retry() }
    /// Falls back to the email request (load failure, person's choice).
    func useEmail() { step = .unavailable }

    func signOut(_ actions: AccountDeletionActions) async {
        guard !signingOut else { return }
        signingOut = true
        signOutFailed = false
        let result = await actions.signOut()
        signingOut = false
        if case .signedOut = result { return }
        signOutFailed = true
    }
}

/// Export first, then the owner-approved REL-DEL wording, which overrides
/// three legal-review keys (`AccountDeletionPendingCopy`).
@MainActor
enum AccountDeletionCopy {
    static func text(_ key: String, design: LiveDesign, argument: String? = nil) -> String {
        if let approved = AccountDeletionPendingCopy.override(exportKey: key, locale: design.locale) { return approved }
        return design.text(key, arguments: argument.map { [.text($0)] } ?? [])
    }
    static func phone(_ name: String, design: LiveDesign, argument: String? = nil) -> String {
        text("src.matrix.mobile-copy.mobilePhoneCopy." + name, design: design, argument: argument)
    }
    static func device(_ name: String, design: LiveDesign) -> String {
        text("src.matrix.mobile-device-copy.mobileDeviceCopy." + name, design: design)
    }
    static func date(_ milliseconds: Int64, design: LiveDesign) -> String {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
            .formatted(Date.FormatStyle(date: .long, time: .omitted).locale(Locale(identifier: design.locale)))
    }
    static func blocker(_ blocker: AccountDeletionBlocker, design: LiveDesign) -> String? {
        switch blocker {
        case .companyOwnerWithMembers: device("deletionStatesBlockedOwnerText", design: design)
        case .sellerPayoutPending: device("deletionStatesBlockedPayoutText", design: design)
        case .purchaseReconciliationPending: device("deletionStatesReconciliationText", design: design)
        case .other: nil
        }
    }
    static let refundRequest = URL(string: "mailto:support@atumplatform.com")!
}

struct AccountDeletionSheet: View {
    let design: LiveDesign
    /// The Matrix user ID, for the email fallback only (never shown).
    let accountID: String
    let actions: AccountDeletionActions
    let onDone: () -> Void

    @State private var model: AccountDeletionModel
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, accountID: String, actions: AccountDeletionActions, onDone: @escaping () -> Void) {
        self.design = design; self.accountID = accountID; self.actions = actions; self.onDone = onDone
        _model = State(initialValue: AccountDeletionModel(service: actions.makeService(), custody: actions.custody,
                                                          accountID: accountID, onAccepted: actions.onAccepted))
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        Group {
            if case .unavailable = model.step {
                DeleteAccountRequestSheet(design: design, accountID: accountID, onDone: onDone)
            } else {
                page
                    .atumDesign(design)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled(isWorking)
            }
        }
        .task { await model.load() }
        .onChange(of: model.step) { _, step in
            if case .accepted = step {
                actions.onAccepted()
                Task { await model.signOut(actions) }
            }
            if let notice = announcement(step) { AccessibilityNotification.Announcement(notice).post() }
        }
    }

    private var isWorking: Bool {
        switch model.step {
        case .reauthenticating, .submitting, .accepted: true
        default: false
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                content
            }
            .padding(kit.space(.s5))
            .padding(.top, kit.space(.s2))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .accessibilityIdentifier("account.deletion.sheet")
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .loading, .unavailable:
            waiting(AccountDeletionCopy.device("welcomeStatesLoadingText", design: design), id: "loading")
        case .loadFailed:
            title(phone("deletionTitle"))
            notice(phone("deletionStatusFailed"), tone: .warning, id: "load-failed")
            primary(phone("retry"), id: "retry") { Task { await model.load() } }
            secondary(text("src.matrix.legal-copy.copy.deleteAccountHelp"), id: "email") { model.useEmail() }
            cancel
        case let .disclosure(overview):
            disclosure(overview)
        case let .blocked(overview):
            blocked(overview.blockers, action: overview.blockerActionURL)
        case .alreadyRequested, .refused(.alreadyRequested):
            title(AccountDeletionCopy.device("deletionProgressTitle", design: design))
            notice(phone("deletionAlreadyRequested"), tone: .neutral, id: "already-requested")
            paragraph(phone("deletionContact"))
            close
        case .confirm:
            confirm(state: nil)
        case .reauthCancelled:
            confirm(state: AccountDeletionCopy.device("deletionReauthStatesCancelledText", design: design))
        case .refused(.reauthRequired):
            confirm(state: AccountDeletionCopy.device("deletionReauthStatesNonceExpiredText", design: design))
        case .refused(.wrongAccount):
            confirm(state: phone("deletionReauthWrongAccount"))
        case .refused(.failed):
            // Not requested: custody couldn't be kept, or a held request
            // aged out before its replay. The privacy contact covers both.
            confirm(state: phone("deletionFailed"), contact: true)
        case let .refused(.blocked(blockers)):
            blocked(blockers, action: nil)
        case .reauthenticating, .submitting:
            waiting(phone("deletionSubmitting"), id: "submitting")
        case .unconfirmed, .refused(.rateLimited):
            title(phone("deletionTitle"))
            notice(model.step == .unconfirmed ? phone("deletionUnconfirmed") : phone("deletionRateLimited"),
                   tone: .warning, id: model.step == .unconfirmed ? "unconfirmed" : "rate-limited")
            if model.canReplay {
                primary(phone("retry"), id: "replay") { Task { await model.retry() } }
            }
            close
        case let .accepted(receipt):
            accepted(receipt)
        }
    }

    // MARK: Screens

    @ViewBuilder private func disclosure(_ overview: AccountDeletionOverview) -> some View {
        title(phone("deletionTitle"))
        paragraph(phone("deletionHelp"))
        row(label: "deletionRows0Label", detail: "deletionRows0Detail", id: "deleted")
        row(label: "deletionRows1Label", detail: "deletionRows1Detail", id: "retained")
        row(label: "deletionRows2Label", detail: "deletionRows2Detail", id: "protons")
        if let protons = overview.availableProtons, protons > 0 {
            paragraph(phone("deletionBalance", argument: protons.formatted(.number.locale(Locale(identifier: design.locale)))))
                .accessibilityIdentifier("account.deletion.balance")
        }
        if overview.refundEligible {
            paragraph(phone("deletionRefundEligible"))
            secondary(phone("deletionRefundAction"), id: "refund") { actions.open(AccountDeletionCopy.refundRequest) }
        }
        paragraph(phone("deletionTimeline"))
        danger(AccountDeletionCopy.device("deletionActionsDeletionReauthLabel", design: design), id: "continue") {
            model.proceed()
        }
        cancel
    }

    @ViewBuilder private func blocked(_ blockers: [AccountDeletionBlocker], action: URL?) -> some View {
        title(phone("deletionBlockedTitle"))
        ForEach(Array(blockers.enumerated()), id: \.offset) { _, blocker in
            if let line = AccountDeletionCopy.blocker(blocker, design: design) {
                notice(line, tone: .warning, id: "blocked." + blocker.rawValue)
            }
        }
        if let action {
            // The blocker's own page (e.g. company ownership) on the web.
            secondary(text("src.matrix.mobile-copy.mobileScreensCopy.connections.sheet.continue"),
                      id: "blocked.action") { actions.open(action) }
        }
        close
    }

    @ViewBuilder private func confirm(state: String?, contact: Bool = false) -> some View {
        title(AccountDeletionCopy.device("deletionReauthTitle", design: design))
        paragraph(AccountDeletionCopy.device("deletionReauthBody", design: design))
        notice(phone("deletionConfirmBody"), tone: .danger, id: "confirm-body")
        if let state { notice(state, tone: .warning, id: "confirm-state") }
        if contact { paragraph(phone("deletionContact")) }
        danger(AccountDeletionCopy.device("deletionReauthActionsDeletionProgressLabel", design: design), id: "confirm") {
            Task { await model.confirm() }
        }
        cancel
    }

    @ViewBuilder private func accepted(_ receipt: AccountDeletionReceipt) -> some View {
        title(AccountDeletionCopy.device("deletionProgressTitle", design: design))
        notice(AccountDeletionCopy.device("deletionProgressStatesAcceptedText", design: design),
               tone: .neutral, id: "accepted")
        paragraph(phone("deletionCompletesBy", argument: AccountDeletionCopy.date(receipt.completesBy, design: design)))
        paragraph(phone("deletionTimeline"))
        if model.signOutFailed {
            primary(text("src.matrix.copy.copies.signOut"), id: "sign-out") { Task { await model.signOut(actions) } }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    // MARK: Pieces

    private func phone(_ name: String, argument: String? = nil) -> String {
        AccountDeletionCopy.phone(name, design: design, argument: argument)
    }
    private func text(_ key: String) -> String { AccountDeletionCopy.text(key, design: design) }

    private func title(_ value: String) -> some View {
        Text(value)
            .font(.title3.weight(.semibold))
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .accessibilityAddTraits(.isHeader)
    }

    private func paragraph(_ value: String) -> some View {
        Text(value)
            .font(.body)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(label: String, detail: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(AccountDeletionCopy.device(label, design: design))
                .font(.headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Text(AccountDeletionCopy.device(detail, design: design))
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account.deletion.row." + id)
    }

    private func notice(_ value: String, tone: AtumNoticeTone, id: String) -> some View {
        AtumNotice(glyph: tone == .neutral ? .checkCircle : .alertCircle, title: value, tone: tone) { EmptyView() }
            .accessibilityIdentifier("account.deletion." + id)
    }

    private func waiting(_ value: String, id: String) -> some View {
        HStack(spacing: kit.space(.s3)) {
            ProgressView()
            Text(value).font(.body).foregroundStyle(atum.color(.soft, scheme: scheme))
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("account.deletion." + id)
    }

    private func primary(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.atumPrimary)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("account.deletion." + id)
    }

    private func secondary(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.atumSecondary)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("account.deletion." + id)
    }

    private func danger(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(label, role: .destructive, action: action)
            .buttonStyle(.atumDestructive)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("account.deletion." + id)
    }

    private var cancel: some View {
        secondary(text("src.matrix.chat-copy.copies.cancel"), id: "cancel", action: onDone)
    }

    private var close: some View {
        secondary(text("src.matrix.attention-copy.copies.close"), id: "close", action: onDone)
    }

    private func announcement(_ step: AccountDeletionStep) -> String? {
        switch step {
        case .accepted: AccountDeletionCopy.device("deletionProgressStatesAcceptedText", design: design)
        case .unconfirmed: phone("deletionUnconfirmed")
        case .refused(.failed): phone("deletionFailed")
        case .refused(.wrongAccount): phone("deletionReauthWrongAccount")
        case .loadFailed: phone("deletionStatusFailed")
        default: nil
        }
    }
}

/// The signed-out receipt's screen (`deletion-progress`): reads progress with
/// the status token alone, until the deletion completes.
struct AccountDeletionProgressSheet: View {
    let design: LiveDesign
    let receipt: AccountDeletionReceipt
    /// Completed or unknown: the receipt has served its purpose.
    let onFinished: () -> Void
    let onClose: () -> Void

    @State private var read: AccountDeletionProgressRead?
    @State private var checking = false
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                Text(AccountDeletionCopy.device("deletionProgressTitle", design: design))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityAddTraits(.isHeader)
                state
                Button(AccountDeletionCopy.text("src.matrix.attention-copy.copies.close", design: design)) {
                    if finished { onFinished() }
                    onClose()
                }
                .buttonStyle(.atumSecondary)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("account.deletion.progress.close")
            }
            .padding(kit.space(.s5))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .atumDesign(design)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await check() }
        .accessibilityIdentifier("account.deletion.progress")
    }

    private var finished: Bool {
        switch read {
        case .tokenLost: true
        case let .progress(snapshot): snapshot.state == .completed
        default: false
        }
    }

    @ViewBuilder private var state: some View {
        switch read {
        case let .progress(snapshot) where snapshot.state == .completed:
            line(AccountDeletionCopy.device("deletionProgressStatesCompleteText", design: design), id: "complete")
            line(AccountDeletionCopy.phone("deletionCompleteBody", design: design), id: "complete-body")
        case .tokenLost:
            line(AccountDeletionCopy.device("deletionProgressStatesTokenLostText", design: design), id: "token-lost")
            line(AccountDeletionCopy.phone("deletionContact", design: design), id: "contact")
        case let .progress(snapshot):
            line(AccountDeletionCopy.device("deletionProgressBody", design: design), id: "body")
            line(AccountDeletionCopy.phone("deletionCompletesBy", design: design,
                                           argument: AccountDeletionCopy.date(snapshot.completesBy ?? receipt.completesBy,
                                                                              design: design)), id: "completes-by")
            line(AccountDeletionCopy.phone("deletionTimeline", design: design), id: "timeline")
            checkButton
        case .unavailable:
            line(AccountDeletionCopy.device("deletionProgressBody", design: design), id: "body")
            line(AccountDeletionCopy.phone("deletionProgressCheckFailed", design: design), id: "check-failed")
            checkButton
        case nil:
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private var checkButton: some View {
        Button(AccountDeletionCopy.phone("deletionCheckProgress", design: design)) { Task { await check() } }
            .buttonStyle(.atumPrimary)
            .frame(maxWidth: .infinity)
            .disabled(checking)
            .accessibilityIdentifier("account.deletion.progress.check")
    }

    private func line(_ value: String, id: String) -> some View {
        Text(value)
            .font(.body)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("account.deletion.progress." + id)
    }

    private func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        read = await AccountDeletionProgressClient.read(receipt)
    }
}

/// The welcome screen's entry to the receipt: shown once after sign-out,
/// then a quiet button until the deletion is complete or the person clears it.
/// Fix round r19: with no receipt but a sent request in custody (its answer
/// was lost; the fenced account was then signed out), the same entry offers
/// the replay, which turns into the receipt's progress once it is accepted.
/// Nothing here gates sign-in: Continue stays on the welcome screen below.
struct AccountDeletionReceiptEntry: ViewModifier {
    let design: LiveDesign
    var custody: AccountDeletionPendingCustody = AccountDeletionPendingKeychain()
    @State private var receipt: AccountDeletionReceipt?
    @State private var pending: AccountDeletionPendingRequest?
    @State private var showing = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if receipt != nil || pending != nil {
                    Button(AccountDeletionCopy.device("deletionProgressTitle", design: design)) { showing = true }
                        .buttonStyle(.atumSecondary)
                        .padding(.top, design.kit.space(.s4))
                        .accessibilityIdentifier("welcome.account-deletion")
                }
            }
            .atumSheet(isPresented: $showing) {
                if let receipt {
                    AccountDeletionProgressSheet(design: design, receipt: receipt, onFinished: {
                        AccountDeletionReceiptKeychain().remove()
                        self.receipt = nil
                    }, onClose: { showing = false })
                } else if let pending {
                    AccountDeletionReplaySheet(
                        design: design, request: pending,
                        replay: AccountDeletionPendingReplay(custody: custody,
                                                             keepReceipt: { try AccountDeletionReceiptKeychain().save($0) }),
                        onAccepted: { accepted in
                            self.pending = nil
                            self.receipt = accepted
                        },
                        onDropped: { self.pending = nil },
                        onClose: {
                            showing = false
                            // Another account's request, if any, gets the entry next.
                            if self.receipt == nil, self.pending == nil { self.pending = custody.live(at: Date()).first }
                        })
                }
            }
            .task {
                if receipt == nil, let stored = AccountDeletionReceiptKeychain().load() {
                    receipt = stored
                    showing = true
                    return
                }
                guard receipt == nil, pending == nil, let stored = custody.live(at: Date()).first else { return }
                pending = stored
                showing = true
            }
    }
}

/// The signed-out replay (fix round r19): the request's answer was lost and
/// the account may already be fenced, so "Try again" resends the same bytes
/// on the same bearer without a session (`AccountDeletionPendingReplay`).
/// Accepted → the receipt's progress; refused → what happened, and the
/// privacy contact; still unknown → try again later. Closing keeps it.
struct AccountDeletionReplaySheet: View {
    let design: LiveDesign
    let request: AccountDeletionPendingRequest
    let replay: AccountDeletionPendingReplay
    let onAccepted: (AccountDeletionReceipt) -> Void
    /// A definite refusal: custody is already cleared.
    let onDropped: () -> Void
    let onClose: () -> Void

    @State private var outcome: AccountDeletionPendingReplay.Outcome = .unconfirmed
    @State private var sending = false
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                Text(AccountDeletionCopy.device("deletionProgressTitle", design: design))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityAddTraits(.isHeader)
                state
                Button(AccountDeletionCopy.text("src.matrix.attention-copy.copies.close", design: design), action: onClose)
                    .buttonStyle(.atumSecondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("account.deletion.replay.close")
            }
            .padding(kit.space(.s5))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .atumDesign(design)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(sending)
        .accessibilityIdentifier("account.deletion.replay")
    }

    @ViewBuilder private var state: some View {
        if sending {
            HStack(spacing: kit.space(.s3)) {
                ProgressView()
                line(phone("deletionSubmitting"), id: "submitting")
            }
        } else {
            switch outcome {
            case .unconfirmed:
                notice(phone("deletionUnconfirmed"), tone: .warning, id: "unconfirmed")
                retryButton
            case .refused(.rateLimited):
                notice(phone("deletionRateLimited"), tone: .warning, id: "rate-limited")
                retryButton
            case .refused(.alreadyRequested):
                notice(phone("deletionAlreadyRequested"), tone: .neutral, id: "already-requested")
                line(phone("deletionContact"), id: "contact")
            case .refused:
                notice(phone("deletionFailed"), tone: .warning, id: "failed")
                line(phone("deletionContact"), id: "contact")
            case .accepted:
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    private var retryButton: some View {
        Button(phone("retry")) { Task { await send() } }
            .buttonStyle(.atumPrimary)
            .frame(maxWidth: .infinity)
            .disabled(sending)
            .accessibilityIdentifier("account.deletion.replay.retry")
    }

    private func send() async {
        guard !sending else { return }
        sending = true
        let result = await replay.replay(request)
        sending = false
        outcome = result
        switch result {
        case let .accepted(receipt): onAccepted(receipt)
        case .refused(.rateLimited), .unconfirmed: break
        case .refused: onDropped()
        }
        if let notice = announcement(result) { AccessibilityNotification.Announcement(notice).post() }
    }

    private func announcement(_ outcome: AccountDeletionPendingReplay.Outcome) -> String? {
        switch outcome {
        case .accepted: AccountDeletionCopy.device("deletionProgressStatesAcceptedText", design: design)
        case .unconfirmed: phone("deletionUnconfirmed")
        case .refused(.rateLimited): phone("deletionRateLimited")
        case .refused(.alreadyRequested): phone("deletionAlreadyRequested")
        case .refused: phone("deletionFailed")
        }
    }

    private func phone(_ name: String) -> String { AccountDeletionCopy.phone(name, design: design) }

    private func notice(_ value: String, tone: AtumNoticeTone, id: String) -> some View {
        AtumNotice(glyph: tone == .neutral ? .checkCircle : .alertCircle, title: value, tone: tone) { EmptyView() }
            .accessibilityIdentifier("account.deletion.replay." + id)
    }

    private func line(_ value: String, id: String) -> some View {
        Text(value)
            .font(.body)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("account.deletion.replay." + id)
    }
}

extension View {
    func accountDeletionReceiptEntry(design: LiveDesign) -> some View {
        modifier(AccountDeletionReceiptEntry(design: design))
    }
}
