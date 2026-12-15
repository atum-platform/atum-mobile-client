import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

// REQ-AGENT-DEFAULT-REACHABILITY-01 & REQ-CONTACTS-AUTO-SIGNUP-01, W4 `M3b`:
// the owner's assistant reachability, access policy, blocked contacts and
// outside-visitor queue, with the App Review 1.2 Report, Block and Leave sheet.
//
// Every word comes from Neon's locked table (`ContactsDiscoveryReachPendingCopy`)
// or, once `ios/Vendor/AtumDesign` carries the key, the pinned export; the
// only other words are the pinned Personal Contacts chrome (Cancel, Done,
// Refresh, Loading). Visitor names, MXIDs and intro notes are their own data.
//
// Fail-closed: nothing shows until the store has an authoritative answer, a
// `404`/`403` hides every entry point, and a failed read never claims "Off".
// Personal mode only: the shell builds the context for the owner's own active
// assistants in a Personal room (never Team Space, a human DM or an app).

/// The pinned export's value when present, else Neon's locked pending table.
@MainActor
enum AssistantReachText {
    typealias Key = ContactsDiscoveryReachPendingCopy.Key
    typealias CopyLine = AssistantReachabilityPresentation.CopyLine

    // PENDING-COPY:src.matrix.contacts-discovery-reach-copy.copies.*
    static func text(_ design: LiveDesign, _ key: Key) -> String {
        line(design, CopyLine(key))
    }

    /// A key with its positional arguments. A pinned export whose arguments
    /// do not fit is skipped (the locked table answers), never a crash.
    static func line(_ design: LiveDesign, _ line: CopyLine) -> String {
        line.resolve(locale: design.locale) { exportKey, arguments in
            guard design.copy.contains(exportKey) else { return nil }
            return try? design.copy.text(exportKey, locale: design.locale,
                                         arguments: arguments.map(atumArgument))
        }
    }

    static func atumArgument(_ argument: ContactsDiscoveryReachPendingCopy.Argument) -> AtumCopy.Argument {
        switch argument {
        case let .text(value): .text(value)
        case let .number(value): .number(value)
        }
    }
}

/// One owner's assistant as the shell hands it to these views.
@MainActor
struct AssistantReachabilityContext {
    let store: AssistantReachabilityStore
    let assistantID: NativeID
    /// `LiveAppModel.accountScopeGeneration` when built: a change closes every sheet.
    let accountGeneration: UInt64
    let clientID: ObjectIdentifier
    let sessionID: ObjectIdentifier

    var taskKey: String { "\(assistantID.rawValue)|\(accountGeneration)|\(clientID)|\(sessionID)" }

    /// Binds the shared store to this owner and assistant; false keeps everything hidden.
    let activate: @MainActor () -> Bool
    /// Still the same account, client and assistant: checked after every `await`.
    let isCurrent: @MainActor () -> Bool

    /// The store serves this assistant now.
    let bound: @MainActor () -> Bool
    var isBound: Bool { bound() }

    /// Bind and refresh each time the panel opens (a read already in flight is joined).
    func prepare() async {
        guard !Task.isCancelled, activate(), isBound else { return }
        await store.refreshAll()
    }
}

/// A short confirmation or failure line at the top of a sheet.
struct AssistantReachFeedback: Equatable {
    let line: AssistantReachabilityPresentation.CopyLine
    let isError: Bool
}

// MARK: - Assistant card entry

/// "Who can message this assistant" on the owner's assistant card. Hidden
/// unless the store has an authoritative answer for this assistant.
struct AssistantReachabilityEntrySection: View {
    let design: LiveDesign
    let context: AssistantReachabilityContext
    let rowBackground: Color

    @ObservedObject private var store: AssistantReachabilityStore
    @State private var showsSheet = false
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    init(design: LiveDesign, context: AssistantReachabilityContext, rowBackground: Color) {
        self.design = design
        self.context = context
        self.rowBackground = rowBackground
        _store = ObservedObject(wrappedValue: context.store)
    }

    static func isVisible(_ context: AssistantReachabilityContext) -> Bool {
        let store = context.store
        return context.isBound && AssistantReachabilityPresentation.entryVisible(
            status: AssistantReachabilityPresentation.LoadStatus(store.policyState), hasPolicy: store.policy != nil)
    }

