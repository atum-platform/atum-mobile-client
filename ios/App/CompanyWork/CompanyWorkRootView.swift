import AtumChat
import AtumNativeAPI
import SwiftUI

// Team Space › Work on iPhone (`REQ-SPACE-WORK-SPLIT-01` Phase 2, Mobile `M1b`), plan §13/§14.
//
// Read, Reply and Deny only: no diff text, no Stop, no host or spend management, and no
// Allow once or Answer controls (Gate G-ACP holds `allowOnce: false`; host-only requests
// say "Review on host"). Backed directly by the memory-only `CompanyWorkStore`
// (`ios/Sources/AtumNativeAPI/CompanyWorkStore.swift:50`); nothing here persists.
//
// Hosting (M1c): push or embed inside the Team Space navigation stack; thread rows push
// `CompanyWorkThreadDetailView` with a plain `NavigationLink`, so no destination needs
// registering. The roster comes from the company workspace snapshot the Team Space
// already loads (`CompanyWorkRosterLookup.loaded(snapshot.members)`), or `.unavailable`
// when that read failed — which renders "Unknown member", never "Former member".
//
// Every §14 state renders distinctly; in particular empty, none for you, unavailable,
// offline and denied are five different answers (AGENTS §3.4).

/// The Team Space › Work root.
struct CompanyWorkRootView: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyWorkStore
    let companyID: NativeID
    let roster: CompanyWorkRosterLookup

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    /// The rendered view aged out (90 s or the read credential's earlier expiry) and was
    /// cleared; shown until the next load instead of a generic "unavailable".
    @State private var viewExpired = false
    @State private var reloadOnActive = false
    /// The first page picks the group that has threads, once per company.
    @State private var autoSelectedGroup = false

    private var copy: CompanyWorkCopyResolver { CompanyWorkCopyResolver(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        ZStack { content }
            .atumDesign(design)
            .task(id: companyID) { await start() }
            .onChange(of: store.generation) { _, _ in
                viewExpired = store.lastWipeReason == .viewExpired
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background:
                    // RD-7 §10 foreground rule: nothing stays in memory in the background.
                    if store.activeCompanyID == companyID {
                        store.handleDidEnterBackground()
                    }
                    reloadOnActive = true
                case .active where reloadOnActive:
                    reloadOnActive = false
                    let generation = store.generation
                    Task {
                        guard store.generation == generation, store.activeCompanyID == companyID else { return }
                        await start()
                    }
                default:
                    break
                }
            }
    }

    @ViewBuilder private var content: some View {
        if store.entryState == .hidden || store.activeCompanyID != companyID {
            // Capability off (or not yet confirmed): render nothing, announce nothing.
            EmptyView()
        } else {
            List {
                CompanyWorkHeaderSection(copy: copy)
                entrySections
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(verbatim: copy.text(.navTitle)))
            .refreshable { await reload() }
            .accessibilityIdentifier("company.work.root")
        }
    }

    // MARK: §14 Team Space Work entry

    @ViewBuilder private var entrySections: some View {
        switch store.entryState {
        case .hidden:
            EmptyView()
        case .loading:
            Section {
                CompanyWorkProgressRow(text: copy.text(.entryLoading))
            }
            .accessibilityIdentifier("company.work.entry.loading")
        case .workOff:
            // The store also lands here for a host suspended for another reason (custodian
            // lost); then only the host card speaks, so "Company Work is off" is never claimed.
            if store.summary?.workEnabled == false || store.hostCardState == nil
                || store.hostCardState == .suspendedWorkOff {
                noticeSection(.entryWorkOffTitle, .entryWorkOffBody, glyph: .lock, id: "company.work.entry.workOff")
            }
            hostCardSection
        case .noHost:
            noticeSection(.entryNoHostTitle, isOwnerOrAdmin ? .entryNoHostAdminBody : .entryNoHostBody,
                          glyph: .laptop, id: "company.work.entry.noHost")
        case .denied:
            noticeSection(.entryDeniedTitle, .entryDeniedBody, glyph: .lock, tone: .warning,
                          id: "company.work.entry.denied")
        case .error:
            if store.hostCardState == .needsWorkUpdate {
                noticeSection(.entryUpdateRequiredTitle, .entryUpdateRequiredBody, glyph: .info,
                              tone: .warning, id: "company.work.entry.updateRequired")
            } else if case .offline = store.hostCardState {
                noticeSection(.errorNetworkOffline, .entryErrorBody, glyph: .cloudOff,
                              tone: .warning, retry: true, id: "company.work.entry.offline")
            } else {
                noticeSection(.entryErrorTitle, .entryErrorBody, glyph: .alertCircle, tone: .danger,
                              retry: true, id: "company.work.entry.error")
            }
        case .hostListed:
            projectSection
            // Off-project callers never get a host card (contract); a released host after a
            // refusal has a card but no project read, and still shows it.
            if store.projectAccessState != .noneForYou {
                hostCardSection
            }
            if case .onProject = store.projectAccessState {
                CompanyWorkThreadListSection(design: design, store: store, companyID: companyID, roster: roster,
                                             viewExpired: viewExpired, reload: reload,
                                             selectGroup: selectGroup)
            }
        }
    }

    // MARK: §14 Project

    @ViewBuilder private var projectSection: some View {
        switch store.projectAccessState {
        case let .onProject(_, projectName):
            Section {
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    CompanyWorkChip(text: copy.text(.projectBadge, .text(projectName)), glyph: .folder,
                                    tone: .neutral)
                    Text(verbatim: copy.text(.projectOnProjectHint, .text(projectName)))
                        .font(kit.font(.callout))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                }
                .padding(.vertical, kit.space(.s1))
                .accessibilityElement(children: .combine)
            } header: {
                Text(verbatim: copy.text(.projectHeaderLabel))
            }
            .accessibilityIdentifier("company.work.project.onProject")
        case .noneForYou:
            Section {
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    CompanyWorkChip(text: copy.text(.projectNotMemberBadge), glyph: .lock, tone: .neutral)
                    CompanyWorkMessage(title: copy.text(.projectNotMemberTitle),
                                       message: copy.text(.projectNotMemberBody))
                    if isOwnerOrAdmin {
                        Text(verbatim: copy.text(.projectNotMemberAdminNote))
                            .font(kit.font(.callout))
                            .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    }
                }
                .padding(.vertical, kit.space(.s1))
            } header: {
                Text(verbatim: copy.text(.projectHeaderLabel))
            }
            .accessibilityIdentifier("company.work.project.noneForYou")
        case .error:
            noticeSection(.projectErrorTitle, .projectErrorBody, glyph: .alertCircle, tone: .danger,
                          retry: true, id: "company.work.project.error")
        case nil:
            EmptyView()
        }
    }

    // MARK: §14 Host card

    @ViewBuilder private var hostCardSection: some View {
        if let state = store.hostCardState {
            Section {
                CompanyWorkHostStatusRow(copy: copy, kit: kit, state: state)
                if let host = store.summary?.host {
                    LabeledContent {
                        Text(verbatim: host.projectName)
                    } label: {
                        Text(verbatim: copy.text(.hostCardProjectLabel))
                    }
                    .accessibilityIdentifier("company.work.host.project")
                }
                if let summary = store.summary,
                   let access = copy.access(role: summary.callerRole, authority: summary.callerAuthority) {
                    LabeledContent {
                        Text(verbatim: access)
                    } label: {
                        Text(verbatim: copy.text(.hostCardYourAccessLabel))
                    }
                    .accessibilityIdentifier("company.work.host.access")
                }
            } header: {
                Text(verbatim: copy.text(.hostCardSectionTitle))
            } footer: {
                // §4.1: the custody disclosure travels with every host card.
                Text(verbatim: copy.text(.hostCardTeammateDisclosure))
                    .accessibilityIdentifier("company.work.host.disclosure")
            }
            .accessibilityIdentifier("company.work.host")
        }
    }

    // MARK: Helpers

    private var isOwnerOrAdmin: Bool {
        guard let role = store.summary?.callerRole else { return false }
        return role == .owner || role == .admin
    }

    private func noticeSection(_ title: CompanyWorkPendingCopy.Key, _ message: CompanyWorkPendingCopy.Key,
                               glyph: AtumGlyph, tone: AtumNoticeTone = .neutral, retry: Bool = false,
                               id: String) -> some View {
        Section {
            AtumNotice(glyph: glyph, title: copy.text(title), message: copy.text(message), tone: tone) {
                if retry {
                    Button {
                        Task { await reload() }
                    } label: {
                        Text(verbatim: copy.text(.retryAction))
                    }
                    .buttonStyle(.atumSecondary)
                    .accessibilityIdentifier(id + ".retry")
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        .accessibilityIdentifier(id)
    }

    /// First open, a company switch, or a return from the background (which wiped memory).
    private func start() async {
        // Only the shell selects a company. A delayed view task must never
        // restore its old scope after the user moved to Personal or another team.
        guard !Task.isCancelled, store.isEntryVisible(for: companyID) else { return }
        guard scenePhase != .background else {
            reloadOnActive = true
            return
        }
        autoSelectedGroup = false
        let generation = store.generation
        await store.loadCapabilities(for: companyID)
        guard store.generation == generation, store.entryState != .hidden else { return }
        await reload()
    }

    /// Pull to refresh, Try again and Refresh: the summary, then the list when it can load.
    private func reload() async {
        guard isCurrentCompany else { return }
        viewExpired = false
        await store.loadSummary(for: companyID)
        guard isCurrentCompany, store.entryState == .hostListed, case .onProject = store.projectAccessState else { return }
        let generation = store.generation
        await store.loadThreads(group: store.selectedGroup)
        guard isCurrentCompany, store.generation == generation else { return }
        await autoSelectGroupIfNeeded()
    }

    private var isCurrentCompany: Bool {
        !Task.isCancelled && scenePhase != .background && store.activeCompanyID == companyID && store.entryState != .hidden
    }

    private func selectGroup(_ group: CompanyWorkThreadGroup) async {
        guard isCurrentCompany else { return }
        autoSelectedGroup = true
        viewExpired = false
        await store.loadThreads(group: group)
    }

    /// Opens on the first group that has threads (Needs you, then Running, then Recent),
    /// so a busy project never opens on an empty group.
    private func autoSelectGroupIfNeeded() async {
        guard !autoSelectedGroup, let counts = store.threadCounts else { return }
        autoSelectedGroup = true
        guard store.threads.isEmpty else { return }
        if counts.running > 0 {
            await store.loadThreads(group: .running)
        } else if counts.recent > 0 {
            await store.loadThreads(group: .recent)
        }
    }
}

// MARK: - Header

private struct CompanyWorkHeaderSection: View {
    let copy: CompanyWorkCopyResolver
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = copy.design.kit
        Section {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: copy.text(.paneTitle))
                    .font(kit.font(.title))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: copy.text(.paneSubtitle))
                    .font(kit.font(.body))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("company.work.header")
        }
    }
}

