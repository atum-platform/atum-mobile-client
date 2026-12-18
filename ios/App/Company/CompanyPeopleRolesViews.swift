import AtumDesign
import AtumNativeAPI
import SwiftUI

// REQ-CONTACT-MANAGEMENT-01 Slice 3B: Team Space People & roles on the phone.
//
// Team Space only (the company overview's People section). Each person shows
// their server-authorized Team Space role (Owner, Admin, Member), the
// channels they lead, and two descriptive details: job title and reporting
// line. Owners and admins may edit those two details; nobody edits a
// channel lead here. Only the owner, through `/administration` wire 1.3
// (REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01), may make another active member an
// admin or a member, or transfer ownership to them.
//
// Fail closed: until the People & roles service has answered for the open
// company, or while it is off (`404`), the existing People list is drawn
// untouched (`CompanyPeopleRolesSurface.fallbackToLegacy`). Every sheet,
// read and save is fenced on the account scope and the open company
// (`CompanyPeopleRolesScope`); a change closes the sheets and drops late
// answers. Nothing here reads the device address book or Personal mode data.

// MARK: - Actions and copy

/// What People & roles may do. Built by the shell (`LiveAppModel`).
struct CompanyPeopleRolesActions {
    let store: CompanyPeopleRolesStore
    /// Binds the store to the account, the open company and the domain client
    /// (`LiveAppModel.syncCompanyPeopleRoles`).
    let sync: @MainActor () -> Void
    /// Syncs, then the scope to fence on when `companyID` is the open company.
    let prepare: @MainActor (_ companyID: String) -> CompanyPeopleRolesScope?
    /// Still that account scope, the open company and the store's company.
    let isCurrent: @MainActor (CompanyPeopleRolesScope) -> Bool
    /// The scope for `companyID` when the store is already bound to it as the
    /// open company, without re-binding (safe to read while drawing), so the
    /// first frame draws what the store knows (a `403` included) instead of
    /// the legacy list.
    let currentScope: @MainActor (_ companyID: String) -> CompanyPeopleRolesScope?
}

/// Pinned `AtumDesign` copy for Team Space People & roles (`atum-desktop@44097055`).
@MainActor
enum CompanyPeopleRolesCopy {
    static func text(_ key: CompanyPeopleRolesCopyKey, design: LiveDesign,
                     arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key.exportKey, arguments: arguments)
    }

    static func role(_ role: CompanyPersonRole, design: LiveDesign) -> String {
        text(role.copyKey, design: design)
    }

    static func count(_ count: Int, design: LiveDesign) -> String {
        if count == 1 { return text(.countOne, design: design) }
        return text(.count, design: design, arguments: [.number(Int64(count))])
    }

    static func filteredCount(shown: Int, total: Int, design: LiveDesign) -> String {
        text(.filteredCount, design: design, arguments: [.number(Int64(shown)), .number(Int64(total))])
    }

    static func leadSummary(for row: CompanyPeopleRolesRow, design: LiveDesign) -> String? {
        switch row.leadSummaryKind {
        case nil: nil
        case let .namedChannel(name): text(.leadsChannel, design: design, arguments: [.text(name)])
        case .oneChannel: text(.leadsChannelsCountOne, design: design)
        case let .channels(count): text(.leadsChannelsCount, design: design, arguments: [.number(Int64(count))])
        }
    }

    static func reportsToLine(for row: CompanyPeopleRolesRow, design: LiveDesign) -> String? {
        guard let name = row.reportsToName else { return nil }
        return text(.reportsToLine, design: design, arguments: [.text(name)])
    }
}

/// The open company's roster and channel names, as the projection takes them.
struct CompanyPeopleRolesInputs {
    let companyID: String
    let roster: [CompanyPeopleRolesRosterMember]
    let channelNames: [NativeID: String]
    let unnamed: String

    @MainActor
    init(workspace: CompanyWorkspacePresentation, design: LiveDesign) {
        companyID = workspace.id
        roster = workspace.members.map { member in
            CompanyPeopleRolesRosterMember(memberRef: member.id, name: member.name, handle: member.handle,
                                           avatarURI: member.avatarURI, isSelf: member.isSelf,
                                           isActive: member.state == nil)
        }
        var names = [NativeID: String]()
        for channel in workspace.channels {
            guard let id = try? NativeID(channel.id) else { continue }
            names[id] = channel.title.hasPrefix("#") ? channel.title : "#" + channel.title
        }
        channelNames = names
        unnamed = CompanyCopy(design: design).text(CompanyCopyKey("someone"))
    }

    @MainActor
    func surface(_ store: CompanyPeopleRolesStore, scope: CompanyPeopleRolesScope?, live: Bool,
                 locale: String) -> CompanyPeopleRolesSurface {
        CompanyPeopleRolesProjection.surface(store: CompanyPeopleRolesStoreSnapshot(store: store),
                                             companyID: live ? scope?.companyID : nil,
                                             roster: roster, channelNames: channelNames, unnamed: unnamed,
                                             locale: Locale(identifier: locale))
    }
}

// MARK: - Overview entry

/// The People row's title in the company overview: "People & roles" once the
/// service has answered for this company, else the existing word.
struct CompanyPeopleEntryTitle: View {
    let design: LiveDesign
    let workspace: CompanyWorkspacePresentation
    let actions: CompanyPeopleRolesActions?

    var body: some View {
        if let actions {
            CompanyPeopleEntryTitleObserving(design: design, workspace: workspace, actions: actions)
        } else {
            Text(verbatim: CompanyCopy(design: design).membersTitle)
        }
    }
}

private struct CompanyPeopleEntryTitleObserving: View {
    let design: LiveDesign
    let workspace: CompanyWorkspacePresentation
    let actions: CompanyPeopleRolesActions
    @ObservedObject private var store: CompanyPeopleRolesStore

    init(design: LiveDesign, workspace: CompanyWorkspacePresentation, actions: CompanyPeopleRolesActions) {
        self.design = design
        self.workspace = workspace
        self.actions = actions
        _store = ObservedObject(wrappedValue: actions.store)
    }

