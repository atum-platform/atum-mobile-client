import AtumChat
import AtumNativeAPI
import SwiftUI

// The phone's Team Space surfaces (B19 S4, daily-use slice U1/U4). The
// Workplace root is the last-used company's channel list, Slack-style: a
// company header that always opens the switcher sheet (every company with its
// mark and a check on the current one, invitations, "Create company"),
// invitations on top, then "Channels" with unread and mention marks and a mute
// action, then "Direct messages" (You, the Chief of Staff, the company's DMs).
// A channel pushes the existing chat and Back returns to the list. With no
// company and no invitation the root is a "Create your company" empty state.
// Every company mark is a circle (owner ruling 2).
//
// Wave 2 (TS-6..TS-10, docs/ports/team-space-structure.md): Chat · Board pages
// under the header, a "Search {company}" field over channels and DMs, the
// Saved row once something is saved, the Activity icon beside the "…" company
// menu (Company overview, Add company, Leave company; entries the phone cannot
// open yet are not drawn), and the Invite teammates footer once an invite
// sheet exists.
//
// Wave 3 (TS-11, TS-13, docs/ports/w3-team-space.md): Invite teammates and
// Invite people open "Add people to {company}" (with the share link where the
// server has links on), "Join with invite link" sits in the empty state and the
// create form, and the channel list has Favorites, Channels with "+" (Create a
// channel, for admins) and a collapsed Archived.
//
// Wave 4 W4-E7 (desktop revamp #114, docs/ports/w4-e7-team-space.md): the header
// box offers "Search “…”" (company message search in a sheet) and says "No
// matches"; a failed channel open says so under its row with Try again; the Board
// page has Board · List and Mine; the overview shows People and AI one at a time.
//
// UI-TEAMSPACE-REVAMP (REQ-MOBILE-TEAMSPACE-REVAMP-01, owner 7 Dec 2026: "see
// how desktop does it, and also how Mattermost mobile itself does it"): the
// root row is the switcher (logo and chevron), "Search {company}" and "…";
// the bell and the sliders view menu are gone. Chat · Board (· Marketplace)
// is a segmented tab strip under the row (desktop `company-space-tabs.tsx`);
// the Chat page opens with Activity, Threads and Saved rows (Mattermost
// Mobile's rows above the channel list); Board · List and Mine are the Board
// page's toolbar (desktop `company-board.tsx` header).

/// One ask of company message search from the header box (desktop `searchPane` with its serial).
struct TeamSpaceMessageSearchRequest: Identifiable, Equatable {
    let id = UUID()
    let companyID: String
    let query: String
}

struct TeamSpacePresentation: Equatable {
    var isLoading: Bool
    var isUnavailable: Bool
    var invitations: [CompanyHomeRow] = []
    /// The active company; nil with no company (only invitations, or none).
    var workspace: CompanyWorkspacePresentation?
    /// Every company with its mark and the active one flagged, even when there
    /// is only one: the switcher sheet is also where a person creates another.
    var switcher: [CompanySwitcherEntry] = []
    /// The platform says this person may create a company (advisory; a refused
    /// create is still handled).
    var canCreate = false
    /// The app-icon count (Home rows plus company channels), kept current while
    /// Workplace is the screen, because Home is not mounted then.
    var appIconCount = 0
    /// Company ID → its logo's MXC URI (`CompanyWorkspaceModel.logoURIs`).
    var logos: [String: String] = [:]
    /// The company menu's entries for the open company (desktop `menuAllowed`).
    var menu = CompanyMenuAllowed()
    /// The viewer's role in the open company, for the overview.
    var viewerRole: String?
    /// P-4b: the open company's Store (`atum.company-store/1`) answered with a
    /// team agent or a card to show (`CompanyMarketplaceStore.isAvailable(for:)`),
    /// so the Marketplace page is there (never a dead tab).
    var marketplaceAvailable = false
    /// Team Space › Work (`atum.company-work/1`, Mobile M1c): strictly
    /// default-OFF / hidden while capability is absent or `store.entryState == .hidden`.
    var workAvailable = false
    /// What the invite sheet may do in the open company (TS-11).
    var inviteAbilities = CompanyInviteAbilities.none
    /// The viewer may create a channel in the open company (TS-13).
    var canCreateChannel = false
    /// Favorites / Channels / Archived sections: only in the desktop's C2
    /// channels mode (`CompanyTeamSpaceProfile.channels`); a flat list before it.
    var sectionsChannels = false
    /// A board link tapped in a chat, until this screen shows that board.
    var boardLinkRequest: CompanyBoardLinkRequest?
    /// The room pushed over the list (the router's Team Space room), so a held channel
    /// failure clears when another room comes on screen (W4-E7).
    var activeRoomID: String?
    /// Settings › Team Space asked for the company sheet on a tab of one
    /// company (`Router.openTeamSpaceSettings`), armed once Settings has
    /// dismissed; shown once that company is open.
    var settingsRequest: Router.TeamSpaceSettingsIntent?
}

struct TeamSpaceActions {
    let refresh: () async -> Void
    let selectCompany: (String) -> Void
    let openRoom: (String) -> Void
    let acceptInvitation: (String) async -> Bool
    let declineInvitation: (String) -> Void
    let leave: (String) async -> Void
    let setMuted: (String, Bool) -> Void
    /// Creates a company; nil when it was created and shown, else why not.
    let createCompany: (String) async -> CompanyCreateFailure?
    /// The person edited the name after a failed try, so the next try is a new
    /// request instead of a replay of the old one.
    var createNameEdited: (() -> Void)?
    var setAppIconBadge: ((Int) async -> Void)?
    /// Direct messages; nil keeps the section off whatever the presentation says.
    var conversations: ConversationListActions?
    /// Authenticated Matrix media, for company logos and people's photos.
    var loadMatrixThumbnail: ((String, Int) async -> Data?)?
    /// "You" and the Chief of Staff rows of Direct messages.
    var directMessages = DirectMessagesActions()
    /// The open company's Activity inbox (TS-7); nil when it could not be read.
    var loadActivity: ((String) async -> [CompanyActivityRow]?)?
    /// The account's Saved pointers (TS-6); nil when unreadable.
    var loadSavedPointers: (() async -> [CompanySavedMessagePointer]?)?
    var loadSavedRows: (([CompanySavedMessagePointer]) async -> [CompanySavedRow])?
    /// The invite sheet, invite links, join with a link and channel create (TS-11, TS-13).
    /// Nil keeps all of them undrawn.
    var invites: CompanyInviteActions?
    /// The board link was applied (its company's Board page shows, with its card).
    var clearBoardLink: ((CompanyBoardLinkRequest) -> Void)?
    /// The Threads row and its company list (TS-6b); nil keeps the row undrawn.
    var threads: CompanyThreadsActions?
    /// Header search's company message search (W4-E7); nil keeps the row and the
    /// keyboard's Search to filtering only.
    var messageSearch: TeamSpaceMessageSearchActions?
    /// A channel tap with its answer: true opened, false failed, nil replaced by
    /// another open. Nil falls back to `openRoom`, with no failure line (W4-E7).
    var openChannel: ((_ roomID: String, _ companyID: String) async -> RoomOpenResult)?
    /// The Settings request with this serial was shown or dropped; the router clears it.
    var settingsRequestShown: ((UInt64) -> Void)?
    /// Team Space wave 1 (channel admission on): Browse channels and the create
    /// with public/private, purpose, header and people. Nil keeps the TS-13 create.
    var channelAdmission: TeamSpaceChannelListHooks?
    /// RD-1b: the header's Preferences, Settings › Team Space; nil draws none.
    var openPreferences: (() -> Void)?
    /// Team Space People & roles in the company overview (REQ-CONTACT-MANAGEMENT-01
    /// Slice 3B). Nil keeps the existing People list.
    var peopleRoles: CompanyPeopleRolesActions?
    /// The company bot profile in the overview's AI section (M2b). Nil keeps the
    /// legacy Chief of Staff card.
    var botProfile: CompanyBotProfileActions?
    /// The workspace accent in the overview's Workspace tab (Slice T `T-M2`, owners
    /// and admins). Nil keeps the tab undrawn.
    var workspaceTheme: CompanyWorkspaceThemeActions?
    /// The company logo and channel creation policy in the overview's Workspace tab
    /// (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01, owners and admins). Nil keeps both undrawn.
    var workspaceAdmin: CompanyWorkspaceAdminActions?
    /// Team Space › Work (`atum.company-work/1`, Mobile M1c): nil or
    /// `presentation.workAvailable == false` keeps the Work page completely hidden.
    var companyWork: CompanyWorkActions?
    /// Team Space › Marketplace (`atum.company-store/1`, P-4b, browse only): nil or
    /// `presentation.marketplaceAvailable == false` keeps the page completely hidden.
    var companyMarketplace: CompanyMarketplaceActions?
    /// Team Space › Board (`atum.company-board/1.1`): nil keeps the Board page on
    /// its honest unavailable state (`company.board.unavailable`).
    var companyBoard: CompanyBoardActions?
    /// S4: retry post-create CoS DM onboarding ONLY (never re-calls `createCompany`).
    var retryOwnerDmOnboarding: ((String) async -> Void)?
    /// S4: dismiss the post-create CoS DM onboarding card and cancel any active poll.
    var dismissOwnerDmOnboarding: (() -> Void)?
}