    var body: some View {
        if Self.isVisible(context) {
            Section {
                Button { showsSheet = true } label: {
                    HStack(spacing: atum.kit.space(.s3)) {
                        Image(atum.symbol(.shield))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                            Text(verbatim: AssistantReachText.text(design, .policySectionTitle))
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                            Text(verbatim: subtitle)
                                .font(.footnote)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(atum.symbol(.chevronRight))
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("assistant.reach.entry")
            }
            .listRowBackground(rowBackground)
            .atumSheet(isPresented: $showsSheet) {
                AssistantReachabilitySheet(design: design, context: context)
            }
            .onChange(of: store.policyState) { _, state in
                if case .disabled = state { showsSheet = false }
            }
        }
    }

    private var subtitle: String {
        guard let policy = store.policy else { return AssistantReachText.text(design, .reachReadErrorBanner) }
        let mode = AssistantReachabilityPresentation.AudienceMode(policy.audienceMode)
        return AssistantReachText.text(design, AssistantReachabilityPresentation.policyModeOption(mode).label)
    }
}

// MARK: - The settings sheet

/// Contact reach (with the five-disclosure confirmation and OD-6 limits),
/// who may message the assistant, blocked contacts and outside visitors.
struct AssistantReachabilitySheet: View {
    let design: LiveDesign
    let context: AssistantReachabilityContext

    @ObservedObject private var store: AssistantReachabilityStore
    @State private var feedback: AssistantReachFeedback?
    @State private var confirmingEnable = false
    @State private var confirmingDisable = false
    @State private var capText = ""
    @State private var budgetText = ""
    @State private var modeDraft: AssistantAudienceMode = .onlyMe
    @State private var discoverableDraft = false
    @State private var strangerCapText = ""
    @State private var maxVisitorsDraft = AssistantReachabilityContract.defaultStrangerMaxMonthlyVisitors
    @State private var loadedRevision: Int64?
    @State private var unblocking: AssistantContactBlockEntry?
    @State private var promoting: AssistantReachabilityPresentation.StrangerItem?
    @State private var promotionLimit = ""
    @State private var safety: AssistantReachabilityPresentation.StrangerItem?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    private typealias Presentation = AssistantReachabilityPresentation

    init(design: LiveDesign, context: AssistantReachabilityContext) {
        self.design = design
        self.context = context
        _store = ObservedObject(wrappedValue: context.store)
    }

    var body: some View {
        NavigationStack {
            List {
                if let feedback { feedbackSection(feedback) }
                if context.isBound {
                    reachSections
                    if store.policy != nil { policySection }
                    if !store.contactBlocks.isEmpty { blockedContactsSection }
                    strangersSections
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                guard context.isBound else { return }
                await store.refreshAll()
            }
            .navigationTitle(text(.policySectionTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(PersonalContactsCopy.text(.doneAction, design: design)) { dismiss() }
                        .accessibilityIdentifier("assistant.reach.done")
                }
            }
        }
        .atumDesign(visual: atum)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("assistant.reach.sheet")
        .onChange(of: store.policy, initial: true) { _, policy in adopt(policy) }
        .onChange(of: context.accountGeneration) { _, _ in dismiss() }
        .onChange(of: store.policyState) { _, state in
            if case .disabled = state { dismiss() }
        }
        .onChange(of: store.assistantID) { _, assistant in
            if assistant != context.assistantID { dismiss() }
        }
        .atumSheet(isPresented: $confirmingEnable) {
            AssistantReachEnableSheet(design: design, context: context,
                                      capMicroUsd: Presentation.parseUSDToMicro(capText),
                                      budgetMicroUsd: Presentation.parseUSDToMicro(budgetText)) { result in
                feedback = result
            }
        }
        .atumSheet(item: $safety) { item in
            AssistantStrangerSafetySheet(design: design, context: context, item: item) { result in
                feedback = result
            }
        }
        .alert(text(.reachTurnOffConfirmTitle), isPresented: $confirmingDisable) {
            Button(text(.reachTurnOffConfirmAction), role: .destructive) { setReach(false) }
            Button(PersonalContactsCopy.text(.cancelAction, design: design), role: .cancel) {}
        } message: {
            Text(verbatim: text(.reachTurnOffConfirmBody))
        }
        .alert(unblockTitle, isPresented: isUnblocking) {
            Button(text(.unblockConfirmAction)) { if let entry = unblocking { unblock(entry) } }
            Button(PersonalContactsCopy.text(.cancelAction, design: design), role: .cancel) {}
        } message: {
            Text(verbatim: unblockBody)
        }
        .alert(promoteTitle, isPresented: isPromoting) {
            TextField(text(.reachPerContactCapLabel), text: $promotionLimit)
                .keyboardType(.decimalPad)
            Button(text(.strangersPromoteConfirmAction)) {
                if let item = promoting, let cap = promotionCap { approve(item, monthlyLimit: cap) }
            }
            .disabled(promotionCap == nil)
            Button(PersonalContactsCopy.text(.cancelAction, design: design), role: .cancel) {}
        } message: {
            Text(verbatim: promoteBody)
        }
    }

    // MARK: Contact reach

    @ViewBuilder private var reachSections: some View {
        switch store.presentationReachSection {
        case .hidden:
            EmptyView()
        case .loading:
            Section {
                HStack(spacing: kit.space(.s2)) {
                    ProgressView()
                    Text(verbatim: PersonalContactsCopy.text(.loading, design: design))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("assistant.reach.loading")
            }
            .listRowBackground(atum.color(.cell, scheme: scheme))
        case let .readError(banner):
            staleSection(banner)
        case let .ready(model):
            if let banner = model.staleBanner { staleSection(banner) }
            reachSection(model)
        }
    }

    private func staleSection(_ banner: AssistantReachText.Key) -> some View {
        Section {
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                Label {
                    Text(verbatim: text(banner))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(atum.symbol(.alertCircle))
                        .foregroundStyle(atum.kitColor(.warn, scheme: scheme))
                }
                Button(PersonalContactsCopy.text(.refreshAction, design: design)) {
                    Task { @MainActor in
                        guard context.isBound else { return }
                        await store.refreshAll()
                    }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("assistant.reach.refresh")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("assistant.reach.stale")
        }
        .listRowBackground(atum.kitColor(.warnFill, scheme: scheme))
    }

    private func reachSection(_ model: Presentation.ReachSectionModel) -> some View {
        Section {
            Toggle(isOn: Binding(get: { model.isToggleOn }, set: { wantsOn in
                guard wantsOn != model.isToggleOn, !store.isSavingPolicy else { return }
                feedback = nil
                if wantsOn { confirmingEnable = true } else { confirmingDisable = true }
            })) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: text(model.toggleTitle))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(verbatim: line(model.toggleSubtitle))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .tint(atum.color(.ink, scheme: scheme))
            .disabled(store.isSavingPolicy)
            .frame(minHeight: 44)
            .accessibilityIdentifier("assistant.reach.toggle")
            if model.isToggleOn {
                amountField(.reachPerContactCapLabel, text: $capText, id: "cap")
                amountField(.reachMonthlyBudgetLabel, text: $budgetText, id: "budget")
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: line(model.usageSummary))
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(verbatim: line(model.spendDetail))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("assistant.reach.usage")
                if let draftError = limitsDraftError {
                    Text(verbatim: line(draftError))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("assistant.reach.limits.error")
                }
                Button { saveLimits() } label: {
                    Text(verbatim: text(store.isSavingPolicy ? .reachSavingAction : .reachSaveChangesAction))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(!canSaveLimits)
                .accessibilityIdentifier("assistant.reach.limits.save")
            }
        } header: {
            Text(verbatim: text(model.sectionTitle))
        } footer: {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: text(model.defaultsNote))
                if model.isToggleOn {
                    Text(verbatim: text(model.blocklistSummary))
                        .accessibilityIdentifier("assistant.reach.blocklist-summary")
                    Text(verbatim: text(model.nonRecyclingNote))
                }
            }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private func amountField(_ label: AssistantReachText.Key, text binding: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(verbatim: text(label))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
            HStack(spacing: kit.space(.s1)) {
                Text(verbatim: "US$")
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityHidden(true)
                TextField(text(label), text: binding)
                    .keyboardType(.decimalPad)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityLabel(Text(verbatim: text(label)))
            }
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("assistant.reach.limits.\(id)")
    }

    private var limitsDraftError: Presentation.CopyLine? {
        guard let cap = Presentation.parseUSDToMicro(capText),
              let budget = Presentation.parseUSDToMicro(budgetText),
              let policy = store.policy else { return nil }
        return Presentation.limitsDraftError(contactCapMicroUsd: cap, monthlyBudgetMicroUsd: budget,
                                             allocatedMicroUsd: policy.contactsAllocatedMicroUsd)
    }

    private var canSaveLimits: Bool {
        guard !store.isSavingPolicy, let policy = store.policy,
              let cap = Presentation.parseUSDToMicro(capText), cap > 0,
              let budget = Presentation.parseUSDToMicro(budgetText), budget > 0,
              limitsDraftError == nil else { return false }
        return cap != policy.contactMonthlyMicroUsd || budget != policy.contactsMonthlyBudgetMicroUsd
    }

    // MARK: Access policy

    private var discoveryUnavailable: Bool { store.lastPolicyError == .publicDiscoveryUnavailable }

    private var policySection: some View {
        let mode = Presentation.AudienceMode(modeDraft)
        let option = Presentation.policyModeOption(mode)
        return Section {
            Picker(selection: $modeDraft) {
                ForEach(Presentation.allPolicyModeOptions, id: \.mode) { option in
                    Text(verbatim: text(option.label)).tag(wireMode(option.mode))
                }
            } label: {
                Text(verbatim: text(.policySectionTitle))
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .accessibilityIdentifier("assistant.policy.mode")
            Text(verbatim: text(option.help))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if Presentation.showsAnyoneDisclosure(for: mode) {
                Label {
                    Text(verbatim: text(.policyAnyoneDisclosure))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(atum.symbol(.info)).foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                .accessibilityIdentifier("assistant.policy.anyone-disclosure")
                amountField(.policyStrangerPoolCapLabel, text: $strangerCapText, id: "stranger-cap")
                Text(verbatim: text(.policyStrangerPoolCapHelp))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Stepper(value: $maxVisitorsDraft,
                        in: AssistantReachabilityContract.minStrangerMaxMonthlyVisitors
                            ... AssistantReachabilityContract.maxStrangerMaxMonthlyVisitors) {
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        Text(verbatim: text(.policyStrangerMaxVisitorsLabel))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                        Text(maxVisitorsDraft, format: .number)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("assistant.policy.max-visitors")
            }
            Toggle(isOn: $discoverableDraft) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: text(.policyDiscoverableToggleLabel))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(verbatim: text(discoveryUnavailable ? .policyDiscoverableUnavailableNote
                                                             : .policyDiscoverableToggleHelp))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .tint(atum.color(.ink, scheme: scheme))
            .disabled(!Presentation.canEnableDiscoverable(mode: mode, discoveryUnavailable: discoveryUnavailable))
            .frame(minHeight: 44)
            .accessibilityIdentifier("assistant.policy.discoverable")
            Button { savePolicy() } label: {
                Text(verbatim: text(.policySaveAction))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!canSavePolicy)
            .accessibilityIdentifier("assistant.policy.save")
        } header: {
            Text(verbatim: text(.policySectionTitle))
        } footer: {
            Text(verbatim: text(.policySectionSubtitle))
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .onChange(of: modeDraft) { _, mode in
            if mode == .onlyMe { discoverableDraft = false }
        }
    }

    private var policyDraft: AssistantAccessPolicyUpdateRequest? {
        guard let policy = store.policy else { return nil }
        let outside = modeDraft.allowsOutsideVisitors
        let strangerCap = outside ? Presentation.parseUSDToMicro(strangerCapText) : nil
        if outside && strangerCap == nil { return nil }
        let discoverable = modeDraft == .onlyMe || discoveryUnavailable ? false : discoverableDraft
        return try? AssistantAccessPolicyUpdateRequest(
            expectedRevision: policy.revision,
            audienceMode: modeDraft,
            publicDiscoverable: discoverable,
            strangerMonthlyMicroUsd: strangerCap,
            strangerMaxMonthlyVisitors: outside ? maxVisitorsDraft : nil)
    }

    private var canSavePolicy: Bool {
        guard !store.isSavingPolicy, let policy = store.policy, let draft = policyDraft else { return false }
        if (try? store.validatePolicyDraft(draft)) == nil { return false }
        return draft.audienceMode != policy.audienceMode
            || draft.publicDiscoverable != policy.publicDiscoverable
            || (draft.strangerMonthlyMicroUsd.map { $0 != policy.strangerMonthlyMicroUsd } ?? false)
            || (draft.strangerMaxMonthlyVisitors.map { $0 != policy.strangerMaxMonthlyVisitors } ?? false)
    }

    // MARK: Blocked contacts

    private var blockedContactsSection: some View {
        Section {
            ForEach(store.contactBlocks) { entry in
                HStack(spacing: atum.kit.space(.s3)) {
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        Text(verbatim: PeopleNameWords.person(nil, userID: entry.visitorMxid))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                        Text(verbatim: entry.visitorMxid)
                            .font(.caption)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                    }
                    .lineLimit(2)
                    Spacer(minLength: 0)
                    Button(text(.personCardUnblockAction)) { unblocking = entry }
                        .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
                        .disabled(store.inFlightContactMXIDs.contains(entry.visitorMxid))
                        .accessibilityIdentifier("assistant.blocks.unblock")
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("assistant.blocks.row")
            }
        } header: {
            Text(verbatim: text(.personCardReachBlockedBadge))
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    // MARK: Outside visitors

    @ViewBuilder private var strangersSections: some View {
        if strangersVisible {
            let sections = store.presentationStrangersSections
            if sections.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: kit.space(.s1)) {
                        Text(verbatim: text(.strangersEmptyTitle))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                        Text(verbatim: text(.strangersEmptyBody))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("assistant.strangers.empty")
                } header: {
                    Text(verbatim: text(.strangersSectionTitle))
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            } else {
                strangerGroup(sections.pending, heading: .strangersPendingHeading, id: "pending")
                strangerGroup(sections.active, heading: .strangersActiveHeading, id: "active")
                strangerGroup(sections.blocked, heading: .strangersBlockedHeading, id: "blocked")
            }
        }
    }

    private var strangersVisible: Bool {
        switch store.strangersState {
        case .loaded: true
        case .idle, .loading, .unavailable, .failed: store.strangersSnapshot != nil
        case .disabled: false
        }
    }

    @ViewBuilder
    private func strangerGroup(_ items: [Presentation.StrangerItem], heading: AssistantReachText.Key,
                               id: String) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items, id: \.id) { item in strangerRow(item) }
            } header: {
                Text(verbatim: text(heading))
            }
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityIdentifier("assistant.strangers.\(id)")
        }
    }

    private func strangerRow(_ item: Presentation.StrangerItem) -> some View {
        let busy = (try? NativeID(item.id)).map { store.inFlightStrangerSessionIDs.contains($0) } ?? true
        return VStack(alignment: .leading, spacing: kit.space(.s2)) {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: item.visitorDisplayName.isEmpty
                     ? PeopleNameWords.person(nil, userID: item.visitorMxid) : item.visitorDisplayName)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Text(verbatim: item.visitorMxid)
                    .font(.caption)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                if let note = item.introNote, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .lineLimit(4)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { strangerActions(item) }
                VStack(alignment: .leading, spacing: kit.space(.s2)) { strangerActions(item) }
            }
            .disabled(busy)
            if item.state == .pendingApproval {
                Text(verbatim: text(.strangersApproveHint))
                    .font(.caption)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, kit.space(.s1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.strangers.row")
    }

    @ViewBuilder private func strangerActions(_ item: Presentation.StrangerItem) -> some View {
        switch item.state {
        case .pendingApproval:
            Button(text(.strangersApproveAction)) { approve(item) }
                .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("assistant.strangers.approve")
            safetyButton(item)
        case .active, .paused:
            Button(text(.strangersPromoteAction)) {
                let saved = store.policy?.contactMonthlyMicroUsd ?? 0
                promotionLimit = Presentation.editableUSD(saved > 0 ? saved : Presentation.defaultContactCapMicroUsd)
                promoting = item
            }
            .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
            .accessibilityIdentifier("assistant.strangers.promote")
            safetyButton(item)
        case .blocked:
            Button(text(.personCardUnblockAction)) { unblockStranger(item) }
                .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("assistant.strangers.unblock")
        case .promotedGuest:
            EmptyView()
        }
    }

    private func safetyButton(_ item: Presentation.StrangerItem) -> some View {
        Button { safety = item } label: {
            Label(text(.strangerSafetyMenuAction), image: atum.symbol(.alertCircle))
        }
        .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
        .accessibilityIdentifier("assistant.strangers.safety")
    }

    // MARK: Feedback

    private func feedbackSection(_ feedback: AssistantReachFeedback) -> some View {
        Section {
            Label {
                Text(verbatim: line(feedback.line))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(atum.symbol(feedback.isError ? .alertCircle : .checkCircle))
                    .foregroundStyle(feedback.isError ? atum.color(.danger, scheme: scheme)
                                                      : atum.color(.muted, scheme: scheme))
            }
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityIdentifier("assistant.reach.feedback")
        }
        .listRowBackground(feedback.isError ? atum.kitColor(.dangerFill, scheme: scheme)
                                            : atum.color(.cell, scheme: scheme))
        .onChange(of: feedback, initial: true) { _, current in
            AccessibilityNotification.Announcement(line(current.line)).post()
        }
    }

    // MARK: Values

    private var isUnblocking: Binding<Bool> {
        Binding(get: { unblocking != nil }, set: { if !$0 { unblocking = nil } })
    }

    private var isPromoting: Binding<Bool> {
        Binding(get: { promoting != nil }, set: { if !$0 { promoting = nil } })
    }

    private var unblockTitle: String {
        guard let entry = unblocking else { return "" }
        return line(Presentation.unblockAssistantConfirmation(personName: name(entry.visitorMxid)).title)
    }

    private var unblockBody: String {
        guard let entry = unblocking else { return "" }
        return line(Presentation.unblockAssistantConfirmation(personName: name(entry.visitorMxid)).body)
    }

    private var promoteTitle: String {
        guard let item = promoting else { return "" }
        return line(Presentation.promoteStrangerConfirmation(visitorName: name(item)).title)
    }

    private var promotionCap: Int64? {
        guard let cap = Presentation.parseUSDToMicro(promotionLimit),
              (1...AssistantReachabilityContract.maxPromoteMonthlyMicroUsd).contains(cap) else { return nil }
        return cap
    }

    private var promoteBody: String {
        guard let item = promoting else { return "" }
        let body = line(Presentation.promoteStrangerConfirmation(visitorName: name(item)).body)
        guard let cap = promotionCap else { return body }
        return body + "\n" + line(.init(.personCardReachCapDetail, arguments: [.text(Presentation.formatMicroUSD(cap))]))
    }

    private func name(_ mxid: String) -> String { PeopleNameWords.person(nil, userID: mxid) }

    private func name(_ item: Presentation.StrangerItem) -> String {
        item.visitorDisplayName.isEmpty ? name(item.visitorMxid) : item.visitorDisplayName
    }

    private func wireMode(_ mode: Presentation.AudienceMode) -> AssistantAudienceMode {
        switch mode {
        case .onlyMe: .onlyMe
        case .friends: .friends
        case .anyoneRequests: .anyoneRequests
        case .anyoneFrontDesk: .anyoneFrontDesk
        }
    }

    /// Loads the drafts from a new server revision (never over the person's edits
    /// to the same revision).
    private func adopt(_ policy: AssistantAccessPolicy?) {
        guard let policy, policy.revision != loadedRevision else { return }
        loadedRevision = policy.revision
        capText = Presentation.editableUSD(policy.contactMonthlyMicroUsd > 0
            ? policy.contactMonthlyMicroUsd : Presentation.defaultContactCapMicroUsd)
        budgetText = Presentation.editableUSD(policy.contactsMonthlyBudgetMicroUsd > 0
            ? policy.contactsMonthlyBudgetMicroUsd : Presentation.defaultMonthlyBudgetMicroUsd)
        modeDraft = policy.audienceMode
        discoverableDraft = policy.publicDiscoverable
        strangerCapText = Presentation.editableUSD(policy.strangerMonthlyMicroUsd)
        maxVisitorsDraft = min(max(policy.strangerMaxMonthlyVisitors,
                                   AssistantReachabilityContract.minStrangerMaxMonthlyVisitors),
                               AssistantReachabilityContract.maxStrangerMaxMonthlyVisitors)
    }

    private func text(_ key: AssistantReachText.Key) -> String { AssistantReachText.text(design, key) }
    private func line(_ line: Presentation.CopyLine) -> String { AssistantReachText.line(design, line) }

    // MARK: Actions

    private func setReach(_ enabled: Bool) {
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                _ = try await store.setContactsReach(enabled: enabled)
            } catch let failure as AssistantReachabilityFailure {
                report(failure, map: Presentation.ownerReachError)
            } catch {}
        }
    }

    private func saveLimits() {
        guard let cap = Presentation.parseUSDToMicro(capText),
              let budget = Presentation.parseUSDToMicro(budgetText) else { return }
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                _ = try await store.setContactsReach(enabled: true, contactMonthlyMicroUsd: cap,
                                                     contactsMonthlyBudgetMicroUsd: budget)
            } catch let failure as AssistantReachabilityFailure {
                report(failure, map: Presentation.ownerReachError)
            } catch {}
        }
    }

    private func savePolicy() {
        guard let draft = policyDraft else { return }
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                _ = try await store.updatePolicy(draft)
                guard context.isBound else { return }
                feedback = AssistantReachFeedback(line: .init(.policySavedToast), isError: false)
            } catch let failure as AssistantReachabilityFailure {
                if failure == .publicDiscoveryUnavailable { discoverableDraft = false }
                report(failure, map: Presentation.ownerPolicyError)
            } catch let validation as AssistantAccessPolicyValidationError {
                report(.validation(validation), map: Presentation.ownerPolicyError)
            } catch {}
        }
    }

    private func unblock(_ entry: AssistantContactBlockEntry) {
        unblocking = nil
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                let response = try await store.unblockContact(visitorMxid: entry.visitorMxid,
                                                              unblockAllAssistants: entry.blockAllAssistants)
                guard response.unblocked else { throw AssistantReachabilityFailure.conflict }
                guard context.isBound else { return }
                feedback = AssistantReachFeedback(
                    line: Presentation.unblockSuccessToast(personName: name(entry.visitorMxid)), isError: false)
            } catch let failure as AssistantReachabilityFailure {
                report(failure) { _ in Presentation.blockActionError() }
            } catch {}
        }
    }

    private func approve(_ item: Presentation.StrangerItem, monthlyLimit: Int64? = nil) {
        let promote = monthlyLimit != nil
        promoting = nil
        guard let sessionID = try? NativeID(item.id) else { return }
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                guard let session = store.strangerSession(id: sessionID), session.room == item.roomID,
                      session.visitorMxid == item.visitorMxid, Presentation.StrangerSessionState(session.state) == item.state
                else { return }
                _ = try await store.approveStranger(sessionID: sessionID, promoteToGuest: promote,
                                                    monthlyMicroUsd: monthlyLimit)
                guard context.isBound else { return }
                let toast: Presentation.CopyLine = promote
                    ? .init(.strangersPromotedToast, arguments: [.text(name(item))])
                    : .init(.strangersApprovedToast, arguments: [.text(name(item))])
                feedback = AssistantReachFeedback(line: toast, isError: false)
            } catch let failure as AssistantReachabilityFailure {
                report(failure) { _ in Presentation.strangerActionError() }
            } catch {}
        }
    }

    private func unblockStranger(_ item: Presentation.StrangerItem) {
        guard let sessionID = try? NativeID(item.id) else { return }
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                guard let session = store.strangerSession(id: sessionID), session.room == item.roomID,
                      session.visitorMxid == item.visitorMxid, session.state == .blocked else { return }
                _ = try await store.unblockStranger(sessionID: sessionID)
                guard context.isBound else { return }
                feedback = AssistantReachFeedback(line: Presentation.unblockSuccessToast(personName: name(item)),
                                                  isError: false)
            } catch let failure as AssistantReachabilityFailure {
                report(failure) { _ in Presentation.strangerActionError() }
            } catch {}
        }
    }

    /// A refusal as its locked line; a cancelled, superseded or retired call says nothing.
    private func report(_ failure: AssistantReachabilityFailure,
                        map: (Presentation.RefusalReason) -> Presentation.CopyLine) {
        guard context.isBound, let reason = Presentation.RefusalReason(failure) else { return }
        feedback = AssistantReachFeedback(line: map(reason), isError: true)
    }
}