// MARK: - Host card status

private struct CompanyWorkHostStatusRow: View {
    let copy: CompanyWorkCopyResolver
    let kit: AtumKit
    let state: CompanyWorkHostCardState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let face = face
        HStack(alignment: .top, spacing: kit.space(.s3)) {
            CompanyWorkGlyph(design: copy.design, glyph: face.glyph, tone: face.tone)
            CompanyWorkMessage(title: face.title, message: face.body)
        }
        .padding(.vertical, kit.space(.s1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("company.work.host.status." + face.id)
    }

    private var face: (id: String, glyph: AtumGlyph, tone: CompanyWorkTone, title: String, body: String) {
        switch state {
        case .ready:
            ("ready", .checkCircle, .ok, copy.text(.hostStatusReady), copy.text(.hostCardReadyBody))
        case .suspendedWorkOff:
            ("suspendedWorkOff", .lock, .warn, copy.text(.hostStatusSuspendedWorkOff),
             copy.text(.hostCardSuspendedWorkOffBody))
        case .suspendedNeedsOwnerOrAdmin:
            ("suspendedNeedsAdmin", .lock, .warn, copy.text(.hostStatusSuspendedNeedsAdmin),
             copy.text(.hostCardSuspendedNeedsAdminBody))
        case .releasedSealed:
            ("released", .lock, .neutral, copy.text(.hostStatusReleased), copy.text(.hostCardReleasedBody))
        case .eraseAuthorized:
            ("eraseAuthorized", .trash, .danger, copy.text(.hostStatusEraseAuthorized),
             copy.text(.hostCardEraseAuthorizedBody))
        case .lostUnconfirmed:
            ("lost", .alertCircle, .danger, copy.text(.hostStatusLost), copy.text(.hostCardLostBody))
        case let .offline(lastSyncAt):
            ("offline", .cloudOff, .warn,
             copy.relative(lastSyncAt).map { copy.text(.hostCardOfflineLastSeen, .text($0)) }
                ?? copy.text(.hostStatusOffline),
             copy.text(.hostCardOfflineBody))
        case .needsWorkUpdate:
            ("needsUpdate", .info, .warn, copy.text(.hostStatusNeedsUpdate), copy.text(.hostCardNeedsUpdateBody))
        case .unavailable:
            ("unavailable", .alertCircle, .neutral, copy.text(.hostStatusUnavailable),
             copy.text(.hostCardUnavailableBody))
        }
    }
}

// MARK: - §14 Thread list

private struct CompanyWorkThreadListSection: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyWorkStore
    let companyID: NativeID
    let roster: CompanyWorkRosterLookup
    let viewExpired: Bool
    let reload: () async -> Void
    let selectGroup: (CompanyWorkThreadGroup) async -> Void

