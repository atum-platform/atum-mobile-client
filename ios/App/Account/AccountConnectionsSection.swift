import AtumChat
import AtumDesign
import AtumNativeAPI
import ContactsUI
import Observation
import SwiftUI
import UIKit

struct AccountConnectionsActions {
    struct Scope: Equatable, Hashable {
        let generation: UInt64
        let client: ObjectIdentifier?
    }

    var scope = Scope(generation: 0, client: nil)
    var isCurrent: @MainActor () -> Bool = { true }
    let read: @MainActor () async -> AccountConnections?
    let readReadiness: @MainActor () async -> WorkPlanReadinessRead
    let makePoll: AccountPlanPollFactory
    /// The owner's account consent for one plan (desktop `readPlanConsent`):
    /// true while the owner's assistants use it; nil when it could not be read.
    var readConsent: (@MainActor (AccountPlan) async -> Bool?)?
    /// Stop using (desktop `revokePlanConsent`): true once the platform
    /// recorded the plan off on every Mac.
    var revokeConsent: (@MainActor (AccountPlan) async -> Bool)?
    /// The owner's account-wide Work consent (REQ-WORK-CONSENT-UX-01). Each
    /// returns the server's record, or nil when the call failed.
    var readAccountConsent: (@MainActor () async -> WorkAccountConsentRecord?)?
    /// On, optionally resuming one individually paused plan.
    var setAccountConsent: (@MainActor (_ alsoWhenScheduled: Bool, _ resumePlan: WorkAccountConsentRecord.Plan?)
        async -> WorkAccountConsentRecord?)?
    var revokeAccountConsent: (@MainActor () async -> WorkAccountConsentRecord?)?
}

typealias AccountPlanPollFactory = @MainActor () -> AccountPlanPoll

struct AccountPlanLanding {
    let readiness: WorkPlanReadiness?
    let registry: AccountConnections?
}

/// Both reads use the session the sheet opened with and never rotate the grant.
@MainActor
struct AccountPlanPoll {
    let isCurrent: @MainActor () -> Bool
    let readReadiness: @MainActor () async -> WorkPlanReadinessRead
    let readRegistry: @MainActor () async -> AccountConnections?

    func follow(_ request: AccountPlanConnectRequest,
                onReadiness: @MainActor (WorkPlanReadiness) -> Void = { _ in },
                onRegistry: @MainActor (AccountConnections) -> Void = { _ in },
                latestReadiness: @MainActor (WorkPlanReadiness?) -> WorkPlanReadiness? = { $0 },
                onLanded: @MainActor (AccountPlanLanding) -> Bool) async -> Bool {
        guard isCurrent(), !Task.isCancelled else { return false }
        // Each read can take the stored bearer before the other spends its validity margin.
        async let registryRead = readRegistry()
        let result = await readReadiness()
        guard isCurrent(), !Task.isCancelled else { return false }
        if let snapshot = result.snapshot { onReadiness(snapshot) }
        let observedReady = AccountConnectionsView.connectLanded(result.snapshot, plan: request.plan)
        let registry = await registryRead
        guard isCurrent(), !Task.isCancelled else { return false }
        if let registry { onRegistry(registry) }
        let latest = latestReadiness(result.snapshot)
        let stillReady = AccountConnectionsView.connectLanded(latest, plan: request.plan)
        switch result {
        case .available:
            guard observedReady, stillReady else { return false }
        case .unsupported:
            guard request.wasSignedOut, latest == nil || stillReady,
                  AccountConnectionsView.planRow(registry, request.plan).state == .signedIn else { return false }
        case .unavailable:
            return false
        }
        return onLanded(AccountPlanLanding(readiness: result.snapshot, registry: registry))
    }
}

/// The words of a connections phrase, from the pinned export.
@MainActor
enum AccountConnectionsWords {
    static func text(_ phrase: AccountConnectionsCopy.Phrase, design: LiveDesign) -> String {
        design.text(phrase.key, arguments: phrase.arguments.map { .text($0) })
    }
}