// MARK: - Turn on: the five disclosures

/// The mandatory confirmation before saved contacts may message the
/// assistant (plan §6.8): the limits, prepaid-only billing, friends parity,
/// Keep for invitation contacts, and that saved people can tell.
struct AssistantReachEnableSheet: View {
    let design: LiveDesign
    let context: AssistantReachabilityContext
    let capMicroUsd: Int64?
    let budgetMicroUsd: Int64?
    let report: (AssistantReachFeedback?) -> Void

    @ObservedObject private var store: AssistantReachabilityStore
    @State private var submitted = false
    @State private var failure: AssistantReachabilityPresentation.CopyLine?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    init(design: LiveDesign, context: AssistantReachabilityContext, capMicroUsd: Int64?, budgetMicroUsd: Int64?,
         report: @escaping (AssistantReachFeedback?) -> Void) {
        self.design = design
        self.context = context
        self.capMicroUsd = capMicroUsd
        self.budgetMicroUsd = budgetMicroUsd
        self.report = report
        _store = ObservedObject(wrappedValue: context.store)
    }

    /// The limits the confirmation names and the write sends: the owner's
    /// valid draft, else the OD-6 defaults.
    private var cap: Int64 {
        guard let capMicroUsd, capMicroUsd > 0 else { return AssistantReachabilityPresentation.defaultContactCapMicroUsd }
        return capMicroUsd
    }

