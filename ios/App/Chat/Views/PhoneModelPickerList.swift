import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

// Ported from T3 Code (MIT, Copyright (c) 2026 T3 Tools Inc.), pingdotgg/t3code
// at bede1303c571f486c3bb3e095d9631ca7053c574. Notice:
// ios/App/Resources/ThirdPartyNotices/T3Code-ModelPicker-NOTICE.txt. Rule-by-rule sources
// are in docs/ports/r17-t3-model-picker.md.

/// The phone model picker, drawn as T3 Code mobile's model sheet (owner,
/// 2026-11-30: "do EXACTLY like T3 code does it… not just the thinking level
/// but everything"; T3 `ThreadSettingsSheet.tsx`, `ThreadSettingsRows.shared.tsx`).
/// One section per provider, the providers T3 treats as primary open and the
/// rest folded with their model count; starred models first inside their
/// provider; a tap stages a model and the bar's check saves it ("Save") or
/// closes ("Done"); the Options card below the catalog holds Reasoning, whose
/// levels open on their own page with T3's words. Search and the filter sit in
/// the bar at the foot, where T3's iPhone search toolbar puts them.
///
/// The rules are `PhoneModelPickerCatalog`; this view draws them. Rows come
/// only from decoded model-choice contracts and every save goes through the
/// container's existing fenced write: it owns no provider discovery, account
/// identity, credential or remote Mac route.
struct PhoneModelPickerList: View {
    enum Context: Equatable { case conversation, cloudAssistant, mac }

    typealias Row = PhoneModelPickerProjection.Row
    typealias Entry = PhoneModelPickerCatalog.Entry

    /// W4-Y2: the assistant's Work models from connected plan catalogs, each
    /// one a real pick (`work_selection_set`). Nil keeps the W4-X2 read-only
    /// hand-off, for a host that cannot write a Work selection.
    struct WorkRows {
        let rows: [PhoneModelPickerProjection.WorkRow]
        let answering: WorkModelSelection?
        /// The pick in flight.
        let saving: WorkModelSelection?
        /// Saves a staged Work model: the existing assistant-level
        /// `work_selection_set` using the provider default.
        let select: (WorkModelSelection) -> Void
        /// Desktop `planReadReason` for the plans Work reports while this
        /// read has not settled; nil once it has (`workPlanReadReason`).
        var planReadReason: PhoneModelPickerProjection.Row.Unavailable? = nil
        /// Once it has settled, why each plan that cannot be picked is greyed
        /// (desktop `workRelayPickerView`, `workRelayGreyed`).
        var relayGreyed: [AccountPlan: PhoneModelPickerProjection.WorkRelayGreyed] = [:]
    }

    let design: LiveDesign
    let matrixAccountID: String
    let destinationID: String
    let rows: [Row]
    let context: Context
    let savingRowID: String?
    let savingRow: Row?
    let saveFailed: Bool
    /// The levels the saved Atum model accepts (the composer's picker only:
    /// a destination's default has no level of its own to write).
    let thinking: PhoneModelPickerProjection.Thinking?
    /// The levels a staged Atum model accepts, before it is saved.
    let stagedThinking: (Row) -> PhoneModelPickerProjection.Thinking?
    let savingEffort: ManagedModelEffort?
    let showsEffortCost: Bool
    let selectEffort: (ManagedModelEffort) -> Void
    /// Returns a Mac to Atum's model; given only when its saved choice is a connection's.
    let switchBack: (() -> Void)?
    /// The account's plans with nothing to pick yet (connected nowhere or
    /// signed out): each gets "Use your {Plan} plan" and one Connect, which
    /// opens the connect sheet (desktop `AccountPlanConnectState`).
    let planConnects: [AccountPlan]
    /// The plans among them that need the owner to sign in again (the
    /// registry's `needs_attention`). ChatGPT's says so in desktop's words.
    let planSignInAgain: Set<AccountPlan>
    /// Makes the connect sheet's registry poll when it opens (bound to that
    /// account session; it never rotates the grant).
    let makeConnectionsPoll: AccountPlanPollFactory?
    /// REQ-NF4B-COMPANION-BRIDGES-01 Surface 1: on a verified zero-Mac account
    /// the picker offers the Mac app (`MacCompanionBridgeCard`) and the connect
    /// sheet says where to connect; anything else draws no bridge.
    let macPresence: MacPairingPresence
    /// The sheet saw a plan land: the picker takes that registry, so the
    /// plan's Connect entry goes away.
    let onConnectionsChanged: @MainActor (AccountConnections) -> Void
    /// W4-X2: the destination readback's own line, drawn above the models
    /// (a failure leaves every loaded catalog visible and read-only).
    let destinationStatus: PhoneModelPickerStatus?
    /// One line per account source still loading or failed (desktop #126).
    let providerStatuses: [PhoneModelPickerStatus]
    /// Plans Work reports on a Mac: read-only models with a hand-off to the
    /// Mac, never a native consent the phone cannot host.
    let handoffs: [PhoneModelPickerProjection.WorkPlanHandoff]
    let work: WorkRows?
    let retry: (PhoneModelPickerStatus.Source) -> Void
    /// Saves a staged row, with the reasoning level chosen for it (nil keeps
    /// the level a pick of that model writes).
    let select: (Row, ManagedModelEffort?) -> Void

    @State private var query = ""
    @State private var filter = PhoneModelPickerCatalog.Filter.none
    /// T3 `providerExpansionOverrides`: providers a person opened or closed.
    @State private var expansionOverrides: Set<String> = []
    /// T3 nitro `expandedLegacyAtom`: providers whose older models a person
    /// opened with "Show more", until the sheet opens again.
    @State private var legacyExpanded: Set<String> = []
    /// T3 `pendingModel`: the staged model's key, saved by the bar's check.
    @State private var pending: String?
    @State private var stagedEffort: ManagedModelEffort?
    /// Work reports the saved choice directly. SwiftUI can coalesce a fast
    /// write and its acknowledgment into a single render with no busy frame.
    private var committing: Bool { committingCloud || work?.saving != nil }
    @State private var committingCloud = false
    /// The container began that save (its saving state turned on).
    @State private var commitStarted = false
    @State private var preferences: ModelPickerPreferences
    @State private var connecting: AccountPlanConnectRequest?
    /// The sources whose failed line VoiceOver has been told about, so each
    /// failure is announced once, when its line first appears (desktop
    /// `role="alert"`). A line that loads again and fails again is new.
    @State private var announcedFailures: Set<PhoneModelPickerStatus.Source> = []
    /// T3 `Haptics.selectionAsync()` on every press.
    @State private var pressCount = 0
    /// The bar's controls grow with the text, to a cap, so a large type size
    /// never squeezes the filter symbol out of its circle.
    @ScaledMetric(relativeTo: .body) private var barControl = 44.0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private let preferenceStore: ModelPickerPreferencesStore

