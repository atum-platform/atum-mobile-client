import AtumChat
import AtumDesign
import AtumDrive
import AtumNativeAPI
import SwiftUI
import UIKit

struct AccountSettingsDetailCallbacks {
    var openSection: (AccountSettingsSectionID) -> Void
    /// The row a route named (desktop `SETTINGS_ROW_ROUTES`); the page scrolls
    /// to it once, then `rowShown` clears it.
    var focusRow: AccountSettingsRow? = nil
    var rowShown: () -> Void = {}
    /// Settings › Chat: Home's eligible muted chats; a row closes Settings and
    /// opens its chat.
    var mutedChats: [AccountMutedChat] = []
    var openRoom: (String) -> Void = { _ in }
    /// Settings › Team Space: the open company and its phone tabs.
    var teamSpace: AccountTeamSpaceSummary = .empty
    /// Closes Settings and shows Team Space, its company sheet on the tab.
    var openTeamSpace: ((CompanySettingsSection?) -> Void)? = nil
    /// Settings › Discover › Purchased items. Nil draws no row.
    var openStorePurchased: (() -> Void)? = nil
    /// Billing & Protons › Purchased items, pushed in Settings. Nil draws no row.
    var openPurchaseHistory: (() -> Void)? = nil
    var openStore: () -> Void
    var openLegal: () -> Void
    var openRecoveryKey: () -> Void
    var restoreMessages: () -> Void
    var beginSignOut: () -> Void
    var notificationTapped: () -> Void
    /// Account › How Atum answers › Protons: desktop's "Top up". Nil draws no
    /// button. This is the Store stream's slot (plan v2 ST-5): it passes the
    /// pack sheet here and Settings draws the button beside the balance.
    var openTopUp: (() -> Void)? = nil
    var founderContactAvailable: Bool = false
    /// The roster's local draft is the only Founder chat on offer: opening it makes nothing.
    var founderDraftAvailable: Bool = false
    var openFounderDraft: () -> Void = {}
    var contactFounder: @MainActor () async -> String? = { nil }
    var openFounderRoom: (String) -> Void = { _ in }
    /// The assistant's existing card (name, photo, instructions, model,
    /// routines), built by the app root from the chat's own assistant actions.
    /// Settings never implements a second editor. Nil: no card to open.
    var assistantCard: ((AccountAssistantSummary) -> AnyView)? = nil
    /// Encrypted messages › Private chats (ML5 trust UI). Nil hides the row.
    var openSecurity: (() -> Void)? = nil
}

extension EnvironmentValues {
    @Entry var voiceCaptureSettings: VoiceCaptureSettingsModel? = nil
}

struct AccountSettingsDetail: View {
    let section: AccountSettingsSectionID
    let design: LiveDesign
    let presentation: AccountPresentation
    let actions: AccountActions
    let store: LiveProductStoreRead
    let checkingSignOut: Bool
    let notificationState: AccountNotificationState
    let shareActivity: Bool
    let setShareActivity: @MainActor (Bool) async -> Bool
    let crashReportsEnabled: Bool
    let setCrashReportsEnabled: @MainActor (Bool) -> Void
    let usageDataEnabled: Bool
    let setUsageDataEnabled: @MainActor (Bool) -> Void
    let callbacks: AccountSettingsDetailCallbacks

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var openedAssistant: AccountAssistantSummary?
    @State private var deletesAccount = false
    @State private var deviceLoad = AccountDeviceLoad.loading
    @State private var deviceToSignOut: AccountDevice?
    @State private var deviceSignOutPending = false
    @State private var deviceSignOutFailed = false
    @State private var showsPhoneApprovals = false
    @Environment(\.voiceCaptureSettings) private var voiceCapture
    @State private var showsVoiceCapture = false
    /// A host with no capture store still draws the row; its page says the
    /// recordings are unavailable rather than disappearing.
    @State private var unavailableVoiceCapture = VoiceCaptureSettingsModel.unavailable()
    private var voiceCaptureModel: VoiceCaptureSettingsModel { voiceCapture ?? unavailableVoiceCapture }
    @State private var connectionsModel = AccountConnectionsModel()

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    /// The settings rows' leading glyph column; help lines indent past it.
    private static let glyphColumn: CGFloat = 28

    @AppStorage(AtumAppearance.storageKey) private var appearance = AtumAppearance.system.rawValue
    /// Settings › Drive: the very keys the Drive toolbar's view menu writes
    /// (`DriveScreen.swift` `storedLayout`/`storedGroupBy`), so either place
    /// changes both.
    @AppStorage(DriveLayout.storageKey) private var driveLayout = DriveLayout.fallback.rawValue
    @AppStorage(DriveGroupBy.storageKey) private var driveGroupBy = DriveGroupBy.none.rawValue

    var body: some View {
        ScrollViewReader { proxy in
            page.task(id: callbacks.focusRow) { await scrollToFocusRow(proxy) }
                .onChange(of: callbacks.focusRow, initial: true) { _, row in
                    if row == .voiceCapture { showsVoiceCapture = true }
                }
                .navigationDestination(isPresented: $showsVoiceCapture) {
                    VoiceCaptureSettingsPage(design: design, model: voiceCaptureModel)
                }
                .task {
                    if section == .notifications { await voiceCaptureModel.refresh() }
                }
        }
    }

