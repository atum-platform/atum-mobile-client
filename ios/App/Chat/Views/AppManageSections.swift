import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

/// The standard Account and Settings sections of every integrated app's side
/// panel (account-settings plan, slice 1; desktop `app-bots/manage-sections.tsx`,
/// atum-desktop #359). The same for every app, filled only from declared
/// catalog facts and live reads (`AppManageSession`): no slug, name, URL or
/// asset in this file. Account appears only when the app declares a
/// connection; Settings only when it has a bot. Each row pushes its screen
/// inside the panel (`ChatPanelPolicy.Page.appAccount`, `.appPermissions`),
/// as the Members row does.
///
/// Slice 2 adds About (`AppManageAboutSection`, its own screen, links opened
/// in the existing app-content viewer under its navigation policy). Slice 5
/// adds Connect, Reconnect and Agree again where the phone's one onboarding
/// flow is reachable, and an explicit "can't from here" line where it is not:
/// never a disabled button. Not here: management routes (slice 3), Remove
/// app, Switch account.

extension EnvironmentValues {
    /// The panel's one session, owned by `ChatPanelHost`; nil outside an app chat's panel.
    @Entry var appManageSession: AppManageSession? = nil
    /// Slice 5: the host closes the panel, then starts the existing onboarding
    /// flow (as the pages' Connect hands back to the chat). Nil starts it in place.
    @Entry var appManageOnboard: (@MainActor () -> Void)? = nil
    /// Slice 2: opens an About link in the existing app-content viewer.
    @Entry var appManageOpenLink: (@MainActor (URL) -> Void)? = nil
}

/// The sections' words: the pinned export once it carries `manageCopy`, else
/// the PENDING-COPY table (`AppManagePendingCopy`, desktop's provisional values).
@MainActor
enum AppManageCopy {
    static func text(_ key: AppManagePendingCopy.Key, design: LiveDesign, _ argument: String? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, words: argument.map { [$0] } ?? [])
        }
        return AppManagePendingCopy.text(key, locale: design.locale, argument: argument)
    }

    /// The Atum connection's value on its row and its screen; nil while loading.
    static func accountValue(_ view: AppManageAccountView, design: LiveDesign) -> String? {
        switch view {
        case .hidden, .loading: nil
        case .cantCheck: text(.stateCantCheck, design: design)
        case .unknown: text(.unconfirmedValue, design: design)
        case let .state(shown): text(accountKey(shown.state), design: design)
        }
    }

    private static func accountKey(_ state: AppManageAccountState) -> AppManagePendingCopy.Key {
        switch state {
        case .connected: .stateConnected
        case .finishing: .stateFinishing
        case .needsAttention: .stateNeedsAttention
        case .notConnected: .stateNotConnected
        case .notConnectedBotAPI: .stateNotConnectedBotApi
        case .guest: .stateGuest
        case .disconnected: .stateDisconnected
        }
    }

    /// The chat permission's value on its row and its screen; nil while loading.
    static func permissionValue(_ view: AppManagePermissionView, design: LiveDesign) -> String? {
        switch view {
        case .hidden, .loading: nil
        case .cantCheck: text(.consentCantCheck, design: design)
        case .unknown: text(.unconfirmedValue, design: design)
        case let .state(shown):
            switch shown.state {
            case .allowed: text(.consentAllowed, design: design)
            case .notGiven: text(.consentNotGiven, design: design)
            case .withdrawn: text(.consentWithdrawn, design: design)
            }
        }
    }
}

/// The two home rows, inserted after the pages (plan §6 order).
struct AppManageSections: View {
    let design: LiveDesign
    let rowBackground: Color

    @Environment(\.appManageSession) private var session

    var body: some View {
        if let session, let facts = session.facts {
            if facts.accountShown {
                Section {
                    NavigationLink(value: ChatPanelPolicy.Page.appAccount) {
                        AppManageRow(design: design, glyph: "user-circle",
                                     label: AppManageCopy.text(.accountRow, design: design),
                                     value: AppManageCopy.accountValue(session.account, design: design))
                    }
                    .accessibilityIdentifier("info.app.account")
                } header: {
                    Text(verbatim: AppManageCopy.text(.sectionAccount, design: design))
                }
                .listRowBackground(rowBackground)
            }
            if facts.settingsShown {
                Section {
                    NavigationLink(value: ChatPanelPolicy.Page.appPermissions) {
                        AppManageRow(design: design, glyph: "shield-check",
                                     label: AppManageCopy.text(.permissions, design: design),
                                     value: AppManageCopy.permissionValue(session.permission, design: design))
                    }
                    .accessibilityIdentifier("info.app.permissions")
                } header: {
                    Text(verbatim: AppManageCopy.text(.sectionSettings, design: design))
                }
                .listRowBackground(rowBackground)
            }
        }
    }
}