    var body: some View {
        let replaces = store.activeCompanyID?.rawValue == workspace.id
            && store.hasConfirmedAvailability && store.state != .unavailable
        Text(verbatim: replaces ? CompanyPeopleRolesCopy.text(.title, design: design)
                                : CompanyCopy(design: design).membersTitle)
    }
}

/// Draws the open company's cached roster bits in the overview (member
/// faces, member count) unless this company refused the viewer's membership
/// (`403`): then nothing from the cached roster is shown.
struct CompanyPeopleRosterGate<Content: View>: View {
    let workspace: CompanyWorkspacePresentation
    let actions: CompanyPeopleRolesActions?
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let actions {
            CompanyPeopleRosterGateObserving(workspace: workspace, store: actions.store, content: content)
        } else {
            content()
        }
    }
}

private struct CompanyPeopleRosterGateObserving<Content: View>: View {
    let workspace: CompanyWorkspacePresentation
    @ObservedObject var store: CompanyPeopleRolesStore
    let content: () -> Content

    var body: some View {
        if !CompanyPeopleRolesProjection.isMembershipDenied(store: CompanyPeopleRolesStoreSnapshot(store: store),
                                                           companyID: workspace.id) {
            content()
        }
    }
}

/// The overview's People destination: People & roles when the service is on
/// for the open company, else the existing list, untouched.
struct CompanyPeopleDestination: View {
    let design: LiveDesign
    let workspace: CompanyWorkspacePresentation
    let actions: CompanyPeopleRolesActions?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    /// The owner's admin toggle and ownership transfer (REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01).
    /// Nil keeps every person's sheet read only.
    var workspaceAdmin: CompanyWorkspaceAdminActions? = nil