    private var page: some View {
        List { pageContent }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .phoneScreenName(AccountSettingsCopy.sectionTitle(section, design: design))
        .navigationDestination(item: $openedAssistant) { assistant in
            if let card = callbacks.assistantCard {
                card(assistant)
            }
        }
        .navigationDestination(isPresented: $showsPhoneApprovals) {
            if let model = actions.phoneApprovals {
                PhoneApprovalSettingsPage(design: design, model: model)
            }
        }
        .atumSheet(isPresented: $deletesAccount) {
            if let deletion = actions.accountDeletion {
                AccountDeletionSheet(design: design, accountID: presentation.matrixUserID, actions: deletion) {
                    deletesAccount = false
                }
            } else {
                DeleteAccountRequestSheet(design: design, accountID: presentation.matrixUserID) {
                    deletesAccount = false
                }
            }
        }
        .task(id: section) {
            if readsDevices { await reloadDevices() }
        }
        .workMacPriority(section == .devices ? actions.macPriority : nil, design: design)
        .task(id: section == .connections ? actions.accountConnections?.scope : nil) {
            if section == .connections { await reloadConnections() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from the browser page that signed a device out.
            if phase == .active, readsDevices { Task { await reloadDevices() } }
            // Back from the Mac, as the desktop re-reads on focus.
            if phase == .active, section == .connections { Task { await reloadConnections() } }
        }
        .atumSheet(item: $connectionsModel.connecting) { request in
            if let connections = actions.accountConnections {
                AccountPlanConnectSheet(design: design, request: request, makePoll: connections.makePoll) {
                    poll, request, announce in
                    await connectionsModel.follow(poll, request: request, actions: connections, onLanded: announce)
                }
            }
        }
        .accessibilityIdentifier("account.settings." + section.rawValue)
    }

    /// One page per section (desktop `SettingsRevampPane`).
    @ViewBuilder private var pageContent: some View {
        switch section {
        case .general: generalContent
        case .account:
            accountContent
            // Desktop: Sign out, then Delete account… beside it, both neutral,
            // the last thing on the Account page.
            Section {
                signOutButton
                deleteAccountButton
            }
        case .appearance: appearanceContent
        case .notifications: notificationsContent
        case .connections: connectionsContent
        case .devices: devicesContent
        case .privacy:
            ForEach(PrivacyPageSection.order(restoresFirst: restoresFirst), id: \.self) { part in
                privacySection(part)
            }
        case .billing: billingContent
        case .help: helpContent
        case .advanced: advancedContent
        case .chat: chatContent
        case .teamSpace: teamSpaceContent
        case .drive: driveContent
        case .discover: discoverContent
        }
    }

    /// Privacy lists the signed-in devices; Devices & Macs holds this phone
    /// and its approvals, which the same read refreshes.
    private var readsDevices: Bool { section == .privacy || section == .devices }

    /// A row-precise route lands on its row once the page has drawn.
    private func scrollToFocusRow(_ proxy: ScrollViewProxy) async {
        guard let row = callbacks.focusRow else { return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        withMotion(.standard) { proxy.scrollTo(row, anchor: .top) }
        callbacks.rowShown()
    }

    // MARK: Account

    /// Who you are: name and photo (edited in place) and the public handle.
    @ViewBuilder private var accountContent: some View {
        Section {
            AccountProfileHeader(design: design, presentation: presentation, actions: actions,
                                 identifierPrefix: "account.settings.account.profile",
                                 background: .cell, showsHandle: false)
        }

        // Only the directory's @handle, never the Matrix ID's localpart. With
        // the person's own directory calls the row reads, checks and changes
        // it (spec/public-handles/v1); without them, and with no handle read
        // yet (plan SV-4), the read-only row is left out.
        if let handles = actions.publicHandle {
            Section {
                AccountHandleEditor(design: design, actions: handles,
                                    shownHandle: presentation.directoryHandle,
                                    offline: presentation.connection == .offline)
                    .buttonStyle(.borderless)
                    .listRowInsets(EdgeInsets())
                    // A different account starts from nothing: no pending
                    // change, check or notice crosses accounts.
                    .id(handles.accountID)
            }
        } else if let handle = presentation.publicHandle {
            Section {
                statusRow(glyph: .userCircle,
                          title: copy("shared.matrix-alias-copy.copy.title"),
                          value: handle,
                          identifier: "account.settings.account.handle")
                    .textSelection(.enabled)
            }
        }
    }

    /// The desktop recovery key comes last unless this phone must restore
    /// messages before anything else (desktop `recovery_required`).
    private var restoresFirst: Bool {
        AccountRecoverySlot.decide(
            offersHistoryRecovery: presentation.offersHistoryRecovery,
            holdsRecoveryKey: presentation.holdsRecoveryKey
        ) == .restoreMessages
    }

    @ViewBuilder private func privacySection(_ part: PrivacyPageSection) -> some View {
        switch part {
        case .recovery:
            Section {
                Group { recoveryRows }.id(AccountSettingsRow.recoveryKey)
                securityRow
            } header: {
                Text(copy("src.matrix.settings-copy.copy.encryptedMessages"))
            }
        case .devices: signedInDevicesContent
        case .chats: chatsContent
        case .memory: memoryContent
        case .activity: activityContent
        case .reporting: reportingContent
        case .ignored: ignoredContent
        }
    }

    // MARK: Billing & Protons

    /// Desktop's Billing & Protons (`ProtonsPane`): the personal wallet. One
    /// Protons row with the whole-Proton balance and what it pays for (never
    /// a paid/bonus split or a rate), Top up when the Store stream provides
    /// it, then what was bought.
    @ViewBuilder private var billingContent: some View {
        walletContent
        if let openPurchaseHistory = callbacks.openPurchaseHistory {
            Section {
                settingsRow(glyph: .history,
                            title: copy(SettingsIndexCopyKey.purchased),
                            indicator: .push,
                            identifier: "account.settings.billing.purchased",
                            action: openPurchaseHistory)
                    .id(AccountSettingsRow.purchased)
            }
        }
    }

    @ViewBuilder private var walletContent: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s2)))
            : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
        Section {
            layout {
                HStack(spacing: kit.space(.s3)) {
                    ProtonMark(.regular)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        Text(copy("desktop.atum.protons.title"))
                            .font(.body)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(protonsHelp)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("account.settings.protons.balance")
                }
                // ST-5: the one Proton top-up entry (the shared pack sheet), or a
                // host-provided opener. Neither: no button.
                if let openTopUp = callbacks.openTopUp {
                    topUpButton(openTopUp)
                } else {
                    ProtonTopUpEntry(design: design) { present in topUpButton(present) }
                }
            }
            .frame(minHeight: 52)
            settingsRow(glyph: .compass,
                        title: copy("src.matrix.mobile-device-copy.mobileDeviceCopy.uiStore"),
                        indicator: .push,
                        identifier: "account.settings.protons.store",
                        action: callbacks.openStore)
        }
    }

    private func topUpButton(_ action: @escaping () -> Void) -> some View {
        Button(text(.topUp), action: action)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(atum.color(.ink, scheme: scheme))
            .accessibilityIdentifier("account.settings.protons.top-up")
    }

    private var protonsHelp: String {
        // The whole-Proton total in desktop's own balance words
        // (`protons.balance`): the old "left · … and the Store" line named
        // Store beside the Discover row (review r1).
        if let value = store.walletText(locale: design.locale) {
            return copy(AccountSettingsCopy.balanceKey, [.text(value)])
        }
        // Desktop's Protons wording while the wallet is read (`protons.checking`),
        // then its wallet-unavailable line. Totals only: never a paid, earned or
        // bonus figure, and never a rate (owner ruling 1).
        if store.isWalletLoading {
            return copy("desktop.atum.protons.checking")
        }
        return text(.walletUnavailableHelp)
    }

    /// Devices & Macs (desktop `DevicesPane`): this phone, how it is
    /// connected, and its own approvals, then the order the assistants try the
    /// owner's Macs in. macOS permissions are the Mac's own; signed-in
    /// sessions are under Privacy & security.
    @ViewBuilder private var devicesContent: some View {
        Section {
            statusRow(glyph: .deviceMobile,
                      title: UIDevice.current.name,
                      value: thisDeviceTitle + " · " + connectionText,
                      identifier: "account.settings.devices.current")
            // Approve on this iPhone sits with This iPhone: it is this
            // phone's own security setting (UX §4.7).
            if let approvals = actions.phoneApprovals, approvals.showsRow {
                PhoneApprovalSettingsRow(design: design, model: approvals) { showsPhoneApprovals = true }
            }
        } header: {
            Text(thisDeviceTitle)
        }
        if let priority = actions.macPriority {
            WorkMacPrioritySection(design: design, store: priority)
        }
    }

    private var thisDeviceTitle: String {
        text(UIDevice.current.userInterfaceIdiom == .pad ? .thisIPad : .thisIPhone)
    }

    /// The account's signed-in devices come first on Privacy & security
    /// (desktop `PrivacyPane`, row route `signedInDevices`).
    @ViewBuilder private var signedInDevicesContent: some View {
        Section {
            // `signedInDevices` lands on this section's first row in every
            // state, the unavailable reader's row included (review r1).
            if actions.loadDevices != nil {
                otherDeviceRows
            } else {
                capabilityRow(capability: presentation.settingsCapabilities.pairedDevices,
                              glyph: .users,
                              title: text(.otherDevices),
                              identifier: "account.settings.privacy.devices.others")
                    .id(AccountSettingsRow.signedInDevices)
            }
        } header: {
            // With no rows (an empty device list) the header is the target.
            Text(copy("src.matrix.security-copy.copies.devicesTitle"))
                .id(devicesHaveNoRow ? AnyHashable(AccountSettingsRow.signedInDevices)
                                     : AnyHashable("account.settings.privacy.devices.header"))
        } footer: {
            if showsDeviceSignOutHelp {
                footer(copy(SecurityCopyKey.manageHelp))
            }
        }
    }

    private var devicesHaveNoRow: Bool {
        guard actions.loadDevices != nil, case let .loaded(devices) = deviceLoad else { return false }
        return devices.isEmpty
    }

    private var offersDeviceSignOut: Bool { actions.deviceSignOutURL != nil }

    private var showsDeviceSignOutHelp: Bool {
        guard offersDeviceSignOut, case let .loaded(devices) = deviceLoad else { return false }
        return !devices.isEmpty
    }

    /// The account's other devices (desktop `DevicesPanel`): each by the name it
    /// gave itself and when it was last active, never an ID; a spinner while
    /// they load; "Couldn't load your devices." with Try again.
    @ViewBuilder private var otherDeviceRows: some View {
        switch deviceLoad {
        case .loading:
            HStack(spacing: kit.space(.s3)) {
                AtomWait().frame(width: 20, height: 20)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(copy(SecurityCopyKey.loading))
                    .font(.body)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 52)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account.settings.privacy.devices.loading")
            .id(AccountSettingsRow.signedInDevices)
        case .failed:
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s2)))
                : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
            layout {
                Text(copy(SecurityCopyKey.devicesFailed))
                    .font(.body)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("account.settings.privacy.devices.failed")
                Button(copy(SecurityCopyKey.retry)) { Task { await reloadDevices() } }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(atum.color(.ink, scheme: scheme))
                    .accessibilityIdentifier("account.settings.privacy.devices.retry")
            }
            .padding(.leading, Self.glyphColumn + kit.space(.s3))
            .padding(.vertical, kit.space(.s2))
            .frame(minHeight: 52)
            .id(AccountSettingsRow.signedInDevices)
        case let .loaded(devices):
            ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                deviceRow(device, index: index)
                    .id(index == 0 ? AnyHashable(AccountSettingsRow.signedInDevices) : AnyHashable(device.id))
            }
            if deviceSignOutFailed {
                Text(copy(SecurityCopyKey.error))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.glyphColumn + kit.space(.s3))
                    .accessibilityIdentifier("account.settings.privacy.devices.error")
            }
        }
    }

    private func deviceName(_ device: AccountDevice) -> String {
        device.name ?? copy(SecurityCopyKey.otherDevice)
    }

    @ViewBuilder private func deviceRow(_ device: AccountDevice, index: Int) -> some View {
        let name = deviceName(device)
        let seen = device.lastSeen.map {
            copy(SecurityCopyKey.seen, [.text(AccountDeviceSeen.ago($0, locale: design.locale))])
        }
        let content = HStack(spacing: kit.space(.s3)) {
            // Aligned with This iPhone's text; a device's kind is not known.
            Color.clear.frame(width: 28, height: 1)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: name)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let seen {
                    Text(seen)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if offersDeviceSignOut {
                Image(atum.symbol(.logOut))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, kit.space(.s2))
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        let identifier = "account.settings.privacy.devices.other.\(index)"
        if offersDeviceSignOut {
            Button { deviceToSignOut = device } label: { content }
                .buttonStyle(.plain)
                .disabled(deviceSignOutPending)
                .accessibilityLabel(name)
                .accessibilityValue(seen ?? "")
                .accessibilityHint(copy(SecurityCopyKey.revoke))
                .accessibilityIdentifier(identifier)
                // Signing a device out asks here first, then the sign-in server's
                // own page asks again and does it (desktop `manageHelp`). On the
                // row, so the popover points at the device it is about.
                .confirmationDialog(Text(verbatim: name),
                                    isPresented: Binding(get: { deviceToSignOut?.id == device.id },
                                                         set: { if !$0 { deviceToSignOut = nil } }),
                                    titleVisibility: .visible) {
                    Button(copy(SecurityCopyKey.revoke), role: .destructive) { signOut(device) }
                        .accessibilityIdentifier("account.settings.privacy.devices.confirm-sign-out")
                    Button(copy(SecurityCopyKey.cancel), role: .cancel) {}
                } message: {
                    Text(copy(SecurityCopyKey.manageHelp))
                }
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([name, seen].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier(identifier)
        }
    }

    /// Reads the list again; a list already on screen stays while it does.
    private func reloadDevices() async {
        if let approvals = actions.phoneApprovals { Task { await approvals.refresh() } }
        guard let load = actions.loadDevices else { return }
        if case .failed = deviceLoad { deviceLoad = .loading }
        if let devices = await load() {
            deviceLoad = .loaded(devices)
        } else {
            deviceLoad = .failed
        }
    }

    /// Opens the sign-in server's page for ending that device's session, in
    /// the browser, where the person confirms. Nothing is ended from here.
    private func signOut(_ device: AccountDevice) {
        guard let resolve = actions.deviceSignOutURL else { return }
        deviceSignOutPending = true
        deviceSignOutFailed = false
        Task { @MainActor in
            let url = await resolve(device.id)
            deviceSignOutPending = false
            guard let url else {
                deviceSignOutFailed = true
                return
            }
            openURL(url)
        }
    }

    /// The fact that is true for every chat, as on the desktop: where chats are
    /// kept, that end-to-end encryption is per chat, and what it does to memory.
    @ViewBuilder private var chatsContent: some View {
        Section {
            helpRow(glyph: .keyRound,
                    title: text(.chatsStored),
                    help: text(.chatsStoredHelp),
                    value: nil,
                    identifier: "account.settings.privacy.chats")
        } header: {
            header(.chats)
        } footer: {
            footer(text(.encryptionDetail))
        }
    }

    /// Memory is not a toggleable setting on phone: one quiet explanatory row
    /// (with no "Not available yet" badge), the AI consent switch, and the
    /// disclosure footer.
    @ViewBuilder private var memoryContent: some View {
        Section {
            helpRow(glyph: .history,
                    title: text(.remembers),
                    help: text(.remembersHelp),
                    value: nil,
                    identifier: "account.settings.privacy.memory")
            if let consent = actions.aiProviderConsent {
                // REL-B2: the post-sign-in answer, changeable either way.
                Toggle(isOn: Binding(get: { consent.allowed }, set: { consent.set($0) })) {
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        // REL-B4/B2 finalize: a statement-style label and
                        // help that says what On and Off do (`AIConsentText`).
                        Text(AIConsentText.text(design, .settingsTitle))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                        Text(AIConsentText.text(design, .settingsHelp))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                }
                .tint(atum.color(.ink, scheme: scheme))
                .frame(minHeight: 52)
                .accessibilityIdentifier("account.ai-provider-consent")
            }
        } header: {
            header(.memory)
        } footer: {
            footer(text(.memoryDisclosure))
        }
    }

    @ViewBuilder private var activityContent: some View {
        Section {
            Toggle(isOn: Binding(
                get: { shareActivity },
                set: { value in Task { _ = await setShareActivity(value) } }
            )) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(text(.shareActivity))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(text(.shareActivityHelp))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
            }
            .tint(atum.color(.ink, scheme: scheme))
            .frame(minHeight: 52)
            .accessibilityIdentifier("account.share-activity")
        } header: {
            header(.activity)
        }
    }

    /// Privacy & security › Reporting (desktop slice 2 moved diagnostic
    /// consent here from Help): an opted-out install stays off until changed
    /// here.
    @ViewBuilder private var reportingContent: some View {
        Section {
            reportingToggle(glyph: .alertCircle,
                            title: .shareCrashReports,
                            detail: .shareCrashReportsHelp,
                            isOn: crashReportsEnabled,
                            identifier: "account.share-crash-reports",
                            set: setCrashReportsEnabled)
                .id(AccountSettingsRow.reporting)
            reportingToggle(glyph: .globe,
                            title: .shareUsageData,
                            detail: .shareUsageDataHelp,
                            isOn: usageDataEnabled,
                            identifier: "account.share-usage-data",
                            set: setUsageDataEnabled)
        } header: {
            Text(copy(SettingsIndexCopyKey.reporting))
        } footer: {
            footer(text(.reportingFooter))
        }
    }

    /// Always drawn, as on the desktop; the list explains how ignoring works
    /// when it is empty.
    @ViewBuilder private var ignoredContent: some View {
        Section {
            NavigationLink {
                IgnoredPeopleList(design: design, actions: actions)
            } label: {
                HStack(spacing: kit.space(.s3)) {
                    Image(atum.symbol(.eyeOff))
                        .font(.title3.weight(.light))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    Text(copy("src.matrix.moderation-copy.copies.ignoredPeople"))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                }
                .frame(minHeight: 52)
            }
            .accessibilityIdentifier("account.settings.privacy.ignored")
        } footer: {
            footer(copy("src.matrix.moderation-copy.copies.ignoredHow"))
        }
    }

    // MARK: Chat

    /// Desktop's Chat section (`ChatSettingsSection`, settings-screens.tsx:70):
    /// the chats you muted (each opens its chat; mute itself stays in that
    /// chat), the account's notification preferences, then the assistants.
    @ViewBuilder private var chatContent: some View {
        Section {
            if callbacks.mutedChats.isEmpty {
                HStack(spacing: kit.space(.s3)) {
                    Image(atum.symbol(.bellOff))
                        .font(.body)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .frame(width: Self.glyphColumn)
                        .accessibilityHidden(true)
                    Text(copy(SettingsIndexCopyKey.noMutedChats))
                        .font(.body)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 52)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("account.settings.chat.muted.empty")
                .id(AccountSettingsRow.mutedChats)
            } else {
                ForEach(callbacks.mutedChats) { chat in
                    mutedChatRow(chat)
                }
            }
        } header: {
            Text(copy(SettingsIndexCopyKey.mutedChats))
        }

        Section {
            settingsRow(glyph: .bell,
                        title: copy(SettingsIndexCopyKey.notificationPreferences),
                        indicator: .push,
                        identifier: "account.settings.chat.notifications") {
                callbacks.openSection(.notifications)
            }
        } header: {
            Text(copy("desktop.atum.settings.notifications"))
        }

        assistantsContent
    }

    private func mutedChatRow(_ chat: AccountMutedChat) -> some View {
        Button { callbacks.openRoom(chat.row.roomID) } label: {
            HStack(spacing: kit.space(.s3)) {
                HomeAvatar(row: chat.row, size: 36, loadMatrixThumbnail: thumbnailLoader)
                Text(verbatim: chat.row.name)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(atum.symbol(.chevronRight))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: chat.row.name))
        .accessibilityIdentifier("account.settings.chat.muted." + chat.row.roomID)
    }

    /// The one index of assistants, as on the desktop: each assistant with
    /// what it is for and whether it is ready, then the lead line. A ready
    /// assistant opens its own card, where everything about it lives.
    @ViewBuilder private var assistantsContent: some View {
        Section {
            if presentation.assistants.isEmpty {
                Text(text(.assistantPrepared))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, kit.space(.s2))
                    .accessibilityIdentifier("account.settings.assistants.empty")
            } else {
                ForEach(presentation.assistants) { assistant in
                    assistantRow(assistant)
                }
            }
        } header: {
            Text(copy("desktop.atum.roster.assistants"))
        } footer: {
            Text(text(.assistantsLead))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .textCase(nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("account.settings.assistants.lead")
        }
    }

    // MARK: Team Space

    /// Desktop's Team Space section (`TeamSpaceSettingsSection`,
    /// settings-screens.tsx:209): the open company and the settings tabs this
    /// member may open, each opening the company's own sheet on that tab. No
    /// company: one state, and a way into Team Space.
    @ViewBuilder private var teamSpaceContent: some View {
        let summary = callbacks.teamSpace
        if summary.hidden {
            // REL-B1: never listed while hidden (`visibleSections`); nothing to draw.
            EmptyView()
        } else if let name = summary.companyName, !summary.tabs.isEmpty {
            Section {
                statusRow(glyph: .briefcase, title: name, value: nil,
                          identifier: "account.settings.teamSpace.company")
            }
            Section {
                ForEach(summary.tabs, id: \.self) { tab in
                    settingsRow(glyph: companyTabGlyph(tab),
                                title: companyTabTitle(tab),
                                indicator: .push,
                                identifier: "account.settings.teamSpace.tab." + tab.rawValue) {
                        callbacks.openTeamSpace?(tab)
                    }
                }
            } header: {
                Text(copy("shared.matrix-team-space-copy.copy.companySettings"))
            }
        } else {
            Section {
                if let name = summary.companyName {
                    statusRow(glyph: .briefcase, title: name, value: nil,
                              identifier: "account.settings.teamSpace.company")
                } else {
                    statusRow(glyph: .briefcase, title: copy(SettingsIndexCopyKey.noTeamSpace), value: nil,
                              identifier: "account.settings.teamSpace.none")
                }
                if let open = callbacks.openTeamSpace {
                    settingsRow(glyph: .arrowUpRight,
                                title: copy(SettingsIndexCopyKey.openTeamSpace),
                                indicator: .push,
                                identifier: "account.settings.teamSpace.open") { open(nil) }
                }
            }
        }
    }

    private func companyTabTitle(_ tab: CompanySettingsSection) -> String {
        switch tab {
        case .people: copy("src.matrix.team-space.revamp-copy.copy.people")
        case .workspace: copy(SettingsIndexCopyKey.companyWorkspace)
        case .ai: copy("src.matrix.team-space.revamp-copy.copy.ai")
        case .billing: copy("src.matrix.team-space.revamp-copy.copy.billing")
        }
    }

    private func companyTabGlyph(_ tab: CompanySettingsSection) -> AtumGlyph {
        switch tab {
        case .people: .users
        case .workspace: .briefcase
        case .ai: .sparkles
        case .billing: .history
        }
    }

    // MARK: Drive

    /// Desktop's Drive section (`DriveSettingsSection`, settings-screens.tsx:275):
    /// the toolbar's own View and Group by, on the same keys. Sorting stays
    /// in Drive. The phone has Grid and List only.
    @ViewBuilder private var driveContent: some View {
        let drive = DriveCopy(design: design)
        Section {
            Picker(selection: $driveLayout) {
                Text(drive.gridView).tag(DriveLayout.icons.rawValue)
                Text(drive.listView).tag(DriveLayout.list.rawValue)
            } label: {
                Text(drive.viewMode).foregroundStyle(atum.color(.ink, scheme: scheme))
            }
            .pickerStyle(.menu)
            .tint(atum.color(.soft, scheme: scheme))
            .frame(minHeight: 52)
            .sensoryFeedback(.selection, trigger: driveLayout)
            .accessibilityIdentifier("account.settings.drive.view")
            Picker(selection: $driveGroupBy) {
                ForEach(DriveGroupBy.allCases, id: \.self) { choice in
                    Text(drive.groupChoice(choice)).tag(choice.rawValue)
                }
            } label: {
                Text(drive.groupTitle).foregroundStyle(atum.color(.ink, scheme: scheme))
            }
            .pickerStyle(.menu)
            .tint(atum.color(.soft, scheme: scheme))
            .frame(minHeight: 52)
            .sensoryFeedback(.selection, trigger: driveGroupBy)
            .accessibilityIdentifier("account.settings.drive.group")
        }
    }

    // MARK: Discover

    /// Desktop's Store section (`StoreSettingsSection`, settings-screens.tsx:338),
    /// named Discover: Purchased items opens Discover's own list; money is the
    /// personal wallet in Billing & Protons.
    @ViewBuilder private var discoverContent: some View {
        Section {
            if let openStorePurchased = callbacks.openStorePurchased {
                settingsRow(glyph: .history,
                            title: copy(SettingsIndexCopyKey.purchased),
                            indicator: .push,
                            identifier: "account.settings.discover.purchased",
                            action: openStorePurchased)
            }
            settingsRow(glyph: .sparkles,
                        title: AccountSettingsCopy.sectionTitle(.billing, design: design),
                        indicator: .push,
                        identifier: "account.settings.discover.billing") {
                callbacks.openSection(.billing)
            }
        }
    }

    // MARK: General

    /// Desktop's General (`GeneralPane`, owner amendment): the version first
    /// (the App Store delivers updates), then App language, which iOS owns
    /// for each app. Open at login is a macOS login item and stays on the Mac.
    @ViewBuilder private var generalContent: some View {
        Section {
            statusRow(glyph: .fileText,
                      title: copy("src.matrix.updates.copy.copy.currentVersion",
                                  [.text(presentation.version)]),
                      value: nil,
                      identifier: "account.version")
                .textSelection(.enabled)
                .id(AccountSettingsRow.update)
        } header: {
            Text(copy("desktop.atum.settings.about"))
        }

        Section {
            settingsRow(glyph: .globe,
                        title: copy(SettingsIndexCopyKey.appLanguage),
                        value: languageName,
                        indicator: .external,
                        identifier: "account.settings.general.language",
                        action: actions.openAppSettings)
                .id(AccountSettingsRow.language)
        } header: {
            Text(copy("desktop.atum.account.language"))
        }
    }

    // MARK: Appearance

    /// Desktop's Appearance: System, Light or Dark, and text size (iOS
    /// Dynamic Type owns the size).
    @ViewBuilder private var appearanceContent: some View {
        Section {
            appearanceRow
            disabledRow(glyph: .fileText,
                        title: copy("desktop.atum.settings.textSize"),
                        value: text(.usesIOSSettings),
                        identifier: "account.settings.appearance.text-size")
        } header: {
            Text(copy("src.matrix.settings-copy.copy.display"))
        }
    }

    // MARK: Notifications

    /// Desktop's Notifications: delivery first. iOS owns the permission,
    /// sound and banners, so the row opens iOS Settings once asked.
    @ViewBuilder private var notificationsContent: some View {
        Section {
            settingsRow(glyph: .bell,
                        title: copy("src.matrix.settings-copy.copy.notifications"),
                        value: notificationValue,
                        indicator: .external,
                        identifier: "account.settings.notifications.permission",
                        action: callbacks.notificationTapped)
            NavigationLink {
                VoiceCaptureSettingsPage(design: design, model: voiceCaptureModel)
            } label: {
                VoiceCaptureRowLabel(design: design, summary: voiceCaptureModel.summary, drawsChevron: false)
            }
            .accessibilityIdentifier("account.settings.voiceCapture")
            .listRowBackground(atum.kitColor(.surface, scheme: scheme))
            .id(AccountSettingsRow.voiceCapture)
        } header: {
            Text(copy("src.matrix.settings-copy.copy.notifications"))
        } footer: {
            footer(text(.opensIOSSettings))
        }
    }

    // MARK: Connections

    private func reloadConnections() async {
        guard let connections = actions.accountConnections else { return }
        await connectionsModel.reload(connections)
    }

    /// Desktop's Connections (#106): every plan and the OpenCode Go key, the
    /// data and tools every assistant has, then Google and the apps used in
    /// your chats. Work on this Mac, browser logins and this Mac's switch are
    /// the Mac's own and stay there. Without the account read wired, the
    /// subscription row stays neutral with no placeholder status text.
    @ViewBuilder private var connectionsContent: some View {
        if let connections = actions.accountConnections {
            AccountConnectionsSections(design: design, actions: connections, model: connectionsModel)
        } else {
            Section {
                helpRow(glyph: .sparkles,
                        title: text(.yourSubscription),
                        help: text(.subscriptionHelp),
                        value: nil,
                        identifier: "account.settings.connections.subscription")
                    // `aiPlans` lands here while the account read is not wired.
                    .id(AccountSettingsRow.plans)
            } header: {
                Text(copy("src.matrix.model-picker-copy.COPY.subscriptions"))
            }
        }

        // REL-B1: Google appears once its phone adapter is live. Until then
        // the row would only say "Not available yet", so it is not drawn. The
        // Apps row had no adapter at all and is gone (App Review 2.1).
        // B-S3: the live row, wherever the host passes the account's store.
        if let google = actions.googleConnection {
            GoogleConnectionSection(design: design, store: google)
                .id(ObjectIdentifier(google))
        } else if AccountSettingsCapabilityStatus(presentation.settingsCapabilities.google) == .live {
            Section {
                statusRow(glyph: .globe, title: text(.google), value: nil,
                          identifier: "account.settings.connections.google")
            } header: {
                header(.google)
            }
        }
    }

    // MARK: Help

    /// Desktop's Help (`HelpPane`): reaching a person, then the fine print.
    /// The version lives in General and the reports in Privacy › Reporting.
    @ViewBuilder private var helpContent: some View {
        Section {
            if callbacks.founderContactAvailable {
                settingsRow(glyph: .mail,
                            // Desktop: "Founder" under the section's "Contact us".
                            title: copy("src.matrix.founder.founder-copy.FOUNDER_COPY.name"),
                            indicator: .push,
                            identifier: "account.settings.help.contact") {
                    Task { @MainActor in
                        switch MobileFounderPolicy.contactAction(
                            founderDraftAvailable: callbacks.founderDraftAvailable
                        ) {
                        case .openDraft:
                            // Nothing exists yet: the draft opens, and its first message
                            // makes the room and its one invitation.
                            callbacks.openFounderDraft()
                        case .contactFounder:
                            guard let roomID = await callbacks.contactFounder() else { return }
                            callbacks.openFounderRoom(roomID)
                        }
                    }
                }
            } else {
                // Desktop: "Email support" when no Founder is reachable.
                settingsRow(glyph: .mail,
                            title: copy("src.matrix.founder.founder-copy.FOUNDER_COPY.emailSupport"),
                            value: AccountSupportMail.mailbox,
                            indicator: .external,
                            identifier: "account.settings.help.contact") {
                    let subject = copy("src.matrix.founder.founder-copy.FOUNDER_COPY.emailSubject")
                    if let url = AccountSupportMail.url(subject: subject) { openURL(url) }
                }
            }
        } header: {
            Text(copy("src.matrix.founder.founder-copy.FOUNDER_COPY.contactTitle"))
        }

        Section {
            settingsRow(glyph: .fileText,
                        title: copy("src.matrix.legal-copy.copy.legal"),
                        indicator: .push,
                        identifier: "account.settings.help.legal",
                        action: callbacks.openLegal)
        }
    }

    // MARK: Advanced

    /// Desktop's Advanced keeps the technical corner (model setup, repair,
    /// identity checks), all about a local runtime the phone does not have.
    /// The phone's own diagnostic is how it is connected right now.
    @ViewBuilder private var advancedContent: some View {
        Section {
            statusRow(glyph: .deviceMobile,
                      title: thisDeviceTitle,
                      value: connectionText,
                      identifier: "account.settings.advanced.connection")
        } header: {
            Text(copy("src.matrix.settings-copy.copy.troubleshooting"))
        }
    }

    @ViewBuilder private var recoveryRows: some View {
        switch AccountRecoverySlot.decide(
            offersHistoryRecovery: presentation.offersHistoryRecovery,
            holdsRecoveryKey: presentation.holdsRecoveryKey
        ) {
        case .restoreMessages:
            settingsRow(glyph: .history,
                        title: copy("src.matrix.chat-copy.copies.restoreMessages"),
                        indicator: .push,
                        identifier: "account.settings.privacy.restore",
                        action: callbacks.restoreMessages)
        case .recoveryKey:
            // Desktop `RecoveryRow`: the key's name and "On".
            settingsRow(glyph: .keyRound,
                        title: copy("src.matrix.security-copy.copies.recoveryTitle"),
                        value: copy(SecurityCopyKey.recoveryOn),
                        indicator: .push,
                        identifier: "account.settings.privacy.recovery-key",
                        action: callbacks.openRecoveryKey)
        case nil:
            // On, or Not set up, as the desktop says; pre-sync/unknown stays
            // quiet (`nil`) rather than showing placeholder status copy.
            disabledRow(glyph: .keyRound,
                        title: copy("src.matrix.security-copy.copies.recoveryTitle"),
                        value: recoveryStatusText,
                        identifier: "account.settings.privacy.recovery-unavailable")
        }
    }

    /// The deliberate entry to verification, the recovery key and Private.
    @ViewBuilder private var securityRow: some View {
        if let openSecurity = callbacks.openSecurity {
            settingsRow(glyph: .shield,
                        title: SecurityCopy(design: design).text(.securityTitle),
                        indicator: .push,
                        identifier: "account.settings.privacy.security",
                        action: openSecurity)
        }
    }

    private var recoveryStatusText: String? {
        switch presentation.recoveryStatus {
        case .on: copy(SecurityCopyKey.recoveryOn)
        case .off: copy(SecurityCopyKey.recoveryOff)
        case .unknown: nil
        }
    }

    private var signOutButton: some View {
        Button(action: callbacks.beginSignOut) {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.logOut))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(copy("desktop.dm.signOut"))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer()
                if checkingSignOut || presentation.signOutInProgress {
                    AtomWait().frame(width: 20, height: 20)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(checkingSignOut || presentation.signOutInProgress)
        .accessibilityIdentifier("account.sign-out")
    }

    /// Desktop `MatrixDeleteAccount`: a neutral action that asks first, then
    /// drafts the deletion request to Atum's privacy mailbox.
    private var deleteAccountButton: some View {
        Button { deletesAccount = true } label: {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.trash))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(copy("src.matrix.legal-copy.copy.deleteAccountAction"))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer()
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.delete-account")
    }

    @ViewBuilder private func assistantRow(_ assistant: AccountAssistantSummary) -> some View {
        // Desktop: the role, then a state only while the assistant is not ready.
        let state = assistant.isReady || assistant.isCachedDisplay ? nil : text(.assistantPreparing)
        let detail = [assistant.title, state].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let opens = assistant.isReady && callbacks.assistantCard != nil
        let content = HStack(spacing: kit.space(.s3)) {
            HomeAvatar(row: assistant.homeRow, size: 36, loadMatrixThumbnail: thumbnailLoader)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: assistant.name)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if opens {
                Image(atum.symbol(.chevronRight))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        if opens {
            Button { openedAssistant = assistant } label: { content }
                .buttonStyle(.plain)
                .accessibilityLabel(text(.openAssistant) + ": " + assistant.name)
                .accessibilityValue(detail)
                .accessibilityIdentifier("account.settings.assistant." + assistant.roomID)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(assistant.name)
                .accessibilityValue(detail)
                .accessibilityIdentifier("account.settings.assistant." + assistant.roomID)
        }
    }

    /// Home's own thumbnail loader, so an assistant wears the same photo here.
    private var thumbnailLoader: ((String, Int) async -> Data?)? {
        actions.loadAvatarThumbnail.map { load in { uri, side in await load(uri, side) } }
    }

    private func capabilityRow(capability: AccountSettingsCapability,
                               glyph: AtumGlyph,
                               title: String,
                               identifier: String) -> some View {
        statusRow(glyph: glyph, title: title,
                  value: capabilityMessage(capability), identifier: identifier)
    }

    /// Nil except while loading: never render "Not available yet" on Settings rows
    /// (APPSTORE-2 #3 / OPT-3 P1 #1).
    private func capabilityMessage(_ capability: AccountSettingsCapability) -> String? {
        switch capability {
        case .unknown: copy("desktop.common.loading")
        case .unavailable, .available: nil
        }
    }

    /// How this phone is connected right now, in the desktop's own words for
    /// the same states (connected, connecting, offline, not connected).
    private var connectionText: String {
        switch presentation.connection {
        case .ready: copy("src.matrix.copy.copies.ready")
        case .connecting: copy("src.matrix.copy.copies.connecting")
        case .offline: copy("src.matrix.copy.copies.offline")
        case .error: copy("src.matrix.copy.copies.enrollmentAbsent")
        }
    }

    private var notificationValue: String? {
        switch notificationState {
        case .unknown, .notDetermined: nil
        case .on: copy("src.matrix.mobile-copy.mobilePhoneCopy.notificationsOn")
        case .off: copy("src.matrix.mobile-copy.mobilePhoneCopy.notificationsOff")
        }
    }

    private var languageName: String {
        let locale = Locale(identifier: design.locale)
        return locale.localizedString(forIdentifier: design.locale)
            ?? locale.localizedString(forLanguageCode: design.locale)
            ?? design.locale
    }

    /// Desktop's General › Look › Appearance: System, Light or Dark, as one
    /// segmented control under the title. It applies at once, to the whole
    /// app (`LiveAppearanceApplier`), and is kept on this phone.
    private var appearanceRow: some View {
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.sun))
                    .font(.title3.weight(.light))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                Text(copy(AtumAppearance.titleKey))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            }
            Picker(copy(AtumAppearance.titleKey), selection: $appearance) {
                ForEach(AtumAppearance.allCases) { mode in
                    Text(copy(mode.copyKey))
                        .tag(mode.rawValue)
                        .accessibilityIdentifier("account.settings.appearance.mode." + mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("account.settings.appearance.mode")
            .sensoryFeedback(.selection, trigger: appearance)
        }
        .padding(.vertical, kit.space(.s2))
        .listRowBackground(atum.kitColor(.surface, scheme: scheme))
    }

    private func reportingToggle(glyph: AtumGlyph,
                                 title: AccountSettingsText,
                                 detail: AccountSettingsText,
                                 isOn: Bool,
                                 identifier: String,
                                 set: @escaping @MainActor (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) {
            HStack(alignment: .top, spacing: kit.space(.s3)) {
                Image(atum.symbol(glyph))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(text(title))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(text(detail))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(atum.color(.ink, scheme: scheme))
        .frame(minHeight: 52)
        .accessibilityIdentifier(identifier)
    }

    private func settingsRow(glyph: AtumGlyph,
                             title: String,
                             value: String? = nil,
                             indicator: AtumSettingsRow.Indicator? = nil,
                             identifier: String,
                             action: @escaping () -> Void) -> some View {
        AtumSettingsRow(glyph: glyph, title: title, value: value,
                        indicator: indicator, identifier: identifier, action: action)
    }

    private func statusRow(glyph: AtumGlyph,
                           title: String,
                           value: String?,
                           identifier: String) -> some View {
        HStack(spacing: kit.space(.s3)) {
            Image(atum.symbol(glyph))
                .font(.body)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(width: 28)
                .accessibilityHidden(true)
            if dynamicTypeSize.isAccessibilitySize {
                stackedStatus(title, value)
            } else {
                // One line when title and value both fit; otherwise the value
                // goes under the title instead of truncating either of them.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: kit.space(.s2)) {
                        statusTitle(title).fixedSize()
                        Spacer(minLength: 8)
                        if let value, !value.isEmpty {
                            Text(value)
                                .font(.body)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    stackedStatus(title, value)
                }
            }
        }
        .frame(minHeight: 52)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, value].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
    }

    private func disabledRow(glyph: AtumGlyph,
                             title: String,
                             value: String?,
                             identifier: String) -> some View {
        statusRow(glyph: glyph, title: title, value: value, identifier: identifier)
    }

    /// A row with a quiet second line under its title, and an optional status
    /// at the end (desktop `SettingsRow` with `help` and a status control).
    private func helpRow(glyph: AtumGlyph,
                         title: String,
                         help: String,
                         value: String?,
                         identifier: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
            Image(atum.symbol(glyph))
                .font(.body)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                statusTitle(title)
                Text(help)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if let value, !value.isEmpty, dynamicTypeSize.isAccessibilitySize {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let value, !value.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 140, alignment: .trailing)
            }
        }
        .padding(.vertical, kit.space(.s2))
        .frame(minHeight: 52)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, help, value].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)
    }

    private func stackedStatus(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            statusTitle(title)
            if let value, !value.isEmpty {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, kit.space(.s1))
    }

    private func statusTitle(_ value: String) -> some View {
        Text(value)
            .font(.body)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
    }

    private func header(_ value: AccountSettingsText) -> some View {
        Text(text(value))
    }

    private func footer(_ value: String) -> some View {
        Text(value)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .textCase(nil)
    }

    private func text(_ key: AccountSettingsText) -> String {
        AccountSettingsCopy.text(key, design: design)
    }

    private func copy(_ key: String,
                      _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key, arguments: arguments)
    }
}