/// Glyph, label and the state as a trailing value. In a row's link the
/// system reads them together (plan §7 accessibility: the state value with
/// its row label). A missing value is the loading skeleton.
private struct AppManageRow: View {
    let design: LiveDesign
    let glyph: String
    let label: String
    let value: String?
    /// A row that carries no value (About) draws no skeleton either.
    var awaitsValue = true

    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var glyphSide: CGFloat = 20

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: design.kit.space(.s3)) {
            Image(AppPanelGlyph.asset(glyph, design: design))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
                .frame(width: min(glyphSide, 32))
                .accessibilityHidden(true)
            Text(verbatim: label)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(2)
            Spacer(minLength: design.kit.space(.s2))
            if let value {
                Text(verbatim: value)
                    .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
            } else if awaitsValue {
                // The skeleton value, read as "Checking…".
                Capsule()
                    .fill(atum.kitColor(.fillQuiet, scheme: scheme))
                    .frame(width: 64, height: 12)
                    .accessibilityElement()
                    .accessibilityLabel(AppManageCopy.text(.stateLoading, design: design))
            }
        }
    }
}

/// The shared parts of the two screens: a grouped list on the panel's ground,
/// read again when the screen opens, announcing a "couldn't confirm" outcome
/// as a status.
private struct AppManageScreen<Content: View>: View {
    let design: LiveDesign
    let title: String
    let session: AppManageSession
    let identifier: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        List { content() }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .scrollContentBackground(.hidden)
            .phoneScreenName(title)
            .accessibilityIdentifier(identifier)
            // On the screen's stable root (never on a branch of its state), so
            // a state change does not start another read.
            .task { await session.reconcile() }
            .refreshable { await session.reconcile() }
            .onChange(of: session.unknownAnnouncements) { old, new in
                guard new != old else { return }
                AccessibilityNotification.Announcement(
                    AppManageCopy.text(.unconfirmedValue, design: design)).post()
            }
    }
}

/// A line of the screen's text, in the panel's quieter ink.
private struct AppManageLine: View {
    let design: LiveDesign
    let text: String
    var identifier: String? = nil

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(AtumVisualSystem(design: design).kitColor(.ink2, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier ?? "info.app.manage.line")
    }
}

/// A notice with one read-only action (Retry or Check again), announced as a status.
private struct AppManageNotice: View {
    let design: LiveDesign
    let text: String
    let action: String
    let identifier: String
    let perform: () -> Void