/// A plan's mark: the provider's real mark, as the desktop draws it
/// (`connect-sheet.tsx` `AccountPlanMark` is a bare `ProviderMark`, #119).
/// ChatGPT (codex) reads as OpenAI's mark.
struct AccountPlanMark: View {
    let design: LiveDesign
    let plan: AccountPlan
    var size: CGFloat = 22

    var body: some View {
        ProviderMark(design: design, provider: plan.rawValue, label: plan.productName, size: size)
    }
}

/// The Connections page's read and its connect sheet. Owned by the page
/// (`AccountSettingsDetail`), whose one list carries the read, the refresh and
/// the sheet: a modifier on a list section can reach each of its rows.
@MainActor @Observable
final class AccountConnectionsModel {
    private(set) var load = AccountConnectionsLoad.loading
    private(set) var readiness: WorkPlanReadiness?
    /// Plans the owner's assistants use now (desktop `usePlansInUse`).
    private(set) var inUse: Set<AccountPlan> = []
    /// Plans whose Stop using is in flight.
    private(set) var stopping: Set<AccountPlan> = []
    /// The master switch's record and its reads and writes (§4.1 state matrix).
    private(set) var accountConsent = WorkAccountConsentSetting()
    private(set) var scope: AccountConnectionsActions.Scope?
    var connecting: AccountPlanConnectRequest?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var registryRequest = 0
    @ObservationIgnored private var readinessRequest = 0
    @ObservationIgnored private var consentRequest = 0

    func reload(_ actions: AccountConnectionsActions) async {
        guard actions.isCurrent(), !Task.isCancelled else { return }
        if scope != actions.scope {
            scope = actions.scope
            load = .loading
            readiness = nil
            inUse = []
            stopping = []
            accountConsent = WorkAccountConsentSetting()
            connecting = nil
        } else if case .failed = load {
            load = .loading
        }
        let registryOrder = nextRequest()
        registryRequest = registryOrder
        let registry = await actions.read()
        guard registryOrder == registryRequest, isCurrent(actions) else { return }
        if let registry {
            load = .loaded(registry)
        } else if case .loading = load {
            load = .failed
        }
        // The registry read may rotate an expired or refused bearer. Readiness
        // can use the replacement only after that foreground read settles.
        let order = nextRequest()
        readinessRequest = order
        let result = await actions.readReadiness()
        applyReadiness(result.snapshot, order: order, actions: actions)
        await refreshAccountConsent(actions)
        await refreshInUse(actions)
    }

    /// The master switch's read. The last record stays meanwhile and after a
    /// failure, which is shown as a failure, never as Off.
    func refreshAccountConsent(_ actions: AccountConnectionsActions) async {
        guard let read = actions.readAccountConsent, isCurrent(actions) else { return }
        let order = nextRequest()
        accountConsent.beginRead(order: order)
        let record = await read()
        // A cancelled or superseded read never leaves the switch locked.
        guard isCurrent(actions) else { return accountConsent.cancelRead(order: order) }
        accountConsent.finishRead(record, order: order)
    }

    /// The master switch: On allows every connected plan on every Mac,
    /// scheduled routines included; Off revokes it everywhere. Only the
    /// server's receipt moves the switch; each plan's status is read again.
    func setAccountConsent(_ on: Bool, actions: AccountConnectionsActions) async {
        await writeAccountConsent(on: on, resumePlan: nil, actions: actions)
    }

    /// Resume one plan the owner paused while the switch stays on.
    func resume(_ plan: AccountPlan, actions: AccountConnectionsActions) async {
        guard let consentPlan = plan.consentPlan else { return }
        await writeAccountConsent(on: true, resumePlan: consentPlan, actions: actions)
    }