/// Desktop `security-copy.ts` words for devices and recovery (all exported).
enum SecurityCopyKey {
    private static let prefix = "src.matrix.security-copy.copies."
    static let loading = prefix + "loading"
    static let devicesFailed = prefix + "devicesFailed"
    static let retry = prefix + "retry"
    static let otherDevice = prefix + "otherDevice"
    static let seen = prefix + "seen"
    static let revoke = prefix + "revoke"
    static let manageHelp = prefix + "manageHelp"
    static let cancel = prefix + "cancel"
    static let error = prefix + "error"
    static let recoveryOn = prefix + "recoveryOn"
    static let recoveryOff = prefix + "recoveryOff"

    static let all = [loading, devicesFailed, retry, otherDevice, seen, revoke, manageHelp,
                      cancel, error, recoveryOn, recoveryOff]
}

extension AccountAssistantSummary {
    /// The row Home would draw for this assistant, so the avatar is Home's.
    var homeRow: HomeRow {
        HomeRow(id: roomID, kind: isAtum ? .atum : .assistant, name: name,
                avatarURL: avatarURL, matrixAvatarURL: matrixAvatarURL,
                avatarSHA256: avatarSHA256)
    }
}

@MainActor
enum AccountSettingsCopy {
    static func text(_ key: AccountSettingsText, design: LiveDesign) -> String {
        // REL-B4/B2 finalize: the usage-data help names who receives the
        // data (PostHog), here and on the welcome screen.
        if key == .shareUsageDataHelp { return AIConsentText.text(design, .usageDataHelp) }
        return key.resolved(locale: design.locale) { exportKey in
            design.copy.contains(exportKey) ? design.text(exportKey) : nil
        }
    }