extension EnvironmentValues {
    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the one company page a Team Space
    /// root draws, set by `RootTabs` on each company tab of a company space
    /// (RD-5), where the pages are the bar's own tabs. Nil is the legacy
    /// Team Space tab, which keeps every page under its strip.
    @Entry var teamSpacePinnedPage: CompanySpaceTab? = nil
}

/// Bridge handed from `TeamSpaceTabHost` into `TeamSpaceScreen` for Team Space › Work.
struct CompanyWorkActions {
    let store: CompanyWorkStore
    let roster: (String) -> CompanyWorkRosterLookup
}

/// Workplace is a separate mode from Personal Home. It reuses the existing
/// owner-bound company reads/actions; it creates no second company authority
/// and never projects company rooms into Home.
struct TeamSpaceScreen: View {
    let design: LiveDesign
    let presentation: TeamSpacePresentation
    let actions: TeamSpaceActions

    private struct OverviewPresentation: Identifiable {
        let initialSection: CompanySettingsSection
        var id: CompanySettingsSection { initialSection }
    }

    @State private var joiningID: String?
    @State private var actionFailure = 0
    @State private var confirmsLeave = false
    @State private var showsSwitcher = false
    @State private var showsCreate = false
    @State private var overview: OverviewPresentation?
    @State private var showsActivity = false
    @State private var showsSaved = false
    @State private var showsThreads = false
    /// The open company's threads (TS-6b): rows read for another company are never shown.
    @State private var threadsRead: (companyID: String, rows: [CompanyThreadListRow]?)?
    @State private var threadsLoading = false
    @State private var threadsGeneration: UInt64 = 0
    @State private var showsInvite = false
    @State private var showsJoin = false
    @State private var showsCreateChannel = false
    @State private var showsBrowseChannels = false
    @State private var showsAdmissionCreate = false
    @State private var archivedExpanded = false
    /// The page per company (desktop keeps it in the company's space preferences).
    @State private var pages = [String: CompanySpaceTab]()
    /// The open card per company (desktop `selectedCardId` in the company's space preferences).
    @State private var boardCards = [String: String]()
    @State private var query = ""
    /// A channel being opened and a failed open, held with its company (W4-E7).
    @State private var channelOpen = CompanyChannelOpenState()
    /// Company message search asked from the header box; a new ask is a new sheet.
    @State private var messageSearch: TeamSpaceMessageSearchRequest?
    /// Board · List and Mine per company, for the session (desktop keeps them in the
    /// company's space preferences, as the phone keeps the page).
    @State private var boardPreferences = [String: CompanyBoardPreference]()
    /// Activity for one company: rows read for another company are never shown.
    @State private var activityRead: (companyID: String, rows: [CompanyActivityRow]?)?
    @State private var activityLoading = false
    /// Bumped by every Activity read; only the latest read may land.
    @State private var activityGeneration: UInt64 = 0

    private var activity: [CompanyActivityRow]? {
        guard let activityRead, activityRead.companyID == presentation.workspace?.id else { return nil }
        return activityRead.rows
    }
    @State private var savedPointers: [CompanySavedMessagePointer] = []
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    /// Slice T: the open company's theme; nil paints the neutral ground.
    @Environment(\.companyWorkspaceTheme) private var workspaceTheme
    /// RD-5: in a company space the header leads with the company's tile,
    /// which opens the space switcher (Personal is one tap away).
    @Environment(\.spaceSwitch) private var spaceSwitch
    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the page this root draws when the
    /// company's pages are the bar's tabs; nil keeps the strip under the row.
    @Environment(\.teamSpacePinnedPage) private var pinnedPage
    /// The channel row's "#" column grows with its text style.
    @ScaledMetric(relativeTo: .title3) private var hashColumn: CGFloat = 28

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var locale: Locale { Locale(identifier: design.locale) }
    private var needle: String? { TeamSpaceSearch.needle(query, locale: locale) }

    /// P-4b: the Marketplace page needs both the store's answer and its actions.
    private var marketplaceShown: Bool {
        presentation.marketplaceAvailable && actions.companyMarketplace != nil
    }

    private var pageTabs: [CompanySpaceTab] {
        CompanySpaceTabs.ids(
            marketplaceAvailable: marketplaceShown,
            workAvailable: presentation.workAvailable && actions.companyWork != nil
        )
    }

    /// This root reads the company's structure (Activity, Threads, Saved,
    /// the directory refresh and the app-icon count) and answers Settings'
    /// hand-off: the legacy root, or the Chats tab of a company space. The
    /// Board, Work and Marketplace tabs read only their own page.
    private var ownsCompanyStructure: Bool {
        pinnedPage == nil || pinnedPage == .chat
    }

    /// A board link opens on the legacy root or on the Board tab only.
    private var handlesBoardLinks: Bool {
        pinnedPage == nil || pinnedPage == .board
    }

    private var page: Binding<CompanySpaceTab> {
        Binding(
            get: {
                if let pinnedPage { return pinnedPage }
                return CompanySpaceTabs.effective(
                    presentation.workspace.flatMap { pages[$0.id] },
                    marketplaceAvailable: marketplaceShown,
                    workAvailable: presentation.workAvailable && actions.companyWork != nil
                )
            },
            set: { tab in
                guard pinnedPage == nil, let id = presentation.workspace?.id else { return }
                pages[id] = tab
            })
    }

    private var boardPreference: Binding<CompanyBoardPreference> {
        Binding(
            get: { presentation.workspace.flatMap { boardPreferences[$0.id] } ?? CompanyBoardPreference() },
            set: { preference in
                guard let id = presentation.workspace?.id else { return }
                boardPreferences[id] = preference
            })
    }

    /// The viewer's own member in the open company (desktop `viewerMemberRef`).
    private var viewerMemberRef: String? {
        presentation.workspace?.members.first(where: \.isSelf)?.id
    }

    private var boardCard: Binding<String?> {
        Binding(
            get: { presentation.workspace.flatMap { boardCards[$0.id] } },
            set: { card in
                guard let id = presentation.workspace?.id else { return }
                boardCards[id] = card
            })
    }

    /// Desktop's board-link effect (company-workspace.tsx:1631): once the company is
    /// listed, select it, show its Board page with the link's card (or none), then clear.
    private func applyBoardLink() {
        guard handlesBoardLinks, let request = presentation.boardLinkRequest else { return }
        let companyID = request.target.companyID
        guard presentation.switcher.contains(where: { $0.id == companyID }) else { return }
        guard presentation.workspace?.id == companyID else {
            actions.selectCompany(companyID)
            return
        }
        pages[companyID] = .board
        boardCards[companyID] = request.target.cardID
        actions.clearBoardLink?(request)
    }

