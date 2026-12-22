import AtumChat
import AtumNativeAPI
import Observation
import SwiftUI

enum WidgetNavigation: Equatable { case home, chat(roomID: String), askAtum }

struct PendingWidgetAction: Equatable {
    let id: UUID
    let generation: String
    let navigation: WidgetNavigation
    let createdAt: Date
}

enum WidgetActionCancel { case superseded, signedOut, expired, denied }

/// The app shell's navigation owner. The four paths deliberately stay
/// independent: switching tabs must not discard work in another tab.
@MainActor
@Observable
final class Router: RouterOpening {
    private var widgetActivation = WidgetActivationStore()
    private(set) var widgetArrival: Date?
    private(set) var pendingWidgetAction: PendingWidgetAction?

    func holdWidgetActivation(_ destination: WidgetActivationStore.Destination,
                              generation: String?, at date: Date = .now) {
        claimNavigation()
        widgetActivation.hold(destination, generation: generation, at: date)
        widgetArrival = date
        if let generation { widgetSessionReady(generation, at: date) }
    }

    func widgetSessionReady(_ generation: String, at date: Date = .now) {
        widgetActivation.sessionReady(generation: generation, at: date)
    }

    /// Preview the single activation until roster classification is conclusive.
    /// Binding a copy preserves W1's original readiness deadline on retries.
    func widgetAction(generation: String, adapter: WidgetRouteAdapter,
                      at date: Date = .now) -> PendingWidgetAction? {
        guard widgetArrival != nil else { return nil }
        var preview = widgetActivation
        guard let activation = preview.bind(to: generation, now: date) else {
            cancelWidgetAction(reason: .expired)
            return nil
        }
        let action = adapter.action(for: activation)
        receiveWidgetAction(action)
        return action
    }

    func receiveWidgetAction(_ action: PendingWidgetAction) {
        pendingWidgetAction = action
    }

    func consumeWidgetAction(id: UUID) -> PendingWidgetAction? {
        guard let action = pendingWidgetAction, action.id == id else { return nil }
        pendingWidgetAction = nil
        widgetActivation.discard()
        widgetArrival = nil
        return action
    }

    func cancelWidgetAction(reason: WidgetActionCancel) {
        pendingWidgetAction = nil
        widgetActivation.discard()
        widgetArrival = nil
    }

    enum WidgetLanding: Equatable {
        case home, alreadyOpen(String), open(String)
    }

    func takeWidgetLanding(_ action: PendingWidgetAction, roomID: String?,
                           decide: (String) -> PendingRoomDecision) -> WidgetLanding? {
        guard pendingWidgetAction?.id == action.id else { return nil }
        if let roomID {
            switch decide(roomID) {
            case .pending: return nil
            case .deny:
                cancelWidgetAction(reason: .denied)
                return .home
            case .allow: break
            }
        }
        guard consumeWidgetAction(id: action.id) != nil else { return nil }
        guard let roomID else { return .home }
        return activeRoomID == roomID ? .alreadyOpen(roomID) : .open(roomID)
    }

    enum PendingRoomDecision: Equatable {
        case pending
        case allow
        case deny
    }
    enum Tab: Hashable, Sendable {
        case home
        case drive
        case store
        case teamSpace
        case work
        /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a company space's own pages in the
        /// bar (RD-5 only, `spaceScope.isCompany`). Its Chat page stays `.home`
        /// on `teamSpacePath`, so every company room route lands on Chats.
        case companyBoard
        case companyWork
        case companyMarketplace

        /// The Team Space page a company-only tab draws; nil for Chats and
        /// every personal or legacy tab.
        var companyPage: CompanySpaceTab? {
            switch self {
            case .companyBoard: .board
            case .companyWork: .work
            case .companyMarketplace: .marketplace
            case .home, .drive, .store, .teamSpace, .work: nil
            }
        }

        /// The tab that draws `page` in a company space; Chat is Chats (`.home`).
        static func company(_ page: CompanySpaceTab) -> Tab {
            switch page {
            case .chat: .home
            case .board: .companyBoard
            case .work: .companyWork
            case .marketplace: .companyMarketplace
            }
        }
    }
    /// Store destinations live on `storePath`, so a shelf route that resets
    /// the path also leaves them (#101).
    enum StoreDestination: Hashable, Sendable {
        case purchased
    }
    /// One attempt to reopen the last personal chat (W4-V2). The ID stays
    /// the same for the intent's retries; the generation is the navigation
    /// generation the intent started under.
    struct ChatRestoreIntent: Equatable {
        let id: UUID
        let entry: PersonalChatRestoreEntry
        let generation: UInt64
    }

    /// Settings › Team Space › a company tab (desktop `requestTeamSpaceSettings`).
    /// It is bound to the account scope, the company the link named and the
    /// navigation generation it was asked under, so a later account, company
    /// or navigation never inherits it (review r1).
    struct TeamSpaceSettingsIntent: Equatable {
        let serial: UInt64
        let tab: CompanySettingsSection
        let companyID: String
        let accountGeneration: UInt64
        let navigationGeneration: UInt64
        /// Nil for the account sheet. Only the originating sheet may arm this intent.
        let switcherGeneration: UInt64?
    }

    /// How long Chats keeps its root covered while a restore intent can
    /// still apply. Past it the roster shows and the intent ends, so a late
    /// restore never replaces a roster the person is reading.
    static func chatRestoreHold(for entry: PersonalChatRestoreEntry) -> Duration {
        switch entry {
        case .launch: .seconds(3)
        case .chatsTap: .seconds(1)
        }
    }

    /// How long a cold notification may keep the boot screen up while its
    /// room is still being validated: the launch restore's hold.
    static let coldDeepLinkHold = chatRestoreHold(for: .launch)

    /// How long a held notification whose room is not in the cached list yet
    /// waits for the roster to sync (or a reconnect to settle). Past it, a
    /// room still unknown is denied, so a revoked room never sticks.
    static let pushRosterHold: Duration = .seconds(15)

    /// Synchronous so a trip through Personal retires pending company work
    /// even when the shell coalesces two navigation changes into one redraw.
    @ObservationIgnored var onTeamSpaceChange: (() -> Void)?
    private(set) var selectedTab: Tab = .home {
        didSet {
            if !spaceSwitchEnabled, (oldValue == .teamSpace) != (selectedTab == .teamSpace) {
                onTeamSpaceChange?()
            }
        }
    }
    /// REL-B1: Team Space is not a destination for an account without beta
    /// features (`TeamSpaceBetaGate.hidden`). The shells set it from the gate;
    /// while it is set company access is unavailable.
    private(set) var hidesTeamSpace = false {
        didSet { if hidesTeamSpace != oldValue { onTeamSpaceChange?() } }
    }
    /// RD-5 (Decision A8/A9): active space scope for the shell. Defaults to
    /// `.personal` and stays `.personal` whenever `spaceSwitchEnabled == false`.
    private(set) var spaceScope: SpaceScope = .personal {
        // A10: the voice mark's destination chooser belongs to the space it
        // was opened in; any space change takes it away.
        didSet {
            if spaceScope != oldValue {
                isVoiceMarkChooserPresented = false
                // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a company page's stack
                // belongs to the company it was opened in.
                resetCompanyPagePaths()
                enforceCompanyPageScope()
                onTeamSpaceChange?()
            }
        }
    }
    /// RD-5 (Decision A9): when true, company navigation lives on the scoped
    /// Chats stack under `SpaceScope.company(id:)` rather than a `.teamSpace`
    /// bottom tab. Defaults to `false` so existing behavior is unchanged until
    /// RD-5 UI is mounted.
    private(set) var spaceSwitchEnabled = false {
        didSet {
            if spaceSwitchEnabled != oldValue {
                enforceCompanyPageScope()
                onTeamSpaceChange?()
            }
        }
    }
    /// RD-7: whether the personal Work destination is gated on for the active
    /// account. Defaults to `false`; strictly personal-only and mutually
    /// exclusive with the legacy Team Space tab (A3 / REQ-SPACE-WORK-SPLIT-01).
    private(set) var workTabEnabled = false
    var homePath = NavigationPath()
    var drivePath = NavigationPath()
    var storePath = NavigationPath()
    var teamSpacePath = NavigationPath()
    var workPath = NavigationPath()
    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: each company page tab keeps its own
    /// stack, so switching Chats · Board · Work · Marketplace keeps each one's
    /// place. Company rooms never push here (they open on Chats).
    var companyBoardPath = NavigationPath()
    var companyWorkPath = NavigationPath()
    var companyMarketplacePath = NavigationPath()