    /// Billing & Protons' balance line: desktop's whole-Proton balance words
    /// (`%1$@` is the formatted total). Never a split and never a rate.
    static let balanceKey = "desktop.atum.protons.balance"

    static func sectionTitle(_ section: AccountSettingsSectionID,
                             design: LiveDesign) -> String {
        switch section.title(isPad: UIDevice.current.userInterfaceIdiom == .pad) {
        case let .exported(key): design.text(key)
        case let .owed(key): text(key, design: design)
        }
    }
}

/// Settings › Account › Public handle (`spec/public-handles/v1`), the
/// person's counterpart of the assistant card's `AssistantHandleEditor`: the
/// handle the directory holds with Change, or "No handle yet" with Choose; a
/// field checked once typing pauses; Save asks to confirm, then claims a
/// first handle or renames the one shown. The platform decides availability,
/// reserved names, ownership and the rolling 30-day rule; this only shows
/// what it answers. The handle is an alias over the permanent Matrix ID: it
/// is not the sign-in name and not the display name.
struct AccountHandleEditor: View {
    let design: LiveDesign
    let actions: AccountHandleActions
    /// The handle the app already knows (the verified-handle cache), shown
    /// until this editor's own `current` read answers. Change waits for it.
    let shownHandle: String?
    let offline: Bool