    private func writeAccountConsent(on: Bool, resumePlan: WorkAccountConsentRecord.Plan?,
                                     actions: AccountConnectionsActions) async {
        guard isCurrent(actions), let set = actions.setAccountConsent, let revoke = actions.revokeAccountConsent
        else { return }
        let order = nextRequest()
        guard accountConsent.beginWrite(on: on, order: order) else { return }
        let receipt: WorkAccountConsentRecord?
        if on { receipt = await set(true, resumePlan) } else { receipt = await revoke() }
        // A cancelled write unlocks the switch on the record it last knew;
        // the next read shows what the server kept.
        guard isCurrent(actions) else { return accountConsent.cancelWrite(order: order) }
        accountConsent.finishWrite(receipt, order: order)
        guard receipt != nil else { return }
        await refreshInUse(actions)
    }

    /// Desktop `usePlansInUse`: each plan's account consent. A plan whose
    /// read fails is not in use, as on the desktop. A newer read or a scope
    /// change discards this one.
    func refreshInUse(_ actions: AccountConnectionsActions) async {
        guard let read = actions.readConsent, isCurrent(actions) else { return }
        let order = nextRequest()
        consentRequest = order
        var on: Set<AccountPlan> = []
        for plan in AccountPlan.allCases {
            if await read(plan) == true { on.insert(plan) }
            guard order == consentRequest, isCurrent(actions) else { return }
        }
        inUse = on
    }

    /// Stop using: the account consent for this plan is revoked on every Mac,
    /// then every plan's consent is read again (desktop `stopUsing`).
    func stopUsing(_ plan: AccountPlan, actions: AccountConnectionsActions) async {
        guard let revoke = actions.revokeConsent, isCurrent(actions), !stopping.contains(plan) else { return }
        stopping.insert(plan)
        _ = await revoke(plan)
        // A cancelled Stop using never leaves its row disabled (a scope
        // change already cleared it).
        if scope == actions.scope { stopping.remove(plan) }
        guard isCurrent(actions) else { return }
        // The account record lists the plan as paused, which offers Resume.
        await refreshAccountConsent(actions)
        await refreshInUse(actions)
    }

    func follow(_ poll: AccountPlanPoll, request: AccountPlanConnectRequest, actions: AccountConnectionsActions,
                onLanded: @MainActor () -> Void = {}) async -> Bool {
        guard isCurrent(actions), poll.isCurrent() else { return false }
        let order = nextRequest()
        readinessRequest = order
        return await poll.follow(request, onReadiness: { snapshot in
            applyReadiness(snapshot, order: order, actions: actions)
        }, latestReadiness: { _ in readiness }, onLanded: { landing in
            guard isCurrent(actions) else { return false }
            // A speculative sheet read leaves the foreground registry alone
            // until it confirms a landing. A newer registry keeps its own order.
            if let registry = landing.registry, order > registryRequest {
                registryRequest = order
                load = .loaded(registry)
            } else if landing.readiness == nil {
                let currentRegistry = AccountConnectionsContent(load: load, readiness: readiness).registry
                guard AccountConnectionsView.planRow(currentRegistry, request.plan).state == .signedIn else {
                    return false
                }
            }
            onLanded()
            return true
        })
    }

    private func applyReadiness(_ snapshot: WorkPlanReadiness?, order: Int, actions: AccountConnectionsActions) {
        // Each request yields one snapshot. Its checkedAt validates the wire
        // timestamps, while the local request order also works across a clock step.
        guard order == readinessRequest, isCurrent(actions) else { return }
        readiness = snapshot
    }

    private func nextRequest() -> Int {
        sequence += 1
        return sequence
    }

    private func isCurrent(_ actions: AccountConnectionsActions) -> Bool {
        scope == actions.scope && actions.isCurrent() && !Task.isCancelled
    }
}

struct AccountConnectionsContent {
    let load: AccountConnectionsLoad
    let readiness: WorkPlanReadiness?

    var registry: AccountConnections? {
        guard case let .loaded(registry) = load else { return nil }
        return registry
    }

    var showsPlans: Bool { registry != nil || readiness != nil }
    var showsRetry: Bool { load == .failed }
    var openCodeGoLine: AccountConnectionsCopy.Phrase? {
        if let registry {
            return AccountConnectionsView.openCodeGoConnected(registry)
                ? AccountConnectionsCopy.inCloud : AccountConnectionsCopy.notConnected
        }
        return readiness == nil ? nil : AccountConnectionsCopy.readFailed
    }
    var toolRows: [AccountToolRow] { AccountConnectionsView.toolRows(registry) }
}