    var body: some View {
        AtumNotice(glyph: .info, title: text) {
            Button(action, action: perform)
                .buttonStyle(.atumPlain)
                .accessibilityIdentifier(identifier + ".action")
        }
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The Atum connection screen: its state, what it is, what it is not, and
/// Disconnect while linked (plan §6). A confirmation is bound when it opens
/// and dropped when the screen is left.
struct AppManageAccountScreen: View {
    let design: LiveDesign
    let appName: String
    let session: AppManageSession

    @State private var confirming: AppManageConfirmation?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appManageOnboard) private var hostOnboard

    private func onboard() {
        if let hostOnboard { hostOnboard() } else { session.beginOnboarding() }
    }

    private func text(_ key: AppManagePendingCopy.Key, _ argument: String? = nil) -> String {
        AppManageCopy.text(key, design: design, argument)
    }

    var body: some View {
        let view = session.account
        let facts = session.facts
        AppManageScreen(design: design, title: text(.accountTitle), session: session,
                        identifier: "info.app.account.screen") {
            Section {
                AppManageRow(design: design, glyph: "user-circle", label: text(.accountRow),
                             value: AppManageCopy.accountValue(view, design: design))
                    .accessibilityIdentifier("info.app.account.state")
                details(view)
            } footer: {
                VStack(alignment: .leading, spacing: design.kit.space(.s2)) {
                    Text(verbatim: text(.explainAtumConnection, appName))
                    Text(verbatim: text(.explainAppOwnSignIn, appName))
                }
            }
            .listRowBackground(AtumVisualSystem(design: design).color(.cell, scheme: scheme))
            if case let .state(shown) = view, shown.disconnectOffered || shown.recheck {
                Section {
                    if shown.disconnectOffered {
                        Button(text(.disconnectAction), role: .destructive) {
                            confirming = session.confirmation(.disconnect)
                        }
                        .accessibilityIdentifier("info.app.account.disconnect")
                    }
                    // Read-only: unconfirmed clean-up is checked again, never re-sent.
                    if shown.recheck {
                        Button(text(.checkAgain)) { Task { await session.reconcile() } }
                            .accessibilityIdentifier("info.app.account.check-again")
                    }
                }
                .listRowBackground(AtumVisualSystem(design: design).color(.cell, scheme: scheme))
            }
            // Slice 5 (plan §4.4): Connect or Reconnect where the onboarding
            // flow is reachable, else the line that says so. Never disabled.
            if case let .state(shown) = view, let connect = shown.connect {
                Section {
                    if connect.reachable {
                        Button(text(connect.action == .reconnect ? .reconnect : .connect)) { onboard() }
                            .accessibilityIdentifier("info.app.account.connect")
                    } else {
                        AppManageLine(design: design, text: text(.connectUnavailable, appName),
                                      identifier: "info.app.account.connect-unavailable")
                    }
                }
                .listRowBackground(AtumVisualSystem(design: design).color(.cell, scheme: scheme))
            }
        }
        .confirmationDialog(text(.disconnectConfirmTitle, appName),
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { confirmation in
            Button(text(.disconnectConfirmAction), role: .destructive) {
                confirming = nil
                Task { await session.disconnect(confirmation) }
            }
            .accessibilityIdentifier("info.app.account.disconnect.confirm")
            Button(design.text(ChatCopyKey.cancel.rawValue), role: .cancel) { confirming = nil }
        } message: { _ in
            Text(verbatim: [
                text(.disconnectConfirmBody, appName),
                text(.disconnectKeepsAppAccount, appName),
                facts?.guestEnabled == true ? text(.disconnectGuestAlsoWithdraws, appName) : nil,
                facts?.transport == .botAPI ? text(.disconnectBotApiStillKnown, appName) : nil,
            ].compactMap { $0 }.joined(separator: "\n\n"))
        }
        // A confirmation never outlives its screen.
        .onDisappear { confirming = nil }
    }

    @ViewBuilder private func details(_ view: AppManageAccountView) -> some View {
        switch view {
        case .hidden, .loading:
            EmptyView()
        case .cantCheck:
            AppManageNotice(design: design, text: text(.stateCantCheck), action: text(.retry),
                            identifier: "info.app.account.cant-check") { Task { await session.reconcile() } }
        case let .unknown(cleanup):
            AppManageNotice(design: design, text: text(.disconnectUnknown), action: text(.checkAgain),
                            identifier: "info.app.account.unknown") { Task { await session.reconcile() } }
            cleanupLine(cleanup)
        case let .state(shown):
            if shown.outcome == .done {
                AppManageLine(design: design, text: text(.disconnectDone, appName), identifier: "info.app.account.done")
            }
            if shown.outcome == .notDone {
                AppManageLine(design: design, text: text(.disconnectNotDone, appName),
                              identifier: "info.app.account.not-done")
            }
            if shown.stale {
                AppManageNotice(design: design, text: text(.staleNotice), action: text(.retry),
                                identifier: "info.app.account.stale") { Task { await session.reconcile() } }
            }
            if shown.state == .notConnectedBotAPI {
                AppManageLine(design: design, text: text(.stateNotConnectedBotApiNote, appName))
            }
            if shown.receipt == .pending {
                AppManageLine(design: design, text: text(.stateCleanupPending, appName),
                              identifier: "info.app.account.receipt-pending")
            }
            if shown.receipt == .unconfirmed {
                AppManageLine(design: design, text: text(.stateCleanupUnconfirmed, appName),
                              identifier: "info.app.account.receipt-unconfirmed")
            }
            cleanupLine(shown.cleanup)
        }
    }

    @ViewBuilder private func cleanupLine(_ cleanup: AppManageCleanupLine?) -> some View {
        switch cleanup {
        case .confirmed?:
            AppManageLine(design: design, text: text(.disconnectCleanupConfirmed, appName),
                          identifier: "info.app.account.cleanup-confirmed")
        case .pending?:
            AppManageLine(design: design, text: text(.disconnectCleanupPending, appName),
                          identifier: "info.app.account.cleanup-pending")
        case nil:
            EmptyView()
        }
    }
}

/// The Permissions screen: the chat permission's name and state, the effect
/// line for the declared transport, the agreement version, and a Withdraw
/// button (not a switch: agreeing again runs the disclosure flow, slice 5's
/// Agree again). Bot API apps offer Withdraw now that the platform enforces
/// it (`AppManagePolicy.botAPIWithdrawEnforced`, 0630 live).
struct AppManagePermissionsScreen: View {
    let design: LiveDesign
    let appName: String
    let session: AppManageSession

    @State private var confirming: AppManageConfirmation?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appManageOnboard) private var hostOnboard

    private func onboard() {
        if let hostOnboard { hostOnboard() } else { session.beginOnboarding() }
    }

    private func text(_ key: AppManagePendingCopy.Key, _ argument: String? = nil) -> String {
        AppManageCopy.text(key, design: design, argument)
    }

    var body: some View {
        let view = session.permission
        let facts = session.facts
        AppManageScreen(design: design, title: text(.permissionsTitle), session: session,
                        identifier: "info.app.permissions.screen") {
            Section {
                AppManageRow(design: design, glyph: "shield-check", label: text(.consentLabel),
                             value: AppManageCopy.permissionValue(view, design: design))
                    .accessibilityIdentifier("info.app.permissions.state")
                details(view)
            }
            .listRowBackground(AtumVisualSystem(design: design).color(.cell, scheme: scheme))
            if case let .state(shown) = view, shown.withdrawOffered {
                Section {
                    Button(text(.withdrawAction), role: .destructive) {
                        confirming = session.confirmation(.withdraw)
                    }
                    .accessibilityIdentifier("info.app.permissions.withdraw")
                }
                .listRowBackground(AtumVisualSystem(design: design).color(.cell, scheme: scheme))
            }
            // Slice 5 (plan §4.4): Agree again through the existing consent
            // flow where it is reachable, else the line that says so. Never disabled.
            if case let .state(shown) = view, let reachable = shown.agreeAgainReachable {
                Section {
                    if reachable {
                        Button(text(.agreeAgain)) { onboard() }
                            .accessibilityIdentifier("info.app.permissions.agree-again")
                    } else {
                        AppManageLine(design: design, text: text(.agreeUnavailable, appName),
                                      identifier: "info.app.permissions.agree-unavailable")
                    }
                }
                .listRowBackground(AtumVisualSystem(design: design).color(.cell, scheme: scheme))
            }
        }
        .confirmationDialog(text(.withdrawConfirmTitle, appName),
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { confirmation in
            Button(text(.withdrawConfirmAction), role: .destructive) {
                confirming = nil
                Task { await session.withdraw(confirmation) }
            }
            .accessibilityIdentifier("info.app.permissions.withdraw.confirm")
            Button(design.text(ChatCopyKey.cancel.rawValue), role: .cancel) { confirming = nil }
        } message: { _ in
            // Neutral (plan R3-A3): Atum withdrew the permission; nothing here
            // says the app's pages or messages stop.
            Text(verbatim: facts?.transport == .botAPI ? text(.withdrawConfirmBodyPages, appName)
                                                       : text(.withdrawConfirmBodyChat, appName))
        }
        .onDisappear { confirming = nil }
    }

    @ViewBuilder private func details(_ view: AppManagePermissionView) -> some View {
        switch view {
        case .hidden, .loading:
            EmptyView()
        case .cantCheck:
            AppManageNotice(design: design, text: text(.consentCantCheck), action: text(.retry),
                            identifier: "info.app.permissions.cant-check") { Task { await session.reconcile() } }
        case .unknown:
            AppManageNotice(design: design, text: text(.withdrawUnknown), action: text(.checkAgain),
                            identifier: "info.app.permissions.unknown") { Task { await session.reconcile() } }
        case let .state(shown):
            if shown.outcome == .done {
                AppManageLine(design: design, text: text(.withdrawDone, appName),
                              identifier: "info.app.permissions.done")
            }
            if shown.outcome == .notDone {
                AppManageLine(design: design, text: text(.withdrawNotDone), identifier: "info.app.permissions.not-done")
            }
            if shown.stale {
                AppManageNotice(design: design, text: text(.staleNotice), action: text(.retry),
                                identifier: "info.app.permissions.stale") { Task { await session.reconcile() } }
            }
            if shown.state == .allowed {
                if shown.transport == .botAPI {
                    AppManageLine(design: design, text: text(.effectPages, appName))
                    AppManageLine(design: design, text: text(.effectPagesMessagesStillSent, appName))
                } else {
                    AppManageLine(design: design, text: text(.effectChat, appName))
                }
                if shown.guest { AppManageLine(design: design, text: text(.effectGuest, appName)) }
            }
            AppManageLine(design: design, text: text(.disclosureVersion, String(shown.disclosureVersion)),
                          identifier: "info.app.permissions.version")
        }
    }
}

/// Slice 2 (plan §6 item 6): "About {app}" after the conversation controls
/// and before Delete chat, pushing the About screen. Hidden, heading and all,
/// when the catalog entry declares nothing to show (or the app left the catalog).
struct AppManageAboutSection: View {
    let design: LiveDesign
    let appName: String
    let rowBackground: Color

    @Environment(\.appManageSession) private var session

    var body: some View {
        if let session, session.about != nil {
            Section {
                NavigationLink(value: ChatPanelPolicy.Page.appAbout) {
                    AppManageRow(design: design, glyph: "info",
                                 label: AppManageCopy.text(.aboutRow, design: design, appName),
                                 value: nil, awaitsValue: false)
                }
                .accessibilityIdentifier("info.app.about")
            } header: {
                Text(verbatim: AppManageCopy.text(.sectionAbout, design: design))
            }
            .listRowBackground(rowBackground)
        }
    }
}

/// The About screen (plan §6): the declared description, the developer, and
/// the declared links the phone's link policy allows, each with its host as
/// the trailing value. A link opens in the existing app-content viewer
/// (`AppContentBrowser`, every navigation through `LinkPolicy.appContentDecision`).
struct AppManageAboutScreen: View {
    let design: LiveDesign
    let session: AppManageSession

    @Environment(\.colorScheme) private var scheme
    @Environment(\.appManageOpenLink) private var openLink

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    private func text(_ key: AppManagePendingCopy.Key) -> String {
        AppManageCopy.text(key, design: design)
    }

    private func label(_ kind: AppAboutPresentation.LinkKind) -> String {
        switch kind {
        case .website: text(.aboutWebsite)
        case .privacy: text(.aboutPrivacy)
        case .terms: text(.aboutTerms)
        case .support: text(.aboutSupport)
        }
    }

    var body: some View {
        let about = session.about
        List {
            if let description = about?.description {
                Section {
                    Text(verbatim: description.localized(locale: design.locale))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("info.app.about.description")
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
            if let about, about.developerName != nil || !about.links.isEmpty {
                Section {
                    if let developer = about.developerName {
                        AppAboutRow(design: design, label: text(.aboutDeveloper), value: developer, opens: false)
                            .accessibilityIdentifier("info.app.about.developer")
                    }
                    ForEach(about.links) { link in
                        Button { openLink?(link.url) } label: {
                            AppAboutRow(design: design, label: label(link.kind), value: link.host, opens: true)
                        }
                        .accessibilityHint(text(.aboutOpensInBrowser))
                        .accessibilityIdentifier("info.app.about." + link.kind.rawValue)
                    }
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .phoneScreenName(text(.aboutTitle))
        .accessibilityIdentifier("info.app.about.screen")
    }
}

/// One About row: its label, the value (the developer, or a link's host) and,
/// for a link, the external-link glyph.
private struct AppAboutRow: View {
    let design: LiveDesign
    let label: String
    let value: String
    let opens: Bool

    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var glyphSide: CGFloat = 16

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: design.kit.space(.s3)) {
            Text(verbatim: label)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .lineLimit(2)
            Spacer(minLength: design.kit.space(.s2))
            Text(verbatim: value)
                .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.middle)
            if opens {
                Image(AppPanelGlyph.asset("arrow-square-out", design: design))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
                    .frame(width: min(glyphSide, 28))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