    @State private var current: NativeHandle?
    @State private var loaded = false
    @State private var readFailed = false
    @State private var editing = false
    @State private var raw = ""
    @State private var checked: AssistantHandleCheckState?
    /// Moves to check the same typing again (after a conflict re-read).
    @State private var checkRound = 0
    /// A spent check budget (429): no check is sent before this.
    @State private var checksPausedUntil: Date?
    /// A rename refused as too soon: no rename is offered before this.
    @State private var renameAvailableAt: Date?
    @State private var busy = false
    @State private var saved = false
    @State private var notice: AccountHandleNotice?
    @State private var confirming: AccountHandleChange?
    @Environment(\.colorScheme) private var scheme

    /// A confirmed change whose answer was lost, kept by the model (on disk,
    /// per account) so it survives this editor, the sheet and a relaunch. It
    /// is resent exactly as it was (same request ID and body) only by Retry.
    private var unanswered: AccountHandleChange? { actions.pending }
    /// This editor or another one (a reopened sheet) is waiting on a change.
    private var working: Bool { busy || actions.sending }

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: AssistantHandleCopy { AssistantHandleCopy(design: design) }

    private var full: String { PersonHandleRules.typed(raw) }
    private var localProblem: AgentHandleRules.Problem? {
        full.isEmpty ? nil : PersonHandleRules.localProblem(full)
    }
    private var unchanged: Bool { current?.rawValue == full }
    private var available: Bool {
        localProblem == nil && checked?.handle == full && checked?.problem == nil && checked?.failed == false
    }
    private var renameWaiting: Bool {
        guard current != nil, let renameAvailableAt else { return false }
        return renameAvailableAt > Date()
    }
    private var canSave: Bool {
        loaded && !working && !offline && editing && available && !unchanged && unanswered == nil
            && !renameWaiting && !actions.ledgerUnavailable
    }
    private var shownValue: String? {
        if loaded { return current.map { "@" + $0.rawValue } }
        return MatrixPersonName.validHandle(shownHandle).map { "@" + $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if editing {
                editor
            } else {
                summary
            }
            if let notice {
                noticeRow(notice)
            }
            if unanswered != nil {
                pendingRow
            }
        }
        .task { await load() }
        .task(id: full + "#" + String(checkRound)) { await check() }
        .alert(confirmTitle, isPresented: confirmBinding, presenting: confirming) { change in
            Button(copy.text("cancel"), role: .cancel) { confirming = nil }
            Button(change.isRename ? copy.text("renameConfirm") : copy.text("claimConfirm")) { send(change) }
                .accessibilityIdentifier("account.settings.account.handle.confirm")
        } message: { change in
            Text(confirmText(change))
        }
    }