/// Settings › Connections, AI plans and Apps & data (desktop
/// `AccountSubscriptionsSection` and `AccountToolsSection`): every plan the
/// account can use, one row each (its mark, where it runs or that the owner's
/// assistants use it, at most one action), the OpenCode Go key, then your
/// chats and the home hubs.
struct AccountConnectionsSections: View {
    let design: LiveDesign
    let actions: AccountConnectionsActions
    let model: AccountConnectionsModel

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    /// REQ-APPLE-INTEGRATIONS-01 Wave 3: nil unless `AppleSourcesFeatureFlag` is on.
    @Environment(\.atumAppleSources) private var appleSources
    @State private var expiryTick = Date.distantPast
    /// The source whose switch is being turned on: its disclosure is open.
    @State private var appleConsent: AppleSourceConsentRequest?

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var content: AccountConnectionsContent {
        guard model.scope == actions.scope else { return .init(load: .loading, readiness: nil) }
        return .init(load: model.load, readiness: model.readiness)
    }

    var body: some View {
        let content = content
        let now = max(Date.now, expiryTick)
        let expiry = content.readiness?.nextExpiry(after: now)
        let plans = content.showsPlans
            ? AccountConnectionsView.planRows(content.registry, readiness: content.readiness, now: now) : []
        let showsMaster = showsMasterConsent(plans: plans, content: content)
        // The row route `aiPlans` lands on this section's first row in every
        // state: the master switch when it shows, else loading, failed, the
        // plans, or OpenCode Go alone (review r1).
        let anchor = AnyHashable(AccountSettingsRow.plans)
        Section {
            if showsMaster {
                // REQ-WORK-CONSENT-UX-01: one switch at the head of AI plans.
                masterConsentRow
                    .id(anchor)
            }
            if content.load == .loading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .accessibilityIdentifier("account.settings.connections.loading")
                    .id(showsMaster ? AnyHashable("connections.loading") : anchor)
            }
            if content.showsRetry {
                failedRow
                    .id(showsMaster ? AnyHashable("connections.failed") : anchor)
            }
            ForEach(Array(plans.enumerated()), id: \.element.plan) { index, row in
                planRow(row)
                    .id(!showsMaster && index == 0 && content.load != .loading && !content.showsRetry
                        ? anchor : AnyHashable(row.plan))
            }
            if let line = content.openCodeGoLine {
                openCodeGoRow(line)
                    .id(!showsMaster && plans.isEmpty && content.load != .loading && !content.showsRetry
                        ? anchor : AnyHashable("opencode-go"))
            }
        } header: {
            Text(words(AccountConnectionsCopy.aiPlans))
        }
        .task(id: expiry) {
            guard let expiry else { return }
            while expiry > .now {
                do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) } catch { return }
            }
            guard !Task.isCancelled else { return }
            expiryTick = expiry
        }
        Section {
            ForEach(content.toolRows, id: \.self) { row in toolRow(row) }
        } header: {
            Text(words(AccountConnectionsCopy.dataAndTools))
        }
        if let appleSources, appleSources.isFeatureEnabled {
            appleSection(appleSources)
        }
    }

    // MARK: Apple on this iPhone

    /// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): Calendar, Reminders and
    /// Contacts on this iPhone, each off until the person turns it on. Turning
    /// one on shows the disclosure first (and third-party AI consent before
    /// it, when that is off); only its Allow may raise the iOS dialog, and
    /// only while AI consent still holds (`turnOnFromSettings`).
    private func appleSection(_ engine: AppleSourcesEngine) -> some View {
        let state = engine.state
        return Section {
            ForEach(AppleSource.allCases, id: \.self) { source in
                appleRow(source, state: state)
            }
        } header: {
            Text(AppleSourcesText.text(design, .sectionTitle))
        } footer: {
            Text(AppleSourcesText.text(design, .sectionFooter))
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { state.refreshAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            // Back from iOS Settings: the grant may have changed there.
            if phase == .active { state.refreshAuthorization() }
        }
        .atumSheet(item: $appleConsent) { request in
            AppleConsentSheet(design: design, source: request.source,
                              allow: {
                                  appleConsent = nil
                                  // AI consent is re-read at the OS dialog (Sol R1 P1 #2).
                                  Task { await engine.turnOnFromSettings(request.source) }
                              },
                              notNow: { _ in appleConsent = nil })
        }
    }

    private func appleRow(_ source: AppleSource, state: AppleSourcesState) -> some View {
        let kit = design.kit
        let row = state.state(for: source)
        let authorization = state.authorizations[source] ?? .notDetermined
        let title = AppleSourcesText.text(design, AppleSourcesPendingCopy.rowTitle(source))
        return VStack(alignment: .leading, spacing: kit.space(.s2)) {
            connectionRow(lead: AnyView(glyph(Self.appleGlyph(source))), title: title,
                          line: AppleSourcesText.text(design, AppleSourcesPendingCopy.rowLine(source)),
                          status: AppleSourcesText.text(design, AppleSourcesPendingCopy.state(row)),
                          identifier: "account.settings.connections.apple.\(source.rawValue)") {
                Toggle(title, isOn: Binding(
                    get: { AppleSourcesSettingsPolicy.isOn(row) },
                    set: { on in
                        switch AppleSourcesSettingsPolicy.toggle(to: on) {
                        case .showDisclosure: appleConsent = AppleSourceConsentRequest(source: source)
                        case .turnOff: Task { await state.setSwitch(source, on: false) }
                        }
                    }
                ))
                .labelsHidden()
                .tint(atum.color(.ink, scheme: scheme))
                .disabled(!state.isBound)
                .accessibilityHint(AppleSourcesText.text(design, .a11ySwitchHint))
                .accessibilityIdentifier("account.settings.connections.apple.\(source.rawValue).switch")
            }
            switch AppleSourcesSettingsPolicy.followUp(row, authorization: authorization, source: source) {
            case .openSettings:
                if authorization == .denied {
                    appleNote(AppleSourcesText.text(design, AppleSourcesPendingCopy.osDenied(source)))
                }
                Button(AppleSourcesText.text(design, .actionOpenSettings)) {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .buttonStyle(.atumSecondary)
                .accessibilityIdentifier("account.settings.connections.apple.\(source.rawValue).openSettings")
            case .addContacts:
                // iOS limited access: the system control adds people to the shared set.
                ContactAccessButton(queryString: "")
                    .accessibilityIdentifier("account.settings.connections.apple.contacts.addContacts")
            case .restricted:
                appleNote(AppleSourcesText.text(design, .errorRestricted))
            case nil:
                EmptyView()
            }
        }
    }

    private func appleNote(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func appleGlyph(_ source: AppleSource) -> AtumGlyph {
        switch source {
        case .calendar: .clock
        case .reminders: .checkCircle
        case .contacts: .userCircle
        }
    }

    // MARK: Rows

    /// §4.1 Empty: never ask about AI plans with none connected and consent
    /// off. Shown once a plan is ready (OpenCode Go included) or consent is
    /// or was on, and only where the host wired the account calls.
    private func showsMasterConsent(plans: [AccountPlanRow], content: AccountConnectionsContent) -> Bool {
        guard model.scope == actions.scope, actions.readAccountConsent != nil, actions.setAccountConsent != nil,
              actions.revokeAccountConsent != nil else { return false }
        let hasReadyPlan = plans.contains(where: \.isReady)
            || AccountConnectionsView.openCodeGoConnected(content.registry)
        return model.accountConsent.showsSwitch(hasReadyPlan: hasReadyPlan)
    }

    /// "Let assistants use your connected AI plans": no value until the first
    /// read answers (never a false Off), the last record after a failure (with
    /// Try again for a read), and only a receipt moves it.
    private var masterConsentRow: some View {
        let setting = model.accountConsent
        let kit = design.kit
        let title = WorkConsentText.text(design, .settingsTitle)
        let subtitle = WorkConsentText.text(design, .settingsSubtitle)
        let label = HStack(spacing: kit.space(.s2)) {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(title)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if setting.writing != nil || (setting.isOn == nil && setting.failure == nil) {
                AtomWait()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        return VStack(alignment: .leading, spacing: kit.space(.s2)) {
            if let isOn = setting.isOn {
                Toggle(isOn: Binding(get: { isOn }, set: { value in
                    Task { await model.setAccountConsent(value, actions: actions) }
                })) { label }
                    .tint(atum.color(.ink, scheme: scheme))
                    .disabled(!setting.acceptsToggle)
                    .accessibilityIdentifier("account.settings.connections.masterConsent")
            } else {
                label
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
                    .accessibilityValue(setting.failure == nil ? design.text("desktop.common.loading") : "")
                    .accessibilityIdentifier("account.settings.connections.masterConsent")
            }
            if let failure = setting.failure {
                masterConsentFailure(failure)
            }
        }
        .padding(.vertical, kit.space(.s1))
        .frame(minHeight: 52)
    }

    @ViewBuilder private func masterConsentFailure(_ failure: WorkAccountConsentSetting.Failure) -> some View {
        let kit = design.kit
        switch failure {
        case .read:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s3)) { masterFailureText(.settingsReadFailed); masterRetry }
                VStack(alignment: .leading, spacing: kit.space(.s2)) { masterFailureText(.settingsReadFailed); masterRetry }
            }
        case .write:
            masterFailureText(.allowFailed)
        }
    }

    private func masterFailureText(_ key: WorkConsentPendingCopy.Key) -> some View {
        Text(WorkConsentText.text(design, key))
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("account.settings.connections.masterConsent.failed")
    }

    private var masterRetry: some View {
        Button(words(AccountConnectionsCopy.tryAgain)) {
            Task { await model.refreshAccountConsent(actions) }
        }
        .buttonStyle(.atumSecondary)
        .disabled(model.accountConsent.isReading)
        .accessibilityIdentifier("account.settings.connections.masterConsent.retry")
    }

    private func planRow(_ row: AccountPlanRow) -> some View {
        // Desktop: a ready plan the assistants use reads "{Plan} · your
        // assistants use it" with Stop using; otherwise where it runs.
        let inUse = row.isReady && model.inUse.contains(row.plan) && actions.revokeConsent != nil
        // A plan paused on its own while the master switch is on offers Resume.
        let paused = row.isReady && actions.setAccountConsent != nil
            && row.plan.consentPlan.map(model.accountConsent.isPaused) == true
        let line = words(inUse ? AccountConnectionsCopy.inUse(row.plan)
                         : AccountConnectionsCopy.line(AccountConnectionsView.line(row)))
        return connectionRow(
            // The 28 pt lead column the tool glyphs share keeps the titles aligned.
            lead: AnyView(AccountPlanMark(design: design, plan: row.plan).frame(minWidth: 28)),
            title: row.plan.productName, line: line,
            identifier: "account.settings.connections.plan." + row.plan.rawValue) {
            if row.offersConnect {
                Button(words(AccountConnectionsCopy.connect)) {
                    let wasSignedOut = content.registry.map { AccountConnectionsView.planRow($0, row.plan).offersConnect }
                    model.connecting = AccountPlanConnectRequest(plan: row.plan, wasSignedOut: wasSignedOut == true)
                }
                .buttonStyle(.atumSecondary)
                .accessibilityLabel(words(AccountConnectionsCopy.sheetTitle(row.plan)))
                .accessibilityIdentifier("account.settings.connections.plan." + row.plan.rawValue + ".connect")
            } else if paused {
                let resume = WorkConsentText.text(design, .resume)
                Button(resume) {
                    Task { await model.resume(row.plan, actions: actions) }
                }
                .buttonStyle(.atumSecondary)
                .disabled(!model.accountConsent.acceptsToggle)
                .accessibilityLabel(resume + ", " + row.plan.productName)
                .accessibilityIdentifier("account.settings.connections.plan." + row.plan.rawValue + ".resume")
            } else if inUse {
                Button(words(AccountConnectionsCopy.stopUsing)) {
                    Task { await model.stopUsing(row.plan, actions: actions) }
                }
                .buttonStyle(.atumSecondary)
                .disabled(model.stopping.contains(row.plan))
                .accessibilityLabel(words(AccountConnectionsCopy.stopUsing) + ", " + row.plan.productName)
                .accessibilityIdentifier("account.settings.connections.plan." + row.plan.rawValue + ".stop-using")
            }
        }
    }

    /// OpenCode Go's key is entered on the desktop; the phone shows only
    /// where it stands (follow-up: the key sheet, docs/ports/w4-e6-connections.md).
    private func openCodeGoRow(_ line: AccountConnectionsCopy.Phrase) -> some View {
        connectionRow(
            lead: AnyView(ProviderMark(design: design, provider: "opencode-go", label: "OpenCode Go", size: 22)
                .frame(minWidth: 28)),
            title: "OpenCode Go",
            line: words(line),
            identifier: "account.settings.connections.opencode-go") { EmptyView() }
    }

    @ViewBuilder private func toolRow(_ row: AccountToolRow) -> some View {
        switch row {
        case .ownerChats:
            connectionRow(lead: AnyView(glyph(.messages)),
                          title: words(AccountConnectionsCopy.ownerChatsTitle),
                          line: words(AccountConnectionsCopy.ownerChatsLine),
                          identifier: "account.settings.connections.owner-chats") { EmptyView() }
        case let .homeHub(id, name, connected):
            connectionRow(lead: AnyView(glyph(.home)), title: name,
                          line: words(AccountConnectionsCopy.homeToolsLine),
                          status: connected ? nil : words(AccountConnectionsCopy.notConnected),
                          identifier: "account.settings.connections." + id) { EmptyView() }
        }
    }

    private var failedRow: some View {
        HStack(spacing: 12) {
            Text(words(AccountConnectionsCopy.readFailed))
                .font(.body)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("account.settings.connections.failed")
            Button(words(AccountConnectionsCopy.tryAgain)) {
                Task { await model.reload(actions) }
            }
            .buttonStyle(.atumSecondary)
            .accessibilityIdentifier("account.settings.connections.retry")
        }
        .frame(minHeight: 52)
    }

    /// One connection: its mark, its name, one quiet line under it, and an
    /// optional status word or action at the end. At accessibility sizes the
    /// action goes under the text instead of squeezing it.
    private func connectionRow<Control: View>(lead: AnyView, title: String, line: String,
                                              status: String? = nil, identifier: String,
                                              @ViewBuilder control: () -> Control) -> some View {
        let text = VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Text(line)
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let status, dynamicTypeSize.isAccessibilitySize {
                Text(status).font(.subheadline).foregroundStyle(atum.color(.soft, scheme: scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, line, status].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(identifier)

        let control = control()
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) { lead; text }
                    control
                }
            } else {
                HStack(spacing: 12) {
                    lead
                    text
                    if let status {
                        // The row's label already says it.
                        Text(status).font(.subheadline).foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityHidden(true)
                    }
                    control
                }
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 52)
    }

    private func glyph(_ glyph: AtumGlyph) -> some View {
        Image(atum.symbol(glyph))
            .font(.body)
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .frame(width: 28)
            .accessibilityHidden(true)
    }

    private func words(_ phrase: AccountConnectionsCopy.Phrase) -> String {
        AccountConnectionsWords.text(phrase, design: design)
    }
}

