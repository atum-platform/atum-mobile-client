import AtumChat
import AtumNativeAPI
import SwiftUI

/// What the no-Mac state's link actions did, for the caller's telemetry or bridge retirement.
enum WorkMacLinkEvent: Sendable {
    case copied
}

/// The Work tab's root (RD-7 Mobile Work v1): the header search and filter, the Mac
/// strip, the Needs you / Running / Recent groups with their counts, and the selected
/// Mac's threads. Every row, count and state is read live from `MobileWorkStore`; the
/// view keeps only UI choices (group, search text, status filter, which sheet is open).
///
/// Mount it inside the tab's `NavigationStack`; it registers `WorkThreadRoute`.
struct WorkTabRootView: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let store: MobileWorkStore
    /// The owner's saved Mac order. Nil, or one not read, keeps the platform's.
    var priority: WorkRelayPriorityStore? = nil
    var onMacLink: (WorkMacLinkEvent) -> Void = { _ in }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @State private var group: P.Group = .needsYou
    @State private var query = ""
    @State private var statusFilter: P.StatusFilter = .all
    @State private var hostsLoaded = false
    @State private var pairingTarget: WorkPairingTarget?

    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    // MARK: Store projections

    private var selectedHost: MobileWorkHostSummary? {
        guard let id = store.selectedHostID else { return nil }
        return store.hosts.first { $0.deviceServiceId == id }
    }

    private var ranks: WorkMacRanks { WorkMacRanks(priority?.savedOrder) }

    /// The Macs in the owner's order. The selected Mac is kept by its ID, so
    /// a new order never changes which one that is.
    private var orderedHosts: [MobileWorkHostSummary] {
        ranks.sorted(store.hosts) { $0.deviceServiceId.rawValue }
    }

    private var selectedPhase: P.HostPhase? {
        selectedHost.map { WorkProjection.host(store.hostRowState(for: $0)) }
    }

    private var snapshot: MobileWorkGroupListSnapshot {
        store.groupLists[WorkProjection.group(group)] ?? MobileWorkGroupListSnapshot()
    }

    private var listPhase: P.ListPhase {
        store.isOffline ? .offline : WorkProjection.list(snapshot.state)
    }

    private var entitled: Bool { store.capabilities?.account.workRelay?.entitled == true }

    private var rootState: P.RootState {
        P.rootState(isOffline: store.isOffline, capabilityKnown: store.capabilities != nil,
                    entitled: entitled, hostsLoaded: hostsLoaded, hostsFailed: store.hostsLoadFailed,
                    hostCount: store.hosts.count, selectedHost: selectedPhase, list: listPhase)
    }

    /// The rows that pass search and the status filter (never stored here).
    private var visibleRows: [MobileWorkThreadRow] {
        guard case .list = rootState else { return [] }
        let rows = snapshot.rows
        let kept = Set(P.filter(rows.map(WorkProjection.facts), query: query, status: statusFilter).map(\.id))
        return rows.filter { kept.contains($0.id) }
    }

    private var hostName: String { selectedHost?.displayName ?? "" }

    // MARK: Body

    var body: some View {
        let rows = visibleRows
        let state = rootState
        ScrollView {
            LazyVStack(alignment: .leading, spacing: kit.space(.s3)) {
                titleBlock
                if !store.hosts.isEmpty, entitled {
                    hostStrip
                }
                if case .list = state {
                    groupTabs
                    if listPhase == .refreshing {
                        WorkNoticeView(design: design, notice: P.Notice(.pending(.listRefreshingNotice)))
                    }
                }
                if let hostID = selectedHost?.deviceServiceId {
                    ForEach(rows) { row in
                        NavigationLink(value: WorkThreadRoute(hostID: hostID, threadID: row.id, hostName: hostName)) {
                            WorkThreadRowView(design: design, row: row, hostName: hostName)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(P.AccessibilityID.row(row.id))
                    }
                }
                if let empty = P.emptyContent(state, host: hostName,
                                              filtering: P.isFiltering(query: query, status: statusFilter),
                                              visibleRows: rows.count) {
                    emptyView(empty)
                } else if rows.isEmpty, isLoading(state) {
                    loadingView
                }
                if case .list(.live) = state, snapshot.nextCursor != nil {
                    Button(copy.pinned(.loadMore)) {
                        guard let id = store.selectedHostID else { return }
                        Task { await store.loadThreadsNextPage(hostID: id, group: WorkProjection.group(group)) }
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier(P.AccessibilityID.loadMore)
                }
            }
            .padding(.horizontal, kit.space(.s4))
            .padding(.bottom, kit.space(.s8))
            .accessibilityIdentifier(P.AccessibilityID.list)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(kit.color(.ground, scheme: scheme))
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaBar(edge: .top, spacing: 0) { header }
        .refreshable { await reload() }
        .navigationDestination(for: WorkThreadRoute.self) { route in
            WorkThreadDetailView(design: design, store: store, route: route)
        }
        .accessibilityIdentifier(P.AccessibilityID.root)
        .task { await reload() }
        .task(id: priority?.generation) {
            if let priority, priority.savedOrder == nil { await priority.load() }
        }
        .onChange(of: group) { _, _ in
            if (snapshot.state == .idle || snapshot.state == .refreshing), !store.isOffline {
                Task { await refreshList() }
            }
        }
        .onChange(of: store.selectedHostID) { _, _ in
            Task { await refreshList() }
        }
        .onChange(of: snapshot.state) { _, newState in
            // A list that expired (90 s -> .refreshing) or was reset (.idle) comes back while the tab is in view.
            if (newState == .idle || newState == .refreshing), scenePhase == .active, !store.isOffline {
                Task { await refreshList() }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                store.handleEnterBackground()
                pairingTarget = nil
            case .active:
                Task { await reload() }
            default:
                break
            }
        }
        .onChange(of: store.isOffline) { _, offline in
            if !offline { Task { await reload() } }
        }
        .atumSheet(item: $pairingTarget) { target in
            WorkPairingSheet(design: design, store: store, hostID: target.hostID) { pairingTarget = nil }
                .atumDesign(design)
        }
    }

    // MARK: Header

    private var header: some View {
        PhoneRootHeader(design: design, query: $query, prompt: copy.pending(.searchPrompt),
                        label: copy.pinned(.search), identifier: P.AccessibilityID.search) {
            filterMenu
        }
        .accessibilityHint(copy.pending(.searchAccessibilityHint))
    }

    private var filterMenu: some View {
        let filtering = P.isFiltering(query: "", status: statusFilter)
        return Menu {
            if store.hosts.count > 1 {
                Section(copy.pending(.filterByMac)) {
                    Picker(copy.pending(.filterByMac), selection: Binding<NativeID?>(
                        get: { store.selectedHostID },
                        set: { if let id = $0 { select(id) } }
                    )) {
                        ForEach(orderedHosts) { host in
                            Text(verbatim: host.displayName).tag(Optional(host.deviceServiceId))
                        }
                    }
                }
            }
            Section(copy.pending(.filterByStatus)) {
                Picker(copy.pending(.filterByStatus), selection: $statusFilter) {
                    ForEach(P.StatusFilter.allCases, id: \.self) { filter in
                        Text(copy(filter.title))
                            .tag(filter)
                            .accessibilityIdentifier(P.AccessibilityID.statusFilter(filter))
                    }
                }
            }
            if P.isFiltering(query: query, status: statusFilter) {
                Button(copy.pending(.clearFiltersAction), action: clearFilters)
            }
        } label: {
            PhoneRootHeaderGlyph(design: design, glyph: filtering ? .funnelFilled : .funnel)
        }
        .modifier(PhoneRootHeaderGlass(design: design))
        .accessibilityLabel(copy.pinned(.filterMenu))
        .accessibilityHint(copy.pending(.filterAccessibilityHint))
        .accessibilityIdentifier(P.AccessibilityID.filter)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(copy.pinned(.work))
                .font(kit.font(.display))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
            Text(selectedHost.map { copy.pending(.headerSubtitleHost, .text($0.displayName)) }
                 ?? copy.pending(.headerSubtitlePersonal))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        .padding(.top, kit.space(.s2))
        .accessibilityElement(children: .combine)
    }

    // MARK: Macs

    private var hostStrip: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(copy.pending(.hostsSectionTitle))
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink3, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: kit.space(.s2)) {
                    ForEach(orderedHosts) { host in
                        WorkHostCard(design: design, host: host,
                                     rank: ranks.rank(host.deviceServiceId.rawValue),
                                     phase: WorkProjection.host(store.hostRowState(for: host)),
                                     selected: host.deviceServiceId == store.selectedHostID) {
                            tapHost(host)
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(P.AccessibilityID.hosts)
    }

    // MARK: Groups

    private var groupTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: kit.space(.s2)) {
                ForEach(P.Group.allCases, id: \.self) { item in
                    groupTab(item)
                }
            }
        }
        .scrollClipDisabled()
    }

    private func count(_ item: P.Group) -> Int64 {
        switch item {
        case .needsYou: return store.counts.needsYou
        case .running: return store.counts.running
        case .recent: return store.counts.recent
        }
    }

    private func groupTab(_ item: P.Group) -> some View {
        let selected = item == group
        let number = count(item)
        return Button {
            withMotion(.quick) { group = item }
        } label: {
            HStack(spacing: kit.space(.s2)) {
                Text(copy(item.title))
                    .font(kit.font(selected ? .bodyStrong : .body))
                if let badge = P.badgeNumber(number) {
                    Text(verbatim: badge)
                        .font(kit.font(.caption).monospacedDigit())
                        .foregroundStyle(kit.color(item == .needsYou ? .onInk : .ink2, scheme: scheme))
                        .padding(.horizontal, kit.space(.s2))
                        .background(kit.color(item == .needsYou ? .ink : .fillHover, scheme: scheme),
                                    in: Capsule())
                }
            }
            .foregroundStyle(kit.color(selected ? .ink : .ink2, scheme: scheme))
            .padding(.horizontal, kit.space(.s3))
            .frame(minHeight: 44)
            .background(kit.color(selected ? .fillSelected : .fillQuiet, scheme: scheme), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(item == .needsYou ? (copy(P.badgeAccessibility(number)) ?? "")
                            : (number > 0 ? String(number) : ""))
        .accessibilityIdentifier(P.AccessibilityID.group(item))
    }

    // MARK: Empty & loading

    private func isLoading(_ state: P.RootState) -> Bool {
        switch state {
        case .loading: return true
        case let .list(list): return list == .loading || list == .idle || list == .refreshing
        default: return false
        }
    }

    private var loadingView: some View {
        HStack(spacing: kit.space(.s2)) {
            ProgressView()
            Text(copy.pinned(.loading))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, kit.space(.s8))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func emptyView(_ empty: P.EmptyContent) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            WorkNoticeView(design: design, notice: empty.notice, identifier: P.AccessibilityID.empty)
            if case let .host(phase) = rootState, let lastSeen = lastSeenText(phase) {
                Text(lastSeen)
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
            }
            switch empty.action {
            case .none:
                EmptyView()
            case .retry:
                Button(copy.pinned(.tryAgain)) { Task { await reload() } }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                    .accessibilityIdentifier(P.AccessibilityID.emptyAction)
            case .clearFilters:
                Button(copy.pending(.clearFiltersAction), action: clearFilters)
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                    .accessibilityIdentifier(P.AccessibilityID.clearFilters)
            case .showPairingCode:
                if let id = selectedHost?.deviceServiceId {
                    Button(copy.pending(.pairingCodeHeading)) { pairingTarget = WorkPairingTarget(hostID: id) }
                        .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
                        .accessibilityIdentifier(P.AccessibilityID.emptyAction)
                }
            case .sendMacLink:
                MacCompanionBridgeActions(design: design, surface: .workAction,
                                          onHandedOff: { onMacLink(.copied) })
                    .accessibilityIdentifier(P.AccessibilityID.sendMacLink)
            case .signInAgain:
                EmptyView()
            }
        }
        .padding(.top, kit.space(.s2))
    }

    private func lastSeenText(_ phase: P.HostPhase) -> String? {
        switch phase {
        case let .offline(lastSeenAt), let .sleeping(lastSeenAt):
            return copy(P.lastSeen(lastSeenAt, now: Date(), language: copy.language))
        default:
            return nil
        }
    }

    // MARK: Actions

    private func clearFilters() {
        query = ""
        statusFilter = .all
    }

    private func tapHost(_ host: MobileWorkHostSummary) {
        select(host.deviceServiceId)
        if P.opensPairing(WorkProjection.host(store.hostRowState(for: host))) {
            pairingTarget = WorkPairingTarget(hostID: host.deviceServiceId)
        }
    }

    private func select(_ id: NativeID) {
        guard id != store.selectedHostID else { return }
        store.selectHost(id)
    }

    /// Picks a Mac when none (or a vanished one) is selected: the first ready Mac in the owner's order, else the first.
    private func autoSelectHost() {
        if let id = store.selectedHostID, store.hosts.contains(where: { $0.deviceServiceId == id }) { return }
        let hosts = orderedHosts
        let ready = hosts.first { store.hostRowState(for: $0) == .ready }
        if let host = ready ?? hosts.first { store.selectHost(host.deviceServiceId) }
    }

    private func reload() async {
        guard !store.isOffline, entitled else { return }
        await store.refreshHosts()
        hostsLoaded = true
        autoSelectHost()
        await refreshList()
    }

    private func refreshList() async {
        guard !store.isOffline, entitled, let id = store.selectedHostID,
              let host = store.hosts.first(where: { $0.deviceServiceId == id }),
              store.hostRowState(for: host) == .ready else { return }
        await store.refreshThreadsFirstPage(hostID: id, group: WorkProjection.group(group))
    }
}

/// Which Mac's pairing sheet is open.
struct WorkPairingTarget: Identifiable, Equatable {
    let hostID: NativeID
    var id: String { hostID.rawValue }
}

// MARK: - Mac card

/// One Mac: its name, status chip and, when offline or asleep, only when it was last seen.
struct WorkHostCard: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let host: MobileWorkHostSummary
    /// Its place in the owner's Mac priority; nil when it has none.
    var rank: Int? = nil
    let phase: P.HostPhase
    let selected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        let copy = WorkCopyResolver(design: design)
        let badge = P.hostBadge(phase)
        Button(action: action) {
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                HStack(spacing: kit.space(.s2)) {
                    Image(design.symbol(AtumGlyph.laptop.rawValue))
                        .font(kit.font(.callout))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        .accessibilityHidden(true)
                    if let rank {
                        Text(verbatim: MultiMacText.text(design, .priorityRankLabel, rank: rank))
                            .font(kit.font(.callout).monospacedDigit())
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    }
                    Text(verbatim: host.displayName)
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .lineLimit(2)
                }
                WorkStatusChip(design: design, text: copy(badge.text), tone: badge.tone)
                if let seen = lastSeen(copy) {
                    Text(seen)
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                        .lineLimit(2)
                }
            }
            .padding(kit.space(.s3))
            .frame(minWidth: 160, alignment: .leading)
            .background(kit.color(selected ? .fillSelected : .surface, scheme: scheme),
                        in: RoundedRectangle(cornerRadius: kit.radius(.lg), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(P.AccessibilityID.host(host.deviceServiceId.rawValue))
    }

    private func lastSeen(_ copy: WorkCopyResolver) -> String? {
        switch phase {
        case let .offline(lastSeenAt), let .sleeping(lastSeenAt):
            return copy(P.lastSeen(lastSeenAt, now: Date(), language: copy.language))
        default:
            return nil
        }
    }
}

// MARK: - Thread row

/// One thread: title, project and branch, status chip, what needs you, and the
/// updated / steps / diff / worked-for line.
struct WorkThreadRowView: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let row: MobileWorkThreadRow
    let hostName: String

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        let copy = WorkCopyResolver(design: design)
        let status = P.status(WorkProjection.rowState(row.state),
                              pendingKind: row.pending.map { WorkProjection.requestKind($0.kind) })
        let project = [copy(P.project(row.project)) ?? row.project, row.branch].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                Text(verbatim: copy(P.title(row.title)) ?? row.title)
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(design.symbol(AtumGlyph.chevronRight.rawValue))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink4, scheme: scheme))
                    .accessibilityHidden(true)
            }
            Text(verbatim: project)
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .lineLimit(2)
            FlowChips(spacing: kit.space(.s2)) {
                WorkStatusChip(design: design, text: copy(status.text), tone: status.tone)
                if let pending = P.pendingCount(row.pendingCount) {
                    WorkStatusChip(design: design, text: copy(pending), tone: .attention)
                }
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let parts = [
                    copy(P.updated(row.updatedAt, now: context.date, language: copy.language)),
                    copy(P.steps(row.steps)),
                    copy(row.diff.flatMap { P.diff(files: $0.files, additions: $0.additions, deletions: $0.deletions) }),
                    copy(P.workedFor(milliseconds: row.elapsedMs, language: copy.language)),
                ].compactMap { $0 }
                if !parts.isEmpty {
                    Text(verbatim: parts.joined(separator: " · "))
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                }
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kit.color(.surface, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