    private var budget: Int64 {
        guard let budgetMicroUsd, budgetMicroUsd > 0 else {
            return AssistantReachabilityPresentation.defaultMonthlyBudgetMicroUsd
        }
        return budgetMicroUsd
    }

    var body: some View {
        let confirmation = AssistantReachabilityPresentation.reachEnableConfirmation(
            perContactCapMicroUsd: cap, monthlyBudgetMicroUsd: budget)
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                Text(verbatim: AssistantReachText.text(design, confirmation.title))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                bullet(AssistantReachText.line(design, confirmation.budgetLine), id: "budget")
                bullet(AssistantReachText.text(design, confirmation.billingLine), id: "billing")
                bullet(AssistantReachText.text(design, confirmation.friendsLine), id: "friends")
                bullet(AssistantReachText.text(design, confirmation.inviteKeepLine), id: "invite-keep")
                bullet(AssistantReachText.text(design, confirmation.visibilityLine), id: "visibility")
                if let failure {
                    Text(verbatim: AssistantReachText.line(design, failure))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("assistant.reach.confirm.error")
                }
                Button {
                    confirm()
                } label: {
                    Text(verbatim: AssistantReachText.text(design, submitted ? confirmation.confirmingAction
                                                                             : confirmation.confirmAction))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                .disabled(submitted || store.isSavingPolicy || !context.isBound)
                .accessibilityIdentifier("assistant.reach.confirm.turnOn")
                Button(PersonalContactsCopy.text(.cancelAction, design: design)) { dismiss() }
                    .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                    .frame(maxWidth: .infinity)
                    .disabled(submitted)
                    .accessibilityIdentifier("assistant.reach.confirm.cancel")
            }
            .padding(kit.space(.s6))
        }
        .scrollBounceBehavior(.basedOnSize)
        .interactiveDismissDisabled(submitted)
        .presentationDetents([.large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .onChange(of: context.accountGeneration) { _, _ in dismiss() }
        .accessibilityIdentifier("assistant.reach.confirm-sheet")
    }

    private func bullet(_ value: String, id: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
            Image(atum.symbol(.checkCircle))
                .imageScale(.small)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
            Text(verbatim: value)
                .font(.body)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("assistant.reach.disclosure.\(id)")
    }

    private func confirm() {
        guard !submitted, context.isBound else { return }
        submitted = true
        failure = nil
        Task { @MainActor in
            defer { submitted = false }
            guard context.isBound else { return dismiss() }
            do {
                _ = try await store.setContactsReach(enabled: true, contactMonthlyMicroUsd: cap,
                                                     contactsMonthlyBudgetMicroUsd: budget)
                report(nil)
                dismiss()
            } catch let error as AssistantReachabilityFailure {
                guard context.isBound, let reason = AssistantReachabilityPresentation.RefusalReason(error) else {
                    return dismiss()
                }
                failure = AssistantReachabilityPresentation.ownerReachError(reason)
            } catch {
                dismiss()
            }
        }
    }
}

// MARK: - App Review 1.2: Report, Block and Leave

/// Report an outside visitor, and optionally block them and leave the chat,
/// or just leave. Every path reachable without an API client.
struct AssistantStrangerSafetySheet: View {
    let design: LiveDesign
    let context: AssistantReachabilityContext
    let item: AssistantReachabilityPresentation.StrangerItem
    let report: (AssistantReachFeedback?) -> Void