struct AccountPlanConnectRequest: Identifiable, Equatable {
    let plan: AccountPlan
    /// Captured from the registry when the person taps Connect.
    var wasSignedOut = false
    /// A Work plan that is already connected on a Mac: the sheet only hands
    /// off to Atum on the Mac (desktop's Allow sheet on a device without Work).
    var handoff = false
    var id: String { plan.rawValue }
}

/// The one connect sheet (desktop `AccountConnectSheet`, owner Q1) as a
/// device without Work shows it: the plan's mark, "Connect {Plan}" and where
/// to connect, "Open Atum on your Mac to connect.", with Close. Signing in is
/// T3's own sign-in in Work on a Mac, so the phone never starts one and never
/// shows the consent sentence ("…through this Mac"): there is no Mac here.
///
/// While the sheet is open the phone follows the account read (every 3 s, for
/// at most 10 minutes, the desktop's `ACCOUNT_CONNECT_POLL_MS` and
/// `ACCOUNT_CONNECT_WAIT_MS`). When it confirms readiness or Mac sign-in, the
/// sheet says "{Plan} is connected" with a check and leaves after a beat
/// (`ACCOUNT_CONNECT_DONE_MS`), as the desktop's title band does.
struct AccountPlanConnectSheet: View {
    static let pollInterval: Duration = .seconds(3)
    static let waitLimit: Duration = .seconds(600)
    static let doneBeat: Duration = .milliseconds(2_500)