    @Environment(\.colorScheme) private var scheme
    private var copy: CompanyWorkCopyResolver { CompanyWorkCopyResolver(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        Section {
            if let labels = groupLabels, showsGroups {
                Picker(selection: groupBinding) {
                    ForEach(CompanyWorkThreadGroup.allCases, id: \.self) { group in
                        Text(verbatim: labels[group] ?? "").tag(group)
                    }
                } label: {
                    Text(verbatim: copy.text(.threadListTitle))
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("company.work.threads.group")
            }
            stateRows
        } header: {
            header
        }
        .accessibilityIdentifier("company.work.threads")
    }

    @ViewBuilder private var stateRows: some View {
        if viewExpired, store.threadListState == .unavailable {
            CompanyWorkExpiredRow(copy: copy, refresh: reload)
        } else {
            switch store.threadListState {
            case .loading:
                CompanyWorkProgressRow(text: copy.text(.threadListLoading))
                    .accessibilityIdentifier("company.work.threads.loading")
            case .empty:
                if totalThreads > 0 {
                    // This group is empty, the project is not: say so with the count only.
                    Text(verbatim: copy.threadCount(0))
                        .font(kit.font(.callout))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        .accessibilityIdentifier("company.work.threads.groupEmpty")
                } else {
                    CompanyWorkMessage(title: copy.text(.threadListEmptyTitle),
                                       message: copy.text(.threadListEmptyBody))
                        .padding(.vertical, kit.space(.s1))
                        .accessibilityIdentifier("company.work.threads.empty")
                }
            case .live, .refreshing:
                ForEach(store.threads) { row in
                    let threadID = row.id
                    NavigationLink {
                        CompanyWorkThreadDetailView(design: design, store: store, companyID: companyID, threadID: threadID,
                                                    roster: roster)
                    } label: {
                        CompanyWorkThreadRowView(copy: copy, row: row)
                    }
                    .accessibilityIdentifier("company.work.thread." + row.id)
                }
            case .unavailable:
                stateMessage(.threadListUnavailableTitle, .threadListUnavailableBody, glyph: .alertCircle,
                             retry: true, id: "company.work.threads.unavailable")
            case .offline:
                stateMessage(.threadListOfflineTitle, .threadListOfflineBody, glyph: .cloudOff,
                             retry: false, id: "company.work.threads.offline")
            case .denied:
                stateMessage(.threadListDeniedTitle, .threadListDeniedBody, glyph: .lock,
                             retry: false, id: "company.work.threads.denied")
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: kit.space(.s2)) {
                headerTitle
                Spacer(minLength: 0)
                headerState
            }
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                headerTitle
                headerState
            }
        }
    }

    private var headerTitle: some View {
        HStack(spacing: kit.space(.s2)) {
            Text(verbatim: copy.text(.threadListTitle))
            if let counts = store.threadCounts, store.threadListState == .live || store.threadListState == .refreshing {
                Text(verbatim: "· " + copy.threadCount(Self.count(counts, store.selectedGroup)))
            }
        }
    }

    @ViewBuilder private var headerState: some View {
        switch store.threadListState {
        case .refreshing:
            Text(verbatim: copy.text(.threadListRefreshing))
                .accessibilityIdentifier("company.work.threads.refreshing")
        case .live:
            CompanyWorkFreshnessBadge(design: design, store: store, label: copy.text(.threadListLiveBadge))
                .accessibilityIdentifier("company.work.threads.live")
        default:
            EmptyView()
        }
    }

    private func stateMessage(_ title: CompanyWorkPendingCopy.Key, _ message: CompanyWorkPendingCopy.Key,
                              glyph: AtumGlyph, retry: Bool, id: String) -> some View {
        HStack(alignment: .top, spacing: kit.space(.s3)) {
            CompanyWorkGlyph(design: design, glyph: glyph, tone: .neutral)
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                CompanyWorkMessage(title: copy.text(title), message: copy.text(message))
                if retry {
                    Button {
                        Task { await reload() }
                    } label: {
                        Text(verbatim: copy.text(.retryAction))
                    }
                    .buttonStyle(.atumSecondary)
                    .accessibilityIdentifier(id + ".retry")
                }
            }
        }
        .padding(.vertical, kit.space(.s1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private var totalThreads: Int64 {
        guard let counts = store.threadCounts else { return 0 }
        return counts.needsYou + counts.running + counts.recent
    }

    private var showsGroups: Bool {
        switch store.threadListState {
        case .live, .refreshing, .empty: totalThreads > 0
        default: false
        }
    }

    private var groupBinding: Binding<CompanyWorkThreadGroup> {
        Binding(get: { store.selectedGroup }, set: { group in Task { await selectGroup(group) } })
    }

    /// The lock has no group labels yet, so the picker reuses words the pin already
    /// carries in all five locales (Needs you, Running, Recent), or hides.
    private var groupLabels: [CompanyWorkThreadGroup: String]? {
        let needsYou = "shared.matrix-settings-revamp-copy.copies.assistantNeedsYou"
        let recent = "src.matrix.thread-copy.copy.recent"
        guard let needsYouLabel = try? design.copy.text(needsYou, locale: design.locale),
              let recentLabel = try? design.copy.text(recent, locale: design.locale) else { return nil }
        return [.needsYou: needsYouLabel, .running: copy.text(.threadStatusRunning), .recent: recentLabel]
    }

    static func count(_ counts: CompanyWorkThreadCounts, _ group: CompanyWorkThreadGroup) -> Int {
        switch group {
        case .needsYou: Int(counts.needsYou)
        case .running: Int(counts.running)
        case .recent: Int(counts.recent)
        }
    }
}

private struct CompanyWorkThreadRowView: View {
    let copy: CompanyWorkCopyResolver
    let row: CompanyWorkThreadRow
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let kit = copy.design.kit
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            if typeSize.isAccessibilitySize {
                titleText
                updatedText
            } else {
                HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                    titleText
                    Spacer(minLength: 0)
                    updatedText
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { details }
                VStack(alignment: .leading, spacing: kit.space(.s1)) { details }
            }
        }
        .padding(.vertical, kit.space(.s1))
        .accessibilityElement(children: .combine)
    }

    private var titleText: some View {
        Text(verbatim: row.title.isEmpty ? row.project : row.title)
            .font(copy.design.kit.font(.bodyStrong))
            .foregroundStyle(copy.design.kit.color(.ink, scheme: scheme))
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
    }

    @ViewBuilder private var updatedText: some View {
        if let updated = copy.relative(row.updatedAt) {
            Text(verbatim: updated)
                .font(copy.design.kit.font(.caption))
                .foregroundStyle(copy.design.kit.color(.ink3, scheme: scheme))
        }
    }

    @ViewBuilder private var details: some View {
        let kit = copy.design.kit
        CompanyWorkChip(text: copy.threadStatus(row.state), glyph: statusGlyph, tone: statusTone)
        if row.elapsedMs > 0 {
            Text(verbatim: copy.text(.threadWorkedFor, .text(copy.duration(milliseconds: row.elapsedMs))))
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        if let diff = row.diff, diff.files > 0 {
            // The count only: iPhone shows no diff text (OD-6).
            Text(verbatim: copy.filesChanged(diff.files))
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
    }

    private var statusGlyph: AtumGlyph {
        switch row.state {
        case .needsYou: .bell
        case .running: .clock
        case .failed: .alertCircle
        case .idle: .checkCircle
        }
    }

    private var statusTone: CompanyWorkTone {
        switch row.state {
        case .needsYou: .warn
        case .running: .neutral
        case .failed: .danger
        case .idle: .ok
        }
    }
}

// MARK: - Shared pieces (root and thread detail)

enum CompanyWorkTone: Sendable {
    case neutral, ok, warn, danger

    var role: AtumKit.ColorRole {
        switch self {
        case .neutral: .ink2
        case .ok: .ok
        case .warn: .warn
        case .danger: .danger
        }
    }

    var fill: AtumKit.ColorRole {
        switch self {
        case .neutral: .fillQuiet
        case .ok: .okFill
        case .warn: .warnFill
        case .danger: .dangerFill
        }
    }
}

/// A small status capsule: a glyph and a short label, tinted by tone.
struct CompanyWorkChip: View {
    let text: String
    let glyph: AtumGlyph
    let tone: CompanyWorkTone
    @Environment(\.atumKit) private var kit
    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let kit, let atum {
            AtumCapsulePill(
                text: text,
                lead: .glyph(atum.symbol(glyph)),
                font: kit.font(.caption),
                foreground: kit.color(tone.role, scheme: scheme),
                background: kit.color(tone.fill, scheme: scheme),
                horizontalPadding: kit.space(.s2),
                verticalPadding: kit.space(.s1),
                leadSpacing: kit.space(.s1),
                lineLimit: 2,
                fixedSizeHorizontal: false
            )
        }
    }
}

/// A leading state glyph in a quiet circle.
struct CompanyWorkGlyph: View {
    let design: LiveDesign
    let glyph: AtumGlyph
    let tone: CompanyWorkTone
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 32

    var body: some View {
        let kit = design.kit
        Image(design.symbol(glyph.rawValue))
            .font(kit.font(.body))
            .foregroundStyle(kit.color(tone.role, scheme: scheme))
            .frame(width: side, height: side)
            .background(kit.color(tone.fill, scheme: scheme), in: Circle())
            .accessibilityHidden(true)
    }
}

/// A title and body pair.
struct CompanyWorkMessage: View {
    let title: String
    let message: String
    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let kit {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(verbatim: title)
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                Text(verbatim: message)
                    .font(kit.font(.body))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

struct CompanyWorkProgressRow: View {
    let text: String
    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let kit {
            HStack(spacing: kit.space(.s3)) {
                ProgressView()
                Text(verbatim: text)
                    .font(kit.font(.body))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
            }
            .padding(.vertical, kit.space(.s1))
            .accessibilityElement(children: .combine)
        }
    }
}

/// "View cleared for freshness…" with Refresh, after the 90-second per-view age or the
/// read credential's earlier expiry wiped the rendered content.
struct CompanyWorkExpiredRow: View {
    let copy: CompanyWorkCopyResolver
    let refresh: () async -> Void

    var body: some View {
        AtumNotice(glyph: .clock, title: copy.text(.threadMobileViewExpiredBanner)) {
            Button {
                Task { await refresh() }
            } label: {
                Text(verbatim: copy.text(.refreshAction))
            }
            .buttonStyle(.atumSecondary)
            .accessibilityIdentifier("company.work.expired.refresh")
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("company.work.expired")
    }
}

/// "Live" with a small gauge of the view's remaining freshness (90 s maximum, or the read
/// credential's earlier expiry). It draws the store's expiry; the store itself retires
/// the view when it runs out.
struct CompanyWorkFreshnessBadge: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyWorkStore
    let label: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = design.kit
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = store.effectiveViewExpiry.map { max(0, $0.timeIntervalSince(context.date)) } ?? 0
            let fraction = min(1, remaining / CompanyWorkContract.viewMaxAgeSeconds)
            HStack(spacing: kit.space(.s1)) {
                ZStack {
                    Circle()
                        .stroke(kit.color(.okFill, scheme: scheme), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(kit.color(.ok, scheme: scheme), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: kit.space(.s3), height: kit.space(.s3))
                .accessibilityHidden(true)
                Text(verbatim: label)
            }
            .foregroundStyle(kit.color(.ok, scheme: scheme))
        }
        .accessibilityElement(children: .combine)
    }
}