    var body: some View {
        if let actions {
            CompanyPeopleRolesDirectoryView(design: design, workspace: workspace, actions: actions,
                                            loadMatrixThumbnail: loadMatrixThumbnail,
                                            workspaceAdmin: workspaceAdmin)
        } else {
            CompanyMembersView(design: design, members: workspace.members, isLoading: workspace.membersLoading,
                               loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }
}

// MARK: - Directory

private struct CompanyPersonSelection: Identifiable, Equatable {
    let id: String
}

struct CompanyPeopleRolesDirectoryView: View {
    let design: LiveDesign
    let workspace: CompanyWorkspacePresentation
    let actions: CompanyPeopleRolesActions
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let workspaceAdmin: CompanyWorkspaceAdminActions?

    @ObservedObject private var store: CompanyPeopleRolesStore
    @State private var scope: CompanyPeopleRolesScope?
    @State private var query = ""
    @State private var filter = CompanyPeopleRolesFilter.all
    @State private var selected: CompanyPersonSelection?
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, workspace: CompanyWorkspacePresentation, actions: CompanyPeopleRolesActions,
         loadMatrixThumbnail: ((String, Int) async -> Data?)?,
         workspaceAdmin: CompanyWorkspaceAdminActions? = nil) {
        self.design = design
        self.workspace = workspace
        self.actions = actions
        self.loadMatrixThumbnail = loadMatrixThumbnail
        self.workspaceAdmin = workspaceAdmin
        _store = ObservedObject(wrappedValue: actions.store)
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var locale: Locale { Locale(identifier: design.locale) }
    private var inputs: CompanyPeopleRolesInputs { CompanyPeopleRolesInputs(workspace: workspace, design: design) }
    /// The scope `load` bound, while current; else the store's current
    /// binding for this company, so the first frame (before `.task` runs)
    /// already draws a known `403` instead of the legacy list.
    private var effectiveScope: CompanyPeopleRolesScope? {
        if let scope, actions.isCurrent(scope) { return scope }
        return actions.currentScope(workspace.id)
    }

    private var isLive: Bool { effectiveScope != nil }

    private var surface: CompanyPeopleRolesSurface {
        inputs.surface(store, scope: effectiveScope, live: isLive, locale: design.locale)
    }

    var body: some View {
        let surface = self.surface
        Group {
            switch surface {
            case .fallbackToLegacy:
                CompanyMembersView(design: design, members: workspace.members,
                                   isLoading: workspace.membersLoading,
                                   loadMatrixThumbnail: loadMatrixThumbnail)
            case .loading:
                ContentUnavailableView {
                    ProgressView()
                } description: {
                    Text(verbatim: copy(.loading))
                }
                .accessibilityIdentifier("company.peopleRoles.loading")
                .phoneScreenName(copy(.title))
            case .denied:
                stateScreen(surface, identifier: "company.peopleRoles.denied")
            case .failed:
                stateScreen(surface, identifier: "company.peopleRoles.failed")
            case let .directory(directory):
                directoryList(directory)
            }
        }
        .task(id: workspace.id) { await load() }
        .onChange(of: workspace.id) { _, _ in
            selected = nil
            query = ""
            filter = .all
        }
        // The account or the open company changed: close the person's sheet.
        .onChange(of: isLive) { _, live in if !live { selected = nil } }
        .atumSheet(item: $selected) { selection in
            if let scope = effectiveScope {
                CompanyPersonRoleDetailSheet(design: design, memberRef: selection.id, inputs: inputs,
                                             actions: actions, scope: scope,
                                             loadMatrixThumbnail: loadMatrixThumbnail,
                                             workspaceAdmin: workspaceAdmin) { selected = nil }
                    .id(scope)
                    .atumDesign(visual: atum)
            }
        }
    }

    // MARK: Pieces

    private func directoryList(_ directory: CompanyPeopleRolesDirectory) -> some View {
        let roleWord: (CompanyPersonRole) -> String = { CompanyPeopleRolesCopy.role($0, design: design) }
        let shown = CompanyPeopleRolesProjection.filter(directory.rows, query: query, filter: filter,
                                                        roleWord: roleWord, locale: locale)
        let phase = CompanyPeopleRolesProjection.listPhase(total: directory.rows.count, shown: shown.count,
                                                           query: query, filter: filter)
        return List {
            if directory.isStale { staleSection }
            Section {
                Picker(selection: $filter) {
                    ForEach(CompanyPeopleRolesFilter.allCases, id: \.self) { item in
                        Text(verbatim: copy(item.copyKey)).tag(item)
                    }
                } label: {
                    Text(verbatim: copy(.title))
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("company.peopleRoles.filter")
            } footer: {
                Text(verbatim: copy(.subtitle))
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if phase == .list {
                Section {
                    ForEach(shown) { row in
                        Button { selected = CompanyPersonSelection(id: row.id) } label: {
                            CompanyPeopleRolesRowView(design: design, row: row,
                                                      loadMatrixThumbnail: loadMatrixThumbnail)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("company.peopleRoles.row." + row.id)
                    }
                } header: {
                    Text(verbatim: shown.count == directory.rows.count
                         ? CompanyPeopleRolesCopy.count(directory.rows.count, design: design)
                         : CompanyPeopleRolesCopy.filteredCount(shown: shown.count,
                                                                total: directory.rows.count, design: design))
                        .accessibilityIdentifier("company.peopleRoles.count")
                } footer: {
                    if !directory.viewerCanEditDescriptions {
                        Text(verbatim: copy(.readOnlyHint))
                            .accessibilityIdentifier("company.peopleRoles.readOnly")
                    }
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
        }
        .listStyle(.insetGrouped)
        .overlay { emptyOverlay(phase) }
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $query, prompt: Text(verbatim: copy(.searchPlaceholder)))
        .refreshable { await refresh() }
        .phoneScreenName(copy(.title))
        .accessibilityIdentifier("company.peopleRoles.list")
    }

    private var staleSection: some View {
        Section {
            VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
                Label {
                    Text(verbatim: copy(.staleBanner))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                } icon: {
                    Image(atum.symbol(.alertCircle))
                        .foregroundStyle(atum.kitColor(.warn, scheme: scheme))
                }
                Button(copy(.retryAction)) { Task { @MainActor in await refresh() } }
                    .accessibilityIdentifier("company.peopleRoles.stale.retry")
            }
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("company.peopleRoles.stale")
        }
        .listRowBackground(atum.kitColor(.warnFill, scheme: scheme))
    }

    @ViewBuilder private func emptyOverlay(_ phase: CompanyPeopleRolesListPhase) -> some View {
        switch phase {
        case .list:
            EmptyView()
        case .empty:
            ContentUnavailableView {
                Label { Text(verbatim: copy(.emptyTitle)) } icon: { Image(atum.symbol(.users)) }
            } description: {
                Text(verbatim: copy(.emptyBody))
            }
            .accessibilityIdentifier("company.peopleRoles.empty")
        case .searchEmpty:
            ContentUnavailableView {
                Text(verbatim: copy(.searchEmptyTitle))
            } description: {
                Text(verbatim: copy(.searchEmptyBody))
            }
            .accessibilityIdentifier("company.peopleRoles.searchEmpty")
        case .filterEmpty:
            ContentUnavailableView {
                Text(verbatim: copy(.filterEmptyTitle))
            } description: {
                Text(verbatim: copy(.filterEmptyBody))
            } actions: {
                Button(copy(.filterAll)) { filter = .all }
                    .accessibilityIdentifier("company.peopleRoles.filterEmpty.all")
            }
            .accessibilityIdentifier("company.peopleRoles.filterEmpty")
        }
    }

    /// `.denied` ("You don't have access…") and `.failed` ("Couldn't load…"),
    /// each with Try again.
    private func stateScreen(_ surface: CompanyPeopleRolesSurface, identifier: String) -> some View {
        let words = surface.stateCopy
        return ContentUnavailableView {
            Label { Text(verbatim: copy(words?.title ?? .loadFailedTitle)) } icon: {
                Image(atum.symbol(surface == .denied ? .lock : .alertCircle))
            }
        } description: {
            if let body = words?.body { Text(verbatim: copy(body)) }
        } actions: {
            Button(copy(.retryAction)) { Task { @MainActor in await refresh() } }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(identifier + ".retry")
        }
        .accessibilityIdentifier(identifier)
        .phoneScreenName(copy(.title))
    }

    // MARK: Reads

    private func load() async {
        guard let next = actions.prepare(workspace.id) else {
            scope = nil
            return
        }
        scope = next
        guard actions.isCurrent(next) else { return }
        await store.refresh()
    }

    private func refresh() async {
        guard let scope = effectiveScope, actions.isCurrent(scope) else { return }
        await store.refresh()
    }

    private func copy(_ key: CompanyPeopleRolesCopyKey) -> String {
        CompanyPeopleRolesCopy.text(key, design: design)
    }
}

// MARK: - Row

/// One person: face, name (and "You"), role and channel lead badges, job
/// title and reporting line.
struct CompanyPeopleRolesRowView: View {
    let design: LiveDesign
    let row: CompanyPeopleRolesRow
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(alignment: .top, spacing: atum.kit.space(.s3)) {
            MatrixFace(kind: .person, name: row.name, matrixURI: row.avatarURI, size: 40,
                       loadMatrixThumbnail: loadMatrixThumbnail)
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                HStack(spacing: atum.kit.space(.s2)) {
                    Text(verbatim: row.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(lineLimit)
                    if row.isSelf {
                        Text(verbatim: copy(.youBadge))
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: atum.kit.space(.s2)) { badges }
                    VStack(alignment: .leading, spacing: atum.kit.space(.s1)) { badges }
                }
                if let title = row.title {
                    Text(verbatim: title)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .lineLimit(lineLimit)
                }
                if let line = reportsLine {
                    Text(verbatim: line)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .lineLimit(lineLimit)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var badges: some View {
        CompanyRolePill(design: design, role: CompanyPeopleRolesCopy.role(row.role, design: design),
                        isAdmin: row.isOwnerOrAdmin)
        if row.isChannelLead {
            CompanyPeopleRolesBadge(design: design, text: copy(.channelLeadBadge))
                .accessibilityIdentifier("company.peopleRoles.row.lead")
        }
    }

    private var lineLimit: Int { dynamicTypeSize.isAccessibilitySize ? 4 : 1 }

    private var reportsLine: String? {
        CompanyPeopleRolesCopy.reportsToLine(for: row, design: design)
    }

    private var spoken: String {
        [row.name, row.isSelf ? copy(.youBadge) : nil, CompanyPeopleRolesCopy.role(row.role, design: design),
         CompanyPeopleRolesCopy.leadSummary(for: row, design: design),
         row.title, reportsLine]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func copy(_ key: CompanyPeopleRolesCopyKey) -> String {
        CompanyPeopleRolesCopy.text(key, design: design)
    }
}

/// A compact badge beside the role pill ("Channel lead").
struct CompanyPeopleRolesBadge: View {
    let design: LiveDesign
    let text: String
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Label {
            Text(verbatim: text)
        } icon: {
            Image(atum.symbol(.hash)).imageScale(.small)
        }
        .labelStyle(.titleAndIcon)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(atum.kitColor(.ink2, scheme: scheme))
        .padding(.horizontal, atum.kit.space(.s2))
        .padding(.vertical, atum.kit.space(.s1))
        .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Capsule())
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - Person details

/// One person's role, channel leads, job title and reporting line. Owners and
/// admins get "Edit role details"; the owner also gets Workspace access (the
/// admin toggle and ownership transfer) on any other active member.
struct CompanyPersonRoleDetailSheet: View {
    let design: LiveDesign
    let memberRef: String
    let inputs: CompanyPeopleRolesInputs
    let actions: CompanyPeopleRolesActions
    let scope: CompanyPeopleRolesScope
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let workspaceAdmin: CompanyWorkspaceAdminActions?
    let close: () -> Void

    @ObservedObject private var store: CompanyPeopleRolesStore
    @State private var editing: CompanyMemberDescriptionEditorRequest?
    /// Outlives the access controls, so a transfer's confirmation stays after they hide.
    @State private var accessNotice: CompanyMemberAccessNotice?
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, memberRef: String, inputs: CompanyPeopleRolesInputs,
         actions: CompanyPeopleRolesActions, scope: CompanyPeopleRolesScope,
         loadMatrixThumbnail: ((String, Int) async -> Data?)?,
         workspaceAdmin: CompanyWorkspaceAdminActions? = nil, close: @escaping () -> Void) {
        self.design = design
        self.memberRef = memberRef
        self.inputs = inputs
        self.actions = actions
        self.scope = scope
        self.loadMatrixThumbnail = loadMatrixThumbnail
        self.workspaceAdmin = workspaceAdmin
        self.close = close
        _store = ObservedObject(wrappedValue: actions.store)
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var isLive: Bool { actions.isCurrent(scope) }
    private var surface: CompanyPeopleRolesSurface {
        inputs.surface(store, scope: scope, live: isLive, locale: design.locale)
    }

    var body: some View {
        let surface = self.surface
        let directory = surface.directory
        let row = directory?.row(memberRef: memberRef)
        NavigationStack {
            Group {
                if let directory, let row {
                    details(row, directory: directory)
                } else if let words = surface.stateCopy, surface == .denied {
                    ContentUnavailableView {
                        Text(verbatim: copy(words.title))
                    } description: {
                        if let body = words.body { Text(verbatim: copy(body)) }
                    }
                    .accessibilityIdentifier("company.person.denied")
                } else {
                    ContentUnavailableView {
                        Text(verbatim: copy(.errorMemberNotFound))
                    }
                    .accessibilityIdentifier("company.person.gone")
                }
            }
            .phoneScreenName(row?.name ?? copy(.title))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { close() }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.person.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.person")
        // Only an account or company change closes it. A demotion keeps an
        // open editor (and its draft) with Save off; Edit is hidden on reopen.
        .onChange(of: isLive) { _, live in if !live { close() } }
        .atumSheet(item: $editing) { request in
            CompanyMemberDescriptionEditorSheet(design: design, session: request.session, inputs: inputs,
                                                actions: actions, scope: scope,
                                                loadMatrixThumbnail: loadMatrixThumbnail) { editing = nil }
                .atumDesign(visual: atum)
        }
    }

    private func details(_ row: CompanyPeopleRolesRow, directory: CompanyPeopleRolesDirectory) -> some View {
        List {
            Section {
                HStack(spacing: atum.kit.space(.s3)) {
                    MatrixFace(kind: .person, name: row.name, matrixURI: row.avatarURI, size: 56,
                               loadMatrixThumbnail: loadMatrixThumbnail)
                    VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                        HStack(spacing: atum.kit.space(.s2)) {
                            Text(verbatim: row.name)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                                .lineLimit(2)
                            if row.isSelf {
                                Text(verbatim: copy(.youBadge))
                                    .font(.subheadline)
                                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                            }
                        }
                        if let handle = row.handle {
                            Text(verbatim: "@" + handle)
                                .font(.footnote)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("company.person.header")
            }

            CompanyWorkspaceAdminReader(workspaceAdmin: workspaceAdmin) { admin in
                let manages = canManageAccess(row, admin: admin)
                let role = displayedRole(row, admin: admin)
                roleSection(row, role: role, managesAccess: manages)
                if let admin, manages || (accessNotice != nil && isAccessCurrent(row, admin: admin)) {
                    CompanyMemberAccessSection(design: design, companyID: inputs.companyID, row: row,
                                               admin: admin, peopleRoles: actions, peopleScope: scope,
                                               canManage: manages,
                                               role: admin.store.memberRole(companyID: inputs.companyID,
                                                                            memberRef: row.id),
                                               notice: $accessNotice)
                        .id(admin.generation)
                }
            }

            if row.isChannelLead {
                Section {
                    ForEach(Array(row.leadChannelNames.enumerated()), id: \.offset) { _, name in
                        Label { Text(verbatim: name) } icon: { Image(atum.symbol(.hash)) }
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .frame(minHeight: 44, alignment: .leading)
                    }
                } header: {
                    HStack(spacing: atum.kit.space(.s2)) {
                        CompanyPeopleRolesBadge(design: design, text: copy(.channelLeadBadge))
                        Text(verbatim: CompanyPeopleRolesCopy.leadSummary(for: row, design: design) ?? "")
                    }
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
                .accessibilityIdentifier("company.person.leads")
            }

            Section {
                if directory.viewerCanEditDescriptions {
                    Button {
                        guard isLive, let session = CompanyMemberDescriptionEditSession(store: store,
                                                                                        memberRef: row.id) else {
                            return
                        }
                        editing = CompanyMemberDescriptionEditorRequest(session: session)
                    } label: {
                        Label { Text(verbatim: copy(.editRoleDetailsAction)) } icon: { Image(atum.symbol(.pencil)) }
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("company.person.edit")
                }
            } footer: {
                if !directory.viewerCanEditDescriptions {
                    Text(verbatim: copy(.readOnlyHint))
                        .accessibilityIdentifier("company.person.readOnly")
                }
            }
            .listRowBackground(atum.color(.cell, scheme: scheme))
        }
        .listStyle(.insetGrouped)
    }

    /// Membership role, job title and reporting line. The read-only note stays for
    /// everyone but the owner looking at a member they can promote, demote or hand
    /// ownership to.
    private func roleSection(_ row: CompanyPeopleRolesRow, role: CompanyPersonRole, managesAccess: Bool) -> some View {
        Section {
            HStack(spacing: atum.kit.space(.s2)) {
                Text(verbatim: copy(.membershipRoleLabel))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer(minLength: 0)
                CompanyRolePill(design: design, role: CompanyPeopleRolesCopy.role(role, design: design),
                                isAdmin: role == .owner || role == .admin)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("company.person.role")
            valueRow(label: copy(.titleLabel), value: row.title, empty: copy(.noTitleSet),
                     identifier: "company.person.title")
            valueRow(label: copy(.reportsToLabel), value: row.reportsToName, empty: copy(.noManagerSet),
                     identifier: "company.person.reportsTo")
        } footer: {
            if !managesAccess {
                Text(verbatim: copy(.membershipRoleReadOnlyNote))
            }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    /// The admin bridge while its scope and this company hold, never for the viewer's own row.
    private func isAccessCurrent(_ row: CompanyPeopleRolesRow, admin: CompanyWorkspaceAdminActions) -> Bool {
        !row.isSelf && admin.accessGate(companyID: inputs.companyID, people: actions, scope: scope)()
            && admin.isCurrent(companyID: inputs.companyID)
    }

    /// The owner, on an active member other than the owner, once `/administration` answered.
    private func canManageAccess(_ row: CompanyPeopleRolesRow, admin: CompanyWorkspaceAdminActions?) -> Bool {
        guard let admin, isAccessCurrent(row, admin: admin) else { return false }
        return admin.store.canManageMemberAccess(companyID: inputs.companyID, memberRef: row.id)
    }

    /// The administration read's role when it knows this member (it moves at once
    /// with a saved change), else People & roles' own.
    private func displayedRole(_ row: CompanyPeopleRolesRow, admin: CompanyWorkspaceAdminActions?) -> CompanyPersonRole {
        guard let admin, isLive, admin.store.isCurrent(generation: admin.generation),
              let role = admin.store.memberRole(companyID: inputs.companyID, memberRef: row.id) else { return row.role }
        switch role {
        case .owner: return .owner
        case .admin: return .admin
        case .member: return .member
        }
    }

    private func valueRow(label: String, value: String?, empty: String, identifier: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: atum.kit.space(.s2)) {
            Text(verbatim: label)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Spacer(minLength: atum.kit.space(.s3))
            Text(verbatim: value ?? empty)
                .foregroundStyle(atum.color(value == nil ? .muted : .soft, scheme: scheme))
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func copy(_ key: CompanyPeopleRolesCopyKey) -> String {
        CompanyPeopleRolesCopy.text(key, design: design)
    }
}

struct CompanyMemberDescriptionEditorRequest: Identifiable {
    let session: CompanyMemberDescriptionEditSession
    var id: String { session.memberRef }
}

// MARK: - Workspace access (the owner)

/// What the last admin toggle or ownership transfer came to.
enum CompanyMemberAccessNotice: Equatable {
    case promoted, demoted, transferred, conflict, forbidden, roleFailed, transferFailed

    var key: CompanyWorkspaceAdminCopy.Key {
        switch self {
        case .promoted: .rolePromotedNotice
        case .demoted: .roleDemotedNotice
        case .transferred: .ownershipTransferredNotice
        case .conflict: .memberRoleConflict
        case .forbidden: .memberRoleForbidden
        case .roleFailed: .memberRoleFailed
        case .transferFailed: .transferFailed
        }
    }

    var isAlert: Bool {
        switch self {
        case .promoted, .demoted, .transferred: false
        case .conflict, .forbidden, .roleFailed, .transferFailed: true
        }
    }
}

/// Hands `content` the admin bridge, observing its store so the person's sheet
/// redraws when `/administration` or a saved change moves; with no bridge it
/// draws `content(nil)` and observes nothing.
private struct CompanyWorkspaceAdminReader<Content: View>: View {
    let workspaceAdmin: CompanyWorkspaceAdminActions?
    @ViewBuilder let content: (CompanyWorkspaceAdminActions?) -> Content

    var body: some View {
        if let workspaceAdmin {
            CompanyWorkspaceAdminObserving(store: workspaceAdmin.store) { content(workspaceAdmin) }
        } else {
            content(nil)
        }
    }
}

private struct CompanyWorkspaceAdminObserving<Content: View>: View {
    @ObservedObject var store: CompanyWorkspaceAdminStore
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// The owner's Make admin / Remove admin and Transfer ownership for one active
/// member, and the outcome of the last one. After a transfer the viewer is an
/// admin: the buttons hide and only the confirmation stays.
private struct CompanyMemberAccessSection: View {
    let design: LiveDesign
    let companyID: String
    let row: CompanyPeopleRolesRow
    let admin: CompanyWorkspaceAdminActions
    let peopleRoles: CompanyPeopleRolesActions
    let peopleScope: CompanyPeopleRolesScope
    let canManage: Bool
    /// The member's role as `/administration` has it.
    let role: CompanyWorkspaceRole?
    @Binding var notice: CompanyMemberAccessNotice?

    private enum Running { case role, transfer }

    @State private var running: Running?
    @State private var confirmingTransfer = false
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var busy: Bool { running != nil || admin.store.isMutating(companyID: companyID) }

    private func text(_ key: CompanyWorkspaceAdminCopy.Key) -> String {
        CompanyWorkspaceAdminCopy.text(key, locale: design.locale)
    }

    var body: some View {
        Section {
            if canManage, let role, role != .owner {
                roleToggle(role)
                transferButton
            }
            if let notice {
                Text(verbatim: text(notice.key))
                    .font(.footnote)
                    .foregroundStyle(atum.color(notice.isAlert ? .danger : .soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("company.person.access.notice")
            }
        } header: {
            Text(verbatim: text(.memberAccessTitle))
                .accessibilityAddTraits(.isHeader)
        } footer: {
            if canManage {
                Text(verbatim: text(.memberAccessHint))
                    .accessibilityIdentifier("company.person.access.hint")
            }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .accessibilityIdentifier("company.person.access")
    }

    private func roleToggle(_ role: CompanyWorkspaceRole) -> some View {
        let next: CompanyAssignableRole = role == .admin ? .member : .admin
        return Button {
            change(to: next)
        } label: {
            HStack(spacing: atum.kit.space(.s2)) {
                if running == .role {
                    ProgressView()
                } else {
                    Image(atum.symbol(.shield)).accessibilityHidden(true)
                }
                Text(verbatim: text(next == .admin ? .makeAdminAction : .removeAdminAction))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(busy)
        .accessibilityIdentifier("company.person.roleToggle")
    }

    private var transferButton: some View {
        Button(role: .destructive) {
            guard !busy else { return }
            confirmingTransfer = true
        } label: {
            HStack(spacing: atum.kit.space(.s2)) {
                if running == .transfer {
                    ProgressView()
                } else {
                    Image(atum.symbol(.keyRound)).accessibilityHidden(true)
                }
                Text(verbatim: text(.transferOwnershipAction))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(busy)
        .accessibilityIdentifier("company.person.transferOwnership")
        .alert(Text(verbatim: text(.transferConfirmTitle)), isPresented: $confirmingTransfer) {
            Button(role: .cancel) {} label: { Text(verbatim: text(.cancelAction)) }
            Button(role: .destructive) { transfer() } label: { Text(verbatim: text(.transferConfirmAction)) }
        } message: {
            Text(verbatim: String(format: text(.transferConfirmBody), row.name))
        }
    }

    // MARK: Actions

    /// The alert may still hold the view that presented it. Check live authority
    /// and the original People scope again when confirming.
    private var accessIsCurrent: Bool {
        admin.accessGate(companyID: companyID, people: peopleRoles, scope: peopleScope)()
    }

    private var mayAct: Bool {
        canManage && !busy && accessIsCurrent
            && admin.store.canManageMemberAccess(companyID: companyID, memberRef: row.id)
    }

    private func change(to next: CompanyAssignableRole) {
        guard mayAct else { return }
        notice = nil
        running = .role
        Task {
            defer { running = nil }
            let outcome = await admin.changeMemberRole(companyID: companyID, memberRef: row.id, role: next,
                                                       peopleRoles: peopleRoles, peopleScope: peopleScope)
            guard accessIsCurrent else { return }
            switch outcome {
            case let .saved(answer): show(answer.role == .admin ? .promoted : .demoted)
            case .conflict: show(.conflict)
            case .forbidden: show(.forbidden)
            case .unavailable, .failed: show(.roleFailed)
            }
        }
    }

    private func transfer() {
        guard mayAct else { return }
        notice = nil
        running = .transfer
        Task {
            defer { running = nil }
            let outcome = await admin.transferOwnership(companyID: companyID, targetMemberRef: row.id,
                                                        peopleRoles: peopleRoles, peopleScope: peopleScope)
            guard accessIsCurrent else { return }
            switch outcome {
            case .saved: show(.transferred)
            case .conflict: show(.conflict)
            case .forbidden: show(.forbidden)
            case .unavailable, .failed: show(.transferFailed)
            }
        }
    }

    private func show(_ next: CompanyMemberAccessNotice) {
        notice = next
        AccessibilityNotification.Announcement(text(next.key)).post()
    }
}

// MARK: - Editor (owners and admins)

/// Job title and reporting line for one member. Membership role is shown
/// read only. A `409` keeps the draft and offers the latest values.
struct CompanyMemberDescriptionEditorSheet: View {
    let design: LiveDesign
    let inputs: CompanyPeopleRolesInputs
    let actions: CompanyPeopleRolesActions
    let scope: CompanyPeopleRolesScope
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let close: () -> Void

    @ObservedObject private var store: CompanyPeopleRolesStore
    @State private var session: CompanyMemberDescriptionEditSession
    @State private var saving = false
    @FocusState private var titleFocused: Bool
    @Environment(\.colorScheme) private var scheme

    init(design: LiveDesign, session: CompanyMemberDescriptionEditSession, inputs: CompanyPeopleRolesInputs,
         actions: CompanyPeopleRolesActions, scope: CompanyPeopleRolesScope,
         loadMatrixThumbnail: ((String, Int) async -> Data?)?, close: @escaping () -> Void) {
        self.design = design
        self.inputs = inputs
        self.actions = actions
        self.scope = scope
        self.loadMatrixThumbnail = loadMatrixThumbnail
        self.close = close
        _store = ObservedObject(wrappedValue: actions.store)
        _session = State(initialValue: session)
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var isLive: Bool { actions.isCurrent(scope) }
    private var directory: CompanyPeopleRolesDirectory? {
        inputs.surface(store, scope: scope, live: isLive, locale: design.locale).directory
    }

    var body: some View {
        let directory = self.directory
        let canEdit = directory?.viewerCanEditDescriptions ?? false
        NavigationStack {
            Form {
                if let notice = session.notice, notice.field == nil,
                   (!session.isInConflict || notice != .conflictUpdated) {
                    noticeSection(notice)
                } else if !canEdit {
                    // Demoted, removed or refused while editing: the draft
                    // stays on screen, Save is off.
                    noticeSection(.denied)
                }
                if let latest = session.conflict {
                    conflictSection(latest, directory: directory)
                }
                roleSection(directory)
                titleSection
                managerSection(directory)
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(saving)
            .phoneScreenName(copy(.editorTitle))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy(.cancelAction)) { close() }
                        .accessibilityIdentifier("company.editor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(copy(saving ? .savingAction : .saveAction)) { save() }
                        .disabled(!session.canSave(viewerCanEditDescriptions: canEdit, isSaving: saving))
                        .accessibilityIdentifier("company.editor.save")
                }
            }
        }
        .interactiveDismissDisabled(saving || session.hasChanges)
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.editor")
        .onChange(of: isLive) { _, live in if !live { close() } }
    }

    // MARK: Sections

    private func noticeSection(_ notice: CompanyPeopleRolesNotice) -> some View {
        Section {
            Label {
                Text(verbatim: copy(notice.copyKey))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            } icon: {
                Image(atum.symbol(notice.isInformational ? .info : .alertCircle))
                    .foregroundStyle(notice.isInformational ? atum.color(.muted, scheme: scheme)
                                                            : atum.color(.danger, scheme: scheme))
            }
            .accessibilityIdentifier("company.editor.notice")
        }
        .listRowBackground(notice.isInformational ? atum.color(.cell, scheme: scheme)
                                                  : atum.kitColor(.dangerFill, scheme: scheme))
    }

    /// "Use latest" takes the server's values; "Keep my changes" rebases
    /// the changed fields onto the latest revision and saves.
    @ViewBuilder private func conflictButtons(canEdit: Bool) -> some View {
        Button(copy(CompanyMemberDescriptionConflictChoice.useLatest.copyKey)) {
            session.resolveConflict(.useLatest)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("company.editor.conflict.useLatest")
        Button(copy(CompanyMemberDescriptionConflictChoice.keepMyChanges.copyKey)) { save() }
            .buttonStyle(.borderedProminent)
            .disabled(saving || !canEdit)
            .accessibilityIdentifier("company.editor.conflict.keepMine")
    }

    /// "Updated on another device": the latest values beside the draft, then
    /// "Use latest" or "Keep my changes".
    private func conflictSection(_ latest: CompanyMemberDescription,
                                 directory: CompanyPeopleRolesDirectory?) -> some View {
        Section {
            Label {
                Text(verbatim: copy(.errorConflictUpdated))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            } icon: {
                Image(atum.symbol(.info))
                    .foregroundStyle(atum.kitColor(.warn, scheme: scheme))
            }
            latestRow(label: copy(.titleLabel), value: latest.title, empty: copy(.noTitleSet))
            latestRow(label: copy(.reportsToLabel), value: managerName(latest.reportsTo, directory: directory),
                      empty: copy(.noManagerSet))
            let canEdit = directory?.viewerCanEditDescriptions ?? false
            ViewThatFits(in: .horizontal) {
                HStack(spacing: atum.kit.space(.s3)) { conflictButtons(canEdit: canEdit) }
                VStack(alignment: .leading, spacing: atum.kit.space(.s2)) { conflictButtons(canEdit: canEdit) }
            }
            .frame(minHeight: 44)
        }
        .listRowBackground(atum.kitColor(.warnFill, scheme: scheme))
        .accessibilityIdentifier("company.editor.conflict")
    }

    private func roleSection(_ directory: CompanyPeopleRolesDirectory?) -> some View {
        Section {
            HStack(spacing: atum.kit.space(.s2)) {
                Text(verbatim: directory?.row(memberRef: session.memberRef)?.name ?? inputs.unnamed)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let role = directory?.row(memberRef: session.memberRef)?.role {
                    CompanyRolePill(design: design, role: CompanyPeopleRolesCopy.role(role, design: design),
                                    isAdmin: role != .member)
                }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
        } header: {
            Text(verbatim: copy(.membershipRoleLabel))
        } footer: {
            Text(verbatim: copy(.membershipRoleReadOnlyNote))
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
        .accessibilityIdentifier("company.editor.role")
    }

    private var titleSection: some View {
        let binding = Binding<String>(get: { session.draftTitle }, set: { value in
            session.draftTitle = value
            if session.notice?.field == .title || session.notice == .noChanges { session.notice = nil }
        })
        return Section {
            HStack(spacing: atum.kit.space(.s2)) {
                TextField(copy(.titlePlaceholder), text: binding)
                    .lineLimit(1)
                    .submitLabel(.done)
                    .focused($titleFocused)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityLabel(Text(verbatim: copy(.titleLabel)))
                    .accessibilityIdentifier("company.editor.title")
                if !session.draftTitle.isEmpty {
                    Button { session.clearTitle() } label: {
                        // A 44 pt target around the small glyph (HIG, AX sizes).
                        Image(atum.symbol(.close))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: copy(.clearFieldAction)))
                    .accessibilityIdentifier("company.editor.title.clear")
                }
            }
            .frame(minHeight: 44)
        } header: {
            Text(verbatim: copy(.titleLabel))
        } footer: {
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                inlineNotice(for: .title)
                HStack(alignment: .firstTextBaseline, spacing: atum.kit.space(.s2)) {
                    Text(verbatim: copy(.titleHelper))
                    Spacer(minLength: 0)
                    if session.showsTitleCount {
                        Text(verbatim: "\(session.titleScalarCount)/\(CompanyPeopleRolesContract.titleMaxCodePoints)")
                            .monospacedDigit()
                            .foregroundStyle(session.titleScalarCount > CompanyPeopleRolesContract.titleMaxCodePoints
                                             ? atum.color(.danger, scheme: scheme)
                                             : atum.color(.soft, scheme: scheme))
                            .accessibilityIdentifier("company.editor.title.count")
                    }
                }
            }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private func managerSection(_ directory: CompanyPeopleRolesDirectory?) -> some View {
        let name = managerName(session.draftReportsTo, directory: directory)
        return Section {
            NavigationLink {
                CompanyManagerPickerView(design: design,
                                         candidates: directory?.managerCandidates(for: session.memberRef) ?? [],
                                         selected: session.draftReportsTo,
                                         loadMatrixThumbnail: loadMatrixThumbnail) { choice in
                    session.chooseManager(choice)
                    if session.notice == .noChanges { session.notice = nil }
                }
            } label: {
                HStack(spacing: atum.kit.space(.s2)) {
                    Text(verbatim: copy(session.draftReportsTo == nil ? .reportsToSelectAction : .reportsToChangeAction))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Spacer(minLength: atum.kit.space(.s3))
                    Text(verbatim: name ?? copy(.reportsToNoneOption))
                        .foregroundStyle(atum.color(name == nil ? .muted : .soft, scheme: scheme))
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("company.editor.reportsTo")
            if session.draftReportsTo != nil {
                Button(role: .destructive) { session.chooseManager(nil) } label: {
                    Text(verbatim: copy(.removeManagerAction))
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("company.editor.reportsTo.remove")
            }
        } header: {
            Text(verbatim: copy(.reportsToLabel))
        } footer: {
            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                inlineNotice(for: .reportsTo)
                Text(verbatim: copy(.reportsToHelper))
                Text(verbatim: copy(.descriptiveOnlyHint))
            }
        }
        .listRowBackground(atum.color(.cell, scheme: scheme))
    }

    private func latestRow(label: String, value: String?, empty: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: atum.kit.space(.s2)) {
            Text(verbatim: label)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
            Spacer(minLength: atum.kit.space(.s3))
            Text(verbatim: value ?? empty)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func inlineNotice(for field: CompanyMemberDescriptionField) -> some View {
        if let notice = session.notice, notice.field == field {
            Text(verbatim: copy(notice.copyKey))
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .accessibilityIdentifier("company.editor.fieldNotice." + field.rawValue)
        }
    }

    // MARK: Values

    /// The manager's name: the directory's, else the unnamed word; nil for none.
    private func managerName(_ memberRef: String?, directory: CompanyPeopleRolesDirectory?) -> String? {
        guard let memberRef else { return nil }
        return directory?.row(memberRef: memberRef)?.name ?? inputs.unnamed
    }

    private func save() {
        guard isLive else { return close() }
        guard !saving else { return }
        titleFocused = false
        saving = true
        Task { @MainActor in
            var working = session
            let outcome = await CompanyPeopleRolesEditing.save(&working, store: store,
                                                               isCurrent: { actions.isCurrent(scope) })
            saving = false
            switch outcome {
            case .saved, .retired:
                // Saved, or the account or company changed.
                close()
            case .kept:
                // Refused or cut off in the same scope (a client swap, a
                // `403`, offline): the draft, any conflict comparison, and its
                // notice stay for a retry.
                session = working
            }
        }
    }

    private func copy(_ key: CompanyPeopleRolesCopyKey) -> String {
        CompanyPeopleRolesCopy.text(key, design: design)
    }
}

// MARK: - Manager picker

/// "Choose manager": every other member of the Team Space, searchable, with
/// "No manager" first.
struct CompanyManagerPickerView: View {
    let design: LiveDesign
    let candidates: [CompanyPeopleRolesRow]
    let selected: String?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let choose: (String?) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        let shown = CompanyPeopleRolesProjection.filter(
            candidates, query: query, filter: .all,
            roleWord: { CompanyPeopleRolesCopy.role($0, design: design) },
            locale: Locale(identifier: design.locale))
        List {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
                    option(selected: selected == nil, identifier: "company.picker.none") {
                        choose(nil)
                    } label: {
                        Text(verbatim: copy(.reportsToNoneOption))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                    }
                }
                .listRowBackground(atum.color(.cell, scheme: scheme))
            }
            Section {
                ForEach(shown) { row in
                    option(selected: selected == row.id, identifier: "company.picker.row." + row.id) {
                        choose(row.id)
                    } label: {
                        HStack(spacing: atum.kit.space(.s3)) {
                            MatrixFace(kind: .person, name: row.name, matrixURI: row.avatarURI, size: 32,
                                       loadMatrixThumbnail: loadMatrixThumbnail)
                            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                                Text(verbatim: row.name)
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                                    .lineLimit(1)
                                if let title = row.title {
                                    Text(verbatim: title)
                                        .font(.footnote)
                                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .listRowBackground(atum.color(.cell, scheme: scheme))
        }
        .listStyle(.insetGrouped)
        .overlay {
            if shown.isEmpty, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView {
                    Text(verbatim: copy(.searchEmptyTitle))
                } description: {
                    Text(verbatim: copy(.searchEmptyBody))
                }
            }
        }
        .searchable(text: $query, prompt: Text(verbatim: copy(.reportsToPickerSearchPlaceholder)))
        .phoneScreenName(copy(.reportsToPickerTitle))
        .accessibilityIdentifier("company.picker")
    }

    private func option<Content: View>(selected: Bool, identifier: String, action: @escaping () -> Void,
                                       @ViewBuilder label: () -> Content) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack(spacing: atum.kit.space(.s2)) {
                label()
                Spacer(minLength: 0)
                if selected {
                    Image(atum.symbol(.check))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func copy(_ key: CompanyPeopleRolesCopyKey) -> String {
        CompanyPeopleRolesCopy.text(key, design: design)
    }
}