    @ObservedObject private var store: AssistantReachabilityStore
    @State private var reason: AssistantReachabilityPresentation.SafetyReportReason?
    @State private var working = false
    @State private var failure: AssistantReachText.Key?
    @State private var sentReport = false
    @State private var blocked = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    init(design: LiveDesign, context: AssistantReachabilityContext,
         item: AssistantReachabilityPresentation.StrangerItem,
         report: @escaping (AssistantReachFeedback?) -> Void) {
        self.design = design
        self.context = context
        self.item = item
        self.report = report
        _store = ObservedObject(wrappedValue: context.store)
    }

    var body: some View {
        let model = AssistantReachabilityPresentation.safetySheetModel()
        NavigationStack {
            List {
                Section {
                    Text(verbatim: text(model.subtitle))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
                Section {
                    ForEach(model.reasons, id: \.reason) { option in
                        Button { reason = option.reason } label: {
                            HStack(spacing: kit.space(.s3)) {
                                Text(verbatim: text(option.label))
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                if reason == option.reason {
                                    Image(atum.symbol(.check))
                                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(reason == option.reason ? .isSelected : [])
                        .accessibilityIdentifier("assistant.safety.reason.\(option.reason.rawValue)")
                    }
                } footer: {
                    Text(verbatim: text(model.privacyNote))
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
                if sentReport { Section { Text(verbatim: text(model.successToast)) } }
                if let failure {
                    Section {
                        Text(verbatim: text(failure))
                            .foregroundStyle(atum.color(.danger, scheme: scheme))
                            .accessibilityIdentifier("assistant.safety.error")
                    }
                    .listRowBackground(atum.kitColor(.dangerFill, scheme: scheme))
                }
                Section {
                    if !sentReport {
                        action(model.submitAction, .reportOnly, needsReason: true, id: "report")
                        action(model.reportAndLeaveAction, .reportAndLeave, needsReason: true, id: "report-leave")
                        action(model.reportBlockAndLeaveAction, .reportBlockAndLeave, needsReason: true,
                               id: "report-block-leave", destructive: true)
                    }
                    if !blocked {
                        action(.personCardBlockAssistantAction, .blockOnly, needsReason: false, id: "block", destructive: true)
                    }
                    action(model.leaveAction, .leaveOnly, needsReason: false, id: "leave", destructive: true)
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            .navigationTitle(text(model.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PersonalContactsCopy.text(.cancelAction, design: design)) { dismiss() }
                        .disabled(working)
                        .accessibilityIdentifier("assistant.safety.cancel")
                }
            }
            .disabled(working)
        }
        .atumDesign(visual: atum)
        .presentationDetents([.large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .interactiveDismissDisabled(working)
        .onChange(of: context.accountGeneration) { _, _ in dismiss() }
        .accessibilityIdentifier("assistant.safety.sheet")
    }

    private func action(_ key: AssistantReachText.Key, _ safetyAction: AssistantStrangerSafetyAction,
                        needsReason: Bool, id: String, destructive: Bool = false) -> some View {
        Button(role: destructive ? .destructive : nil) {
            perform(safetyAction)
        } label: {
            Text(verbatim: text(key))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .disabled(working || (needsReason && reason == nil))
        .accessibilityIdentifier("assistant.safety.\(id)")
    }

    private func perform(_ safetyAction: AssistantStrangerSafetyAction) {
        guard !working, context.isBound else { return }
        let wireReason = reason.map(wireReason)
        working = true
        failure = nil
        Task { @MainActor in
            defer { working = false }
            guard context.isBound, let sessionID = try? NativeID(item.id) else { return dismiss() }
            do {
                let result = try await store.performSafetyAction(
                    roomID: item.roomID, visitorMxid: item.visitorMxid,
                    sessionID: sessionID, action: safetyAction, reason: wireReason)
                guard context.isBound else { return dismiss() }
                if result.reported && safetyAction != .reportOnly && !result.leftRoom {
                    sentReport = true
                    blocked = result.blocked
                    failure = safetyAction == .reportBlockAndLeave && !blocked ? .blockActionError : .strangersActionError
                    return
                }
                report(result.reported
                       ? AssistantReachFeedback(line: .init(AssistantReachabilityPresentation.safetySheetModel().successToast),
                                                isError: false)
                       : nil)
                dismiss()
            } catch {
                guard context.isBound else { return dismiss() }
                let key: AssistantReachText.Key = safetyAction == .blockOnly ? .blockActionError
                    : safetyAction == .leaveOnly ? .strangersActionError : .strangerReportError
                failure = key
                AccessibilityNotification.Announcement(text(key)).post()
            }
        }
    }

    private func wireReason(_ reason: AssistantReachabilityPresentation.SafetyReportReason) -> AssistantSafetyReportReason {
        switch reason {
        case .spam: .spam
        case .harassment: .harassment
        case .impersonation: .impersonation
        case .other: .other
        }
    }

    private func text(_ key: AssistantReachText.Key) -> String { AssistantReachText.text(design, key) }
}

// MARK: - Person card: Block / Unblock from the assistant

/// "Assistant access" on a saved person's card while contact reach is on (or
/// the person is blocked): their badge, the per-contact limit, and Block from
/// assistant (optionally all assistants) or Unblock.
struct PersonalContactAssistantReachSection: View {
    let design: LiveDesign
    let subject: String
    let personName: String
    let context: AssistantReachabilityContext

    @ObservedObject private var store: AssistantReachabilityStore
    @State private var confirmingBlock = false
    @State private var confirmingUnblock = false
    @State private var feedback: AssistantReachFeedback?
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    private typealias Presentation = AssistantReachabilityPresentation

    init(design: LiveDesign, subject: String, personName: String, context: AssistantReachabilityContext) {
        self.design = design
        self.subject = subject
        self.personName = personName
        self.context = context
        _store = ObservedObject(wrappedValue: context.store)
    }

    private var isBlocked: Bool { store.isContactBlocked(mxid: subject) }
    private var snapshot: Presentation.PolicySnapshot? { store.policy.map(Presentation.PolicySnapshot.init) }

    var body: some View {
        if context.isBound, case .loaded = store.contactBlocksState, !store.isContactBlocksStale,
           Presentation.personCardReachVisible(
            status: Presentation.LoadStatus(store.policyState), policy: snapshot, isBlocked: isBlocked) {
            section
        }
    }

    /// Run by the card's always-present form (a hidden section has nothing to
    /// hang a task on): bind to the primary assistant and read policy and blocks.
    static func prepare(_ context: AssistantReachabilityContext) async {
        guard !Task.isCancelled, context.activate(), context.isBound else { return }
        let store = context.store
        await store.refreshPolicy()
        guard context.isBound, store.policy != nil, !Task.isCancelled else { return }
        await store.refreshContactBlocks()
    }

    private var section: some View {
        let badge = Presentation.personCardReachBadge(isBlocked: isBlocked, isInviteOrigin: false,
                                                      effectiveReachOn: snapshot?.effectiveContactsReach == true)
        return Section {
            PersonalContactCapsule(design: design, text: text(badge.copyKey),
                                   tone: badge == .blocked ? .warning : .quiet)
                .accessibilityIdentifier("contact.reach.badge.\(String(describing: badge))")
            if badge == .allowed, let policy = store.policy {
                Text(verbatim: line(.init(.personCardReachCapDetail,
                                          arguments: [.text(Presentation.formatMicroUSD(policy.contactMonthlyMicroUsd))])))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            if let feedback {
                Text(verbatim: line(feedback.line))
                    .font(.footnote)
                    .foregroundStyle(feedback.isError ? atum.color(.danger, scheme: scheme)
                                                      : atum.color(.soft, scheme: scheme))
                    .accessibilityIdentifier("contact.reach.feedback")
            }
            if isBlocked {
                Button { confirmingUnblock = true } label: {
                    Label(text(.personCardUnblockAction), image: atum.symbol(.eye))
                        .frame(minHeight: 44)
                }
                .disabled(store.inFlightContactMXIDs.contains(subject))
                .accessibilityIdentifier("contact.reach.unblock")
            } else {
                Button(role: .destructive) { confirmingBlock = true } label: {
                    Label(text(.personCardBlockAssistantAction), image: atum.symbol(.eyeOff))
                        .frame(minHeight: 44)
                }
                .disabled(store.inFlightContactMXIDs.contains(subject))
                .accessibilityIdentifier("contact.reach.block")
            }
        } header: {
            Text(verbatim: text(.personCardReachSectionTitle))
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .confirmationDialog(line(Presentation.blockAssistantConfirmation(personName: personName).title),
                            isPresented: $confirmingBlock, titleVisibility: .visible) {
            let confirmation = Presentation.blockAssistantConfirmation(personName: personName)
            Button(text(confirmation.confirmAction), role: .destructive) { block(all: false) }
            Button(text(confirmation.blockAllAssistantsOption), role: .destructive) { block(all: true) }
            Button(PersonalContactsCopy.text(.cancelAction, design: design), role: .cancel) {}
        } message: {
            Text(verbatim: line(Presentation.blockAssistantConfirmation(personName: personName).body))
        }
        .alert(line(Presentation.unblockAssistantConfirmation(personName: personName).title),
               isPresented: $confirmingUnblock) {
            Button(text(.unblockConfirmAction)) { unblock() }
            Button(PersonalContactsCopy.text(.cancelAction, design: design), role: .cancel) {}
        } message: {
            Text(verbatim: line(Presentation.unblockAssistantConfirmation(personName: personName).body))
        }
    }

    private func block(all: Bool) {
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                _ = try await store.blockContact(visitorMxid: subject, blockAllAssistants: all)
                guard context.isBound else { return }
                feedback = AssistantReachFeedback(
                    line: Presentation.blockSuccessToast(personName: personName, blockAllAssistants: all), isError: false)
            } catch let failure as AssistantReachabilityFailure {
                guard context.isBound, Presentation.RefusalReason(failure) != nil else { return }
                feedback = AssistantReachFeedback(line: Presentation.blockActionError(), isError: true)
            } catch {}
        }
    }

    private func unblock() {
        let all = store.isContactBlockedAllAssistants(mxid: subject)
        Task { @MainActor in
            guard context.isBound else { return }
            do {
                let response = try await store.unblockContact(visitorMxid: subject, unblockAllAssistants: all)
                guard response.unblocked else { throw AssistantReachabilityFailure.conflict }
                guard context.isBound else { return }
                feedback = AssistantReachFeedback(line: Presentation.unblockSuccessToast(personName: personName),
                                                  isError: false)
            } catch let failure as AssistantReachabilityFailure {
                guard context.isBound, Presentation.RefusalReason(failure) != nil else { return }
                feedback = AssistantReachFeedback(line: Presentation.blockActionError(), isError: true)
            } catch {}
        }
    }

    private func text(_ key: AssistantReachText.Key) -> String { AssistantReachText.text(design, key) }
    private func line(_ line: Presentation.CopyLine) -> String { AssistantReachText.line(design, line) }
}

// MARK: - Shell seam

/// `AssistantSafetyActionHandler` over the live Matrix session: Report goes to
/// the homeserver (`Room.reportRoom`, a fixed category token) and Leave leaves
/// the room. A missing session or a failed call throws (the sheet says so).
@MainActor
final class LiveAssistantSafetyHandler: AssistantSafetyActionHandler {
    private weak var session: LiveMatrixSession?
    private let isCurrent: @MainActor () -> Bool

    init(session: LiveMatrixSession, isCurrent: @escaping @MainActor () -> Bool) {
        self.session = session
        self.isCurrent = isCurrent
    }

    func submitStrangerReport(roomID: String, visitorMxid: String, reason: AssistantSafetyReportReason) async throws {
        guard isCurrent(), let session, await session.reportRoom(roomID: roomID, reason: reason.rawValue), isCurrent() else {
            throw AssistantReachabilityFailure.unavailable
        }
    }

    func leaveStrangerRoom(roomID: String) async throws {
        guard isCurrent(), let session, session.roomMembership(roomID) == .joined,
              await session.exit(roomID: roomID, forget: false), isCurrent() else {
            throw AssistantReachabilityFailure.unavailable
        }
    }
}