    // MARK: Rows

    private var summary: some View {
        HStack(alignment: .top, spacing: kit.space(.s3)) {
            Image(atum.symbol(.userCircle))
                .font(.body)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(width: 28, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: kit.space(.s2)) { summaryLabel; Spacer(minLength: kit.space(.s2)); summaryControls }
                    VStack(alignment: .leading, spacing: kit.space(.s2)) { summaryLabel; summaryControls }
                }
                if saved {
                    Label(copy.text("saved"), image: atum.symbol(.checkCircle))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityIdentifier("account.settings.account.handle.saved")
                }
                Text(copy.text("help"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.vertical, kit.space(.s3))
    }

    private var summaryLabel: some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(copy.text("title"))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            if let shownValue {
                Text(verbatim: shownValue)
                    .font(.footnote.monospaced())
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("account.settings.account.handle")
            } else if loaded {
                Text(copy.text("none"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityIdentifier("account.settings.account.handle.none")
            } else {
                Text(copy.text("loading"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
        }
    }

    private var summaryControls: some View {
        Button(loaded && current == nil ? copy.text("choose") : copy.text("change")) { startEditing() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!loaded || readFailed || offline || working || unanswered != nil)
            .accessibilityIdentifier("account.settings.account.handle.edit")
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(copy.text("title"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
            HStack(spacing: 0) {
                Text(verbatim: "@")
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
                TextField(copy.text("handle"), text: $raw)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.done)
                    .onSubmit(ask)
                    .disabled(working)
                    .accessibilityLabel(copy.text("title"))
                    .accessibilityIdentifier("account.settings.account.handle.field")
            }
            .padding(.horizontal, kit.space(.s3))
            .frame(minHeight: 44)
            .background(atum.color(.ground, scheme: scheme),
                        in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
            statusLine
            HStack(spacing: kit.space(.s3)) {
                Spacer(minLength: 0)
                Button(copy.text("cancel")) { stopEditing() }
                    .disabled(working)
                    .accessibilityIdentifier("account.settings.account.handle.cancel")
                Button(copy.text("save")) { ask() }
                    .buttonStyle(.borderedProminent)
                    .tint(atum.color(.ink, scheme: scheme))
                    .foregroundStyle(atum.color(.onInk, scheme: scheme))
                    .disabled(!canSave)
                    .accessibilityIdentifier("account.settings.account.handle.save")
            }
        }
        .padding(kit.space(.s4))
    }

    @ViewBuilder private var statusLine: some View {
        if let status {
            Text(status)
                .font(.footnote)
                .foregroundStyle(statusIsProblem
                    ? atum.color(.danger, scheme: scheme) : atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("account.settings.account.handle.status")
        } else if current != nil {
            Text(copy.text("rule"))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String? {
        guard !full.isEmpty else { return nil }
        if unchanged { return copy.text("current") }
        if let localProblem { return copy.problem(localProblem) }
        guard let checked, checked.handle == full else {
            return checksPaused ? nil : copy.text("checking")
        }
        if checked.failed { return nil }
        if let problem = checked.problem { return copy.problem(problem) }
        return copy.text("available", [.text(full)])
    }

    private var statusIsProblem: Bool {
        guard !unchanged else { return false }
        return localProblem != nil || (checked?.handle == full && checked?.problem != nil)
    }

    private var checksPaused: Bool {
        guard let checksPausedUntil else { return false }
        return checksPausedUntil > Date()
    }

    private func noticeRow(_ notice: AccountHandleNotice) -> some View {
        HStack(spacing: kit.space(.s2)) {
            Text(verbatim: noticeText(notice))
                .font(.footnote)
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: kit.space(.s2))
            Button(copy.text("refresh")) { Task { await refresh() } }
                .font(.footnote.weight(.semibold))
                .disabled(working)
                .accessibilityIdentifier("account.settings.account.handle.refresh")
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.bottom, kit.space(.s3))
        .accessibilityIdentifier("account.settings.account.handle.failure")
    }

    private func noticeText(_ notice: AccountHandleNotice) -> String {
        switch notice {
        case let .copy(key): return copy.text(key)
        case let .tooSoon(date):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: design.locale)
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return copy.text("tooSoon", [.text(formatter.string(from: date))])
        }
    }

    private var pendingRow: some View {
        HStack(spacing: kit.space(.s2)) {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(copy.text("pending"))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                if let unanswered {
                    Text(verbatim: copy.text("target") + ": " + copy.text("person") + " · @" + unanswered.handle.rawValue)
                        .font(.caption)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: kit.space(.s2))
            Button(copy.text("retry")) { if let unanswered { send(unanswered, resending: true) } }
                .font(.footnote.weight(.semibold))
                .disabled(offline || working)
                .accessibilityIdentifier("account.settings.account.handle.retry")
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.bottom, kit.space(.s3))
        .accessibilityIdentifier("account.settings.account.handle.pending")
    }

    // MARK: Confirm

    private var confirmBinding: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    private var confirmTitle: String {
        confirming?.isRename == true ? copy.text("renameTitle") : copy.text("claimTitle")
    }

    /// Before a rename: the old handle is kept for the person for 30 days and
    /// the next change is possible after 30 days (consumer rules).
    private func confirmText(_ change: AccountHandleChange) -> String {
        switch change {
        case let .claim(request):
            return copy.text("claimTextSelf", [.text(request.handle.rawValue)])
        case let .rename(request):
            return copy.text("renameTextSelf", [.text(request.from.rawValue), .text(request.handle.rawValue)])
        }
    }

    // MARK: Work

    private func startEditing() {
        raw = current?.rawValue ?? ""
        checked = nil
        notice = nil
        saved = false
        editing = true
    }

    private func stopEditing() {
        editing = false
        raw = ""
        checked = nil
    }

    /// The strict `current` read: a handle or none. A failed read is never
    /// "no handle"; it leaves Change off and offers Refresh.
    /// Reads run on the model's lane after any change still out (from this
    /// editor or one closed since), so they never show the handle from before
    /// it. A kept change the directory already shows is cleared there.
    @MainActor private func load(force: Bool = false) async {
        guard !loaded || force else { return }
        // The kept change from an earlier editor or launch: shown with Retry,
        // never sent by itself.
        actions.restore()
        do {
            current = try await actions.current()
            readFailed = false
            if force { notice = nil }
        } catch {
            readFailed = true
            notice = AccountHandleNotice.after(error, renaming: false, now: Date())
        }
        loaded = true
    }

    /// Refresh: read `current` again and, when the advisory check for what
    /// is typed failed, ask about that same handle again (the check task's
    /// identity would not change by itself). A spent budget still waits.
    @MainActor private func refresh() async {
        guard !checksPaused else { return }
        await load(force: true)
        if AccountHandleRefresh.rechecks(editing: editing, typed: full, checkedHandle: checked?.handle,
                                         checkFailed: checked?.failed == true) {
            checked = nil
            checkRound += 1
        }
    }

    /// One advisory check once typing pauses, only for a well-formed handle
    /// that differs from the current one, and none while a check budget is
    /// spent. The answer is kept with the handle it was for.
    @MainActor private func check() async {
        guard editing, !full.isEmpty, localProblem == nil, !unchanged, !checksPaused,
              let handle = try? NativeHandle(full) else { return }
        do { try await Task.sleep(for: AssistantHandleCheckState.pause) } catch { return }
        do {
            let answer = try await actions.check(handle)
            guard !Task.isCancelled, full == handle.rawValue else { return }
            checked = AssistantHandleCheckState(handle: handle.rawValue,
                                                problem: AgentHandleRules.checkProblem(answer.code?.rawValue),
                                                failed: false)
        } catch {
            guard !Task.isCancelled, full == handle.rawValue else { return }
            if let pause = AccountHandleNotice.checkPause(after: error) {
                checksPausedUntil = Date().addingTimeInterval(pause)
            }
            checked = AssistantHandleCheckState(handle: handle.rawValue, problem: nil, failed: true)
            notice = AccountHandleNotice.after(error, renaming: false, now: Date())
        }
    }

    /// Builds the change with a fresh request ID and asks to confirm. The
    /// same change (ID and body) is what a lost answer later resends.
    private func ask() {
        guard canSave, let handle = try? NativeHandle(full),
              let requestID = try? NativeID(UUID().uuidString.lowercased()) else { return }
        if let current {
            guard let request = try? PersonAliasRenameRequest(handle: handle, from: current,
                                                              requestId: requestID) else { return }
            confirming = .rename(request)
        } else {
            confirming = .claim(PersonAliasClaimRequest(handle: handle, requestId: requestID))
        }
    }

    /// Sends a confirmed change through the model, which keeps it on disk
    /// first and clears it once its answer is known. The editor may close
    /// meanwhile; the change still finishes, in order.
    private func send(_ change: AccountHandleChange, resending: Bool = false) {
        confirming = nil
        guard !working else { return }
        busy = true
        notice = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                if resending {
                    current = try await actions.retry()
                } else {
                    current = try await actions.change(change)
                }
                loaded = true
                readFailed = false
                saved = true
                stopEditing()
            } catch {
                let shown = AccountHandleNotice.after(error, renaming: change.isRename, now: Date())
                notice = shown
                if case let .tooSoon(date) = shown { renameAvailableAt = date }
                // Answered, but the handle it left could not be read (a
                // replay's follow-up `current` failed): Change waits for Refresh.
                if actions.pending == nil, !(error is AccountHandleChangeFailure),
                   AccountHandleNotice.leavesChangeUnanswered(error) {
                    readFailed = true
                }
                // Taken since the check, or the handle changed elsewhere:
                // read `current` again so the next change starts from it.
                if AgentAliasRefusal.from(error) == .conflict {
                    checked = nil
                    await load(force: true)
                    notice = shown
                    checkRound += 1
                }
            }
        }
    }
}