    /// Opens the company sheet on the tab Settings asked for (desktop
    /// `requestTeamSpaceSettings`), then clears the request. The router arms
    /// it only after the Settings sheet has dismissed, so it presents at once.
    /// It waits while no company is open yet; it is dropped when another
    /// company is open, or when this member can no longer open that tab.
    private func applySettingsRequest() {
        guard ownsCompanyStructure, let request = presentation.settingsRequest,
              let workspace = presentation.workspace else { return }
        defer { actions.settingsRequestShown?(request.serial) }
        let menu = presentation.menu
        let tabs = CompanySettingsSections.available(
            people: menu.members,
            workspace: menu.settings && (actions.workspaceTheme != nil || actions.workspaceAdmin != nil),
            billing: false)
        guard workspace.id == request.companyID, menu.overview || menu.settings,
              tabs.contains(request.tab), overview == nil else { return }
        overview = OverviewPresentation(initialSection: request.tab)
    }

    private var threadRows: [CompanyThreadListRow]? {
        guard let threadsRead, threadsRead.companyID == presentation.workspace?.id else { return nil }
        return threadsRead.rows
    }

    /// Activity, then Threads and Saved once there is something to open (Mattermost
    /// Mobile's rows above the channel list). Drafts have no phone projection yet (their
    /// desktop record is the per-target `com.atum.draft.v2.*` account data), so that row
    /// stays hidden, as the desktop hides a row with nothing to open.
    private var quickAccess: [TeamSpaceQuickAccessEntry] {
        TeamSpaceQuickAccess.entries(companyOpen: presentation.workspace != nil,
                                     threads: threadRows?.count ?? 0,
                                     threadsAvailable: actions.threads != nil,
                                     saved: savedPointers.count)
    }

    /// Desktop `threadsBadge`: unread thread mentions as a count, else a dot.
    private var threadsBadge: Badge {
        CompanyThreads.badge((threadRows ?? []).map(\.thread))
    }

    private var activityBadge: Badge {
        CompanyActivityFeed.badge((activity ?? []).map(\.item))
    }