    /// Company page tabs exist only while a company space is shown.
    var allowsCompanyPageSelection: Bool { spaceSwitchEnabled && spaceScope.isCompany }

    /// A company page tab outside a company space falls back to Chats, so the
    /// bar never holds a selection it does not draw.
    private func enforceCompanyPageScope() {
        guard selectedTab.companyPage != nil, !allowsCompanyPageSelection else { return }
        selectedTab = .home
    }

    private func resetCompanyPagePaths() {
        if !companyBoardPath.isEmpty { companyBoardPath = NavigationPath() }
        if !companyWorkPath.isEmpty { companyWorkPath = NavigationPath() }
        if !companyMarketplacePath.isEmpty { companyMarketplacePath = NavigationPath() }
    }

    private func resetCompanyPagePath(for tab: Tab) {
        switch tab {
        case .companyBoard: if !companyBoardPath.isEmpty { companyBoardPath = NavigationPath() }
        case .companyWork: if !companyWorkPath.isEmpty { companyWorkPath = NavigationPath() }
        case .companyMarketplace:
            if !companyMarketplacePath.isEmpty { companyMarketplacePath = NavigationPath() }
        case .home, .drive, .store, .teamSpace, .work: break
        }
    }

    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the shell reports the open company's
    /// pages (`CompanySpaceTabs.ids`). A selected page the company does not
    /// have (another company without Marketplace or Work, or Work turned off)
    /// falls back to Chats, never a blank tab.
    func reconcileCompanyPages(_ pages: [CompanySpaceTab]) {
        guard let page = selectedTab.companyPage, !pages.contains(page) else { return }
        resetCompanyPagePath(for: selectedTab)
        claimNavigation()
        selectedTab = .home
    }

    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a company page from outside its tab
    /// (a `#atum-board/...` link opens Board). The company becomes the scope
    /// only when it is a confirmed membership; otherwise nothing moves. The
    /// same company keeps its Chats stack (the channel the link was tapped
    /// in stays under Chats); another company's retained stack is cleared.
    @discardableResult
    func showCompanyPage(_ page: CompanySpaceTab, companyID: String,
                         confirmedCompanyIDs: Set<String>? = nil) -> Bool {
        guard spaceSwitchEnabled else { return false }
        guard case let .scopedChats(targetScope) = spaceRouting.companyDestination(
            companyID: companyID,
            currentScope: spaceScope,
            confirmedCompanyIDs: confirmedCompanyIDs
        ) else { return false }
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        if SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: targetScope,
            hasRetainedCompanyNavigation: teamSpaceRoomID != nil || !teamSpacePath.isEmpty || retainedCompanyID != nil,
            retainedCompanyID: retainedCompanyID
        ) {
            teamSpacePath = NavigationPath()
            teamSpaceRoomID = nil
            retainedCompanyID = nil
            pendingTeamSpaceSettings = nil
            teamSpaceSettingsRequest = nil
        }
        spaceScope = targetScope
        let tab = Tab.company(page)
        resetCompanyPagePath(for: tab)
        selectedTab = tab
        return true
    }

    /// Whether the personal Work tab may be selected right now.
    var allowsWorkTabSelection: Bool {
        workTabEnabled && !showsTeamSpaceTab && spaceScope == .personal
    }

    /// Decision A9: whether the signed-in account has company access, independent
    /// of whether the `.teamSpace` bottom tab is shown.
    var hasCompanyEntitlement: Bool { !hidesTeamSpace }

    /// Decision A9 routing policy combining entitlement and RD-5 tab placement.
    var spaceRouting: SpaceScopedRouting {
        SpaceScopedRouting(hasCompanyEntitlement: hasCompanyEntitlement,
                           spaceSwitchEnabled: spaceSwitchEnabled)
    }

    /// Whether the dedicated `.teamSpace` bottom tab should be shown.
    var showsTeamSpaceTab: Bool { spaceRouting.teamSpaceTabShown }

    var isViewingCompanyChats: Bool {
        spaceSwitchEnabled ? (selectedTab == .home && spaceScope.isCompany) : (selectedTab == .teamSpace)
    }

    /// Expected tab for a personal vs company route under the current mode.
    func expectedTab(isTeamSpace: Bool) -> Tab {
        if isTeamSpace {
            return spaceSwitchEnabled ? .home : .teamSpace
        }
        return .home
    }

    /// Whether the router's selected tab and active `spaceScope` match a
    /// personal or company destination.
    func matchesRoute(isTeamSpace: Bool, companyID: String?) -> Bool {
        spaceRouting.matchesRoute(
            isTeamSpace: isTeamSpace,
            companyID: companyID,
            selectedTabIsHome: selectedTab == .home,
            selectedTabIsTeamSpace: selectedTab == .teamSpace,
            currentScope: spaceScope
        )
    }

    /// The currently open room ID for a company route, scoped to `companyID`
    /// when `spaceSwitchEnabled` is true so a retained room from another
    /// company is never treated as staged for `companyID`.
    func companyRoomID(for companyID: String?) -> String? {
        if spaceSwitchEnabled {
            guard let companyID, retainedCompanyID == companyID else { return nil }
            return teamSpaceRoomID
        }
        return teamSpaceRoomID
    }

    private var activeScopedCompanyRoomID: String? {
        guard let activeCompanyID = spaceScope.companyID,
              retainedCompanyID == activeCompanyID else { return nil }
        return teamSpaceRoomID
    }

    /// Account is no longer a tab. Home's top-left avatar asks the shell to
    /// present the one Settings sheet; a screen's entrance asks for its own
    /// section (desktop `SETTINGS_ENTRANCES`).
    var isAccountPresented = false
    /// True while Settings hosts a recovery-key or sign-out confirmation flow
    /// that a notification tap must not silently dismiss.
    var accountBlocksPushDismissal = false
    /// Where the Settings sheet opens: the index, a section, or a row. Read by
    /// the sheet when it appears; `settingsRouteGeneration` tells a repeat of
    /// the same route from a stale one.
    private(set) var settingsRoute = AccountSettingsRoute.index
    private(set) var settingsRouteGeneration: UInt64 = 0
    private var handledCaptureSetupRequest: UInt64 = 0
    /// Settings › Team Space asked the company sheet for a tab. It waits here
    /// while the Settings sheet is still dismissing: both sheets present from
    /// the same root, so the company sheet may only present after Settings'
    /// `onDismiss` (`accountSheetDismissed`).
    private(set) var pendingTeamSpaceSettings: TeamSpaceSettingsIntent?
    /// The hand-off, armed once Settings has dismissed. Team Space revalidates
    /// it (company, tab), opens its company sheet on it once and clears it.
    private(set) var teamSpaceSettingsRequest: TeamSpaceSettingsIntent?
    private var teamSpaceSettingsSerial: UInt64 = 0
    /// Bumped by every account-scope reset; an intent from another account
    /// never applies.
    private(set) var accountScopeGeneration: UInt64 = 0

    /// The account face: the whole index, every time.
    func presentAccount() {
        presentSettings(.index)
    }

    /// Opens Settings on `route`: a screen's entrance opens its section with
    /// Back to the index; an old destination id resolves through
    /// `AccountSettingsRoute.legacy`.
    func presentSettings(_ route: AccountSettingsRoute) {
        claimNavigation()
        pendingTeamSpaceSettings = nil
        settingsRoute = route
        settingsRouteGeneration &+= 1
        isVoiceMarkChooserPresented = false
        // RD-5: both sheets present from the shell root, so Settings waits
        // for the space switcher's `onDismiss` instead of colliding with it.
        // A second request while it is still animating out only updates the
        // waiting hand-off (Sol R1 P1 #5).
        if spaceSwitcherSheet.queue(.settings) { return }
        isAccountPresented = true
    }

    /// RD-5: the avatar's space switcher sheet, presented from the shell root
    /// beside Settings. Only while avatar space switching is on, and never
    /// over Settings. Its dismissal is tracked (`SpaceSwitcherSheetState`) so
    /// a Settings hand-off waits for its `onDismiss`, and an account reset
    /// makes a late `onDismiss` inert.
    private(set) var spaceSwitcherSheet = SpaceSwitcherSheetState()

    /// The switcher sheet's binding.
    var isSpaceSwitcherPresented: Bool { spaceSwitcherSheet.isPresented }

    func presentSpaceSwitcher() {
        guard spaceSwitchEnabled, !isAccountPresented else { return }
        isVoiceMarkChooserPresented = false
        if pendingTeamSpaceSettings?.switcherGeneration != nil { pendingTeamSpaceSettings = nil }
        spaceSwitcherSheet.present()
    }

    /// Closes the switcher; a Settings hand-off already asked for is dropped.
    func dismissSpaceSwitcher() {
        if pendingTeamSpaceSettings?.switcherGeneration != nil { pendingTeamSpaceSettings = nil }
        spaceSwitcherSheet.dismiss()
    }

    /// The switcher sheet finished dismissing: a Settings request made while
    /// it was up presents now, so the two sheets never overlap; a Team Space
    /// row's settings request arms the company sheet on Team Space. A
    /// callback from an earlier sheet or account (`observedGeneration`)
    /// opens nothing.
    func spaceSwitcherDismissed(observedGeneration: UInt64, confirmedCompanyIDs: Set<String>) {
        switch spaceSwitcherSheet.didDismiss(observedGeneration: observedGeneration) {
        case .settings?: isAccountPresented = true
        case let handoff?:
            guard let intent = pendingTeamSpaceSettings,
                  intent.switcherGeneration == observedGeneration else { return }
            pendingTeamSpaceSettings = nil
            guard intent.companyID == handoff.companyID,
                  intent.accountGeneration == accountScopeGeneration,
                  intent.navigationGeneration == navigationGeneration,
                  handoff.armsTeamSpaceSettings(scopeCompanyID: spaceScope.companyID,
                                                viewingCompanyChats: isViewingCompanyChats,
                                                confirmedCompanyIDs: confirmedCompanyIDs) else { return }
            teamSpaceSettingsRequest = intent
        case nil: break
        }
    }

    /// REQ-SPACE-SWITCHER-ENTITY-UX-01: a Team Space row's chevron in the
    /// switcher. The scope moves to that confirmed company now (Team Space at
    /// its root, as Settings › Team Space does), and its company sheet opens
    /// on `tab` once the switcher has dismissed, through the same
    /// `TeamSpaceSettingsIntent` hand-off (account and navigation generations,
    /// company match). An unconfirmed company fails closed: nothing moves.
    @discardableResult
    func openTeamSpaceSettingsFromSwitcher(_ tab: CompanySettingsSection, companyID: String,
                                           observedGeneration: UInt64, confirmedCompanyIDs: Set<String>) -> Bool {
        guard spaceSwitcherSheet.isPresented, spaceSwitcherSheet.generation == observedGeneration,
              spaceSwitchEnabled, hasCompanyEntitlement, !companyID.isEmpty,
              confirmedCompanyIDs.contains(companyID),
              showTeamSpaceRoot(companyID: companyID, confirmedCompanyIDs: confirmedCompanyIDs),
              spaceScope.companyID == companyID else { return false }
        teamSpaceSettingsRequest = nil
        teamSpaceSettingsSerial &+= 1
        pendingTeamSpaceSettings = TeamSpaceSettingsIntent(
            serial: teamSpaceSettingsSerial, tab: tab, companyID: companyID,
            accountGeneration: accountScopeGeneration, navigationGeneration: navigationGeneration,
            switcherGeneration: observedGeneration)
        return spaceSwitcherSheet.queue(.teamSpaceSettings(companyID: companyID))
    }

    /// RD-3: the voice mark's destination chooser (its hold, or VoiceOver's
    /// "Choose destination"). Personal space only (A10); never over Settings
    /// or the space switcher. A space change or account reset takes it away.
    private(set) var isVoiceMarkChooserPresented = false

    @discardableResult
    func presentVoiceMarkChooser() -> Bool {
        guard spaceScope == .personal, !isAccountPresented, !spaceSwitcherSheet.isActive else { return false }
        settleSpaceRestore()
        isVoiceMarkChooserPresented = true
        return true
    }

    func dismissVoiceMarkChooser() {
        isVoiceMarkChooserPresented = false
    }

    func presentSettings(entrance: AccountSettingsRoute.Entrance) {
        presentSettings(.entrance(entrance))
    }

    func presentCaptureSetup(request: UInt64) {
        guard request > 0, request != handledCaptureSetupRequest else { return }
        handledCaptureSetupRequest = request
        presentSettings(.legacy("voiceCapture"))
    }

    func dismissAccount() {
        isAccountPresented = false
        accountBlocksPushDismissal = false
    }

    /// Settings › Team Space › a company tab: Settings closes, Team Space is
    /// shown at its root, and once Settings has dismissed its company sheet
    /// opens on `tab` for `companyID` (desktop `requestTeamSpaceSettings`).
    /// Nil only shows Team Space.
    ///
    /// The transition is programmatic, so it goes through `showTeamSpaceRoot`
    /// and never the user tab callback: that callback reopens Team Space's
    /// retained channel, which would land the person on that channel instead
    /// of the root (review r1).
    ///
    /// RD-5 (Sol R1 P1 #3): with space switching the company must be a
    /// confirmed membership; the scope then moves to it in the same turn the
    /// workspace shows it. An unconfirmed (or missing) company fails closed:
    /// Settings stays up and nothing moves.
    func openTeamSpaceSettings(_ tab: CompanySettingsSection?, companyID: String?,
                               confirmedCompanyIDs: Set<String>? = nil) {
        guard hasCompanyEntitlement else { return }
        if case .denied = spaceRouting.companyDestination(companyID: companyID, currentScope: spaceScope,
                                                          confirmedCompanyIDs: confirmedCompanyIDs) {
            return
        }
        isAccountPresented = false
        teamSpaceSettingsRequest = nil
        showTeamSpaceRoot(companyID: companyID, confirmedCompanyIDs: confirmedCompanyIDs)
        guard let tab, let companyID, !companyID.isEmpty else {
            pendingTeamSpaceSettings = nil
            return
        }
        teamSpaceSettingsSerial &+= 1
        pendingTeamSpaceSettings = TeamSpaceSettingsIntent(
            serial: teamSpaceSettingsSerial, tab: tab, companyID: companyID,
            accountGeneration: accountScopeGeneration, navigationGeneration: navigationGeneration,
            switcherGeneration: nil)
    }

    /// The Settings sheet finished dismissing (its `onDismiss`). A pending
    /// Team Space hand-off is armed only while it is still current: the same
    /// account, no navigation since, and Team Space still the selected surface.
    func accountSheetDismissed() {
        guard let intent = pendingTeamSpaceSettings, intent.switcherGeneration == nil else { return }
        pendingTeamSpaceSettings = nil
        guard intent.accountGeneration == accountScopeGeneration,
              intent.navigationGeneration == navigationGeneration,
              isViewingCompanyChats else { return }
        teamSpaceSettingsRequest = intent
    }

    /// Team Space answered (or dropped) the hand-off. A stale serial leaves a
    /// newer request alone.
    func teamSpaceSettingsShown(_ serial: UInt64) {
        guard teamSpaceSettingsRequest?.serial == serial else { return }
        teamSpaceSettingsRequest = nil
    }

    /// Settings › Discover › Purchased items: Settings closes and Discover
    /// shows its Purchased list (desktop `StoreSettingsSection`).
    func openStorePurchasedFromSettings() {
        claimNavigation()
        isAccountPresented = false
        if spaceSwitchEnabled, spaceScope.isCompany { spaceScope = .personal }
        storePath = NavigationPath()
        if selectedTab != .store {
            selectedTab = .store
            onUserSelectedTab(.store)
        }
        storePath.append(StoreDestination.purchased)
    }

    /// The one room a notification may ask us to open before the session and
    /// its roster are both authoritative.  A later notification replaces it;
    /// this is intentionally not a queue of stale intent.
    private(set) var pendingDeepLinkRoomID: String?
    private(set) var pendingDeepLinkIsCold = false
    /// The held notification has waited `pushRosterHold` for the roster.
    private(set) var pendingDeepLinkRosterHoldExpired = false
    private(set) var latestPushIntentRoomID: String?
    private(set) var pushIntentGeneration: UInt64 = 0
    private(set) var hasActivePresentation = false
    /// Every navigation Router performs claims the route. A restore intent
    /// stays current only while this matches the generation it started on.
    private(set) var navigationGeneration: UInt64 = 0
    /// The pending restore intent, if any. Chats keeps its root covered while
    /// it is pending, so a restore that applies lands straight in the chat.
    private(set) var chatRestoreIntent: ChatRestoreIntent?

    /// The room represented by Home's path.  `NavigationPath` is type-erased,
    /// so retain this small, typed mirror to distinguish replacement from a
    /// request for the chat that is already visible.
    private(set) var homeRoomID: String?
    /// Company channels belong exclusively to Workplace's stack.
    private(set) var teamSpaceRoomID: String?
    /// The owning company ID for the retained `teamSpacePath` / `teamSpaceRoomID`,
    /// so switching to another company or losing membership while in `.personal`
    /// never allows a room to cross company scopes.
    private(set) var retainedCompanyID: String?

    /// Presentation state is owned by the feature that presents it.  Opening
    /// a room only asks that owner to dismiss, keeping Router free of sheets,
    /// Safari and dialog types.
    @ObservationIgnored var dismissPresentation: @MainActor () -> Void = {}
    /// A second request for the already-open room means "go to latest", not
    /// another push.  ChatScreen supplies the scrolling implementation.
    @ObservationIgnored var onOpenCurrentRoom: @MainActor (String) -> Void = { _ in }
    /// Live composition opens the validated room's model/store before it
    /// mutates the path; tests and non-live hosts may leave this nil and use
    /// Router's direct path behavior.
    @ObservationIgnored var onValidatedRoom: (@MainActor (String) -> Void)?
    @ObservationIgnored var onValidatedColdRoom: (@MainActor (String) -> Void)?
    /// S5 supplies first-contact handling without growing the frozen protocol.
    @ObservationIgnored var onOpenApp: @MainActor (String) -> Void = { _ in }
    /// A re-tap on Home's root scrolls the roster to its top.
    @ObservationIgnored var onHomeRootRetap: @MainActor () -> Void = {}
    /// User tab choices cancel an in-flight room open. Programmatic routing
    /// uses the dedicated root/open methods and does not trigger this hook.
    @ObservationIgnored var onUserSelectedTab: @MainActor (Tab) -> Void = { _ in }

    func open(roomId: String) {
        guard !roomId.isEmpty else { return }
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        if spaceSwitchEnabled, spaceScope.isCompany { spaceScope = .personal }
        selectedTab = .home

        if homeRoomID == roomId {
            onOpenCurrentRoom(roomId)
            return
        }

        // A deep link replaces an open conversation rather than building an
        // unbounded stack of chats behind it.
        homePath = NavigationPath([roomId])
        homeRoomID = roomId
    }

    func openTeamSpace(roomId: String) {
        openTeamSpace(roomId: roomId, companyID: nil, confirmedCompanyIDs: nil)
    }

    func openTeamSpace(roomId: String, companyID: String?, confirmedCompanyIDs: Set<String>? = nil) {
        guard !roomId.isEmpty else { return }
        switch spaceRouting.companyDestination(
            companyID: companyID,
            currentScope: spaceScope,
            confirmedCompanyIDs: confirmedCompanyIDs
        ) {
        case .denied:
            return
        case .teamSpaceTab:
            claimNavigation()
            dismissPresentation()
            hasActivePresentation = false
            selectedTab = .teamSpace
            let effectiveCompanyID = companyID.flatMap { SpaceScope.isValidCompanyID($0) ? $0 : nil }
            if teamSpaceRoomID == roomId
                && (effectiveCompanyID == nil || retainedCompanyID == effectiveCompanyID) {
                onOpenCurrentRoom(roomId)
                return
            }
            teamSpacePath = NavigationPath([roomId])
            teamSpaceRoomID = roomId
            retainedCompanyID = effectiveCompanyID
        case let .scopedChats(targetScope):
            claimNavigation()
            dismissPresentation()
            hasActivePresentation = false
            let targetID = targetScope.companyID
            let sameScope = spaceScope == targetScope && retainedCompanyID == targetID
            spaceScope = targetScope
            selectedTab = .home
            if sameScope, teamSpaceRoomID == roomId {
                onOpenCurrentRoom(roomId)
                return
            }
            teamSpacePath = NavigationPath([roomId])
            teamSpaceRoomID = roomId
            retainedCompanyID = targetID
        }
    }

    func open(app: String) {
        guard !app.isEmpty else { return }
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        if spaceSwitchEnabled, spaceScope.isCompany {
            // Sol R1 P1 #4: the personal chat retained under the company
            // space is no longer loaded; the app's chat (or its onboarding)
            // replaces it, so Chats is shown from its root, never blank.
            spaceScope = .personal
            homePath = NavigationPath()
            homeRoomID = nil
        }
        selectedTab = .home
        onOpenApp(app)
    }

    /// The safe fallback required by S2: Home at its root with transient
    /// presentation dismissed, for a room that cannot open. A warm switch to
    /// a room that can open uses `beginRoomSwitch` instead, so the opened
    /// room replaces the current chat in one path write.
    func showHomeRoot() {
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        if spaceSwitchEnabled, spaceScope.isCompany { spaceScope = .personal }
        selectedTab = .home
        homePath = NavigationPath()
        homeRoomID = nil
    }

    func showTeamSpaceRoot() {
        showTeamSpaceRoot(companyID: nil, confirmedCompanyIDs: nil)
    }

    /// True when Team Space (or the company space) is now shown at its root.
    @discardableResult
    func showTeamSpaceRoot(companyID: String?, confirmedCompanyIDs: Set<String>? = nil) -> Bool {
        switch spaceRouting.companyDestination(
            companyID: companyID,
            currentScope: spaceScope,
            confirmedCompanyIDs: confirmedCompanyIDs
        ) {
        case .denied:
            return false
        case .teamSpaceTab:
            claimNavigation()
            dismissPresentation()
            hasActivePresentation = false
            selectedTab = .teamSpace
            teamSpacePath = NavigationPath()
            teamSpaceRoomID = nil
            retainedCompanyID = nil
            return true
        case let .scopedChats(targetScope):
            claimNavigation()
            dismissPresentation()
            hasActivePresentation = false
            spaceScope = targetScope
            selectedTab = .home
            teamSpacePath = NavigationPath()
            teamSpaceRoomID = nil
            retainedCompanyID = nil
            return true
        }
    }

    /// A warm switch to another room claims the route and selects `tab`
    /// without popping its stack: the open chat stays on screen until the
    /// opened room replaces it in one path write (`open`/`openTeamSpace`).
    /// Popping first would race that write against the pop transition and
    /// publish a nil room that closes the newly opened conversation.
    func beginRoomSwitch(to tab: Tab) {
        guard tab != .teamSpace || spaceRouting.allowsTeamSpaceTabSelection else { return }
        guard tab != .work || allowsWorkTabSelection else { return }
        // Rooms never open on a company page tab; they open on Chats.
        guard tab.companyPage == nil else { return }
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        if tab == .home, spaceSwitchEnabled, spaceScope.isCompany {
            spaceScope = .personal
        }
        selectedTab = tab
    }

    /// Decision A9 warm switch into a company room: uses `.teamSpace` when the
    /// legacy tab is active, or switches `spaceScope` to `.company(id:)` on the
    /// scoped Chats stack when `spaceSwitchEnabled` is true.
    @discardableResult
    func beginCompanyRoomSwitch(companyID: String, confirmedCompanyIDs: Set<String>? = nil) -> Bool {
        switch spaceRouting.companyDestination(
            companyID: companyID,
            currentScope: spaceScope,
            confirmedCompanyIDs: confirmedCompanyIDs
        ) {
        case .denied:
            return false
        case .teamSpaceTab:
            beginRoomSwitch(to: .teamSpace)
            return true
        case let .scopedChats(targetScope):
            claimNavigation()
            dismissPresentation()
            hasActivePresentation = false
            if SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
                whenSelecting: targetScope,
                hasRetainedCompanyNavigation: teamSpaceRoomID != nil || !teamSpacePath.isEmpty || retainedCompanyID != nil,
                retainedCompanyID: retainedCompanyID
            ) {
                teamSpacePath = NavigationPath()
                teamSpaceRoomID = nil
                retainedCompanyID = nil
                pendingTeamSpaceSettings = nil
                teamSpaceSettingsRequest = nil
            }
            spaceScope = targetScope
            selectedTab = .home
            return true
        }
    }

    func receivePushIntent(roomID: String) {
        guard !roomID.isEmpty else { return }
        // The relay's delivery claims the route at once: a restore retry
        // queued before the shell holds this room must not open another.
        claimNavigation()
        latestPushIntentRoomID = roomID
        pushIntentGeneration &+= 1
    }

    func presentationChanged(_ active: Bool) {
        hasActivePresentation = active
    }

    var pushScreen: PushPresentation.Screen {
        if hasActivePresentation { return .other }
        switch selectedTab {
        case .home:
            if spaceSwitchEnabled, spaceScope.isCompany {
                return activeScopedCompanyRoomID.map { .chat(roomID: $0) } ?? .other
            }
            return homeRoomID.map { .chat(roomID: $0) } ?? .homeRoot
        case .teamSpace:
            return teamSpaceRoomID.map { .chat(roomID: $0) } ?? .other
        case .drive, .store, .work, .companyBoard, .companyWork, .companyMarketplace:
            return .other
        }
    }

    /// The room open in the selected tab. It routes presentation reports and
    /// the same-room fast path; it no longer decides whether the tab bar is
    /// shown (each chat destination hides the system bar itself, animated
    /// with the push).
    var activeRoomID: String? {
        switch selectedTab {
        case .home:
            if spaceSwitchEnabled, spaceScope.isCompany { return activeScopedCompanyRoomID }
            return homeRoomID
        case .teamSpace: return teamSpaceRoomID
        case .drive, .store, .work, .companyBoard, .companyWork, .companyMarketplace: return nil
        }
    }

    /// Records a notification before its room can be trusted.  Call
    /// `validatePendingDeepLink` after both the session and room list report
    /// ready; this method deliberately does not navigate on its own.
    func holdDeepLink(roomID: String, cold: Bool = false) {
        guard !roomID.isEmpty else { return }
        // A notification beats a restore that has not landed yet.
        claimNavigation()
        pendingDeepLinkRoomID = roomID
        pendingDeepLinkIsCold = cold
        pendingDeepLinkRosterHoldExpired = false
    }

    /// The roster hold for `roomID` is over; a stale timer leaves a newer
    /// notification alone. The caller validates again.
    func expirePendingDeepLinkRosterHold(roomID: String) {
        guard pendingDeepLinkRoomID == roomID else { return }
        pendingDeepLinkRosterHoldExpired = true
    }

    /// Drops any earlier held notification when a newer tap already lands on
    /// the active room, so a stale push cannot later override it on sync.
    func clearPendingDeepLink() {
        pendingDeepLinkRoomID = nil
        pendingDeepLinkIsCold = false
        pendingDeepLinkRosterHoldExpired = false
    }

    /// Validates and consumes the one held notification intent.  When either
    /// prerequisite or classification is not ready, it remains pending. A
    /// conclusive denial is consumed; only an allowed room is handed off.
    @discardableResult
    func validatePendingDeepLink(sessionAndRosterAreReady: Bool,
                                 decision: (String) -> PendingRoomDecision) -> Bool {
        guard let roomID = pendingDeepLinkRoomID else { return false }
        let result = sessionAndRosterAreReady ? decision(roomID) : .pending
        guard result != .pending || pendingDeepLinkRosterHoldExpired else { return false }
        let wasCold = pendingDeepLinkIsCold
        clearPendingDeepLink()
        guard result == .allow else { return false }
        if wasCold, let onValidatedColdRoom { onValidatedColdRoom(roomID) }
        else if let onValidatedRoom { onValidatedRoom(roomID) }
        else { open(roomId: roomID) }
        return true
    }

    /// The cold hold is over: the shell mounts at its roster. The
    /// notification stays held, now as a foreground one, so a later
    /// conclusive validation opens it the way a foreground notification
    /// opens (and a denial drops it). Navigation is not claimed: nothing
    /// moved.
    func releaseColdDeepLinkHold() {
        pendingDeepLinkIsCold = false
    }

    /// The shell applies each new account scope here. `replacesAccount` is
    /// true only when a signed-in account's scope ends (sign-out, another
    /// account): its routes go with it. The first scope after none (a cold
    /// launch, a fresh sign-in) is initial setup, not a switch, so a
    /// notification received while booting is carried through and validated
    /// against the resumed account. The scope then reopens its last chat
    /// unless a notification already owns the route.
    func applyAccountScope(replacesAccount: Bool) {
        if replacesAccount {
            resetAccountScope()
        } else if pendingDeepLinkRoomID == nil && latestPushIntentRoomID == nil {
            claimNavigation(preservingWidget: true)
        } else {
            // Keep `navigationGeneration` intact so an already-validated cold
            // notification `requestRoomOpen` is never cancelled by initial
            // account-scope setup.
            chatRestoreIntent = nil
        }
        // RD-5 (Sol R1 P1 #6): the account's saved space may be restored
        // once, and only while nothing has navigated since this point.
        spaceRestoreEpoch &+= 1
        spaceRestoreBaseline = (pendingDeepLinkRoomID == nil && latestPushIntentRoomID == nil
                                && widgetArrival == nil) ? navigationGeneration : nil
        // A full reset clears the received intent, so one still recorded here
        // arrived while no account was scoped.
        guard pendingDeepLinkRoomID == nil, latestPushIntentRoomID == nil, widgetArrival == nil,
              homePath.isEmpty, homeRoomID == nil else { return }
        beginChatRestore(.launch)
    }

    // MARK: Saved space (RD-5, Sol R1 P1 #6)

    /// Bumped by every applied account scope; the shell keys its one restore
    /// attempt on it.
    private(set) var spaceRestoreEpoch: UInt64 = 0
    /// The navigation generation the account scope started on; nil once the
    /// restore is settled (applied, refused or overtaken by a choice).
    private var spaceRestoreBaseline: UInt64?

    /// True until this account scope's saved space is settled.
    var spaceRestorePending: Bool { spaceRestoreBaseline != nil }

    /// The person chose a space (or there is nothing to restore): a later
    /// restore for this account scope never applies.
    func settleSpaceRestore() {
        spaceRestoreBaseline = nil
    }

    /// Restores the account's saved company space, once. It applies only when
    /// nothing has claimed navigation since the account scope began (a cold
    /// notification, a widget, a tap, Settings: each claims it), Chats is
    /// shown in Personal and nothing is presented. A launch chat restore does
    /// not count as navigation. The company must be confirmed; the scope and
    /// the workspace then move together (the shell's scope observer).
    @discardableResult
    func restoreSpace(_ scope: SpaceScope, confirmedCompanyIDs: Set<String>) -> Bool {
        guard let baseline = spaceRestoreBaseline else { return false }
        spaceRestoreBaseline = nil
        guard scope.isCompany, spaceSwitchEnabled, hasCompanyEntitlement,
              baseline == navigationGeneration,
              pendingDeepLinkRoomID == nil, widgetArrival == nil, pendingWidgetAction == nil,
              selectedTab == .home, spaceScope == .personal,
              !isAccountPresented, !spaceSwitcherSheet.isActive, !hasActivePresentation,
              scope.reconciled(confirmedCompanyIDs: confirmedCompanyIDs) == scope else { return false }
        selectSpace(scope, confirmedCompanyIDs: confirmedCompanyIDs)
        return spaceScope == scope
    }

    func resetAccountScope() {
        cancelWidgetAction(reason: .signedOut)
        // Sol R1 P1 #5: a switcher animating out (or its Settings hand-off)
        // belongs to the account that is ending; its late `onDismiss` opens
        // nothing for the next one. The voice mark's chooser goes too.
        spaceSwitcherSheet.reset()
        isVoiceMarkChooserPresented = false
        spaceRestoreBaseline = nil
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        selectedTab = .home
        spaceScope = .personal
        homePath = NavigationPath()
        drivePath = NavigationPath()
        storePath = NavigationPath()
        teamSpacePath = NavigationPath()
        workPath = NavigationPath()
        resetCompanyPagePaths()
        homeRoomID = nil
        teamSpaceRoomID = nil
        retainedCompanyID = nil
        isAccountPresented = false
        accountBlocksPushDismissal = false
        settingsRoute = .index
        accountScopeGeneration &+= 1
        pendingTeamSpaceSettings = nil
        teamSpaceSettingsRequest = nil
        pendingDeepLinkRoomID = nil
        pendingDeepLinkIsCold = false
        pendingDeepLinkRosterHoldExpired = false
        latestPushIntentRoomID = nil
        pushIntentGeneration &+= 1
    }

    func stageColdRoom(roomID: String) {
        guard !roomID.isEmpty else { return }
        claimNavigation()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            hasActivePresentation = false
            if spaceSwitchEnabled, spaceScope.isCompany { spaceScope = .personal }
            selectedTab = .home
            homePath = NavigationPath([roomID])
            homeRoomID = roomID
        }
    }

    @discardableResult
    func stageColdTeamSpaceRoom(roomID: String) -> Bool {
        stageColdTeamSpaceRoom(roomID: roomID, companyID: nil, confirmedCompanyIDs: nil)
    }

    @discardableResult
    func stageColdTeamSpaceRoom(roomID: String, companyID: String?,
                                confirmedCompanyIDs: Set<String>? = nil) -> Bool {
        guard !roomID.isEmpty else { return false }
        switch spaceRouting.companyDestination(
            companyID: companyID,
            currentScope: spaceScope,
            confirmedCompanyIDs: confirmedCompanyIDs
        ) {
        case .denied:
            return false
        case .teamSpaceTab:
            claimNavigation()
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hasActivePresentation = false
                selectedTab = .teamSpace
                teamSpacePath = NavigationPath([roomID])
                teamSpaceRoomID = roomID
                retainedCompanyID = companyID.flatMap { SpaceScope.isValidCompanyID($0) ? $0 : nil }
            }
            return true
        case let .scopedChats(targetScope):
            claimNavigation()
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hasActivePresentation = false
                spaceScope = targetScope
                selectedTab = .home
                teamSpacePath = NavigationPath([roomID])
                teamSpaceRoomID = roomID
                retainedCompanyID = targetScope.companyID
            }
            return true
        }
    }

    /// The Store shelf requested from outside the Store tab (for example,
    /// "Find more skills" → Skills, desktop's `openShelf`). The Store scrolls
    /// to it once and clears it; a later request replaces it.
    private(set) var storeShelfRequest: StoreSectionKind?

    /// Shows the Store at its root, scrolled to `shelf`.
    func openStore(shelf: StoreSectionKind) {
        claimNavigation()
        if spaceSwitchEnabled, spaceScope.isCompany { spaceScope = .personal }
        // Resetting the path also leaves Purchased (#101).
        storePath = NavigationPath()
        storeShelfRequest = shelf
        if selectedTab != .store {
            selectedTab = .store
            onUserSelectedTab(.store)
        }
    }

    func storeShelfShown() {
        storeShelfRequest = nil
    }

    /// Store's Purchased list, pushed on `storePath` (#101).
    func openStorePurchased() {
        claimNavigation()
        storePath.append(StoreDestination.purchased)
    }

    /// Called by the tab shell for both user selection and a selected-tab
    /// re-tap.  A re-tap pops that tab only; Home at root is the roster's
    /// scroll-to-top affordance.
    func select(tab: Tab) {
        guard tab != .teamSpace || spaceRouting.allowsTeamSpaceTabSelection else { return }
        guard tab != .work || allowsWorkTabSelection else { return }
        guard tab.companyPage == nil || allowsCompanyPageSelection else { return }
        claimNavigation()
        guard selectedTab == tab else {
            selectedTab = tab
            onUserSelectedTab(tab)
            return
        }

        switch tab {
        case .home:
            if spaceSwitchEnabled, spaceScope.isCompany {
                if teamSpaceRoomID != nil || !teamSpacePath.isEmpty || retainedCompanyID != nil {
                    teamSpacePath = NavigationPath()
                    teamSpaceRoomID = nil
                    retainedCompanyID = nil
                }
            } else if homeRoomID != nil || !homePath.isEmpty {
                homePath = NavigationPath()
                homeRoomID = nil
            } else {
                onHomeRootRetap()
            }
        case .drive:
            guard !drivePath.isEmpty else { return }
            drivePath = NavigationPath()
        case .store:
            guard !storePath.isEmpty else { return }
            storePath = NavigationPath()
        case .teamSpace:
            if teamSpaceRoomID != nil || !teamSpacePath.isEmpty || retainedCompanyID != nil {
                teamSpacePath = NavigationPath()
                teamSpaceRoomID = nil
                retainedCompanyID = nil
            }
        case .work:
            guard !workPath.isEmpty else { return }
            workPath = NavigationPath()
        case .companyBoard, .companyWork, .companyMarketplace:
            // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a re-tap pops that page's stack only.
            resetCompanyPagePath(for: tab)
        }
    }

    /// What the shell reopens when a person switches to `tab`: the room that
    /// tab's stack still shows, or nil when it is at its root. A tab return
    /// keeps each tab's own stack, as iOS tabs do, so it never begins a chat
    /// restore: a roster left showing is the roster on return (owner report,
    /// 28 Nov 2026). Only `applyAccountScope` starts one (`.launch`).
    func retainedRoomID(for tab: Tab) -> String? {
        switch tab {
        case .home:
            if spaceSwitchEnabled, spaceScope.isCompany { return activeScopedCompanyRoomID }
            return homeRoomID
        case .teamSpace: return teamSpaceRoomID
        case .drive, .store, .work, .companyBoard, .companyWork, .companyMarketplace: return nil
        }
    }

    // MARK: Last personal chat (W4-V2)

    /// Starts a restore intent with a fresh ID under the current navigation
    /// generation. The shell starts `.launch` for each account scope only; a
    /// tab return keeps Chats' stack (`retainedRoomID(for:)`).
    @discardableResult
    func beginChatRestore(_ entry: PersonalChatRestoreEntry, id: UUID = UUID()) -> ChatRestoreIntent {
        let intent = ChatRestoreIntent(id: id, entry: entry, generation: navigationGeneration)
        chatRestoreIntent = intent
        return intent
    }

    /// Ends the intent without a restore (its hold expired, or nothing can
    /// apply). A stale ID leaves a newer intent alone.
    func endChatRestore(_ id: UUID) {
        guard chatRestoreIntent?.id == id else { return }
        chatRestoreIntent = nil
    }

    /// A pending or held notification route wins over a restore.
    var hasExplicitRoute: Bool { pendingDeepLinkRoomID != nil }

    /// True while `intent` still owns Chats: no newer navigation, Chats is
    /// selected at its root, and nothing is presented over it.
    func chatRestoreIsCurrent(_ intent: ChatRestoreIntent) -> Bool {
        chatRestoreIntent == intent && navigationGeneration == intent.generation
            && selectedTab == .home && !spaceScope.isCompany && homePath.isEmpty && homeRoomID == nil
            && !hasActivePresentation && !isAccountPresented && pendingDeepLinkRoomID == nil
    }

    /// Whether Chats' root is covered while the pending intent decides.
    var coversChatsRootForRestore: Bool {
        guard let chatRestoreIntent else { return false }
        return chatRestoreIsCurrent(chatRestoreIntent)
    }

    /// Asks `restore` (the model's `restorePersonalChat`) once for the pending
    /// intent, reusing its ID. A returned room is already open in the model;
    /// it is published to Chats' path in the same turn, without a push
    /// animation, and the intent ends. A `nil` keeps the intent pending.
    @discardableResult
    func attemptChatRestore(
        hasExplicitRoute extraExplicitRoute: Bool = false,
        _ restore: (PersonalChatRestoreEntry, UUID, Bool, @escaping @MainActor () -> Bool) -> String?
    ) -> String? {
        guard let intent = chatRestoreIntent, chatRestoreIsCurrent(intent) else { return nil }
        let stillCurrent: @MainActor () -> Bool = { [weak self] in
            self?.chatRestoreIsCurrent(intent) ?? false
        }
        guard let roomID = restore(intent.entry, intent.id, hasExplicitRoute || extraExplicitRoute, stillCurrent),
              !roomID.isEmpty, chatRestoreIsCurrent(intent) else { return nil }
        // The launch restore is not the person navigating: a saved space
        // still pending may apply over it (the chat stays on Chats' stack).
        let keepsSpaceRestore = spaceRestoreBaseline == navigationGeneration
        claimNavigation()
        if keepsSpaceRestore { spaceRestoreBaseline = navigationGeneration }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            homePath = NavigationPath([roomID])
            homeRoomID = roomID
        }
        return roomID
    }

    /// A newer navigation owns the route; any pending restore intent ends.
    @discardableResult
    func claimNavigation(preservingWidget: Bool = false) -> UInt64 {
        if !preservingWidget { cancelWidgetAction(reason: .superseded) }
        navigationGeneration &+= 1
        chatRestoreIntent = nil
        return navigationGeneration
    }

    /// Home's Back action uses this instead of mutating the type-erased path
    /// directly, so the same-room fast path stays correct afterwards.
    func popHomeToRoot() {
        claimNavigation()
        hasActivePresentation = false
        homePath = NavigationPath()
        homeRoomID = nil
    }

    /// REL-B1 / Decision A9: updates company entitlement for the signed-in account.
    /// Revoking entitlement while Team Space or a company scope is active lands
    /// on Personal Chats, drops the company stack and Settings hand-offs, and
    /// resets `spaceScope` to `.personal`.
    func setTeamSpaceHidden(_ hidden: Bool) {
        guard hidesTeamSpace != hidden else { return }
        hidesTeamSpace = hidden
        guard hidden else {
            if selectedTab == .work && !allowsWorkTabSelection {
                workPath = NavigationPath()
                claimNavigation()
                selectedTab = .home
            }
            return
        }
        clearCompanyNavigationAndReturnToPersonal()
    }

    /// Decision A9 explicit entitlement setter (mirrors `setTeamSpaceHidden`).
    func setCompanyEntitlement(_ entitled: Bool) {
        setTeamSpaceHidden(!entitled)
    }

    /// RD-5 (Decision A9): enables or disables avatar space switching,
    /// decoupling `.teamSpace` tab placement from company entitlement.
    func setSpaceSwitchEnabled(_ enabled: Bool) {
        guard spaceSwitchEnabled != enabled else { return }
        spaceSwitchEnabled = enabled
        if enabled {
            if selectedTab == .teamSpace {
                selectedTab = .home
            }
        } else {
            dismissSpaceSwitcher()
            if spaceScope.isCompany {
                spaceScope = .personal
            }
            if selectedTab == .work && !allowsWorkTabSelection {
                workPath = NavigationPath()
                claimNavigation()
                selectedTab = .home
            }
        }
    }

    /// RD-7 / REQ-SPACE-WORK-SPLIT-01: enables or disables the personal Work
    /// tab. Disabling it clears any pushed Work thread and returns from `.work`
    /// to Personal Chats.
    func setWorkTabEnabled(_ enabled: Bool) {
        guard workTabEnabled != enabled else { return }
        workTabEnabled = enabled
        guard !enabled || !allowsWorkTabSelection else { return }
        workPath = NavigationPath()
        if selectedTab == .work {
            claimNavigation()
            selectedTab = .home
        }
    }

    /// RD-5: switches `spaceScope` when space switching is enabled and the
    /// target company (if any) is entitled and confirmed. Falls back to
    /// `.personal` if the target company is unconfirmed or entitlement is off.
    /// Entering a different company (directly or after visiting `.personal`)
    /// clears the prior company's retained room/path so it never crosses scopes.
    func selectSpace(_ scope: SpaceScope, confirmedCompanyIDs: Set<String>? = nil) {
        let resolved: SpaceScope
        switch scope {
        case .personal:
            resolved = .personal
        case let .company(id):
            guard spaceSwitchEnabled, hasCompanyEntitlement, SpaceScope.isValidCompanyID(id) else {
                resolved = .personal
                break
            }
            if let confirmedCompanyIDs {
                resolved = scope.reconciled(confirmedCompanyIDs: confirmedCompanyIDs)
            } else {
                resolved = scope
            }
        }
        let hasRetainedCompanyNav = teamSpaceRoomID != nil || !teamSpacePath.isEmpty || retainedCompanyID != nil
        let clearsRetainedCompany = SpaceScopedRouting.shouldClearRetainedCompanyNavigation(
            whenSelecting: resolved,
            hasRetainedCompanyNavigation: hasRetainedCompanyNav,
            retainedCompanyID: retainedCompanyID
        )
        if clearsRetainedCompany {
            pendingTeamSpaceSettings = nil
            teamSpaceSettingsRequest = nil
            teamSpacePath = NavigationPath()
            teamSpaceRoomID = nil
            retainedCompanyID = nil
        }
        guard spaceScope != resolved else { return }
        claimNavigation()
        dismissPresentation()
        hasActivePresentation = false
        // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: company A → company B keeps the
        // selected company page (Board is in every company); the shell's
        // `reconcileCompanyPages` drops it to Chats if B lacks it. Entering a
        // company from Personal opens Chats; leaving one falls back to Chats
        // (`enforceCompanyPageScope`).
        let keptCompanyPage = spaceScope.isCompany && resolved.isCompany && selectedTab.companyPage != nil
        spaceScope = resolved
        if resolved.isCompany {
            workPath = NavigationPath()
            if !keptCompanyPage { selectedTab = .home }
        }
    }

    /// RD-5: reconciles the active `spaceScope` AND any retained company
    /// navigation against confirmed company memberships. If membership is
    /// revoked (even while currently in `.personal`), clears company
    /// navigation and falls back to `fallbackScope`.
    func reconcileSpaceScope(confirmedCompanyIDs: Set<String>) {
        let hasCompanyNav = teamSpaceRoomID != nil || !teamSpacePath.isEmpty
            || retainedCompanyID != nil
            || pendingTeamSpaceSettings != nil || teamSpaceSettingsRequest != nil
            || selectedTab == .teamSpace
        switch spaceRouting.reconcile(currentScope: spaceScope,
                                      hasCompanyNavigation: hasCompanyNav,
                                      confirmedCompanyIDs: confirmedCompanyIDs,
                                      retainedCompanyID: retainedCompanyID) {
        case .keep:
            return
        case let .clearCompanyNavigation(fallbackScope):
            let wasInCompany = selectedTab == .teamSpace || spaceScope.isCompany
            pendingTeamSpaceSettings = nil
            teamSpaceSettingsRequest = nil
            teamSpacePath = NavigationPath()
            teamSpaceRoomID = nil
            retainedCompanyID = nil
            if spaceScope != fallbackScope {
                spaceScope = fallbackScope
            }
            if wasInCompany && !fallbackScope.isCompany {
                claimNavigation()
                selectedTab = .home
            }
        }
    }

    private func clearCompanyNavigationAndReturnToPersonal() {
        let wasInCompany = selectedTab == .teamSpace || spaceScope.isCompany
        pendingTeamSpaceSettings = nil
        teamSpaceSettingsRequest = nil
        teamSpacePath = NavigationPath()
        teamSpaceRoomID = nil
        retainedCompanyID = nil
        spaceScope = .personal
        if wasInCompany {
            claimNavigation()
            selectedTab = .home
        }
    }

    func popTeamSpaceToRoot() {
        claimNavigation()
        hasActivePresentation = false
        teamSpacePath = NavigationPath()
        teamSpaceRoomID = nil
        retainedCompanyID = nil
    }

    func removeUnavailableRoom(_ roomID: String) {
        if homeRoomID == roomID {
            if selectedTab == .home && !(spaceSwitchEnabled && spaceScope.isCompany) {
                popHomeToRoot()
            } else {
                homePath = NavigationPath()
                homeRoomID = nil
            }
        }
        if teamSpaceRoomID == roomID {
            if isViewingCompanyChats {
                popTeamSpaceToRoot()
            } else {
                teamSpacePath = NavigationPath()
                teamSpaceRoomID = nil
                retainedCompanyID = nil
            }
        }
    }

    /// The shell calls this when a view-pop changed a path outside Router's
    /// own actions.  It keeps the typed mirror accurate without inspecting a
    /// type-erased `NavigationPath`.
    func didPopHomeRoom() {
        if selectedTab == .home && !(spaceSwitchEnabled && spaceScope.isCompany) {
            hasActivePresentation = false
        }
        homeRoomID = nil
    }

    func didPopTeamSpaceRoom() {
        if isViewingCompanyChats { hasActivePresentation = false }
        teamSpaceRoomID = nil
        retainedCompanyID = nil
    }
}

/// Plain, SDK-free roster input projected by `RosterProjection`.
struct RosterSnapshot: Equatable, Sendable {
    var rooms: [RosterProjection.Room]
    var assistants: [RosterProjection.Assistant]
    var apps: [RosterProjection.App]
    var founderRoomID: String?

    init(rooms: [RosterProjection.Room] = [],
         assistants: [RosterProjection.Assistant] = [],
         apps: [RosterProjection.App] = [],
         founderRoomID: String? = nil) {
        self.rooms = rooms
        self.assistants = assistants
        self.apps = apps
        self.founderRoomID = founderRoomID
    }

    var projectionInput: RosterProjection.Input {
        RosterProjection.Input(assistants: assistants, rooms: rooms, apps: apps,
                               founderRoomID: founderRoomID)
    }
}
