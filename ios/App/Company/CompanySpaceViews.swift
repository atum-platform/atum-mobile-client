import AtumChat
import AtumNativeAPI
import SwiftUI

// Wave 2 Team Space structure: the company pages (Chat · Board) as a tab strip,
// the Board's honest state and toolbar, the Company overview sheet, the Activity inbox and Saved.

// MARK: Pages (TS-10, UI-TEAMSPACE-REVAMP)

// Chat · Board (then Marketplace while the company Store answers) is a
// first-class tab strip under the root header row (`TeamSpaceScreen.surfaceTabs`):
// the phone's form of desktop's title-bar page tabs (`company-space-tabs.tsx`,
// an `ak-seg` segmented control with one tab per page). Before
// REQ-MOBILE-TEAMSPACE-REVAMP-01 the pages hid in a sliders glyph that read as
// settings (owner, 7 Dec 2026). The Board's own Board · List and Mine sit on
// the Board page's toolbar, as desktop draws them in the board header
// (`company-board.tsx`).

/// A segmented tab strip on Liquid Glass: one tab per choice, the chosen one on
/// a raised pill (desktop `ak-seg`). Each tab is a 44 pt button with the
/// selected trait and its own identifier; the strip is one container that
/// names the choice. Text grows with Dynamic Type up to AX2, and the Large
/// Content Viewer shows a tab beyond that, as the system tab bar does.
struct TeamSpaceSegmentedTabs<Value: Hashable>: View {
    let design: LiveDesign
    let items: [Value]
    @Binding var selection: Value
    /// The strip's spoken name.
    let label: String
    /// The strip's identifier; each tab's is `identifier(item)`.
    let containerIdentifier: String
    /// Equal-width tabs across the row (the page tabs); else each tab hugs its title (Board · List).
    var fills = true
    let title: (Value) -> String
    let identifier: (Value) -> String

    @Namespace private var pill
    @Environment(\.colorScheme) private var scheme
    /// Slice T: a themed company's chosen tab is `accentText` on `accentSoft`.
    @Environment(\.companyWorkspaceTheme) private var workspaceTheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in
                tab(item)
            }
        }
        .padding(.horizontal, atum.kit.space(.s1))
        .modifier(LiveGlass(design: design, radius: Double(atum.kit.radius(.full))))
        .motion(.quick, value: selection)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: title(selection)))
        .accessibilityIdentifier(containerIdentifier)
    }

    private func tab(_ item: Value) -> some View {
        let selected = item == selection
        let theme = workspaceTheme?.palette(scheme)
        return Button { selection = item } label: {
            Text(verbatim: title(item))
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? theme?.accentText.color ?? atum.color(.ink, scheme: scheme)
                                 : atum.color(.soft, scheme: scheme))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, atum.kit.space(.s4))
                .frame(maxWidth: fills ? .infinity : nil, minHeight: 36)
                .background {
                    if selected {
                        Capsule()
                            .fill(theme?.accentSoft.color ?? atum.color(.cell, scheme: scheme))
                            .overlay(Capsule().strokeBorder(atum.color(.frame, scheme: scheme), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "selection", in: pill)
                    }
                }
                // 36 pt pill, 44 pt target.
                .padding(.vertical, atum.kit.space(.s1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier(item))
    }
}

/// The Board page: Board · List, Mine and New card over the open company's
/// live Board (`atum.company-board/1.1`, `CompanyBoardViews.swift`). Without a
/// Board store (scripted hosts) or while the Board cannot be read (403, 404,
/// outage on first read), it keeps the desktop board's own unavailable state
/// rather than an empty board that would look real (`company-board.tsx`, W4-E7).
struct CompanyBoardPage: View {
    let design: LiveDesign
    let companyID: String
    /// The card a board link names (desktop `selectedCardId`).
    @Binding var selectedCardID: String?
    /// Board · List and the owner filter, kept per company by the screen.
    @Binding var preference: CompanyBoardPreference
    /// The viewer's own member (desktop `viewerMemberRef`); Mine needs one.
    let viewerMemberRef: String?
    /// The live Board; nil keeps the unavailable state.
    var board: CompanyBoardActions? = nil
    /// The company's members, for owner names and faces.
    var members: [CompanyMemberRow] = []
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil

    var body: some View {
        Group {
            if let board {
                CompanyBoardLiveView(design: design, store: board.store, generation: board.generation,
                                     companyID: companyID,
                                     selectedCardID: $selectedCardID, preference: $preference,
                                     viewerMemberRef: viewerMemberRef, members: members,
                                     loadMatrixThumbnail: loadMatrixThumbnail)
                    .id(board.generation)
            } else {
                VStack(spacing: 0) {
                    CompanyBoardToolbar(design: design, preference: $preference,
                                        viewerMemberRef: viewerMemberRef, onCreate: nil)
                    CompanyBoardUnavailableState(design: design)
                }
            }
        }
        // Contain children so TeamSpaceScreen's `.accessibilityIdentifier("teamSpace.screen")`
        // names this page container rather than overwriting `company.board.toolbar` and
        // `company.board.unavailable` on its direct children.
        .accessibilityElement(children: .contain)
    }
}

// MARK: Company overview (TS-8)

/// The company at a glance (desktop `CompanyOverviewFrame`, company-workspace.tsx:3165–3403):
/// its logo and name, the viewer's role, the members, and the Chief of Staff's
/// state. The parts the platform gates (search, logo and policy settings,
/// projects, funding) are not drawn until the phone speaks their wire.
struct CompanyOverviewSheet: View {
    let design: LiveDesign
    let workspace: CompanyWorkspacePresentation
    let logoURI: String?
    let viewerRole: String?
    let menu: CompanyMenuAllowed
    /// The section requested when opening the sheet. An unavailable section falls back to the first one.
    let initialSection: CompanySettingsSection
    /// The Marketplace page is there; until then AI says hiring is being prepared.
    var marketplaceAvailable = false
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let leave: () -> Void
    /// Team Space People & roles (REQ-CONTACT-MANAGEMENT-01 Slice 3B). Nil, or
    /// the service off or not yet answered, keeps the existing People list.
    var peopleRoles: CompanyPeopleRolesActions? = nil
    /// The company bot profile (REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 M2b). Nil keeps
    /// the legacy Chief of Staff card.
    var botProfile: CompanyBotProfileActions? = nil
    /// The workspace accent (Slice T `T-M2`). Nil keeps the Workspace tab undrawn.
    var workspaceTheme: CompanyWorkspaceThemeActions? = nil
    /// The company logo and channel creation policy (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01),
    /// and the owner's admin toggle and ownership transfer in People
    /// (REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01). Nil keeps all of them undrawn.
    var workspaceAdmin: CompanyWorkspaceAdminActions? = nil

    @State private var chosenSection: CompanySettingsSection?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    private var activeMembers: Int {
        workspace.members.filter { CompanyMemberRosterPolicy.isActive($0.memberState) }.count
    }

    /// People, Workspace, AI and Billing, one at a time (desktop #114). The phone draws
    /// People (once the member snapshot is read), Workspace (active owners and admins, once
    /// the company's theme or administration read answered: its logo, accent and channel
    /// policy) and AI; Billing is not drawn yet.
    private var sections: [CompanySettingsSection] {
        CompanySettingsSections.available(people: menu.members,
                                          workspace: menu.settings && (workspaceTheme != nil || workspaceAdmin != nil),
                                          billing: false)
    }

    /// The chosen section while the viewer still has it, else the first one there.
    private var section: CompanySettingsSection {
        CompanySettingsSections.current(chosenSection ?? initialSection, in: sections)
    }