    let design: LiveDesign
    let request: AccountPlanConnectRequest
    /// Makes the poll once, when the sheet first follows; nil: no follow.
    let makePoll: AccountPlanPollFactory?
    /// REQ-NF4B-COMPANION-BRIDGES-01: on a verified zero-Mac account the sheet
    /// says where to connect and hands over the Mac app link; otherwise the
    /// existing "Open Atum on your Mac" line.
    var macPresence: MacPairingPresence = .unknown
    let followPoll: @MainActor (AccountPlanPoll, AccountPlanConnectRequest, @MainActor () -> Void) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var poll: AccountPlanPoll?
    @State private var started: ContinuousClock.Instant?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var plan: AccountPlan { request.plan }

    var body: some View {
        VStack(spacing: 16) {
            AccountPlanMark(design: design, plan: plan, size: 44)
                .padding(.top, 8)
            Text(words(AccountConnectionsCopy.sheetTitle(plan)))
                .font(.title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("connections.sheet.title")
            if landed {
                HStack(spacing: 8) {
                    Image(atum.symbol(.check))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityHidden(true)
                    Text(words(AccountConnectionsCopy.done(plan)))
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("connections.sheet.done")
                .transition(.opacity)
            } else if macPresence == .confirmedNone {
                VStack(spacing: design.kit.space(.s3)) {
                    Text(CompanionBridgeText.text(design, .modelPickerPlanBody, plan: plan.productName))
                        .font(.body)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("connections.sheet.companion-bridge.body")
                    MacCompanionBridgeActions(design: design, surface: .planSheet)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("connections.sheet.companion-bridge")
            } else {
                Text(words(AccountConnectionsCopy.needsMac))
                    .font(.body)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("connections.sheet.needs-mac")
            }
            Spacer(minLength: 0)
            Button(words(AccountConnectionsCopy.close)) { dismiss() }
                .buttonStyle(.atumSecondary)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("connections.sheet.close")
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .atumDesign(design)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // Follow only while the scene is active: leaving it cancels the
        // loop (and a read in flight), and coming back resumes it.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active, !landed else { return }
            await follow()
        }
    }

    @MainActor private func follow() async {
        guard let makePoll else { return }
        // Made once, for the session that was current when the sheet opened.
        if poll == nil { poll = makePoll() }
        guard let poll else { return }
        let clock = ContinuousClock()
        // The 10-minute limit counts from the first follow, across pauses.
        if started == nil { started = clock.now }
        guard let started else { return }
        while clock.now - started < Self.waitLimit {
            do { try await Task.sleep(for: Self.pollInterval) } catch { return }
            guard scenePhase == .active else { return }
            guard poll.isCurrent() else { return }
            let completed = await followPoll(poll, request) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { landed = true }
                UIAccessibility.post(notification: .announcement, argument: words(AccountConnectionsCopy.done(plan)))
            }
            guard completed else { continue }
            do { try await Task.sleep(for: Self.doneBeat) } catch { return }
            dismiss()
            return
        }
    }

    private func words(_ phrase: AccountConnectionsCopy.Phrase) -> String {
        AccountConnectionsWords.text(phrase, design: design)
    }
}
