import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

/// The one Settings sheet (desktop #190 slices 1–2, `settings-sheet.tsx`).
/// The account face opens its index; a screen's entrance opens that screen's
/// section directly (`route`), with Back to the index. There is
/// intentionally no Account tab.
struct AccountScreen: View {
    let design: LiveDesign
    let presentation: AccountPresentation
    let actions: AccountActions
    var store: LiveProductStoreRead
    var storeCommerce: LiveStoreCommerce?
    var refreshStore: @MainActor () async -> Void
    var onLoadStore: (@MainActor () async -> Void)?
    @Environment(\.domainLoadRevision) private var domainLoadRevision
    var onLoadWallet: (@MainActor (Bool) async -> Void)?
    var openStoreRoom: (String) -> Void
    /// The owner's activity switch (`io.atum.desktop.share_activity`), on by
    /// default: public receipts and typing.
    var shareActivity: Bool
    var setShareActivity: @MainActor (Bool) async -> Bool
    /// The two reporting switches are app preferences, not account data.
    var crashReportsEnabled: Bool
    var setCrashReportsEnabled: @MainActor (Bool) -> Void
    var usageDataEnabled: Bool
    var setUsageDataEnabled: @MainActor (Bool) -> Void
    var founderContactAvailable: Bool
    /// Kept for the app root's call site. Help now titles the section
    /// "Contact us" and the row "Founder" from the export, as the desktop does.
    var founderContactTitle: String?
    /// Account › How Atum answers › Top up (plan v2 ST-5 slot). Nil: no button.
    var openTopUp: (() -> Void)?
    /// The Founder draft, when the roster offers one: Contact us opens it and makes nothing;
    /// its first message makes the room.
    var founderDraft: FounderDraftActions?
    var contactFounder: @MainActor () async -> String?
    var openFounderRoom: (String) -> Void
    /// The assistant's existing card, for Settings > Assistants.
    var assistantCard: ((AccountAssistantSummary) -> AssistantCard<EmptyView>)?
    /// Where the sheet opens, and the router's count of asks for it.
    var route: AccountSettingsRoute
    var routeGeneration: UInt64
    /// Settings › Chat: Home's eligible muted chats; a row closes Settings and
    /// opens its chat through normal room routing.
    var mutedChats: [AccountMutedChat]
    var openRoom: (String) -> Void
    /// Settings › Team Space: the open company and the tabs this member may
    /// open; a link closes Settings and opens the company sheet on its tab.
    var teamSpace: AccountTeamSpaceSummary
    var openTeamSpace: ((CompanySettingsSection?) -> Void)?
    /// Settings › Discover › Purchased items (Discover's own list).
    var openStorePurchased: (() -> Void)?
    /// Reports when Settings hosts an active recovery-key or sign-out flow
    /// that a notification tap must not silently dismiss.
    var onPushDismissalBlockedChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var settingsState: AccountSettingsState
    @State private var notificationState = AccountNotificationState.unknown
    @State private var showsLegal = false
    @State private var showsStore = false
    @State private var showsPurchaseHistory = false
    /// The route generation this sheet already opened, so returning to the
    /// index never re-pushes the section an entrance asked for.
    @State private var appliedRouteGeneration: UInt64?
    @State private var recoverySheet: RecoverySheet?
    @State private var securityPresented = false
    @State private var unsavedKeyBeforeSignOut: PendingRecoverySave?
    @State private var savedKeyForSignOut: SavedKeyForSignOut?
    @State private var allowUnfinishedAfterLegacySave = false
    @State private var signOutPreflight: Task<Void, Never>?
    @State private var recoverySignOutTimedOut = false
    @State private var founderDraftPresented = false
    @State private var confirmsSignOut = false
    @State private var signOutError = false
    @Environment(\.voiceCaptureSettings) private var voiceCapture
    @State private var showsVoiceCapture = false
    @State private var unavailableVoiceCapture = VoiceCaptureSettingsModel.unavailable()
    private var voiceCaptureModel: VoiceCaptureSettingsModel { voiceCapture ?? unavailableVoiceCapture }