    private var sectionSelection: Binding<CompanySettingsSection> {
        Binding(get: { section }, set: { chosenSection = $0 })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        CompanyLogo(name: workspace.title, logoURI: logoURI, size: 56,
                                    loadMatrixThumbnail: loadMatrixThumbnail)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: workspace.title)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                if let viewerRole {
                                    CompanyRolePill(design: design, role: viewerRole,
                                                    isAdmin: workspace.members.first(where: \.isSelf)?.isAdmin ?? false)
                                }
                                if !workspace.members.isEmpty {
                                    CompanyPeopleRosterGate(workspace: workspace, actions: peopleRoles) {
                                        Text(verbatim: copy.memberCount(activeMembers))
                                            .font(.footnote)
                                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("company.overview.header")
                }

                if CompanySettingsSections.showsPicker(sections) {
                    Section {
                        Picker(selection: sectionSelection) {
                            ForEach(sections, id: \.self) { item in
                                Text(verbatim: team.settingsSection(item)).tag(item)
                                    .accessibilityIdentifier("company.settings.section." + item.rawValue)
                            }
                        } label: {
                            Text(verbatim: team.settingsSections)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .accessibilityIdentifier("company.settings.sections")
                    }
                }

                if section == .people, menu.members {
                    Section {
                        NavigationLink {
                            CompanyPeopleDestination(design: design, workspace: workspace, actions: peopleRoles,
                                                     loadMatrixThumbnail: loadMatrixThumbnail,
                                                     workspaceAdmin: workspaceAdmin)
                        } label: {
                            HStack(spacing: 12) {
                                Image(atum.symbol(.users)).accessibilityHidden(true)
                                CompanyPeopleEntryTitle(design: design, workspace: workspace, actions: peopleRoles)
                                Spacer()
                                CompanyPeopleRosterGate(workspace: workspace, actions: peopleRoles) {
                                    MemberFacesStack(members: Array(workspace.members.prefix(3)),
                                                     loadMatrixThumbnail: loadMatrixThumbnail)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                        .accessibilityIdentifier("company.overview.members")
                    }
                }

                // Owners and admins: the company logo (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01).
                if section == .workspace, let workspaceAdmin {
                    CompanyWorkspaceLogoSettingsSection(design: design, companyID: workspace.id,
                                                        companyName: workspace.title, logoURI: logoURI,
                                                        actions: workspaceAdmin, store: workspaceAdmin.store,
                                                        loadMatrixThumbnail: loadMatrixThumbnail)
                        .id("workspace.logo.\(workspaceAdmin.generation)." + workspace.id)
                }

                // Owners and admins: the logo-derived workspace accent (Slice T `T-M2`).
                if section == .workspace, let workspaceTheme {
                    CompanyWorkspaceThemeSettingsSection(design: design, companyID: workspace.id, logoURI: logoURI,
                                                         actions: workspaceTheme, store: workspaceTheme.store,
                                                         loadMatrixThumbnail: loadMatrixThumbnail)
                        .id("workspace.theme.\(workspaceTheme.generation)." + workspace.id)
                }

                // Owners and admins, once `/administration` answered: who can create channels.
                if section == .workspace, let workspaceAdmin {
                    CompanyWorkspacePolicySettingsSection(design: design, companyID: workspace.id,
                                                          actions: workspaceAdmin, store: workspaceAdmin.store)
                        .id("workspace.policy.\(workspaceAdmin.generation)." + workspace.id)
                }

                // The company bot (M2b): its owner-set name, handle and portrait for
                // everyone, the editor for the owner only; the legacy Chief of Staff
                // card while the profile is off, denied or unread.
                if section == .ai {
                    CompanyBotProfileSection(design: design, companyID: workspace.id,
                                             chief: workspace.directMessages.chief, actions: botProfile,
                                             loadMatrixThumbnail: loadMatrixThumbnail)
                }

                // Desktop: one line under the AI status while the Marketplace is hidden.
                if section == .ai, !marketplaceAvailable {
                    Section {
                        Text(verbatim: team.hiringPreparing)
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("company.settings.hiringPreparing")
                    }
                }

                // Desktop puts Leave company on the viewer's own row under People; without
                // People (no member snapshot yet) it stays reachable here.
                if menu.leave, section == .people || !sections.contains(.people) {
                    Section {
                        Button(role: .destructive) {
                            dismiss()
                            leave()
                        } label: {
                            Label { Text(verbatim: copy.leaveAction) } icon: { Image(atum.symbol(.logOut)) }
                                .foregroundStyle(atum.color(.danger, scheme: scheme))
                                .frame(minHeight: 44)
                        }
                        .disabled(workspace.leavePending)
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                        .accessibilityIdentifier("company.overview.leave")
                    }
                }
            }
            // P6: a sheet keeps the system sheet background, not a custom fill.
            .phoneScreenName(team.companyOverview)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.overview.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.overview")
        // People & roles answers before People is opened, so the row and the
        // list are right on first tap; off or unanswered keeps the old list.
        .task(id: workspace.id) {
            guard menu.members, let peopleRoles, let scope = peopleRoles.prepare(workspace.id),
                  peopleRoles.isCurrent(scope) else { return }
            await peopleRoles.store.refresh()
        }
        // The bot profile answers before AI is opened (a failed read is asked again here).
        .task(id: "bot." + workspace.id) {
            await botProfile?.refresh(companyID: workspace.id)
        }
        // Owners and admins: the administration read (channel policy) answers before
        // Workspace is opened, and again on every open so the generation is fresh.
        .task(id: "admin." + workspace.id) {
            guard menu.settings, let workspaceAdmin, workspaceAdmin.isCurrent(companyID: workspace.id),
                  let company = try? NativeID(workspace.id) else { return }
            await workspaceAdmin.store.refresh(companyID: company)?.value
        }
    }
}

/// Up to three round member faces, overlapping (desktop `atum-member-stack`).
struct MemberFacesStack: View {
    let members: [CompanyMemberRow]
    var size: CGFloat = 22
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(members) { member in
                MatrixFace(kind: .person, name: member.name, matrixURI: member.avatarURI, size: size,
                           loadMatrixThumbnail: loadMatrixThumbnail)
                    .overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 1.5))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Sidebar utility row (TS-6)

/// Threads, Saved or Drafts: an icon, the name, and its mark (desktop `TeamSpaceSidebarRow`).
struct TeamSpaceUtilityRow: View {
    let design: LiveDesign
    let glyph: AtumGlyph
    let title: String
    var badge: Badge = .none
    let identifier: String
    /// The mark's own identifier (Activity keeps `company.activity.badge`).
    var badgeIdentifier: String?
    /// The mark in words, for VoiceOver (Activity's mention count).
    var spokenValue: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    /// The glyph column grows with the glyph's text style.
    @ScaledMetric(relativeTo: .body) private var glyphColumn: CGFloat = 28
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(atum.symbol(glyph))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: glyphColumn)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(.body.weight(TeamSpaceBadges.isBold(badge) ? .semibold : .regular))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer(minLength: 8)
                if let badgeIdentifier, badge != .none {
                    HomeBadgeView(design: design, badge: badge, pinned: false)
                        .accessibilityIdentifier(badgeIdentifier)
                } else {
                    HomeBadgeView(design: design, badge: badge, pinned: false)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(verbatim: spokenValue ?? ""))
        .accessibilityIdentifier(identifier)
    }
}

// MARK: Activity (TS-7)

/// The company's Activity inbox (desktop `team-space/activity.tsx`): All or
/// Mentions, 25 at a time, each row opening its room.
struct TeamSpaceActivitySheet: View {
    let design: LiveDesign
    let rows: [CompanyActivityRow]?
    let isLoading: Bool
    let reload: () async -> Void
    let open: (CompanyActivityRow) -> Void