    /// `initialQuery` and `initialFilter` start the list in a searched or filtered
    /// state, for previews, the simulator slice and UI tests; the app passes neither.
    init(design: LiveDesign, matrixAccountID: String, destinationID: String, rows: [Row],
         context: Context, savingRowID: String?, savingRow: Row? = nil, saveFailed: Bool,
         preferenceStore: ModelPickerPreferencesStore = ModelPickerPreferencesStore(),
         initialQuery: String = "", initialFilter: PhoneModelPickerCatalog.Filter = .none,
         thinking: PhoneModelPickerProjection.Thinking? = nil,
         stagedThinking: @escaping (Row) -> PhoneModelPickerProjection.Thinking? = { _ in nil },
         savingEffort: ManagedModelEffort? = nil,
         showsEffortCost: Bool = true,
         selectEffort: @escaping (ManagedModelEffort) -> Void = { _ in },
         switchBack: (() -> Void)? = nil,
         planConnects: [AccountPlan] = [],
         planSignInAgain: Set<AccountPlan> = [],
         makeConnectionsPoll: AccountPlanPollFactory? = nil,
         macPresence: MacPairingPresence = .unknown,
         onConnectionsChanged: @escaping @MainActor (AccountConnections) -> Void = { _ in },
         destinationStatus: PhoneModelPickerStatus? = nil,
         providerStatuses: [PhoneModelPickerStatus] = [],
         handoffs: [PhoneModelPickerProjection.WorkPlanHandoff] = [],
         work: WorkRows? = nil,
         retry: @escaping (PhoneModelPickerStatus.Source) -> Void = { _ in },
         select: @escaping (Row, ManagedModelEffort?) -> Void) {
        self.destinationStatus = destinationStatus
        self.providerStatuses = providerStatuses
        self.handoffs = handoffs
        self.work = work
        self.retry = retry
        self.design = design
        self.matrixAccountID = matrixAccountID
        self.destinationID = destinationID
        self.rows = rows
        self.context = context
        self.savingRowID = savingRowID
        self.savingRow = savingRow
        self.saveFailed = saveFailed
        self.thinking = thinking
        self.stagedThinking = stagedThinking
        self.savingEffort = savingEffort
        self.showsEffortCost = showsEffortCost
        self.selectEffort = selectEffort
        self.switchBack = switchBack
        self.planConnects = planConnects
        self.planSignInAgain = planSignInAgain
        self.makeConnectionsPoll = makeConnectionsPoll
        self.macPresence = macPresence
        self.onConnectionsChanged = onConnectionsChanged
        self.select = select
        self.preferenceStore = preferenceStore
        _query = State(initialValue: initialQuery)
        _filter = State(initialValue: initialFilter)
        // Read before the first frame so a starred model never flashes unstarred.
        _preferences = State(initialValue: preferenceStore.read(matrixAccountID: matrixAccountID,
                                                                destinationID: destinationID))
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: PhoneModelPickerCopy { PhoneModelPickerCopy(design: design) }
    private var scope: String { matrixAccountID + "\u{0}" + destinationID }
    private var favorites: Set<String> { Set(preferences.favorites) }
    private var busy: Bool { savingRowID != nil || savingEffort != nil || work?.saving != nil }

    var body: some View {
        let sections = self.sections
        List {
            if let destinationStatus {
                Section { statusRow(destinationStatus) }
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.entries) { modelRow($0) }
                    if let toggle = section.legacyToggle { legacyToggleRow(section.key, toggle) }
                } header: {
                    providerHeader(section)
                }
            }
            if sections.isEmpty, drawnHandoffs.isEmpty || browsing {
                Section { emptyState }
            }
            if !shownProviderStatuses.isEmpty, !browsing {
                Section {
                    ForEach(shownProviderStatuses) { statusRow($0) }
                }
            }
            if !browsing {
                ForEach(drawnHandoffs) { handoffSection($0) }
            }
            if let options = displayedThinking {
                optionsSection(options)
            }
            if let switchBack {
                backToAtumSection(switchBack)
            }
            macCompanionBridgeSection
            if !planConnects.isEmpty, !browsing {
                planConnectSection
            }
            Section {
                Text(verbatim: contextCopy)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("phone.model.context")
            }
        }
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
        .scrollDismissesKeyboard(.immediately)
        // T3 refreshes the catalog on pull (`ThreadSettingsSheet.tsx:1199-1203`).
        .refreshable { retry(.destination) }
        // The foot is a bar, not an overlay: the list scrolls to its edge and
        // blurs softly under it, so a row never reads through the search field
        // and a failed-save note stays legible.
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaBar(edge: .bottom, spacing: 0) { bottomBar }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { confirmButton }
        }
        .accessibilityLabel(copy.text(.modelList))
        // T3 moves rows with a 180 ms layout transition on every catalog change.
        .motion(.quick, value: preferences)
        .motion(.quick, value: expansionOverrides)
        .motion(.quick, value: legacyExpanded)
        .motion(.quick, value: pending)
        .sensoryFeedback(.selection, trigger: pressCount)
        .task(id: scope) {
            preferences = preferenceStore.read(matrixAccountID: matrixAccountID,
                                               destinationID: destinationID)
        }
        .onChange(of: busy) { _, saving in
            if saving { commitStarted = committingCloud } else { settleCloudCommit() }
        }
        .onChange(of: failedStatuses, initial: true) { _, next in announceFailures(next) }
        .atumSheet(item: $connecting) { request in
            AccountPlanConnectSheet(design: design, request: request,
                                    makePoll: request.handoff ? nil : makeConnectionsPoll,
                                    macPresence: macPresence) { poll, request, announce in
                await poll.follow(request, onRegistry: onConnectionsChanged) { landing in
                    if let registry = landing.registry { onConnectionsChanged(registry) }
                    announce()
                    return true
                }
            }
        }
    }

    /// The plans a cloud assistant's picker offers to connect, once the
    /// account read has answered (an unread registry offers nothing).
    static func planConnects(_ account: PhoneSubscriptionAccount?) -> [AccountPlan] {
        account?.accountConnections.map(AccountConnectionsView.pickerConnectPlans) ?? []
    }

    /// The plans the registry says need signing in again.
    static func planSignInAgain(_ account: PhoneSubscriptionAccount?) -> Set<AccountPlan> {
        guard let registry = account?.accountConnections else { return [] }
        return Set(AccountConnectionsView.planRows(registry).filter { $0.state == .needsAttention }.map(\.plan))
    }

    // MARK: The catalog (T3 `buildThreadSettingsCatalogItems`)

    private var catalog: (rows: [Row], work: [PhoneModelPickerProjection.WorkRow]) {
        PhoneModelPickerProjection.pickerCatalog(rows: rows, work: work?.rows ?? [], answering: work?.answering,
                                                 savingRow: savingRow)
    }

    /// Every model as a T3 `ModelOption`: the cloud rows in catalog order,
    /// then the Work rows. Coming-soon and unavailable models are not listed
    /// (SMALL1, `PhoneModelPickerCatalog.listed`).
    private var entries: [Entry] {
        let catalog = self.catalog
        let cloud = catalog.rows.map { Entry(row: $0, label: shownName($0), subtitle: subtitle($0)) }
        guard work != nil else { return PhoneModelPickerCatalog.listed(cloud) }
        let workEntries = catalog.work.map { row in
            Entry(work: row, subtitle: row.macsOff ? copy.text(.macsOff) : "")
        }
        return PhoneModelPickerCatalog.listed(cloud + workEntries)
    }

    private var groups: [PhoneModelPickerCatalog.ProviderGroup] {
        PhoneModelPickerCatalog.groupByProvider(entries, label: label(forConnection:))
    }

    private var sections: [PhoneModelPickerCatalog.Section] {
        PhoneModelPickerCatalog.sections(groups, filter: filter, query: query, favorites: favorites,
                                         expansionOverrides: expansionOverrides,
                                         legacyExpanded: legacyExpanded, displayed: pending,
                                         locale: Locale(identifier: design.locale))
    }

    /// A search or a filter is looking at the list.
    private var browsing: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filter.isActive }

    private var pendingEntry: Entry? {
        pending.flatMap { key in entries.first { $0.key == key } }
    }

    /// T3 `isDisplayed`: the staged model when there is one, else the saved one.
    private func isDisplayed(_ entry: Entry) -> Bool {
        pending.map { $0 == entry.key } ?? entry.isApplied
    }

    /// T3 `ProviderHeader` (`ThreadSettingsSheet.tsx:150-225`): the provider's
    /// mark and name; a collapsible one also shows its model count while
    /// folded and a chevron, and a tap folds or opens it.
    @ViewBuilder
    private func providerHeader(_ section: PhoneModelPickerCatalog.Section) -> some View {
        let content = HStack(spacing: design.kit.space(.s2)) {
            providerMark(section.key)
            Text(verbatim: section.label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
            if section.collapsible {
                Spacer(minLength: design.kit.space(.s2))
                if section.collapsed {
                    Text(verbatim: "\(section.modelCount)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                Image(atum.symbol(.chevronDown))
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(section.collapsed ? 0 : 180))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .textCase(nil)
        .frame(minHeight: design.kit.phoneControlHeight(.regular))
        if section.collapsible {
            Button { toggleSection(section.key) } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // T3 reads "{provider}, {count} models" with `accessibilityState.expanded`.
            // SwiftUI has no expanded trait of its own, so VoiceOver gets a
            // disclosure's: the system says expanded or collapsed (its own value,
            // so the count rides in the label, as T3's does) and toggles it.
            .accessibilityRepresentation {
                DisclosureGroup(isExpanded: Binding(get: { !section.collapsed },
                                                    set: { _ in toggleSection(section.key) })) {
                    EmptyView()
                } label: {
                    Text(verbatim: section.label + ", " + copy.modelCount(section.modelCount))
                }
            }
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("phone.model.section.\(section.key)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("phone.model.section.\(section.key)")
        }
    }

    /// T3 `onToggleProvider`: fold or open one provider.
    private func toggleSection(_ key: String) {
        expansionOverrides = PhoneModelPickerCatalog.toggling(key, in: expansionOverrides)
    }

    /// T3 nitro's `LegacyToggleView` (`ModelPicker.tsx:401-420`): plain
    /// muted words in line with the model names, opening or closing a
    /// provider's older models. Drawn only when a contract marks a model
    /// legacy, which none does yet (`Entry.isLegacy`). The words are the
    /// fold's "Show more" / "Show less" (`MessageFoldPendingCopy`, the same
    /// words in all five locales); a picker-owned key is owed to the export.
    private func legacyToggleRow(_ provider: String, _ toggle: PhoneModelPickerCatalog.LegacyToggle) -> some View {
        Button {
            legacyExpanded = PhoneModelPickerCatalog.toggling(provider, in: legacyExpanded)
        } label: {
            Text(verbatim: foldWord(toggle == .showMore ? .showMore : .showLess))
                .font(.subheadline)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(maxWidth: .infinity, minHeight: design.kit.phoneControlHeight(.regular), alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .accessibilityIdentifier("phone.model.legacy.\(provider)")
    }

    private func foldWord(_ key: MessageFoldPendingCopy.Key) -> String {
        // PENDING-COPY: src.matrix.mobile-copy.mobileChatCopy.showMore / showLess
        if design.copy.contains(key.exportKey) { return design.text(key.exportKey) }
        return MessageFoldPendingCopy.text(key, locale: design.locale)
    }

    /// The empty catalog's words (`ThreadSettingsSheet.tsx:1156-1169`).
    private var emptyState: some View {
        let words: String = switch PhoneModelPickerCatalog.empty(filter: filter, query: query) {
        case .noFavorites: copy.text(.favoritesEmpty)
        case .noMatches: copy.text(.noMatches)
        case .noModels: copy.text(.noModels)
        }
        return Text(verbatim: words)
            .font(.subheadline)
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, design.kit.space(.s12))
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("phone.model.empty")
    }

    // MARK: Rows (T3 `ModelRowContent`)

    /// T3's model row (`ThreadSettingsRows.shared.tsx:37-165`,
    /// `ThreadSettingsRows.tsx:9-29`): the name, a Default badge, "Unavailable"
    /// when it cannot be used, the subtitle under it, the check on the model
    /// shown as chosen, and the star.
    private func modelRow(_ entry: Entry) -> some View {
        let displayed = isDisplayed(entry)
        return HStack(spacing: design.kit.space(.s2)) {
            Button { press(entry) } label: {
                HStack(spacing: design.kit.space(.s2)) {
                    VStack(alignment: .leading, spacing: 0) {
                        nameLine(entry)
                        if !entry.subtitle.isEmpty {
                            Text(verbatim: entry.subtitle)
                                .font(.caption)
                                .foregroundStyle(atum.color(.muted, scheme: scheme))
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if displayed {
                        Image(atum.symbol(.check))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(entry.isDisabled || committing)
            .accessibilityLabel([entry.label, entry.subtitle, machinesLine(entry)]
                .filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityValue(entry.isApplied ? copy.text(.current) : "")
            .accessibilityAddTraits(displayed ? .isSelected : [])
            .accessibilityIdentifier(rowID(entry))

            starButton(entry)
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    /// Renders `leading` beside `trailing` normally, stacking vertically at accessibility text sizes.
    @ViewBuilder
    private func adaptiveStack<Leading: View, Trailing: View>(
        hSpacing: CGFloat,
        vSpacing: CGFloat,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: vSpacing) {
                leading()
                trailing()
            }
        } else {
            HStack(spacing: hSpacing) {
                leading()
                trailing()
            }
        }
    }

    /// The name with its badges: T3's one line at normal sizes. At
    /// accessibility sizes the badges go under the name and the name wraps,
    /// as the phone's picker always drew it there.
    @ViewBuilder
    private func nameLine(_ entry: Entry) -> some View {
        let name = Text(verbatim: entry.label)
            .font(.body.weight(.medium))
            .foregroundStyle(atum.color(entry.isDisabled ? .soft : .ink, scheme: scheme))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        adaptiveStack(hSpacing: design.kit.space(.s2), vSpacing: design.kit.space(.s1)) {
            name
        } trailing: {
            if entry.isDefault || entry.isUnavailable {
                HStack(spacing: design.kit.space(.s2)) { badges(entry) }
            }
        }
    }

    @ViewBuilder
    private func badges(_ entry: Entry) -> some View {
        if entry.isDefault {
            Text(verbatim: copy.text(.badgeDefault))
                .font(.caption2.weight(.bold))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .padding(.horizontal, design.kit.space(.s1) + 2) // design-lint: allow: T3 badge px-1.5 (6 pt)
                .padding(.vertical, 2) // design-lint: allow: T3 badge py-0.5 (2 pt)
                .background(atum.color(.bubble, scheme: scheme),
                            in: RoundedRectangle(cornerRadius: design.kit.radius(.xs), style: .continuous))
                .fixedSize()
        }
        if entry.isUnavailable {
            Text(verbatim: copy.text(.unavailable))
                .font(.caption)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize()
        }
    }

    private func starButton(_ entry: Entry) -> some View {
        let favorite = favorites.contains(entry.favoriteKey)
        return Button { toggleFavorite(entry.favoriteKey) } label: {
            Image(atum.symbol(favorite ? .starFilled : .star))
                .foregroundStyle(atum.color(favorite ? .ink : .soft, scheme: scheme))
                .frame(width: design.kit.phoneControlHeight(.regular),
                       height: design.kit.phoneControlHeight(.regular))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // T3: "Add to favorites: {provider}, {model}".
        .accessibilityLabel(copy.text(favorite ? .unfavorite : .favorite) + ": "
            + label(forConnection: entry.providerKey) + ", " + entry.label)
        .accessibilityAddTraits(favorite ? .isSelected : [])
        .accessibilityIdentifier("phone.model.favorite.\(entry.favoriteKey)")
    }

    private func rowID(_ entry: Entry) -> String {
        switch entry.payload {
        case let .cloud(row): "phone.model.row.\(row.accessibilityID)"
        case let .work(row): "phone.model.work." + row.id.plan.pickerID + ".model." + row.id.model
        }
    }

    /// Desktop `pickerMachinesLine`: a Work row's Macs, "MacBook Air is on ·
    /// Mac mini is off", in its label (desktop puts it in the row's label and
    /// tooltip; the phone has no tooltip, so VoiceOver reads it).
    private func machinesLine(_ entry: Entry) -> String {
        guard case let .work(row) = entry.payload else { return "" }
        return row.machines.map { machine in
            let name = machine.name ?? copy.text(.aMac)
            return copy.text(machine.online ? .machineOn : .machineOff, [.text(name)])
        }.joined(separator: " · ")
    }

    /// An Atum row whose offer has not named its model yet reads "Loading
    /// model…" (desktop #186), never a built-in name.
    private func shownName(_ row: Row) -> String {
        row.namePending ? copy.text(.modelLoading) : row.displayName
    }

    /// T3's subtitle slot holds what Atum's catalog says under a name: why a
    /// subscription's model cannot run now, or Atum's own line for a line-up model.
    private func subtitle(_ row: Row) -> String {
        if let unavailable = row.unavailable { return copy.unavailable(unavailable) }
        if let tagline = row.tagline { return copy.tagline(tagline) }
        return ""
    }

    // MARK: Staging and saving (T3 `pressModel`, `commitPendingModel`)

    private func press(_ entry: Entry) {
        guard !entry.isDisabled, !committing else { return }
        pressCount += 1
        let next = PhoneModelPickerCatalog.pendingAfterPress(entry)
        if next != pending { stagedEffort = nil }
        pending = next
    }

    /// The bar's check (T3 `AppBar` confirm, `ThreadSettingsSheet.tsx:1417-1422`):
    /// "Save" while a model is staged, else "Done". It spins while the save runs.
    @ViewBuilder
    private var confirmButton: some View {
        if committing {
            ProgressView()
                .accessibilityLabel(copy.save)
                .accessibilityIdentifier("phone.model.confirm")
        } else {
            Button { confirm() } label: {
                Image(atum.symbol(.check))
            }
            .buttonStyle(.glassProminent)
            .disabled(busy)
            .accessibilityLabel(pending == nil ? copy.done : copy.save)
            .accessibilityIdentifier("phone.model.confirm")
        }
    }

    private func confirm() {
        guard pending != nil, pendingEntry != nil else { return dismiss() }
        // Staging wrote nothing; this is the one write (T3 nitro `confirm`).
        guard !busy, let commit = PhoneModelPickerCatalog.commit(pending, stagedEffort: stagedEffort,
                                                                 in: entries) else { return }
        pressCount += 1
        switch commit {
        case let .work(choice):
            work?.select(choice)
            return
        case let .cloud(row, effort):
            committingCloud = true
            commitStarted = false
            select(row, effort)
        }
        // A pick the container refused starts no save, so nothing will land:
        // the staged model stays and the check comes back.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            if committingCloud, !commitStarted { committingCloud = false }
        }
    }

    /// The staged save has ended: it landed and the sheet closes, as T3's
    /// Save does; or it failed, and the staged model stays for another try.
    private func settleCloudCommit() {
        guard committingCloud, commitStarted else { return }
        committingCloud = false
        commitStarted = false
        guard let pending else { return }
        if entries.first(where: { $0.key == pending })?.isApplied == true, !saveFailed {
            self.pending = nil
            dismiss()
        }
    }

    // MARK: Options (T3 `ThreadSettingsOptionsItem`)

    /// The Reasoning levels for the model shown as chosen: the staged one's
    /// when a model is staged (T3 `displayedDescriptors`; nitro
    /// `ModelPicker.tsx:669-677, 727`), whichever provider it belongs to,
    /// else the saved one's.
    private var displayedThinking: PhoneModelPickerProjection.Thinking? {
        guard let entry = pendingEntry else { return thinking }
        let staged: PhoneModelPickerProjection.Thinking? = switch entry.payload {
        case let .cloud(row): stagedThinking(row)
        case .work: nil // The current read cannot prove per-model support on the pinned Mac.
        }
        guard let staged else { return nil }
        return .init(model: staged.model, levels: staged.levels, current: stagedEffort ?? staged.current)
    }

    private var displayedEffortCostsProtons: Bool {
        guard let pendingEntry else { return showsEffortCost }
        if case let .cloud(row) = pendingEntry.payload { return row.source == .atum && !row.isSubscription }
        return false
    }

    private var shownLevel: ManagedModelEffort? {
        pending == nil ? (savingEffort ?? thinking?.current) : displayedThinking?.current
    }

    /// "Options", then one row per option: T3's `DisclosureRow` with the
    /// option's label and its current value, opening the choice page
    /// (`ThreadSettingsSheet.tsx:988-1054`). Atum's contracts carry one
    /// option, the reasoning level.
    private func optionsSection(_ options: PhoneModelPickerProjection.Thinking) -> some View {
        Section {
            NavigationLink {
                reasoningChoices(options)
            } label: {
                HStack(spacing: design.kit.space(.s2)) {
                    Text(verbatim: PhoneModelPickerCatalog.reasoningLabel)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Spacer(minLength: design.kit.space(.s2))
                    if let shownLevel {
                        Text(verbatim: PhoneModelPickerCatalog.effortLabel(shownLevel))
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
            }
            .disabled(committing || (pending == nil && busy))
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityIdentifier("phone.model.reasoning")
        } header: {
            Text(verbatim: copy.text(.options))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .textCase(nil)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// The choice page (`ThreadSettingsChoiceContent`, `ThreadSettingsRows.shared.tsx:167-191`):
    /// each level by T3's word, the chosen one checked; a tap applies it and
    /// goes back. The saved model's level is written at once (T3
    /// `onUpdateOptionSelections`); a staged model's waits for Save.
    private func reasoningChoices(_ options: PhoneModelPickerProjection.Thinking) -> some View {
        PhoneModelReasoningChoices(design: design, levels: options.levels, current: shownLevel,
                                   description: { level in
                                       displayedEffortCostsProtons && [.high, .xhigh, .max].contains(level)
                                           ? copy.text(.effortProtons) : nil
                                   },
                                   choose: { level in
                                       switch PhoneModelPickerCatalog.levelChoice(level, pending: pending,
                                                                                  applied: thinking, busy: busy) {
                                       case let .stage(staged): stagedEffort = staged
                                       case let .writeApplied(applied): selectEffort(applied)
                                       case .ignore: break
                                       }
                                   })
    }

    // MARK: Settled reads and the Mac hand-off (W4-X2)

    /// The hand-off groups drawn now. While the ChatGPT relay read is loading
    /// or has failed, its line stands for ChatGPT; desktop never offers a
    /// ChatGPT hand-off on a device that reaches the relay (`model-picker.tsx`
    /// `relayReadReason`), so the same models are not listed twice (W4-X2 r2).
    private var shownHandoffs: [PhoneModelPickerProjection.WorkPlanHandoff] {
        guard providerStatuses.contains(where: { $0.source == .chatGPT })
                || catalog.rows.contains(where: { $0.isSubscription && $0.source == .chatGPTPlan }) else { return handoffs }
        return handoffs.filter { $0.plan != .codex }
    }

    /// Why the reported plans are read-only here (desktop `planReadReason`):
    /// a picker with no Work read says the connections could not be reached;
    /// one with a Work read says loading or the same, until it settles.
    private var handoffReason: PhoneModelPickerProjection.Row.Unavailable? {
        work.map(\.planReadReason) ?? PhoneModelPickerProjection.workPlanReadReason(readsWork: false,
                                                                                    eligibility: nil)
    }

    /// Desktop `relayNote` for a reported plan once this picker's Work read
    /// settled: why its rows are greyed. Nil while the read is pending (then
    /// `handoffReason` speaks) and for a plan that can be picked.
    private func relayGreyed(_ plan: AccountPlan) -> PhoneModelPickerProjection.WorkRelayGreyed? {
        guard handoffReason == nil else { return nil }
        return work?.relayGreyed[plan]
    }

    /// The reported plans drawn read-only: every one while the read is
    /// pending or absent (`handoffReason`), and once it settled only those it
    /// greys (`relayGreyed`), without a model a Work row already lists (a
    /// saved choice outside a pending read). A plan left with no model still
    /// keeps its section for the note: desktop draws a section's note with
    /// zero rows (`model-picker-sections.ts` :196, `subscriptionNoteShown`),
    /// so a saved plan whose only model is the saved row still says why.
    private var drawnHandoffs: [PhoneModelPickerProjection.WorkPlanHandoff] {
        let listed = Set((work?.rows ?? []).map { $0.id.plan.rawValue + "\u{0}" + $0.id.model })
        return shownHandoffs.compactMap { handoff -> PhoneModelPickerProjection.WorkPlanHandoff? in
            guard handoffReason != nil || relayGreyed(handoff.plan) != nil else { return nil }
            let models = handoff.models.filter { !listed.contains(handoff.plan.rawValue + "\u{0}" + $0.id) }
            return PhoneModelPickerProjection.WorkPlanHandoff(plan: handoff.plan, models: models)
        }
    }

    private var shownProviderStatuses: [PhoneModelPickerStatus] {
        guard catalog.work.contains(where: { $0.id.plan == .codex }) else { return providerStatuses }
        return providerStatuses.filter { $0.source != .chatGPT }
    }

    private var failedStatuses: [PhoneModelPickerStatus] {
        ([destinationStatus].compactMap { $0 } + shownProviderStatuses).filter { $0.phase == .failed }
    }

    /// Speaks a line once, when it first reads failed: "{source}, {words}".
    private func announceFailures(_ failed: [PhoneModelPickerStatus]) {
        let sources = Set(failed.map(\.source))
        let fresh = failed.filter { !announcedFailures.contains($0.source) }
        announcedFailures = sources
        guard !fresh.isEmpty else { return }
        let words = fresh.map { status in
            [statusTitle(status.source), copy.status(status)].compactMap { $0 }.joined(separator: ", ")
        }.joined(separator: ". ")
        var announcement = AttributedString(words)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
    }

    /// One settled read line (desktop #126 `catalogState` and the subscription
    /// note): the source, its bounded loading or failed words and, for a
    /// failure, Try again. At accessibility sizes Try again goes under the words.
    private func statusRow(_ status: PhoneModelPickerStatus) -> some View {
        let title = statusTitle(status.source)
        // A saved plan row already says why under its name: desktop gives
        // the reason there only, so the line keeps its source and Try again.
        let message: String? = title != nil && status.isShownOnRow(in: rows) ? nil : copy.status(status)
        let words = VStack(alignment: .leading, spacing: design.kit.space(.s1)) {
            if let title {
                Text(verbatim: title)
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            }
            if let message {
                Text(verbatim: message)
                    .font(title == nil ? .body : .footnote)
                    .foregroundStyle(atum.color(title == nil ? .muted : .soft, scheme: scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        let lead = HStack(alignment: .center, spacing: design.kit.space(.s3)) {
            statusMark(status)
            words
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, message].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(status.phase == .loading ? .updatesFrequently : [])
        .accessibilityIdentifier("phone.model.status." + status.source.rawValue)
        return Group {
            if status.offersRetry {
                adaptiveStack(hSpacing: design.kit.space(.s3), vSpacing: design.kit.space(.s2)) {
                    lead
                } trailing: {
                    retryButton(status, title: title ?? message ?? "")
                }
            } else {
                lead
            }
        }
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? design.kit.space(.s2) : 0)
        .frame(minHeight: design.kit.phoneControlHeight(.regular))
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func statusMark(_ status: PhoneModelPickerStatus) -> some View {
        if status.phase == .loading {
            // A spinner is motion: with Reduce Motion the line keeps a still clock.
            if reduceMotion {
                Image(atum.symbol(.clock))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        } else {
            switch status.source {
            case .destination, .accountConnections:
                Image(atum.symbol(status.source == .destination ? .alertCircle : .link))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityHidden(true)
            case .chatGPT, .openCodeGo:
                let source: ManagedModelDestinationSource = status.source == .chatGPT ? .chatGPTPlan : .opencodeGo
                ProviderMark(design: design, art: ProviderMark.art(source: source, connectionLabel: nil), size: 20)
                    .accessibilityHidden(true)
            }
        }
    }

    private func retryButton(_ status: PhoneModelPickerStatus, title: String) -> some View {
        Button(copy.text(.modelsRetry)) { retry(status.source) }
            .buttonStyle(.atumSecondary)
            .disabled(savingRowID != nil)
            .accessibilityLabel(copy.text(.modelsRetry) + ": " + title)
            .accessibilityIdentifier("phone.model.status." + status.source.rawValue + ".retry")
    }

    /// Whose read the line is about. The destination's line needs no name: its
    /// words already say the assistant's choice cannot change right now.
    private func statusTitle(_ source: PhoneModelPickerStatus.Source) -> String? {
        switch source {
        case .destination: nil
        case .chatGPT: label(for: .chatGPTPlan)
        case .openCodeGo: label(for: .opencodeGo)
        case .accountConnections: AccountConnectionsWords.text(AccountConnectionsCopy.aiPlans, design: design)
        }
    }

    /// A plan Work reports on a Mac (W4-X1 `workPlanHandoffs`): its models,
    /// read-only, under T3's provider header. Desktop draws each relay pick
    /// disabled (`model-picker.tsx` :1278, :1084): while the Work read is
    /// pending or absent each row says `planReadReason` under its name; once
    /// the read settled and greys the plan the rows carry no reason and one
    /// note follows them (`relayNote`, `relay.greyed`), with Connect when the
    /// plan is not connected (`relay.fix.connect`). Desktop shows no "Works in
    /// Work for now" line on a relay plan (docs/work-subscriptions.md :139),
    /// so neither does the phone. Connect hands off to Atum on the Mac, all a
    /// device without Work can offer; it never grants consent itself.
    private func handoffSection(_ handoff: PhoneModelPickerProjection.WorkPlanHandoff) -> some View {
        let planName = copy.text(.planAccount, [.text(handoff.plan.productName)])
        let rowReason = handoffReason.map { copy.unavailable($0) }
        let greyed = relayGreyed(handoff.plan)
        let handoffID = "phone.model.handoff." + handoff.plan.pickerID
        let models = handoff.models.filter { SubscriptionModelListing.isListed($0.id, plan: handoff.plan) }
        return Section {
            ForEach(models, id: \.id) { model in
                let name = ModelDisplayName.name(model: model.id, displayName: model.displayName)
                VStack(alignment: .leading, spacing: design.kit.space(.s1)) {
                    Text(verbatim: name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .lineLimit(1)
                    if let rowReason {
                        Text(verbatim: rowReason)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(handoffID + ".model." + model.id + ".reason")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: design.kit.phoneControlHeight(.regular), alignment: .leading)
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(rowReason.map { name + ", " + $0 } ?? name)
                .accessibilityIdentifier(handoffID + ".model." + model.id)
            }
            if let greyed {
                relayNoteRow(handoff.plan, greyed: greyed, id: handoffID + ".note")
            } else if models.isEmpty, let rowReason {
                // No row is left to carry the reason under its name: the
                // section says it once, as desktop's zero-row note does.
                Text(verbatim: rowReason)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(maxWidth: .infinity, minHeight: design.kit.phoneControlHeight(.regular),
                           alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(atum.color(.cell, scheme: scheme))
                    .accessibilityIdentifier(handoffID + ".reason")
            }
        } header: {
            HStack(spacing: design.kit.space(.s2)) {
                AccountPlanMark(design: design, plan: handoff.plan, size: 15)
                Text(verbatim: planName)
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .textCase(nil)
            .frame(minHeight: design.kit.phoneControlHeight(.regular), alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(handoffID)
        }
    }

    /// Desktop's section note (`model-picker-list.tsx` `data-matrix-model-note`):
    /// the caption in the muted ink, then its one action in the ink.
    private func relayNoteRow(_ plan: AccountPlan, greyed: PhoneModelPickerProjection.WorkRelayGreyed,
                              id: String) -> some View {
        let note = copy.relayNote(greyed)
        let connect = AccountConnectionsWords.text(AccountConnectionsCopy.connect, design: design)
        return HStack(spacing: design.kit.space(.s2)) {
            Text(verbatim: note)
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(id)
            if greyed == .connect {
                Button(connect) {
                    connecting = AccountPlanConnectRequest(plan: plan, handoff: true)
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.medium))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
                .contentShape(Rectangle())
                .accessibilityHint(AccountConnectionsWords.text(AccountConnectionsCopy.needsMac, design: design))
                .accessibilityIdentifier(id + ".connect")
            }
        }
        .frame(minHeight: design.kit.phoneControlHeight(.regular))
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    /// Surface 1: the Mac app for a verified zero-Mac account, above the plans'
    /// Connect rows. Split out of `body` for the type checker.
    @ViewBuilder private var macCompanionBridgeSection: some View {
        if showsMacCompanionBridge {
            Section {
                MacCompanionBridgeCard(design: design, surface: .modelPicker, inList: true)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
    }

    private var showsMacCompanionBridge: Bool { macPresence == .confirmedNone && !browsing }

    /// Desktop's Connect state for a plan with nothing to pick: the plan's
    /// mark, one line, one Connect. T3 has no such row; it stays under the
    /// catalog so a plan with no models is still reachable.
    private var planConnectSection: some View {
        Section {
            ForEach(planConnects, id: \.self) { plan in
                // Desktop's ChatGPT note when its plan needs signing in
                // again (`subscriptionNote`, `COPY.chatgptSignedOut`).
                let signedOut = plan == .codex && planSignInAgain.contains(plan)
                let label = VStack(alignment: .leading, spacing: design.kit.space(.s1)) {
                    Text(verbatim: AccountConnectionsWords.text(AccountConnectionsCopy.pickerUse(plan), design: design))
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    if signedOut {
                        Text(verbatim: copy.text(.chatgptSignedOut))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .accessibilityIdentifier("phone.model.plan." + plan.pickerID + ".signed-out")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                let connect = Button(AccountConnectionsWords.text(AccountConnectionsCopy.connect, design: design)) {
                    connecting = AccountPlanConnectRequest(plan: plan, wasSignedOut: true)
                }
                .buttonStyle(.atumSecondary)
                .accessibilityLabel(AccountConnectionsWords.text(AccountConnectionsCopy.sheetTitle(plan),
                                                                 design: design))
                .accessibilityIdentifier("phone.model.plan." + plan.pickerID + ".connect")
                // At accessibility sizes Connect goes under the words, as in Settings.
                adaptiveStack(hSpacing: design.kit.space(.s3), vSpacing: design.kit.space(.s2)) {
                    HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .firstTextBaseline : .center,
                           spacing: design.kit.space(.s3)) {
                        AccountPlanMark(design: design, plan: plan, size: 20)
                        label
                    }
                } trailing: {
                    connect
                }
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? design.kit.space(.s2) : 0)
                .frame(minHeight: 52) // design-lint: allow: Settings' plan row height
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("phone.model.plan." + plan.pickerID)
            }
        }
    }

    /// "Switch back to Atum's AI": the way home for a Mac that runs a connection's
    /// model. Atum's rows above do the same for a chosen model; this one needs no choosing.
    private func backToAtumSection(_ action: @escaping () -> Void) -> some View {
        Section {
            Button(action: action) {
                HStack(spacing: design.kit.space(.s3)) {
                    ProviderMark(design: design, art: .atum, size: 20)
                    Text(verbatim: copy.text(.backToAtum))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Spacer(minLength: design.kit.space(.s2))
                }
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(savingRowID != nil)
            .listRowBackground(atum.color(.cell, scheme: scheme))
            .accessibilityIdentifier("phone.model.back-to-atum")
        }
    }

    // MARK: The bar at the foot (T3's iPhone search toolbar)

    private var bottomBar: some View {
        VStack(spacing: design.kit.space(.s2)) {
            if saveFailed {
                // Glass behind it: the list scrolls under this bar, and a note drawn
                // straight on a faded row is not legible.
                Text(verbatim: copy.state(.saveFailed))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.danger, scheme: scheme))
                    .padding(.horizontal, design.kit.space(.s3))
                    .padding(.vertical, design.kit.space(.s2))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(LiveGlass(design: design, radius: 14))
                    .accessibilityIdentifier("phone.model.save-failed")
            }
            HStack(spacing: design.kit.space(.s2)) {
                filterMenu
                searchField
            }
        }
        .padding(.horizontal, design.kit.space(.s3))
        .padding(.vertical, design.kit.space(.s2))
    }

    private var searchField: some View {
        HStack(spacing: design.kit.space(.s2)) {
            Image(atum.symbol(.search))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .accessibilityHidden(true)
            TextField(copy.text(.searchPlaceholder), text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("phone.model.search")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(atum.symbol(.close))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .frame(width: controlSide, height: controlSide)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copy.text(.clearSearch))
                .accessibilityIdentifier("phone.model.search.clear")
            }
        }
        .padding(.leading, design.kit.space(.s3))
        .padding(.trailing, query.isEmpty ? design.kit.space(.s3) : 0)
        .frame(minHeight: controlSide)
        .modifier(LiveGlass(design: design, radius: controlSide / 2))
    }

    /// The bar's control height: 44 pt at the default size, growing to 64 pt.
    private var controlSide: CGFloat { min(barControl, 64) }

    /// T3's "Model filters" menu (`ThreadSettingsSheet.tsx:1374-1409`):
    /// Favorites only, and a Provider submenu with All providers and each
    /// provider. Its mark fills while a filter is on.
    private var filterMenu: some View {
        Menu {
            Toggle(isOn: $filter.favoritesOnly) {
                Text(verbatim: copy.text(.favoritesOnly))
            }
            .accessibilityIdentifier("phone.model.filter.favorites")
            Picker(selection: $filter.provider) {
                Text(verbatim: copy.text(.allProviders)).tag(String?.none)
                ForEach(groups) { group in
                    Text(verbatim: sourceLabel(group)).tag(String?.some(group.key))
                }
            } label: {
                Text(verbatim: copy.text(.provider))
            }
            .pickerStyle(.menu)
            // Desktop names its source rail "Model families" for assistive
            // tech only (`model-picker-filter.tsx` aria-label); T3's visible
            // "Provider" stays.
            .accessibilityLabel(copy.text(.modelSources))
            .accessibilityIdentifier("phone.model.filter.provider")
        } label: {
            Image(atum.symbol(filter.isActive ? .funnelFilled : .funnel))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .frame(width: controlSide, height: controlSide)
                .modifier(LiveGlass(design: design, radius: controlSide / 2))
        }
        .accessibilityLabel(filterLabel)
        .accessibilityIdentifier("phone.model.filter")
    }

    /// Desktop's rail tooltip: a signed-out source keeps its place and says
    /// "{Source} · Sign in again" (`model-picker-filter.tsx`).
    private func sourceLabel(_ group: PhoneModelPickerCatalog.ProviderGroup) -> String {
        let signedOut = !group.entries.isEmpty && group.entries.allSatisfy { entry in
            guard case let .cloud(row) = entry.payload else { return false }
            return row.unavailable == .signedOut
        }
        return signedOut ? group.label + " · " + copy.text(.signInAgain) : group.label
    }

    private var filterLabel: String {
        guard filter.isActive else { return copy.text(.filter) }
        let summary = [filter.favoritesOnly ? copy.text(.favoritesOnly) : nil,
                       filter.provider.map(label(forConnection:))]
            .compactMap { $0 }
            .joined(separator: ", ")
        return copy.text(.filterWith, [.text(summary)])
    }

    // MARK: Words

    private var contextCopy: String { copy.text(Self.contextKey(context)) }

    /// The list's last line: what a pick changes. A cloud assistant's line names
    /// the assistant only; plans work in the cloud too, so it sets no Atum-only limit.
    nonisolated static func contextKey(_ context: Context) -> PhonePickerCopyKey {
        switch context {
        case .conversation: .changesConversation
        case .cloudAssistant: .changesCloudAssistant
        case .mac: .thisMac
        }
    }

    private func label(for source: ManagedModelDestinationSource) -> String {
        switch source {
        case .atum: copy.text(.atumProvider)
        case .chatGPTPlan: copy.text(.planAccount, [.text("ChatGPT")])
        case .opencodeGo: copy.text(.planAccount, [.text("OpenCode Go")])
        case let .ownKey(provider): provider
        }
    }

    private func label(forConnection id: String) -> String {
        if let row = catalog.rows.first(where: { $0.connectionID == id }) {
            return row.connectionLabel ?? label(for: row.source)
        }
        if let work = catalog.work.first(where: { $0.connectionID == id }) {
            return copy.text(.planAccount, [.text(work.id.plan.productName)])
        }
        return id
    }

    /// A provider's mark in its header, 15 pt: its first model's provider (T3
    /// `ProviderIcon` from the group's first model); a Work plan's own mark.
    @ViewBuilder
    private func providerMark(_ id: String) -> some View {
        if id == "atum" {
            ProviderMark(design: design, art: .atum, size: 15)
        } else if let row = catalog.rows.first(where: { $0.connectionID == id }) {
            ProviderMark(design: design, art: ProviderMark.art(for: row), size: 15)
        } else if let work = catalog.work.first(where: { $0.connectionID == id }) {
            AccountPlanMark(design: design, plan: work.id.plan, size: 15)
        } else {
            ProviderMark(design: design, art: .monogram(label(forConnection: id)), size: 15)
        }
    }

    // MARK: Actions

    private func toggleFavorite(_ favoriteID: String) {
        pressCount += 1
        let next = preferences.toggling(favoriteID)
        // A manual expansion is relative to the default. Preserve its visible
        // state when the first or last favorite changes that default.
        let nextFavorites = Set(next.favorites)
        for group in groups where expansionOverrides.contains(group.key) {
            if PhoneModelPickerCatalog.opensByDefault(group, favorites: favorites)
                != PhoneModelPickerCatalog.opensByDefault(group, favorites: nextFavorites) {
                expansionOverrides.remove(group.key)
            }
        }
        preferences = next
        preferenceStore.write(preferences, matrixAccountID: matrixAccountID, destinationID: destinationID)
    }
}

/// T3's choice page for one option (`ThreadSettingsChoiceContent`,
/// `ThreadSettingsSheet.tsx:1211-1313`): a grouped card of `ChoiceRow`s, each
/// level by its word with an optional description and the chosen one checked;
/// a tap applies it and goes back.
private struct PhoneModelReasoningChoices: View {
    let design: LiveDesign
    let levels: [ManagedModelEffort]
    let current: ManagedModelEffort?
    let description: (ManagedModelEffort) -> String?
    let choose: (ManagedModelEffort) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var pressCount = 0
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        List {
            Section {
                ForEach(levels, id: \.self) { level in
                    Button {
                        pressCount += 1
                        choose(level)
                        dismiss()
                    } label: {
                        HStack(spacing: design.kit.space(.s3)) {
                            VStack(alignment: .leading, spacing: 2) { // design-lint: allow: T3 ChoiceRow gap-0.5
                                Text(verbatim: PhoneModelPickerCatalog.effortLabel(level))
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                                if let words = description(level) {
                                    Text(verbatim: words)
                                        .font(.subheadline)
                                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if level == current {
                                Image(atum.symbol(.check))
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, design.kit.space(.s1))
                        .frame(minHeight: 56) // design-lint: allow: T3 ChoiceRow min-h-14
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(atum.color(.cell, scheme: scheme))
                    .accessibilityAddTraits(level == current ? .isSelected : [])
                    .accessibilityIdentifier("phone.model.reasoning." + level.rawValue)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
        .navigationTitle(Text(verbatim: PhoneModelPickerCatalog.reasoningLabel))
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: pressCount)
    }
}