    init(design: LiveDesign,
         presentation: AccountPresentation,
         actions: AccountActions,
         store: LiveProductStoreRead = .unavailable,
         storeCommerce: LiveStoreCommerce? = nil,
         refreshStore: @escaping @MainActor () async -> Void = {},
         onLoadStore: (@MainActor () async -> Void)? = nil,
         onLoadWallet: (@MainActor (Bool) async -> Void)? = nil,
         openStoreRoom: @escaping (String) -> Void = { _ in },
         shareActivity: Bool = true,
         setShareActivity: @escaping @MainActor (Bool) async -> Bool = { _ in true },
         crashReportsEnabled: Bool = true,
         setCrashReportsEnabled: @escaping @MainActor (Bool) -> Void = { _ in },
         usageDataEnabled: Bool = true,
         setUsageDataEnabled: @escaping @MainActor (Bool) -> Void = { _ in },
         founderContactAvailable: Bool = false,
         founderContactTitle: String? = nil,
         openTopUp: (() -> Void)? = nil,
         founderDraft: FounderDraftActions? = nil,
         contactFounder: @escaping @MainActor () async -> String? = { nil },
         openFounderRoom: @escaping (String) -> Void = { _ in },
         assistantCard: ((AccountAssistantSummary) -> AssistantCard<EmptyView>)? = nil,
         route: AccountSettingsRoute = .index,
         routeGeneration: UInt64 = 0,
         mutedChats: [AccountMutedChat] = [],
         openRoom: @escaping (String) -> Void = { _ in },
         teamSpace: AccountTeamSpaceSummary = .empty,
         openTeamSpace: ((CompanySettingsSection?) -> Void)? = nil,
         openStorePurchased: (() -> Void)? = nil,
         onPushDismissalBlockedChanged: @escaping (Bool) -> Void = { _ in }) {
        self.design = design
        self.presentation = presentation
        self.actions = actions
        self.store = store
        self.storeCommerce = storeCommerce
        self.refreshStore = refreshStore
        self.onLoadStore = onLoadStore
        self.onLoadWallet = onLoadWallet
        self.openStoreRoom = openStoreRoom
        self.shareActivity = shareActivity
        self.setShareActivity = setShareActivity
        self.crashReportsEnabled = crashReportsEnabled
        self.setCrashReportsEnabled = setCrashReportsEnabled
        self.usageDataEnabled = usageDataEnabled
        self.setUsageDataEnabled = setUsageDataEnabled
        self.founderContactAvailable = founderContactAvailable
        self.founderContactTitle = founderContactTitle
        self.openTopUp = openTopUp
        self.founderDraft = founderDraft
        self.contactFounder = contactFounder
        self.openFounderRoom = openFounderRoom
        self.assistantCard = assistantCard
        self.route = route
        self.routeGeneration = routeGeneration
        self.mutedChats = mutedChats
        self.openRoom = openRoom
        self.teamSpace = teamSpace
        self.openTeamSpace = openTeamSpace
        self.openStorePurchased = openStorePurchased
        self.onPushDismissalBlockedChanged = onPushDismissalBlockedChanged
        _settingsState = State(initialValue: AccountSettingsState(
            accountID: presentation.matrixUserID,
            capabilities: presentation.settingsCapabilities
        ))
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        List {
            identityHeader
            // App, then Screens, each under its name (desktop `SETTINGS_INDEX`).
            ForEach(settingsState.groups) { group in
                Section {
                    // Account is the profile card above (FlowPhone2).
                    ForEach(AccountSettingsState.visibleSections(in: group, teamSpace: teamSpace)) { section in
                        AtumSettingsRow(
                            glyph: sectionGlyph(section),
                            title: AccountSettingsCopy.sectionTitle(section, design: design),
                            value: nil,
                            indicator: .push,
                            identifier: "account.settings.index." + section.rawValue
                        ) {
                            settingsState.select(section)
                        }
                        // Voice capture's recordings, one tap from the index
                        // (not only inside Notifications), drawn in every state.
                        if section == .notifications {
                            VoiceCaptureSettingsRow(design: design, summary: voiceCaptureModel.summary,
                                                    identifier: "account.settings.index.voiceCapture") {
                                showsVoiceCapture = true
                            }
                        }
                    }
                } header: {
                    groupName(group)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ConnectionGlyph(design: design) }
        }
        .task { await refreshNotifications() }
        .task { await voiceCaptureModel.refresh() }
        .navigationDestination(isPresented: $showsVoiceCapture) {
            VoiceCaptureSettingsPage(design: design, model: voiceCaptureModel)
        }
        // An entrance's section opens once per ask; Back returns to the index.
        .task(id: routeGeneration) { applyRoute() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshNotifications() } }
        }
        .onChange(of: presentation.matrixUserID) { _, accountID in
            settingsState.reconcile(accountID: accountID,
                                    capabilities: presentation.settingsCapabilities)
        }
        .onChange(of: presentation.settingsCapabilities) { _, capabilities in
            settingsState.reconcile(accountID: presentation.matrixUserID,
                                    capabilities: capabilities)
        }
        .onChange(of: presentation.signOutFailureToken) { _, _ in signOutError = true }
        .navigationDestination(item: selectedSection) { section in
            let detail = AccountSettingsDetail(
                section: section,
                design: design,
                presentation: presentation,
                actions: actions,
                store: store,
                checkingSignOut: signOutPreflight != nil,
                notificationState: notificationState,
                shareActivity: shareActivity,
                setShareActivity: setShareActivity,
                crashReportsEnabled: crashReportsEnabled,
                setCrashReportsEnabled: setCrashReportsEnabled,
                usageDataEnabled: usageDataEnabled,
                setUsageDataEnabled: setUsageDataEnabled,
                callbacks: AccountSettingsDetailCallbacks(
                    openSection: { settingsState.select($0) },
                    focusRow: settingsState.selectedSection == section ? settingsState.pendingRow : nil,
                    rowShown: { settingsState.rowShown() },
                    mutedChats: mutedChats,
                    openRoom: openRoom,
                    teamSpace: teamSpace,
                    openTeamSpace: openTeamSpace,
                    openStorePurchased: openStorePurchased,
                    openPurchaseHistory: StoreScreen.showsPurchasedEntry(storeCommerce)
                        ? { showsPurchaseHistory = true } : nil,
                    openStore: { showsStore = true },
                    openLegal: { showsLegal = true },
                    openRecoveryKey: { recoverySheet = .show },
                    restoreMessages: { recoverySheet = .restore },
                    beginSignOut: beginSignOut,
                    notificationTapped: { Task { await notificationTapped() } },
                    openTopUp: openTopUp,
                    founderContactAvailable: founderContactAvailable,
                    founderDraftAvailable: founderDraft != nil,
                    openFounderDraft: { founderDraftPresented = true },
                    contactFounder: contactFounder,
                    openFounderRoom: openFounderRoom,
                    assistantCard: assistantCard,
                    openSecurity: actions.security == nil ? nil : { securityPresented = true }
                )
            )
            Group {
                if section == .billing, let onLoadWallet {
                    detail
                        .task(id: domainLoadRevision) { await onLoadWallet(false) }
                        .refreshable { await onLoadWallet(true) }
                } else {
                    detail
                }
            }
            .navigationDestination(isPresented: $showsStore) {
                StoreScreen(design: design, store: store, onRefresh: refreshStore,
                            onOpenRoom: { roomID in
                                showsStore = false
                                openStoreRoom(roomID)
                            },
                            commerce: storeCommerce,
                            // Pushed in Settings: keep the bar and its back.
                            isRoot: false,
                            onAppearLoad: onLoadStore)
            }
            .alert(copy("src.matrix.mobile-copy.mobilePhoneCopy.signOutTitle"),
                   isPresented: $confirmsSignOut) {
                Button(copy("desktop.dm.signOut"), role: .destructive) {
                    Task { await performSignOut() }
                }
                Button(copy("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
            } message: {
                Text(copy("src.matrix.mobile-copy.mobilePhoneCopy.signOutBody"))
            }
            .onDisappear { signOutPreflight?.cancel() }
        }
        .navigationDestination(isPresented: $showsLegal) {
            LegalScreen(design: design, openWebPage: actions.openWebPage)
        }
        .navigationDestination(isPresented: $showsPurchaseHistory) {
            // Billing & Protons › Purchased items: Discover's own list.
            if let storeCommerce {
                StorePurchasedScreen(design: design, commerce: storeCommerce) { itemID in
                    StoreScreen.itemTitle(itemID, store: store, commerce: storeCommerce, design: design)
                }
            }
        }
        .atumSheet(isPresented: $founderDraftPresented) {
            if let draft = founderDraft {
                FounderDraftSheet(design: design, draft: draft) {
                    founderDraftPresented = false
                }
            } else {
                Color.clear.onAppear { founderDraftPresented = false }
            }
        }
        .atumSheet(item: $recoverySheet, onDismiss: continueSignOutAfterKeySave) { sheet in
            switch sheet {
            case .show:
                RecoveryKeySheet(design: design, mode: .show,
                                 load: actions.loadRecoveryKey) {
                    actions.markRecoveryKeySaved()
                    return true
                }
            case .saveBeforeSignOut:
                RecoveryKeySheet(design: design, mode: .saveBeforeSignOut,
                                 load: actions.loadRecoveryKey) {
                    actions.markRecoveryKeySaved()
                    savedKeyForSignOut = .legacy
                    return true
                }
            case .restore:
                RestoreMessagesSheet(design: design,
                                     restore: actions.restoreMessages,
                                     onDone: { recoverySheet = nil })
            }
        }
        .atumSheet(isPresented: $securityPresented) {
            if let security = actions.security {
                SecuritySheet(design: design, actions: security)
            }
        }
        .atumSheet(item: $unsavedKeyBeforeSignOut, onDismiss: continueSignOutAfterKeySave) { pending in
            if let security = actions.security {
                NavigationStack {
                    RecoveryKeySaveView(
                        design: design, id: pending.id, actions: security,
                        mode: .beforeSignOut(signOut: {
                            savedKeyForSignOut = .pending
                            return true
                        }),
                        onSaved: {},
                        close: { unsavedKeyBeforeSignOut = nil },
                        keepRecoveryAndSignOut: actions.signOutKeepingRecovery.map { keepRecovery in
                            { @MainActor @Sendable [id = pending.id] in await keepRecovery(id) }
                        }
                    )
                }
                .atumDesign(design)
            }
        }
        .recoverySignOutTimeoutAlert(design: design, isPresented: $recoverySignOutTimedOut,
                                    wait: beginSignOut, signOut: {
            // Both the timeout escape and ordinary sign-out still honor the
            // legacy recovery key's separate save requirement.
            if requiresLegacyKeySave {
                allowUnfinishedAfterLegacySave = true
                recoverySheet = .saveBeforeSignOut
            } else {
                Task { await performSignOut(allowUnfinishedRecovery: true) }
            }
        })
        .alert(copy("src.matrix.chat-copy.copies.errorGeneric"), isPresented: $signOutError) {
            Button(copy("src.matrix.chat-copy.copies.retry")) { beginSignOut() }
            Button(copy("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
        }
        .onChange(of: blocksPushDismissal, initial: true) { _, blocked in
            onPushDismissalBlockedChanged(blocked)
        }
        .onDisappear { onPushDismissalBlockedChanged(false) }
        .accessibilityIdentifier("account.screen")
    }

    private var blocksPushDismissal: Bool {
        recoverySheet != nil
            || securityPresented
            || unsavedKeyBeforeSignOut != nil
            || savedKeyForSignOut != nil
            || signOutPreflight != nil
            || confirmsSignOut
            || recoverySignOutTimedOut
            || signOutError
    }

    /// A group's name, drawn as the list's section header (desktop
    /// `atum-settings-nav-label`): App, then Screens.
    private func groupName(_ group: AccountSettingsGroupID) -> some View {
        Text(copy(group.titleKey))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("account.settings.group." + group.rawValue)
    }

    /// Opens what the entrance asked for, once per ask.
    private func applyRoute() {
        guard appliedRouteGeneration != routeGeneration else { return }
        appliedRouteGeneration = routeGeneration
        let route = AccountSettingsState.resolved(self.route, teamSpace: teamSpace)
        guard route.section != nil else { return }
        settingsState.open(route)
    }

    private var selectedSection: Binding<AccountSettingsSectionID?> {
        Binding(
            get: { settingsState.selectedSection },
            set: { settingsState.select($0) }
        )
    }

    /// FlowPhone2 › Settings: the profile card. A 56 pt round face, the
    /// name in body semibold and one ink-3 line, with a caret; it opens
    /// Account, where the name and photo are edited. The board's line
    /// ("Account, Protons, devices") has no exported copy yet (atum-app gap
    /// F5), so the card shows the public handle there.
    private var identityHeader: some View {
        Section {
            Button { settingsState.select(.account) } label: {
                HStack(spacing: kit.space(.s3)) {
                    AccountProfileHeader(design: design, presentation: presentation, actions: actions,
                                         identifierPrefix: "account.profile", background: .cell,
                                         editable: false, avatarSize: 56)
                    Image(atum.symbol(.chevronRight))
                        .font(.footnote)
                        .foregroundStyle(atum.kitColor(.ink4, scheme: scheme))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(atum.kitColor(.surface, scheme: scheme))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("account.settings.index.account")
        }
    }

    private func sectionGlyph(_ section: AccountSettingsSectionID) -> AtumGlyph {
        switch section {
        case .general: .settings
        case .account: .userCircle
        case .appearance: .sun
        case .notifications: .bell
        // Connections: an eye, as on the desktop's Settings board.
        case .connections: .eye
        case .devices: .deviceMobile
        case .privacy: .shield
        case .billing: .sparkles
        case .help: .helpCircle
        case .advanced: .slidersHorizontal
        case .chat: .messageCircle
        case .teamSpace: .briefcase
        case .drive: .folder
        case .discover: .compass
        }
    }

    private func beginSignOut() {
        guard signOutPreflight == nil, !presentation.signOutInProgress else { return }
        guard let security = actions.security else { return beginExistingSignOut() }
        signOutPreflight = Task {
            defer { signOutPreflight = nil }
            do {
                let interruption: RecoverySignOutInterruption?
                if let check = security.signOutInterruption {
                    interruption = try await check()
                } else if let id = await security.snapshot()?.pendingSaveID {
                    interruption = .pendingSave(id)
                } else {
                    interruption = nil
                }
                try Task.checkCancellation()
                if let interruption {
                    showSignOutInterruption(interruption)
                } else {
                    beginExistingSignOut()
                }
            } catch is CancellationError {
            } catch {
                signOutError = true
            }
        }
    }

    private var requiresLegacyKeySave: Bool {
        presentation.holdsRecoveryKey && !presentation.recoveryKeySavedOnThisPhone
    }

    private func continueSignOutAfterKeySave() {
        let allowUnfinished = allowUnfinishedAfterLegacySave
        allowUnfinishedAfterLegacySave = false
        guard let savedKeyForSignOut else { return }
        self.savedKeyForSignOut = nil
        let savedLegacyKey = savedKeyForSignOut == .legacy
        if !savedLegacyKey && requiresLegacyKeySave { beginExistingSignOut() }
        else {
            Task {
                await performSignOut(confirmedRecoverySaved: savedLegacyKey, allowUnfinishedRecovery: allowUnfinished)
            }
        }
    }

    private func performSignOut(confirmedRecoverySaved: Bool = false, allowUnfinishedRecovery: Bool = false) async {
        switch await actions.signOut(confirmedRecoverySaved, allowUnfinishedRecovery) {
        case .signedOut:
            AccessibilityNotification.Announcement(copy("desktop.dm.signOut")).post()
        case .interrupted(let interruption):
            showSignOutInterruption(interruption)
        case .failed:
            signOutError = true
        }
    }

    private func showSignOutInterruption(_ interruption: RecoverySignOutInterruption) {
        switch interruption {
        case .pendingSave(let id): unsavedKeyBeforeSignOut = PendingRecoverySave(id: id)
        case .operationTimedOut: recoverySignOutTimedOut = true
        }
    }

    private func beginExistingSignOut() {
        switch AccountSettingsState.signOutPrompt(
            holdsRecoveryKey: presentation.holdsRecoveryKey,
            recoveryKeySavedOnThisPhone: presentation.recoveryKeySavedOnThisPhone
        ) {
        case .confirmation: confirmsSignOut = true
        case .saveRecoveryKey: recoverySheet = .saveBeforeSignOut
        }
    }

    private func refreshNotifications() async {
        notificationState = await actions.readNotificationState()
    }

    private func notificationTapped() async {
        if notificationState == .notDetermined {
            notificationState = await actions.requestNotifications()
        } else {
            actions.openNotificationSettings()
        }
    }

    private func copy(_ key: String,
                      _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key, arguments: arguments)
    }

    private enum RecoverySheet: String, Identifiable {
        case show
        case saveBeforeSignOut
        case restore
        var id: String { rawValue }
    }

    private enum SavedKeyForSignOut {
        case legacy, pending
    }
}