    @State private var filter = CompanyActivityFilter.all
    @State private var visible = CompanyActivityFeed.pageSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    private var filtered: [CompanyActivityRow] {
        (rows ?? []).filter { filter == .all || $0.item.kind == .mention }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker(selection: $filter) {
                    Text(verbatim: copy.activityAll).tag(CompanyActivityFilter.all)
                    Text(verbatim: copy.activityMentions).tag(CompanyActivityFilter.mentions)
                } label: {
                    Text(verbatim: copy.activityFilterLabel)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("company.activity.filter")

                if rows == nil && !isLoading {
                    Text(verbatim: copy.activityFailed)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("company.activity.failed")
                } else if rows == nil {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else if filtered.isEmpty {
                    emptyState.listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    ForEach(filtered.prefix(visible)) { row in
                        activityRow(row)
                    }
                    if filtered.count > visible {
                        Button(copy.activityLoadMore) { visible += CompanyActivityFeed.pageSize }
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("company.activity.more")
                    }
                }
            }
            .listStyle(.plain)
            // P6: a sheet keeps the system sheet background, not a custom fill.
            .refreshable { await reload() }
            .onChange(of: filter) { _, _ in visible = CompanyActivityFeed.pageSize }
            .phoneScreenName(copy.activityTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.activity.close")
                }
            }
        }
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.activity")
    }