    var body: some View {
        Group {
            if presentation.isLoading && presentation.workspace == nil && presentation.invitations.isEmpty {
                ProgressView(copy.text(CompanyCopyKey("loading")))
            } else if presentation.isUnavailable && presentation.workspace == nil
                        && presentation.invitations.isEmpty {
                ContentUnavailableView(
                    copy.text(CompanyCopyKey("unavailable")),
                    image: atum.symbol(.briefcase)
                )
            } else if presentation.workspace == nil && presentation.invitations.isEmpty {
                emptyState
            } else if presentation.workspace != nil, page.wrappedValue == .board {
                CompanyBoardPage(design: design, companyID: presentation.workspace?.id ?? "",
                                 selectedCardID: boardCard, preference: boardPreference,
                                 viewerMemberRef: viewerMemberRef, board: actions.companyBoard,
                                 members: presentation.workspace?.members ?? [],
                                 loadMatrixThumbnail: actions.loadMatrixThumbnail)
                    .id(presentation.workspace?.id)
            } else if let workspace = presentation.workspace,
                      page.wrappedValue == .work,
                      presentation.workAvailable,
                      let companyWork = actions.companyWork,
                      let companyID = try? NativeID(workspace.id) {
                CompanyWorkRootView(design: design, store: companyWork.store, companyID: companyID,
                                    roster: companyWork.roster(workspace.id))
            } else if let workspace = presentation.workspace,
                      page.wrappedValue == .marketplace,
                      marketplaceShown,
                      let companyMarketplace = actions.companyMarketplace {
                CompanyMarketplacePage(design: design, store: companyMarketplace.store, companyID: workspace.id,
                                       loadMatrixThumbnail: actions.loadMatrixThumbnail)
                    .id(companyMarketplace.store.generation)
                    .id(workspace.id)
            } else if page.wrappedValue != .chat {
                // A company tab whose page has just gone (the bar falls back to
                // Chats on its next pass): the ground, never the channel list.
                Color.clear
                    .accessibilityHidden(true)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Slice T: a themed company washes its root as desktop washes its sidebar
        // (ink and muted ink keep 4.5:1 on `sidebarWash`, server-checked).
        .background((workspaceTheme?.palette(scheme).sidebarWash.color
                     ?? atum.color(.ground, scheme: scheme)).ignoresSafeArea())
        // Team Space faces are the app squircle (owner, 2026-12-01; Slack's look).
        .environment(\.atumAvatarSurface, .teamSpace)
        // The page's identifier names the page only. Applied outside the
        // header's `safeAreaBar` it also renamed the header row's container,
        // so `phone.rootHeader` and the switcher in it left the tree (r19
        // UI shard 2).
        .accessibilityIdentifier("teamSpace.screen")
        // P6 (UX audit issue 7, owner decision 4): one header row. The open
        // company's logo leads it and opens the company switcher menu; the
        // page, Board · List and Mine sit in one menu. It replaced the
        // company capsule, the large title and the segmented rows.
        // SMALL1 (coordinator decision, 1 Dec 2026): that row is now HDR1's
        // root header (`PhoneRootHeader`) in a top `safeAreaBar`, with the
        // search field in it, so the switcher, the field and the menus share
        // one row instead of a bar over a search drawer. A pushed Team Space
        // screen keeps its system bar and Back.
        // UI-TEAMSPACE-REVAMP (REQ-MOBILE-TEAMSPACE-REVAMP-01, owner 7 Dec
        // 2026): the row keeps only the switcher (logo and chevron), the
        // field and "…"; Chat · Board (· Marketplace) is a tab strip under
        // it, Activity is the first row of the Chat page, and Board · List
        // and Mine are the Board page's toolbar.
        // No drawn title (owner, 29 Nov 2026: "no i don't want the screen
        // titles on any screen on mobile"): the company's name, or "Team
        // space" with no company, is spoken only. With nothing to put in the
        // row (no company and no invitation) there is no header and its
        // height goes to the page.
        .phoneScreenName(presentation.workspace?.title
                         ?? design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.teamSpaceTitle"))
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaBar(edge: .top, spacing: 0) { rootHeader }
        .sensoryFeedback(.selection, trigger: page.wrappedValue)
        .onChange(of: page.wrappedValue) { _, activePage in
            if activePage == .work {
                actions.companyWork?.store.enforceViewFreshness()
            }
        }
        // A pinned Work tab never changes page: showing the tab is its activation.
        .onAppear {
            if pinnedPage == .work { actions.companyWork?.store.enforceViewFreshness() }
        }
        .atumSheet(item: $overview) { destination in
            if let workspace = presentation.workspace {
                CompanyOverviewSheet(design: design, workspace: workspace,
                                     logoURI: presentation.logos[workspace.id],
                                     viewerRole: presentation.viewerRole, menu: presentation.menu,
                                     initialSection: destination.initialSection,
                                     marketplaceAvailable: marketplaceShown,
                                     loadMatrixThumbnail: actions.loadMatrixThumbnail,
                                     leave: { confirmsLeave = true },
                                     peopleRoles: actions.peopleRoles,
                                     botProfile: actions.botProfile,
                                     workspaceTheme: actions.workspaceTheme,
                                     workspaceAdmin: actions.workspaceAdmin)
                    .atumDesign(visual: atum)
            }
        }
        .atumSheet(isPresented: $showsActivity) {
            TeamSpaceActivitySheet(design: design, rows: activity, isLoading: activityLoading,
                                   reload: { await reloadActivity() },
                                   open: { row in
                                       showsActivity = false
                                       actions.openRoom(row.item.roomID)
                                   })
                .atumDesign(visual: atum)
        }
        .atumSheet(isPresented: $showsThreads) {
            if let threads = actions.threads {
                TeamSpaceThreadsSheet(design: design, rows: threadRows, isLoading: threadsLoading,
                                      reload: { await reloadThreads() },
                                      follow: threads.follow, markRead: threads.markRead,
                                      open: { row in
                                          showsThreads = false
                                          threads.open(row.thread.roomID, row.thread.root.eventID)
                                      },
                                      loadMatrixThumbnail: actions.loadMatrixThumbnail)
                    .atumDesign(visual: atum)
            }
        }
        .onChange(of: showsThreads) { _, shown in
            // A thread read or followed in the list changes the row's mark.
            if !shown { Task { await reloadThreads() } }
        }
        .atumSheet(isPresented: $showsSaved) {
            TeamSpaceSavedSheet(design: design, pointers: savedPointers,
                                load: { await actions.loadSavedRows?($0) ?? [] },
                                open: { row in
                                    showsSaved = false
                                    actions.openRoom(row.pointer.roomID)
                                })
                .atumDesign(visual: atum)
        }
        .onChange(of: presentation.boardLinkRequest?.serial, initial: true) { _, _ in applyBoardLink() }
        // Settings closes first: the router arms the request from the Settings
        // sheet's onDismiss, so it never races that dismissal (review r1).
        .onChange(of: presentation.settingsRequest, initial: true) { _, _ in applySettingsRequest() }
        .onChange(of: presentation.workspace?.id) { _, _ in
            // People & roles follows the open company at once: the old
            // company's roster is wiped and its late answers dropped.
            if ownsCompanyStructure { actions.peopleRoles?.sync() }
            applyBoardLink()
            applySettingsRequest()
        }
        .onChange(of: presentation.switcher.map(\.id)) { _, _ in applyBoardLink() }
        .task(id: presentation.workspace?.id) {
            query = ""
            guard ownsCompanyStructure else { return }
            await reloadStructure()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, ownsCompanyStructure { Task { await reloadStructure() } }
        }
        .atumSheet(isPresented: $showsSwitcher) {
            CompanySwitcherSheet(design: design, presentation: presentation, actions: actions,
                                 joiningID: joiningID,
                                 join: { row, finished in join(row, finished: finished) })
                .atumDesign(visual: atum)
        }
        .atumSheet(isPresented: $showsCreate) {
            NavigationStack {
                CompanyCreateForm(design: design, canCreate: presentation.canCreate,
                                  create: actions.createCompany,
                                  nameEdited: { actions.createNameEdited?() },
                                  onCreated: { showsCreate = false },
                                  invites: actions.invites)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(design.text("src.matrix.chat-copy.copies.cancel")) { showsCreate = false }
                                .accessibilityIdentifier("company.create.cancel")
                        }
                    }
            }
            .atumDesign(visual: atum)
            .presentationDetents([.medium, .large])
        }
        // The right to create can be taken away while the form is open.
        .onChange(of: presentation.canCreate) { _, canCreate in
            if !canCreate { showsCreate = false }
        }
        .atumSheet(isPresented: $showsInvite) {
            if let workspace = presentation.workspace, let invites = actions.invites {
                CompanyInviteSheet(design: design, companyID: workspace.id, companyName: workspace.title,
                                   abilities: presentation.inviteAbilities, actions: invites,
                                   loadMatrixThumbnail: actions.loadMatrixThumbnail)
                    .id(workspace.id)
                    .atumDesign(visual: atum)
            }
        }
        // An invite sheet for a company the viewer may no longer invite to closes.
        .onChange(of: presentation.inviteAbilities.invite) { _, allowed in
            if !allowed { showsInvite = false }
        }
        .onChange(of: presentation.workspace?.id) { _, companyID in
            showsInvite = false
            showsCreateChannel = false
            messageSearch = nil
            channelOpen.navigated(toCompany: companyID)
        }
        // Any room coming on screen (or leaving it) is a successful navigation: desktop
        // clears a held failure on `activeRoomId` as well as on the company.
        .onChange(of: presentation.activeRoomID) { _, _ in
            channelOpen.navigated(toCompany: presentation.workspace?.id)
        }
        .atumSheet(item: $messageSearch) { request in
            if let search = actions.messageSearch {
                TeamSpaceMessageSearchSheet(design: design, companyID: request.companyID,
                                            initialQuery: request.query, actions: search,
                                            opened: { messageSearch = nil })
                    .atumDesign(visual: atum)
            }
        }
        .atumSheet(isPresented: $showsJoin) {
            if let invites = actions.invites {
                CompanyInviteJoinSheet(design: design, actions: invites,
                                       onJoined: { _ in showsJoin = false })
                    .atumDesign(visual: atum)
            }
        }
        .atumSheet(isPresented: $showsCreateChannel) {
            if let workspace = presentation.workspace, let invites = actions.invites {
                CompanyChannelCreateSheet(design: design, companyID: workspace.id,
                                          create: invites.createChannel,
                                          onCreated: { roomID in
                                              if let roomID { actions.openRoom(roomID) }
                                          })
                    .id(workspace.id)
                    .atumDesign(visual: atum)
                    .presentationDetents([.medium, .large])
            }
        }
        .onChange(of: presentation.canCreateChannel) { _, allowed in
            if !allowed { showsCreateChannel = false }
        }
        .atumSheet(isPresented: $showsBrowseChannels) {
            if let workspace = presentation.workspace, let hooks = actions.channelAdmission {
                TeamSpaceBrowseChannelsView(design: design, companyID: workspace.id, hooks: hooks,
                                            openRoom: { actions.openRoom($0) })
                    .id(workspace.id)
                    .environment(\.atumAvatarSurface, .teamSpace)
                    .atumDesign(visual: atum)
            }
        }
        .atumSheet(isPresented: $showsAdmissionCreate) {
            if let workspace = presentation.workspace, let hooks = actions.channelAdmission {
                NavigationStack {
                    TeamSpaceCreateChannelView(design: design, companyID: workspace.id, hooks: hooks) { roomID in
                        showsAdmissionCreate = false
                        if let roomID { actions.openRoom(roomID) }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(design.text("src.matrix.chat-copy.copies.cancel")) { showsAdmissionCreate = false }
                                .accessibilityIdentifier("company.channel.create.cancel")
                        }
                    }
                }
                .id(workspace.id)
                .environment(\.atumAvatarSurface, .teamSpace)
                .atumDesign(visual: atum)
            }
        }
        .confirmationDialog(copy.leaveTitle(company: presentation.workspace?.title ?? ""),
                            isPresented: $confirmsLeave, titleVisibility: .visible) {
            Button(copy.leaveConfirm, role: .destructive) {
                guard let companyID = presentation.workspace?.id else { return }
                Task { await actions.leave(companyID) }
            }
            .accessibilityIdentifier("company.confirm.leave")
            Button(design.text("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: copy.leaveMessage)
        }
        .task {
            guard ownsCompanyStructure else { return }
            await actions.refresh()
        }
        .task(id: AppIconUpdate(count: presentation.appIconCount, isActive: scenePhase == .active)) {
            guard ownsCompanyStructure, scenePhase == .active, !presentation.isLoading,
                  let setAppIconBadge = actions.setAppIconBadge else { return }
            await setAppIconBadge(presentation.appIconCount)
        }
        .sensoryFeedback(.error, trigger: actionFailure)
    }

    private struct AppIconUpdate: Equatable {
        let count: Int
        let isActive: Bool
    }

    /// Activity and Saved, read again for the open company.
    private func reloadStructure() async {
        await reloadSaved()
        await reloadActivity()
        await reloadThreads()
    }

    private func reloadThreads() async {
        threadsGeneration &+= 1
        let generation = threadsGeneration
        guard let companyID = presentation.workspace?.id, let load = actions.threads?.load else {
            threadsRead = nil
            threadsLoading = false
            return
        }
        if threadsRead?.companyID != companyID { threadsRead = nil }
        threadsLoading = true
        let rows = await load(companyID)
        guard generation == threadsGeneration, !Task.isCancelled else { return }
        threadsLoading = false
        // A failed read keeps the rows already shown rather than hiding the row.
        if rows != nil || threadsRead?.companyID != companyID { threadsRead = (companyID, rows) }
    }

    private func reloadActivity() async {
        activityGeneration &+= 1
        let generation = activityGeneration
        guard let companyID = presentation.workspace?.id, let load = actions.loadActivity else {
            activityRead = nil
            activityLoading = false
            return
        }
        if activityRead?.companyID != companyID { activityRead = nil }
        activityLoading = true
        let rows = await load(companyID)
        // `presentation` here is this view's copy from before the await, so
        // the fence is the shared generation: a newer read (a company switch
        // starts one) or a cancelled task drops this answer.
        guard generation == activityGeneration, !Task.isCancelled else { return }
        activityLoading = false
        activityRead = (companyID, rows)
    }

    private func reloadSaved() async {
        guard let load = actions.loadSavedPointers else { return }
        if let pointers = await load() { savedPointers = pointers }
    }

    // MARK: List

    private var list: some View {
        List {
            if let workspace = presentation.workspace {
                if let onboarding = workspace.ownerDmOnboarding {
                    Section {
                        CompanyOwnerDmOnboardingCard(
                            design: design,
                            companyID: workspace.id,
                            destination: onboarding,
                            bot: workspace.directMessages.chief?.bot ?? .legacyFallback,
                            platformName: workspace.directMessages.chief?.platformName,
                            loadMatrixThumbnail: actions.loadMatrixThumbnail,
                            retry: { await actions.retryOwnerDmOnboarding?(workspace.id) },
                            dismiss: { actions.dismissOwnerDmOnboarding?() }
                        )
                        .listRowInsets(EdgeInsets(top: atum.kit.space(.s2),
                                                  leading: atum.kit.space(.s4),
                                                  bottom: atum.kit.space(.s2),
                                                  trailing: atum.kit.space(.s4)))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    .listSectionSeparator(.hidden)
                }
                notices(workspace)
                headerSearch(workspace)
            }
            if !quickAccess.isEmpty {
                Section {
                    ForEach(quickAccess, id: \.self) { entry in
                        quickAccessRow(entry)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
                .listSectionSeparator(.hidden)
            }
            if !presentation.invitations.isEmpty {
                Section {
                    ForEach(presentation.invitations) { row in
                        CompanyInvitationCard(design: design, row: row, joiningID: joiningID,
                                              join: { join(row) },
                                              later: { actions.declineInvitation(row.invitationID) })
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    sectionHeader(copy.invitationsTitle, id: "company.invitations")
                }
                .listSectionSeparator(.hidden)
            }
            if let workspace = presentation.workspace {
                let plan = channelPlan(workspace)
                if !plan.favorites.isEmpty {
                    Section {
                        ForEach(plan.favorites) { channel in channelListRow(channel) }
                    } header: {
                        sectionHeader(team.favorites, id: "company.channels.favorites")
                    }
                    .listSectionSeparator(.hidden)
                }
                Section {
                    if workspace.channelsLoading {
                        note(copy.text(CompanyCopyKey("loadingChannels")))
                    } else if let empty = channelListNote(workspace, plan: plan) {
                        // Desktop `channel-sections.tsx:152–156`: one line in Channels.
                        switch empty {
                        case .noMatches:
                            note(team.noMatches).accessibilityIdentifier("company.search.noMatches")
                        case .noChannels:
                            note(copy.text(CompanyCopyKey("noChannels")))
                        }
                    } else {
                        ForEach(plan.channels) { channel in channelListRow(channel) }
                    }
                } header: {
                    channelsHeader
                }
                .listSectionSeparator(.hidden)
                if !plan.archived.isEmpty {
                    Section {
                        if archivedExpanded {
                            ForEach(plan.archived) { channel in channelListRow(channel) }
                        }
                    } header: {
                        archivedHeader(count: plan.archived.count)
                    }
                    .listSectionSeparator(.hidden)
                }
                // Direct messages is always there for a loaded company (desktop
                // `company-workspace.tsx:2996`): You and the Chief of Staff come first;
                // only the conversation rows and "+" wait for the conversations family.
                ConversationSectionView(design: design, companyID: workspace.id,
                                        directMessages: workspace.directMessages,
                                        actions: actions.conversations,
                                        rowActions: actions.directMessages,
                                        loadMatrixThumbnail: actions.loadMatrixThumbnail,
                                        needle: needle)
                if presentation.menu.invite, actions.invites != nil {
                    Section {
                        Button { showsInvite = true } label: {
                            Label { Text(verbatim: team.inviteTeammates) } icon: { Image(atum.symbol(.plus)) }
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("company.invite.teammates")
                    }
                    .listSectionSeparator(.hidden)
                }
            } else if presentation.canCreate {
                Section {
                    createCompanyButton
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .listSectionSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable {
            await actions.refresh()
            await reloadStructure()
        }
        // The header's field filters as you type; Return runs company
        // message search (`rootHeader`).
        .accessibilityIdentifier("company.channels")
    }

    /// One quick-access row. Activity keeps the header bell's identifiers
    /// (`company.activity.open`, `company.activity.badge`) and its spoken mark.
    @ViewBuilder
    private func quickAccessRow(_ entry: TeamSpaceQuickAccessEntry) -> some View {
        switch entry {
        case .activity:
            // Desktop's Activity glyph is a pulse line; the Kit's nearest is History
            // (recent activity), never the bell the owner asked to drop.
            TeamSpaceUtilityRow(design: design, glyph: .history, title: team.activityTitle,
                                badge: activityBadge, identifier: "company.activity.open",
                                badgeIdentifier: "company.activity.badge",
                                spokenValue: copy.markDescription(activityBadge).joined(separator: ", ")) {
                showsActivity = true
            }
        case .threads:
            TeamSpaceUtilityRow(design: design, glyph: .messageCircle,
                                title: CompanyThreadsCopy(design: design).companyTitle,
                                badge: threadsBadge,
                                identifier: "company.threads.entry") { showsThreads = true }
        case .saved:
            TeamSpaceUtilityRow(design: design, glyph: .star, title: team.savedTitle,
                                identifier: "company.saved.entry") { showsSaved = true }
        }
    }

    // MARK: Empty state

    /// No company and no invitation. Where the platform admits this person to
    /// create one, the screen says so and offers it; otherwise it says plainly
    /// that creating companies is not open yet.
    private var emptyState: some View {
        VStack(spacing: 14) {
            // A text style, so the empty state's glyph scales with its words.
            Image(atum.symbol(.briefcase))
                .font(.largeTitle)
                .imageScale(.large)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
            if presentation.canCreate {
                Text(verbatim: copy.emptyTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                Text(verbatim: copy.emptyBody)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                createCompanyButton
                    .padding(.top, 6)
            } else {
                Text(verbatim: copy.noCompanies)
                    .font(.headline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                Text(verbatim: copy.creationClosed)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            // A person with no company joins one with a link, whether or not they may create.
            if actions.invites != nil {
                Button { showsJoin = true } label: {
                    Text(verbatim: team.joinWithInviteLink)
                        .font(.body.weight(.medium))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("company.join.open")
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.empty")
    }

    private var createCompanyButton: some View {
        Button { showsCreate = true } label: {
            HStack(spacing: 8) {
                Image(atum.symbol(.plus))
                    .accessibilityHidden(true)
                Text(verbatim: copy.createAction)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(atum.color(.actionStrong, scheme: scheme))
        .accessibilityIdentifier("company.create.open")
    }

    @ViewBuilder
    private func notices(_ workspace: CompanyWorkspacePresentation) -> some View {
        if workspace.leavePending {
            note(copy.leavePending).accessibilityIdentifier("company.leave.pending")
        }
        if let notice = workspace.notice {
            note(notice).accessibilityIdentifier("company.converge.notice")
        }
        if let error = workspace.error {
            Text(verbatim: error)
                .font(.footnote)
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .accessibilityIdentifier("company.error")
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
    }

    private func sectionHeader(_ title: String, id: String) -> some View {
        Text(verbatim: title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .textCase(nil)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(id)
    }

    // MARK: Header

    /// The header row has something to hold: a company or an invitation.
    private var showsHeader: Bool {
        // RD-5: the way back to Personal is in this header, so it is drawn
        // even while the company is still loading.
        presentation.workspace != nil || !presentation.invitations.isEmpty || spaceSwitch != nil
    }

    /// The field filters the channel list, so it is in the row wherever that
    /// list is (not on the Board or Work pages, which never had channel search).
    private var headerSearches: Bool {
        presentation.workspace == nil || page.wrappedValue == .chat
    }

    private var searchPrompt: String {
        team.sidebarSearch(company: presentation.workspace?.title ?? "")
    }

    /// SMALL1: HDR1's one root row. The company switcher leads (the logo
    /// with a chevron, like Home's account face and Mattermost's team
    /// switcher), then the Kit search field ("Search {company}"), then the
    /// company "…" on Home's 44 pt glass. While searching, Cancel replaces
    /// the switcher and the menu, as on Home. On the Board page, which has
    /// no search, the row keeps the switcher and the menu. Under the row,
    /// the company's pages as a tab strip (`surfaceTabs`).
    @ViewBuilder private var rootHeader: some View {
        if showsHeader {
            VStack(spacing: 0) {
                rootHeaderRow
                // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: with the pages in the bar
                // (a company space) the row stands alone, as Home's does.
                if presentation.workspace != nil, pinnedPage == nil {
                    surfaceTabs
                }
            }
            .phoneRootHeaderSurface()
        }
    }

    @ViewBuilder private var rootHeaderRow: some View {
        if headerSearches {
            PhoneRootHeader(design: design, query: $query, prompt: searchPrompt, label: searchPrompt,
                            identifier: "company.search", submit: { openMessageSearch() }, surface: false) {
                headerLeading
            } trailing: {
                headerTrailing
            }
        } else {
            HStack(spacing: 10) { // design-lint: allow: Home header's control gap (PhoneRootHeader)
                headerLeading
                Spacer(minLength: 0)
                headerTrailing
            }
            .phoneRootHeaderInsets(atum.kit, surface: false)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("phone.rootHeader")
        }
    }

    @ViewBuilder private var headerLeading: some View {
        if let spaceSwitch {
            SpaceSwitchCompanyFace(
                design: design, context: spaceSwitch,
                companyName: presentation.workspace?.title
                    ?? design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.teamSpaceTitle"),
                logoURI: presentation.workspace.flatMap { presentation.logos[$0.id] })
        } else if let workspace = presentation.workspace {
            switcherMenu(workspace)
        }
    }

    /// The company's "…", the row's one trailing control (UI-TEAMSPACE-REVAMP:
    /// the page menu became `surfaceTabs` and Activity the Chat page's first row,
    /// so the row no longer stacks four glass circles beside the field).
    @ViewBuilder private var headerTrailing: some View {
        // RD-1b: Preferences after Search; the company's "…" stays rightmost.
        if let openPreferences = actions.openPreferences {
            PhoneRootHeaderPreferences(design: design, section: .teamSpace, identifier: "company.preferences",
                                       action: openPreferences)
        }
        if let workspace = presentation.workspace,
           presentation.menu.inCompany || presentation.menu.exits {
            companyMenu(workspace)
        }
    }

    /// The company menu (desktop `company-menu.tsx`): Company overview, then what
    /// the viewer may do in the company, then Add company and Leave company. An
    /// entry the viewer may not use is not drawn. The companies themselves stay
    /// in the header's switcher sheet, the phone's form of the menu's radio list.
    private func companyMenu(_ workspace: CompanyWorkspacePresentation) -> some View {
        let allowed = presentation.menu
        return Menu {
            Section {
                if allowed.overview {
                    Button {
                        overview = OverviewPresentation(
                            initialSection: CompanySettingsSections.initial(fromSettings: false)
                        )
                    } label: {
                        Label { Text(verbatim: team.companyOverview) } icon: { Image(atum.symbol(.briefcase)) }
                    }
                    .accessibilityIdentifier("company.overview.open")
                }
                if allowed.invite, actions.invites != nil {
                    Button { showsInvite = true } label: {
                        Label { Text(verbatim: team.invitePeople) } icon: { Image(atum.symbol(.mail)) }
                    }
                    .accessibilityIdentifier("company.invite")
                }
                if allowed.settings {
                    Button {
                        overview = OverviewPresentation(
                            initialSection: CompanySettingsSections.initial(fromSettings: true)
                        )
                    } label: {
                        Label { Text(verbatim: team.companySettings) } icon: { Image(atum.symbol(.settings)) }
                    }
                    .accessibilityIdentifier("company.settings")
                }
            }
            Section {
                if allowed.create {
                    Button { showsCreate = true } label: {
                        Label { Text(verbatim: team.addCompany) } icon: { Image(atum.symbol(.plus)) }
                    }
                    .accessibilityIdentifier("company.add")
                }
                if allowed.leave {
                    Button(role: .destructive) { confirmsLeave = true } label: {
                        Label { Text(verbatim: copy.leaveAction) } icon: { Image(atum.symbol(.logOut)) }
                    }
                    .accessibilityIdentifier("company.leave")
                }
            }
        } label: {
            PhoneRootHeaderGlyph(design: design, glyph: .moreHorizontal)
        }
        .modifier(PhoneRootHeaderGlass(design: design))
        .accessibilityLabel(Text(verbatim: design.text("desktop.atum.chat.more")))
        .accessibilityIdentifier("company.menu")
    }

    /// The open company's logo and a chevron in the row's leading slot. It
    /// opens the company menu below (owner decision 4's switcher, formerly the
    /// title menu). VoiceOver reads the company's name.
    private func switcherMenu(_ workspace: CompanyWorkspacePresentation) -> some View {
        Menu { titleMenu } label: {
            HStack(spacing: atum.kit.space(.s1)) {
                CompanyLogo(name: workspace.title, logoURI: presentation.logos[workspace.id],
                            size: HomeAccountFace.size, loadMatrixThumbnail: actions.loadMatrixThumbnail)
                // Mattermost's team switcher chevron: the logo opens the company list.
                Image(atum.symbol(.chevronDown))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: workspace.title))
        .accessibilityIdentifier("company.switcher")
    }

    /// The switcher menu (owner decision 4): every company, the open one
    /// checked and each with its mark in words, then Companies, the switcher
    /// sheet with invitations and Create.
    @ViewBuilder private var titleMenu: some View {
        if presentation.workspace != nil {
            Section {
                ForEach(presentation.switcher) { entry in
                    Button {
                        actions.selectCompany(entry.id)
                    } label: {
                        let mark = copy.markDescription(entry.badge).joined(separator: ", ")
                        if entry.isActive {
                            Label {
                                Text(verbatim: entry.title)
                                if !mark.isEmpty { Text(verbatim: mark) }
                            } icon: {
                                atum.barIcon(.check)
                            }
                        } else {
                            Text(verbatim: entry.title)
                            if !mark.isEmpty { Text(verbatim: mark) }
                        }
                    }
                    .accessibilityAddTraits(entry.isActive ? .isSelected : [])
                    .accessibilityIdentifier("company.title.switch." + entry.id)
                }
            }
            Button { showsSwitcher = true } label: {
                Label { Text(verbatim: copy.companiesTitle) } icon: { atum.barIcon(.briefcase) }
            }
            .accessibilityIdentifier("company.header")
        }
    }

    /// Chat · Board (then Marketplace while the company Store answers) as a
    /// tab strip under the root row: desktop's page tabs (`company-space-tabs.tsx`,
    /// one `role="tab"` per page in an `ak-seg`). It replaced the sliders-glyph
    /// view menu, which read as settings (owner, 7 Dec 2026). The strip keeps the
    /// menu's identifiers: `company.pages`, and `company.page.<tab>` per tab.
    private var surfaceTabs: some View {
        ViewThatFits(in: .horizontal) {
            pageStrip(fills: true)
            // A fourth page or larger text can exceed the header width.
            ScrollView(.horizontal) {
                pageStrip(fills: false)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(page.wrappedValue == .marketplace ? .trailing : .leading, for: .initialOffset)
        }
        .padding(.horizontal, atum.kit.space(.s4))
        .padding(.bottom, atum.kit.space(.s2))
    }

    private func pageStrip(fills: Bool) -> some View {
        TeamSpaceSegmentedTabs(design: design, items: pageTabs, selection: page,
                               label: team.pagesLabel, containerIdentifier: "company.pages",
                               fills: fills,
                               title: { team.page($0) },
                               identifier: { "company.page." + $0.rawValue })
    }

    // MARK: Channel sections (TS-13)

    private func channelPlan(_ workspace: CompanyWorkspacePresentation) -> CompanyChannelSectionPlan<CompanyChannelRow> {
        .split(workspace.channels, isFavourite: \.isFavourite, isArchived: \.isArchived,
               matches: { TeamSpaceSearch.matches([$0.title], needle: needle, locale: locale) },
               sectioned: presentation.sectionsChannels)
    }

    @ViewBuilder
    private func channelListRow(_ channel: CompanyChannelRow) -> some View {
        channelRow(channel)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        if let roomID = channel.roomID,
           channelOpen.failedRoom(companyID: presentation.workspace?.id) == roomID {
            CompanyChannelFailedRow(design: design, retry: { openChannel(roomID) })
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    /// Desktop `openRoom` for a channel: one open at a time lands, a failure is held with
    /// its company and room and says so under the row, a success clears it.
    private func openChannel(_ roomID: String) {
        guard let open = actions.openChannel, let companyID = presentation.workspace?.id else {
            actions.openRoom(roomID)
            return
        }
        let attempt = channelOpen.begin(.init(companyID: companyID, roomID: roomID))
        Task { @MainActor in
            let result = await open(roomID, companyID)
            channelOpen.finish(attempt, result: result)
            // Desktop's failed pane is `role="alert"`: VoiceOver hears the line when it lands.
            if result == .failed, channelOpen.failedRoom(companyID: companyID) == roomID {
                actionFailure += 1
                AccessibilityNotification.Announcement(team.channelFailed).post()
            }
        }
    }

    // MARK: Header search (W4-E7)

    /// "Search “…”" under the box once the query is long enough
    /// (desktop `data-matrix-company-sidebar-search`).
    @ViewBuilder
    private func headerSearch(_ workspace: CompanyWorkspacePresentation) -> some View {
        if actions.messageSearch != nil, let messageQuery = TeamSpaceHeaderSearch.messageQuery(query) {
            Section {
                TeamSpaceSearchMessagesRow(design: design, query: messageQuery) { openMessageSearch() }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            .listSectionSeparator(.hidden)
        }
    }

    /// What Channels says when it lists nothing: "No matches" while the box hides live
    /// channels, else "No channels" (`CompanyChannelListNote`).
    /// Desktop never filters Archived, so any archived channel keeps it quiet there; the
    /// phone's box filters Archived too (wave 3), so only archived rows still shown count.
    private func channelListNote(_ workspace: CompanyWorkspacePresentation,
                                 plan: CompanyChannelSectionPlan<CompanyChannelRow>) -> CompanyChannelListNote? {
        CompanyChannelListNote.note(query: query, shown: plan.favorites.count + plan.channels.count,
                                    live: workspace.channels.filter { !$0.isArchived }.count,
                                    archived: plan.archived.count)
    }

    private func openMessageSearch() {
        guard actions.messageSearch != nil, let companyID = presentation.workspace?.id,
              let term = TeamSpaceHeaderSearch.messageQuery(query) else { return }
        messageSearch = TeamSpaceMessageSearchRequest(companyID: companyID, query: term)
    }

    /// "Channels" and, for those who may create one, the desktop's "+" Add channels menu.
    private var channelsHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            sectionHeader(copy.channelsTitle, id: "company.section")
            Spacer(minLength: 8)
            if (presentation.canCreateChannel && actions.invites != nil) || actions.channelAdmission != nil {
                Menu {
                    // Wave 1 (Mattermost's "+": Browse channels, Create new channel).
                    if actions.channelAdmission != nil {
                        Button { showsBrowseChannels = true } label: {
                            Label { Text(verbatim: team.browseChannelsItem) } icon: { Image(atum.symbol(.search)) }
                        }
                        .accessibilityIdentifier("company.channel.browse.open")
                    }
                    if presentation.canCreateChannel {
                        Button {
                            if actions.channelAdmission != nil { showsAdmissionCreate = true } else { showsCreateChannel = true }
                        } label: {
                            Label { Text(verbatim: team.createChannelItem) } icon: { Image(atum.symbol(.plus)) }
                        }
                        .accessibilityIdentifier("company.channel.create.open")
                    }
                } label: {
                    Image(atum.symbol(.plus))
                        .font(.body)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(verbatim: team.addChannels))
                .accessibilityIdentifier("company.channel.add")
            }
        }
    }

    /// "Archived", collapsed until opened (desktop `defaultOpen={false}`).
    private func archivedHeader(count: Int) -> some View {
        Button { archivedExpanded.toggle() } label: {
            HStack(spacing: 6) {
                Image(atum.symbol(archivedExpanded ? .chevronDown : .chevronRight))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
                Text(verbatim: team.archivedSection)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .textCase(nil)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(Text(verbatim: count.formatted()))
        .accessibilityIdentifier("company.channels.archived")
    }

    // MARK: Channel row

    private func channelRow(_ channel: CompanyChannelRow) -> some View {
        Button {
            guard let roomID = channel.roomID, channel.canOpen else { return }
            openChannel(roomID)
        } label: {
            HStack(spacing: 8) {
                // FlowPhone › Team: "#" in a 28 pt ink-3 column, the name in
                // ink, semibold while unread.
                // Wave 1: a private channel wears a lock instead of "#" (Slack, Mattermost).
                TeamSpaceChannelGlyph(design: design, visibility: channel.isPrivate ? .private : .public,
                                      font: .title3)
                    .frame(width: hashColumn)
                Text(verbatim: channel.title)
                    .font(.body.weight(channel.isBold ? .semibold : .regular))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(1)
                if channel.isMuted {
                    Image(atum.symbol(.bellOff))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                if !channel.canOpen {
                    Text(verbatim: channel.state)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                if let roomID = channel.roomID,
                   channelOpen.isOpening(roomID: roomID, companyID: presentation.workspace?.id) {
                    // Desktop's opening state: a spinner where the channel will be, no words.
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityIdentifier("company.channel.opening." + channel.id)
                }
                HomeBadgeView(design: design, badge: channel.badge, pinned: false)
                    .accessibilityIdentifier("company.channel.badge." + channel.id)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!channel.canOpen)
        .opacity(channel.canOpen ? 1 : 0.5)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            muteButton(channel)
        }
        .contextMenu { muteButton(channel) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(copy.channelLabel(channel))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(verbatim: copy.muteTitle(isMuted: channel.isMuted))) {
            toggleMute(channel)
        }
        .accessibilityIdentifier("company.channel." + channel.id)
    }

    @ViewBuilder
    private func muteButton(_ channel: CompanyChannelRow) -> some View {
        if channel.roomID != nil, channel.canOpen {
            Button { toggleMute(channel) } label: {
                Label(copy.muteTitle(isMuted: channel.isMuted),
                      image: atum.symbol(channel.isMuted ? .bell : .bellOff))
            }
            .tint(atum.color(.muted, scheme: scheme))
            .accessibilityIdentifier("company.channel.mute." + channel.id)
        }
    }

    private func toggleMute(_ channel: CompanyChannelRow) {
        guard let roomID = channel.roomID else { return }
        actions.setMuted(roomID, !channel.isMuted)
    }

    // MARK: Invitation

    private func join(_ row: CompanyHomeRow, finished: ((Bool) -> Void)? = nil) {
        guard joiningID == nil else { return }
        joiningID = row.id
        Task { @MainActor in
            let accepted = await actions.acceptInvitation(row.invitationID)
            joiningID = nil
            if !accepted { actionFailure &+= 1 }
            finished?(accepted)
        }
    }
}

/// One waiting invitation, on the Workplace list and in the switcher sheet.
/// "Not now" is the phone's own hide (the platform has no decline in this
/// wire), so it is not worded as a refusal.
struct CompanyInvitationCard: View {
    let design: LiveDesign
    let row: CompanyHomeRow
    /// The invitation being accepted right now, if any; one at a time.
    let joiningID: String?
    let join: () -> Void
    let later: () -> Void

    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: row.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Text(verbatim: row.subtitle ?? copy.invitationsTitle)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button(action: join) {
                    // On ink: the screen's ink foreground otherwise drew the
                    // label ink on ink (blank).
                    Text(verbatim: copy.joinAction)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(atum.color(.onInk, scheme: scheme))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(atum.color(.actionStrong, scheme: scheme))
                .disabled(joiningID != nil)
                .accessibilityIdentifier("company.join." + row.companyID)

                Button(action: later) {
                    Text(verbatim: copy.laterAction)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(joiningID != nil)
                .accessibilityIdentifier("company.later." + row.companyID)
            }
            if joiningID == row.id {
                Text(verbatim: copy.text(CompanyCopyKey("loading")))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
        }
        .padding(14)
        .background(atum.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("company.invitation." + row.companyID)
    }
}

/// The company switcher: every company with its mark and a check on the
/// current one, the invitations waiting, and "Create company". Picking a
/// company makes it the one Workplace opens to next time (the model persists
/// the choice), then closes the sheet.
struct CompanySwitcherSheet: View {
    let design: LiveDesign
    let presentation: TeamSpacePresentation
    let actions: TeamSpaceActions
    let joiningID: String?
    let join: (CompanyHomeRow, @escaping (Bool) -> Void) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(presentation.switcher) { entry in
                        companyRow(entry)
                            .listRowBackground(atum.color(.cell, scheme: scheme))
                    }
                }

                if !presentation.invitations.isEmpty {
                    Section {
                        ForEach(presentation.invitations) { row in
                            CompanyInvitationCard(
                                design: design, row: row, joiningID: joiningID,
                                join: { join(row) { accepted in if accepted { dismiss() } } },
                                later: { actions.declineInvitation(row.invitationID) })
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text(verbatim: copy.invitationsTitle)
                            .accessibilityIdentifier("company.switcher.invitations")
                    }
                }

                switch footer {
                case .create:
                    Section {
                        NavigationLink {
                            CompanyCreateForm(design: design, canCreate: presentation.canCreate,
                                              create: actions.createCompany,
                                              nameEdited: { actions.createNameEdited?() },
                                              onCreated: { dismiss() },
                                              invites: actions.invites)
                        } label: {
                            HStack(spacing: 12) {
                                Image(atum.symbol(.plus))
                                    .accessibilityHidden(true)
                                Text(verbatim: copy.createAction)
                            }
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .frame(minHeight: 44)
                        }
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                        .accessibilityIdentifier("company.create.open")
                    }
                case .closedNote:
                    Section {
                        Text(verbatim: copy.creationClosed)
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("company.create.closed")
                    }
                case .nothing:
                    EmptyView()
                }
            }
            // P6: a sheet keeps the system sheet background, not a custom fill.
            .phoneScreenName(copy.companiesTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.switcher.close")
                }
            }
        }
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.switcher.sheet")
    }

    private var footer: CompanySwitcherFooter {
        .resolve(canCreate: presentation.canCreate, companyCount: presentation.switcher.count)
    }

    /// Up to three companies and no invitation fit the medium sheet; anything
    /// longer opens full height so "Create company" is never below the fold.
    private var detents: Set<PresentationDetent> {
        presentation.invitations.isEmpty && presentation.switcher.count <= 3 ? [.medium, .large] : [.large]
    }

    private func companyRow(_ entry: CompanySwitcherEntry) -> some View {
        Button {
            actions.selectCompany(entry.id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                CompanyLogo(name: entry.title, logoURI: presentation.logos[entry.id], size: 36,
                            loadMatrixThumbnail: actions.loadMatrixThumbnail)
                Text(verbatim: entry.title)
                    .font(.body.weight(entry.badge == .none ? .regular : .semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                Spacer(minLength: 8)
                HomeBadgeView(design: design, badge: entry.badge, pinned: false)
                    .accessibilityIdentifier("company.switch.badge." + entry.id)
                if entry.isActive {
                    Image(atum.symbol(.check))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityIdentifier("company.switch.current." + entry.id)
                }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ([entry.title] + copy.markDescription(entry.badge))
            .joined(separator: ", ")))
        .accessibilityAddTraits(entry.isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("company.switch." + entry.id)
    }
}

/// "New company": one name field and Create. The platform decides who may
/// create; a refusal, or a lost answer, is said under the field and the name
/// stays, so the same name can be tried again (a lost answer replays the same
/// request, so it cannot make two companies).
struct CompanyCreateForm: View {
    let design: LiveDesign
    /// The platform's current say-so. When it is lost the form says so and
    /// cannot be submitted; the model also refuses at submit.
    let canCreate: Bool
    /// Nil when the company was created and shown, else why not.
    let create: (String) async -> CompanyCreateFailure?
    let nameEdited: () -> Void
    let onCreated: () -> Void
    /// "Join with invite link" (desktop create dialog step 1); nil hides it.
    var invites: CompanyInviteActions? = nil

    @State private var showsJoin = false
    @State private var name = ""
    /// The shaped name of the last try, so an edit of it can be told from the
    /// first typing.
    @State private var submittedName: String?
    @State private var isCreating = false
    @State private var failure: CompanyCreateFailure?
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }
    private var canSubmit: Bool { canCreate && CompanyName.normalized(name) != nil && !isCreating }

    var body: some View {
        Form {
            Section {
                TextField(copy.companyNameLabel, text: $name)
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .disabled(isCreating)
                    .onSubmit { submit() }
                    .onChange(of: name) { _, value in
                        // The platform refuses a longer name; stop typing at the limit.
                        if CompanyName.isAtLimit(value), value.utf16.count > CompanyName.maximumLength {
                            name = Self.limited(value)
                        }
                        failure = nil
                        if let submitted = submittedName, CompanyName.normalized(value) != submitted {
                            submittedName = nil
                            nameEdited()
                        }
                    }
                    .accessibilityLabel(copy.companyNameLabel)
                    .accessibilityIdentifier("company.create.name")
            } footer: {
                if !canCreate {
                    Text(verbatim: copy.creationClosed)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("company.create.closed")
                } else if let failure {
                    Text(verbatim: copy.createFailure(failure))
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("company.create.error")
                }
            }
            Section {
                Button(action: submit) {
                    HStack(spacing: 8) {
                        if isCreating { ProgressView() }
                        Text(verbatim: copy.createSubmit)
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(!canSubmit)
                .accessibilityIdentifier("company.create.submit")
            }
            if invites != nil {
                Section {
                    Button { showsJoin = true } label: {
                        Label { Text(verbatim: TeamSpaceCopy(design: design).joinWithInviteLink) }
                            icon: { Image(atum.symbol(.link)) }
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("company.join.open")
                }
            }
        }
        .atumSheet(isPresented: $showsJoin) {
            if let invites {
                CompanyInviteJoinSheet(design: design, actions: invites, onJoined: { _ in
                    showsJoin = false
                    onCreated()
                })
                .atumDesign(visual: AtumVisualSystem(design: design))
            }
        }
        .phoneScreenName(copy.newCompanyTitle)
        .sensoryFeedback(.error, trigger: failure)
        .task { nameFocused = true }
        .accessibilityIdentifier("company.create")
    }

    private func submit() {
        guard canSubmit else { return }
        isCreating = true
        failure = nil
        let typed = name
        submittedName = CompanyName.normalized(typed)
        Task { @MainActor in
            let result = await create(typed)
            isCreating = false
            if let result { failure = result } else { onCreated() }
        }
    }

    /// The longest prefix of `value` the platform accepts, never splitting a
    /// character.
    static func limited(_ value: String) -> String {
        var result = value
        while result.utf16.count > CompanyName.maximumLength { result.removeLast() }
        return result
    }
}

struct CompanyMembersView: View {
    let design: LiveDesign
    let members: [CompanyMemberRow]
    let isLoading: Bool
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil

    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyCopy { CompanyCopy(design: design) }

    var body: some View {
        List {
            if isLoading && members.isEmpty {
                Text(verbatim: copy.text(CompanyCopyKey("loading")))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            } else {
                ForEach(members) { member in
                    HStack(spacing: 12) {
                        MatrixFace(kind: .person, name: member.name, matrixURI: member.avatarURI, size: 36,
                                   loadMatrixThumbnail: loadMatrixThumbnail)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: member.name)
                                    .font(.body)
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                                    .lineLimit(1)
                                CompanyRolePill(design: design, role: member.role, isAdmin: member.isAdmin)
                            }
                            HStack(spacing: 6) {
                                if let handle = member.handle {
                                    Text(verbatim: "@" + handle)
                                }
                                if let state = member.state {
                                    Text(verbatim: "· " + state)
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                        }
                        Spacer()
                        if member.isSelf {
                            Text(verbatim: design.text("desktop.dm.you"))
                                .font(.subheadline)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("company.member." + member.id)
                }
            }
        }
        .phoneScreenName(copy.membersTitle)
        .accessibilityIdentifier("company.members.list")
    }
}

/// A member's role as a pill (desktop `RoleBadge`): admins a shade stronger.
struct CompanyRolePill: View {
    let design: LiveDesign
    let role: String
    let isAdmin: Bool

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Text(verbatim: role)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(atum.color(isAdmin ? .ink : .soft, scheme: scheme))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(atum.color(isAdmin ? .actionQuiet : .cell, scheme: scheme)))
            .overlay(Capsule().strokeBorder(atum.color(.frame, scheme: scheme), lineWidth: 0.5))
            .lineLimit(1)
            .fixedSize()
    }
}