    private var emptyState: some View {
        let mentions = filter == .mentions
        return VStack(spacing: 6) {
            Text(verbatim: mentions ? copy.activityEmptyMentionsTitle : copy.activityEmptyAllTitle)
                .font(.headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Text(verbatim: mentions ? copy.activityEmptyMentionsBody : copy.activityEmptyAllBody)
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .accessibilityIdentifier("company.activity.empty")
    }

    private func activityRow(_ row: CompanyActivityRow) -> some View {
        Button {
            open(row)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: row.item.kind == .mention ? copy.activityMention : copy.activityThreadReply)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                    Text(verbatim: "· " + row.roomName)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(Date(timeIntervalSince1970: TimeInterval(row.item.sentAt) / 1000),
                         format: .dateTime.month(.abbreviated).day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                    if row.item.unread {
                        Circle().fill(atum.color(.actionStrong, scheme: scheme)).frame(width: 8, height: 8)
                            .accessibilityLabel(Text(verbatim: copy.activityUnread))
                    }
                }
                Text(verbatim: row.senderName ?? copy.activitySomeone)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Text(verbatim: row.item.body)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(3)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .accessibilityHint(Text(verbatim: copy.activityOpen(room: row.roomName)))
        .accessibilityIdentifier("company.activity.row." + row.item.eventID)
    }
}

// MARK: Saved (TS-6)

/// The account's Saved messages (desktop `team-space/saved-messages.tsx`):
/// newest first; one that is gone or out of reach says so.
struct TeamSpaceSavedSheet: View {
    let design: LiveDesign
    let pointers: [CompanySavedMessagePointer]
    let load: ([CompanySavedMessagePointer]) async -> [CompanySavedRow]
    let open: (CompanySavedRow) -> Void

    @State private var rows: [CompanySavedRow]?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    var body: some View {
        NavigationStack {
            List {
                if let rows {
                    if rows.isEmpty {
                        VStack(spacing: 6) {
                            Text(verbatim: copy.savedEmptyTitle).font(.headline)
                            Text(verbatim: copy.savedEmptyBody)
                                .font(.subheadline)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                        .listRowBackground(Color.clear)
                    }
                    ForEach(rows) { row in savedRow(row) }
                } else {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            // P6: a sheet keeps the system sheet background, not a custom fill.
            .phoneScreenName(copy.savedTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.saved.close")
                }
            }
            .task(id: pointers) { rows = await load(pointers) }
        }
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.saved")
    }

    @ViewBuilder private func savedRow(_ row: CompanySavedRow) -> some View {
        if let summary = row.summary, let room = row.roomName {
            Button { open(row) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: row.isOwn ? copy.savedYou : (summary.senderName ?? copy.activitySomeone))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                        Text(verbatim: "· " + [room, row.companyName].compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .lineLimit(1)
                    }
                    Text(verbatim: summary.body)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(4)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("company.saved.row." + row.pointer.eventID)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: copy.savedUnavailable).font(.subheadline.weight(.semibold))
                Text(verbatim: copy.savedUnavailableBody)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("company.saved.unavailable." + row.pointer.eventID)
        }
    }
}

// MARK: S4 owner-DM onboarding destination

/// Truthful CoS DM preparing/retry destination shown immediately after creating a company
/// when S4 onboarding is eligible. Send is strictly gated until verified readiness, and Retry
/// calls ONLY `retryCompanyOnboarding(companyID:requestID:)` (never `createCompany`).
struct CompanyOwnerDmOnboardingCard: View {
    let design: LiveDesign
    let companyID: String
    let destination: CompanyOwnerDmOnboardingDestination
    let bot: CompanyBotIdentity
    let platformName: String?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let retry: () async -> Void
    let dismiss: () -> Void

    @State private var retrying = false
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var dmCopy: DirectMessagesCopy { DirectMessagesCopy(design: design) }
    private var onboardingCopy: CompanyOwnerDmCopy { CompanyOwnerDmCopy(design: design) }

    private var botName: String {
        dmCopy.companyBotName(bot: bot, platformName: platformName,
                              onboardingDisplayName: destination.botDisplayName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: atum.kit.space(.s3)) {
            HStack(spacing: atum.kit.space(.s3)) {
                CompanyBotFace(identity: bot, name: botName, size: 36, companyID: companyID,
                               loadMatrixThumbnail: loadMatrixThumbnail)
                VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                    Text(verbatim: destination.isRetryRequired
                         ? onboardingCopy.retryTitle(bot: botName)
                         : onboardingCopy.preparingTitle(bot: botName))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    Text(verbatim: destination.isRetryRequired
                         ? onboardingCopy.retryBody
                         : onboardingCopy.preparingBody)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if destination.isPreparing || retrying {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if destination.setupHints?.funded == false {
                Text(verbatim: onboardingCopy.unfundedHint)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("company.onboarding.unfundedHint")
            }

            if !destination.canSend && destination.isPreparing {
                HStack(spacing: atum.kit.space(.s2)) {
                    Image(atum.symbol(.lock))
                        .font(.caption)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                    Text(verbatim: onboardingCopy.preparingSendGated)
                        .font(.caption)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                .accessibilityIdentifier("company.onboarding.sendGated")
            }

            if destination.isRetryRequired {
                HStack(spacing: atum.kit.space(.s2)) {
                    Button {
                        guard !retrying else { return }
                        retrying = true
                        Task { @MainActor in
                            await retry()
                            retrying = false
                        }
                    } label: {
                        Text(verbatim: onboardingCopy.retryAction)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(atum.color(.onInk, scheme: scheme))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(atum.color(.actionStrong, scheme: scheme))
                    .disabled(retrying)
                    .accessibilityIdentifier("company.onboarding.retry")

                    Button(action: dismiss) {
                        Text(verbatim: onboardingCopy.close)
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .disabled(retrying)
                    .accessibilityIdentifier("company.onboarding.dismiss")
                }
            }
        }
        .padding(atum.kit.space(.s4))
        .background(
            atum.color(.cell, scheme: scheme),
            in: RoundedRectangle(cornerRadius: atum.kit.phoneRadius(.lg), style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.onboarding.cos")
    }
}
