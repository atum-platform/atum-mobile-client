import SwiftUI
import UIKit
import UserNotifications
import AtumChat
import AtumNativeAPI

private struct RoomClassificationInput: Hashable {
    let roomIDs: [String]
    /// Rooms whose create event claims the company conversation type.
    let typeClaims: [String]
    let revision: UInt64
}

enum RoomRootDestination: Equatable {
    case personal
    case teamSpace

    static func authoritative(roomKind: LiveProductRoomKind,
                              classification: CompanyRoomClassification)
        -> RoomRootDestination? {
        // A company DM can look like a person's chat (two people), so the
        // platform's conversation directory decides before the kind does, and a
        // room that only claims the type opens nowhere.
        switch classification {
        case .conversation, .privateCos, .notesSelf: return .teamSpace
        case .quarantined: return nil
        case .company, .personal, .unknown: break
        }
        guard roomKind == .group else { return .personal }
        return switch classification {
        case .company, .conversation, .privateCos, .notesSelf: .teamSpace
        case .personal: .personal
        case .quarantined, .unknown: nil
        }
    }

    var tab: Router.Tab {
        switch self {
        case .personal: .home
        case .teamSpace: .teamSpace
        }
    }

    /// M1 (plan §3.1): Team Space's bot DM, its "You" notes, and an unverified
    /// Matrix bot-DM claim (`io.atum.company_private_cos`) opt into the Team
    /// Space look (flat runs, squircle faces) here. Layout only: threads,
    /// actions and the bot's identity keep their own verified checks.
    static func flatTeamSpaceChat(_ classification: CompanyRoomClassification,
                                  botDMClaim: PersonalChatCompanyClaim? = nil) -> Bool {
        switch classification {
        case .privateCos, .notesSelf: true
        case .company, .conversation: false
        case .personal, .quarantined, .unknown: botDMClaim == .claimed
        }
    }

    /// M1 (plan §3.1): an unverified bot-DM claim gets flat layout and a
    /// neutral face (monogram only; never a verified company/agent photo).
    static func usesNeutralBotDMFace(_ classification: CompanyRoomClassification,
                                     botDMClaim: PersonalChatCompanyClaim?) -> Bool {
        guard botDMClaim == .claimed else { return false }
        switch classification {
        case .privateCos, .notesSelf, .company, .conversation: return false
        case .personal, .quarantined, .unknown: return true
        }
    }

    /// True when the open room may carry an unverified `io.atum.company_private_cos`
    /// claim because no verified Team Space binding resolved for it.
    static func shouldCheckBotDMClaim(_ classification: CompanyRoomClassification) -> Bool {
        switch classification {
        case .personal, .quarantined, .unknown: true
        case .privateCos, .notesSelf, .company, .conversation: false
        }
    }
}

enum CompanyRoomRemovalFence {
    static func closes(openRoomID: String?, removedRoomIDs: Set<String>) -> Bool {
        openRoomID.map(removedRoomIDs.contains) ?? false
    }
}

enum RoomPushDecision {
    /// `awaitsDirectory`: the room claims the company conversation type and
    /// the directory that could vouch for it has not finished. It stays held
    /// (never opens under Chats); the directory then routes it to Team Space
    /// or denies it.
    ///
    /// `rosterSettled`: the room list is the server's (synced, no reconnect
    /// error) or the held notification's `Router.pushRosterHold` is over. A
    /// room the cached list can already open is allowed at once; one it
    /// cannot open stays held until then, since a stale snapshot on wake may
    /// simply not have it yet.
    static func decide(canOpen: Bool,
                       destination: RoomRootDestination?,
                       awaitsDirectory: Bool = false,
                       rosterSettled: Bool = true) -> Router.PendingRoomDecision {
        if awaitsDirectory { return .pending }
        guard canOpen else { return rosterSettled ? .deny : .pending }
        return destination == nil ? .pending : .allow
    }
}

/// Triggers retained-company reconciliation and pending push validation
/// whenever the company workspace readiness or retained/confirmed memberships change.
private struct CompanyMembershipReconciliationKey: Equatable {
    let phase: CompanyWorkspaceModel.Phase
    let retainedCompanyIDs: Set<String>
    let confirmedCompanyIDs: Set<String>
    let membersLoading: Set<String>
}

/// RD-5 (Sol R1 P1 #6): what the one saved-space restore per account scope
/// waits on: the scope, space switching, and the company directory's answer.
private struct SpaceRestoreKey: Equatable {
    let epoch: UInt64
    let enabled: Bool
    let phase: CompanyWorkspaceModel.Phase
    let confirmedCompanyIDs: Set<String>
    let membersLoading: Set<String>
}

/// Active Team Space context inputs that drive `CompanyWorkStore` company
/// switching, Personal-space memory wipes, and capability discovery.
private struct CompanyWorkContextKey: Equatable {
    let hidesTeamSpace: Bool
    let spaceSwitchEnabled: Bool
    let spaceScope: SpaceScope
    let selectedTab: Router.Tab
    let activeCompanyID: String?
    let retainedCompanyIDs: Set<String>
    let leavePending: Set<String>
    let departedCompanies: Set<String>
}

/// One deadline per signed-in tap, including while renewal or directory reads run.
private struct PushRosterHoldKey: Equatable {
    let roomID: String?
    let intent: UInt64
    let account: String?
}

/// The inputs a pending last-chat restore reads; a change retries it.
private struct ChatRestoreSignals: Equatable {
    let intentID: UUID?
    /// Local Matrix readiness and each room publication:
    /// a remembered room can become eligible without the roster changing.
    let matrixReady: Bool
    let roomPublication: UInt64
    let claimRevision: UInt64
    let hasAgentRoster: Bool
    let classificationRevision: UInt64
    let preparedTimeline: InitialChatTimelineState?
    let waiting: Bool
}

struct HomeSnapshotPublication: Equatable {
    let scope: ChatListSnapshotSession.Scope?
    let authoritative: Bool
    let rows: [HomeRow]
    let appIconCount: Int
}

private struct HomeRosterSubscriptions: Equatable {
    let session: LiveMatrixSession?
    let roomIDs: [String]

    init(session: LiveMatrixSession?, rows: [HomeRow]) {
        self.session = session
        roomIDs = RosterPreview.subscriptionRoomIDs(
            top: rows.compactMap { $0.kind == .invitation ? nil : $0.previewRoomKey }, openRoomID: nil)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.roomIDs == rhs.roomIDs
    }
}

/// What the shell shows and counts from the chat list (S3), built once per
/// change and shared by Home, Team Space, Settings and the roster observer.
private struct ShellHome: Equatable {
    let home: HomePresentation
    /// The projection input the rows were ordered from; a change validates a
    /// held notification and retries a pending chat restore.
    let roster: RosterSnapshot
}

/// The two pieces of shell state a route writes and a view reads.
@MainActor
@Observable
private final class RootShellState {
    var dismissChatPresentationRequest: UInt64 = 0
    var roomlessAppFallback: AppBotContinueRequest?
}

/// The signed-in shell's stable references and its routing (S3). `AppRoot`
/// holds one. Each tab's host, the pushed chat and the roster observers take
/// it instead of values `AppRoot.body` built, so the model reads that draw a
/// tab are tracked by that tab's own body and a room-list publication no
/// longer re-runs the root. It holds references only: two copies are equal.
@MainActor
private struct RootShell {
    let model: LiveAppModel
    let router: Router
    let design: LiveDesign
    let state = RootShellState()
    /// HC-3: my assistants' typing, for Home's working atom.
    let assistantActivity: HomeAssistantActivity
    /// A listing hire outlives the New assistant sheet (desktop D9).
    let listingHire = ListingHireFlow()
    /// TS-6b: the one company thread panel.
    let companyThreads = CompanyThreadsCoordinator()
    /// Chat parity S4/S5: pushed group threads and shared pins (`GroupThreadsHost`).
    let groupThreads = GroupThreadsCoordinator()
    let legalLinks = ChatLinkRouter()
    let home: ObservedMemo<ShellHome>
    /// Its own memo: the bar re-runs when a badge changes, not on every row change.
    let tabBadges: ObservedMemo<PhoneTabBadges>

    init(model: LiveAppModel, router: Router, design: LiveDesign) {
        let assistantActivity = HomeAssistantActivity()
        self.model = model
        self.router = router
        self.design = design
        self.assistantActivity = assistantActivity
        model.bindSpaceScopeProvider { [weak router] in
            router?.spaceScope ?? .personal
        }
        model.bindCompanyWorkContextProvider { [weak router, weak model] in
            guard let router, let model, !router.hidesTeamSpace else { return nil }
            if router.spaceSwitchEnabled {
                guard let companyID = router.spaceScope.companyID,
                      model.companyWorkspace.retainedCompanyIDs.contains(companyID) else { return nil }
                return companyID
            }
            guard router.selectedTab == .teamSpace else { return nil }
            return model.companyWorkspace.activeCompanyID
        }
        // The model does not hold the shell, so these closures close no cycle.
        home = ObservedMemo {
            Self.homeRead(model: model, design: design, assistantActivity: assistantActivity)
        }
        tabBadges = ObservedMemo {
            let workspace = model.companyWorkspace
            return PhoneTabBadges(
                teamSpace: workspace.tabBadge(signals: workspace.roomSignals(from: model.cachedProductRooms())))
        }
    }

    private static func homeRead(model: LiveAppModel, design: LiveDesign,
                                 assistantActivity: HomeAssistantActivity) -> ShellHome {
        let presentation = model.presentation()
        // The Founder's local draft is a row, never a room: it never reaches a Matrix call.
        let founderDraft = model.founderDraftRow
        let homeRooms = presentation.rooms.rooms + (founderDraft.map { [$0] } ?? [])
        let roster = AppRoot.rosterSnapshot(from: homeRooms,
                                            founderRoomID: model.founderRoomID ?? founderDraft?.id)
        let home = homePresentation(
            model: model, design: design, assistantActivity: assistantActivity,
            from: presentation, extraRoom: founderDraft, snapshot: roster,
            companySignals: model.companyWorkspace.roomSignals(from: presentation.rooms.rooms))
        return ShellHome(home: home, roster: roster)
    }

    private static func homePresentation(model: LiveAppModel, design: LiveDesign,
                                         assistantActivity: HomeAssistantActivity,
                                         from source: LiveProductPresentation,
                                         extraRoom: LiveProductRoom? = nil,
                                         snapshot: RosterSnapshot,
                                         companySignals: CompanyRoomSignals) -> HomePresentation {
        var state: HomeLoadState = switch source.rooms.availability {
        case .loading: .loading
        case .ready: source.rooms.rooms.isEmpty && extraRoom == nil ? .empty : .ready
        case .empty: extraRoom == nil ? .empty : .ready
        case .offline: .offline
        case .unavailable: .error
        }
        var roomsByID = [String: LiveProductRoom]()
        for room in source.rooms.rooms where roomsByID[room.id] == nil { roomsByID[room.id] = room }
        if let extraRoom, roomsByID[extraRoom.id] == nil { roomsByID[extraRoom.id] = extraRoom }
        let projection = RosterProjection.project(snapshot.projectionInput)
        // A company channel opens from its company, not from the ordinary
        // chat list; the room itself stays in `productRooms()` so the
        // existing chat can open it. Requests (invitations) follow the chats;
        // Home draws them in their own inbox above Chats.
        let ordered = (projection.assistants + projection.chats + projection.requests)
            .compactMap { roomsByID[$0.roomID] }
            .filter { room in
                // A conversation (or a room that claims to be one) is never a Home row,
                // whatever its member count says.
                switch model.companyWorkspace.roomClassification(room.id) {
                case .conversation, .privateCos, .notesSelf, .quarantined: return false
                case .company, .personal, .unknown:
                    guard room.kind == .group else { return true }
                    return model.companyWorkspace.roomClassification(room.id) == .personal
                }
            }
        let locale = Locale(identifier: design.locale)
        let liveRows = ordered.map { HomeRow(product: $0, locale: locale) }
        func eligibleCachedRows() -> [ChatListSnapshot.Room] {
            let exits = model.exitedPersonalChatRoomIDs
            let matrix = model.liveMatrix
            let joined = Set((matrix?.rooms ?? []).map(\.roomID))
            return model.cachedChatList.compactMap { row in
                guard !model.isPrivateCosHomeRow(row), !model.isRetiredCaptureRoom(row) else { return nil }
                guard let roomID = row.previewRoomKey else {
                    // Older app rows do not prove which room supplied the history.
                    var shortcut = row
                    if shortcut.latestEventAt != nil { shortcut.discardPreview() }
                    return shortcut
                }
                guard !exits.contains(roomID) else { return nil }
                if joined.contains(roomID) || !roomID.hasPrefix("!") { return row }
                return matrix?.isRoomAuthoritativelyUnavailable(roomID) == true ? nil : row
            }
        }
        let rows: [HomeRow]
        if model.chatListIsAuthoritative {
            rows = ChatListSnapshot.retainingAuthoritativeRows(in: liveRows, cachedRows: eligibleCachedRows())
        } else if model.hasCachedChatList {
            // Cold launch or a partial refresh: paint the last complete list
            // with its photos and real previews, and let live counts and
            // newer messages move in place.
            rows = ChatListSnapshot.merged(cached: eligibleCachedRows(),
                                           live: liveRows.map(\.snapshotRow),
                                           liveIsAuthoritative: false)
                .map { HomeRow(snapshot: $0) }
            if rows.isEmpty, state == .loading { state = .empty }
        } else if !liveRows.isEmpty, !model.chatListHoldExpired,
                  model.liveMatrix?.roomRosterProvenance != .sdkCache {
            // First ever launch only: wait for the bounded hold instead of
            // painting a wall of initials before /agents and /apps answer.
            rows = []
            state = .loading
        } else {
            rows = liveRows
        }
        // HC-3/HC-5: live-only facts (an assistant at work, a group's size)
        // on top of whichever rows were painted; never cached.
        let memberCounts = (model.liveMatrix?.rooms ?? []).reduce(into: [String: Int]()) {
            $0[$1.roomID] = Int(min($1.memberCount, UInt64(Int.max)))
        }
        // A one-to-one chat's other member, by exact Matrix ID (desktop
        // `directPartner`); its handle is read here so the list repaints
        // when the directory answers.
        let partners = (model.liveMatrix?.rooms ?? []).reduce(into: [String: String]()) {
            if $1.isDirect, $1.memberCount <= 2, $1.memberUserIDs.count == 1 {
                $0[$1.roomID] = $1.memberUserIDs[0]
            }
        }
        let listed = rows.filter { !model.isPrivateCosHomeRow($0.snapshotRow) && !model.isRetiredCaptureRoom($0.snapshotRow) }
        var home = HomePresentation(
            state: state,
            rows: HomeRow.applyingLive(listed,
                                       typingByRoom: assistantActivity.typing(for: model.liveMatrix),
                                       memberCounts: memberCounts,
                                       partners: partners,
                                       handle: { model.handle(for: $0) }),
            showsNotificationPrompt: source.notificationPrompt,
            showsDomainReauthentication: model.domainRecoveryState == .reauthenticationRequired,
            domainReauthenticationBusy: model.domainReauthenticationInProgress,
            actionFailureToken: model.roomActionFailure.token,
            pinnedRoomCount: model.joinedPinnedRoomCount,
            companyAppIconRows: model.companyWorkspace.appIconRows(signals: companySignals))
        home.rowsProvenance = model.chatListIsAuthoritative
            || (!model.hasCachedChatList && model.liveMatrix?.roomRosterProvenance != .sdkCache) ? .live : .cached
        // S15 (desktop #160): after the access checks above, so a listed
        // predecessor never disappears behind a successor this list hides.
        home.hiddenUpgradePredecessors = model.liveMatrix?.hiddenUpgradePredecessors(
            visibleRoomIDs: Set(listed.map(\.roomID))) ?? []
        return home
    }

    func homeActivityKey(rows: [HomeRow]) -> HomeAssistantActivityKey {
        let matrix = model.liveMatrix
        let joinedIDs = Set((matrix?.rooms ?? []).map(\.roomID))
        let candidates = rows.filter { $0.canOpen && !$0.isInvitation && !$0.isWaitingForRoom && !$0.awaitsStart }
            .map { row in
                RosterTyping.Room(id: row.roomID, kind: row.kind.roomKind, latestEventAt: row.latestEventAt,
                                  isJoined: joinedIDs.contains(row.roomID)
                                      || (row.kind.isAssistant && matrix?.roomMembership(row.roomID) == .joined))
            }
        return HomeAssistantActivityKey(scope: matrix.map { .init($0) }, ready: matrix?.isReady == true,
                                        rooms: RosterTyping.watchedRooms(candidates),
                                        knownNames: model.knownAgentAndBotNames)
    }

    /// The model's verified-handle cache, for the lists that show people.
    var personHandles: PersonHandleLookup {
        PersonHandleLookup(handle: { model.handle(for: $0) },
                           request: { model.requestHandles(for: $0) })
    }

    /// REQ-CONTACT-MANAGEMENT-01: Personal Contacts, only while the account's
    /// Contacts answered and is on (nil hides every entry point). Search is
    /// the existing people search; Message is the existing `openPerson`.
    var personalContactsActions: PersonalContactsActions? {
        guard model.personalContactsEntryVisible, model.liveMatrix != nil else { return nil }
        let shell = self
        let model = self.model
        let generation = model.accountScopeGeneration
        let owner = model.personalContacts.owner
        let isCurrent: HomeSearchSources.IsCurrent = {
            model.accountScopeGeneration == generation && model.personalContacts.owner == owner
        }
        return PersonalContactsActions(
            store: model.personalContacts,
            search: {
                guard isCurrent() else { return nil }
                return await shell.model.searchPeople($0)
            },
            profile: {
                guard isCurrent() else { return nil }
                return await shell.model.personalContactProfile($0)
            },
            message: {
                guard isCurrent() else { return .startFailed }
                return await shell.model.openPerson($0)
            },
            openRoom: {
                guard isCurrent() else { return }
                shell.requestRoomOpen($0, isCurrent: isCurrent)
            },
            loadMatrixThumbnail: {
                guard isCurrent() else { return nil }
                return await shell.model.avatarThumbnail(uri: $0, pixelSide: $1)
            },
            handles: PersonHandleLookup(
                handle: { isCurrent() ? model.handle(for: $0) : nil },
                request: {
                    guard isCurrent() else { return }
                    model.requestHandles(for: $0)
                }),
            accountGeneration: generation,
            isCurrent: isCurrent,
            // W4 M3b: Block / Unblock from the owner's primary assistant on a card.
            assistantReach: model.primaryAssistantReachabilityContext(),
            // REQ-A-TALKS-TO-B-BOT-INITIATOR-01: Message a saved contact's assistant.
            // The card cancels its task on dismiss or another contact.
            messageAssistant: { owner, accepted in
                guard isCurrent() else { return .failed(.cancelled) }
                return await shell.model.startContactAssistantChat(
                    ownerMxid: owner, isCurrent: { isCurrent() && !Task.isCancelled },
                    accepted: { _ in accepted() })
            },
            ownUserID: model.signedInMatrixUserID)
    }

    /// ML5 trust UI: one live runtime's verification, recovery key and
    /// Private readiness. Nil while no session is live hides every entry.
    var securityActions: SecurityActions? {
        model.securityRuntime.map { runtime in
            SecurityActions.live(runtime: runtime, restore: { await model.restoreMessages(using: $0) })
        }
    }

    /// The Founder draft's one send: its first message makes the chat (or finds the one another
    /// device made) and opens it. From Settings the account stays up until the send lands, so a
    /// failure keeps the draft and its words; a success dismisses Settings to the chat behind it.
    func founderDraftActions(dismissAccountOnSent: Bool) -> FounderDraftActions? {
        model.founderDraftPresentation.map { copy in
            FounderDraftActions(
                name: copy.name,
                subtitle: copy.subtitle,
                intro: copy.intro,
                unready: copy.unready,
                send: { body in
                    guard let roomID = await model.openFounderDraftRoom(),
                          await openRoomAndRoute(roomID) else { return false }
                    let sent = model.sendInOpenConversation(body, roomID: roomID)
                    if sent, dismissAccountOnSent { router.dismissAccount() }
                    return sent
                }
            )
        }
    }

    func requestRoomOpen(_ roomID: String, stagedCold: Bool = false, requiringCompany: String? = nil,
                         isPushRoute: Bool = false,
                         isCurrent: @escaping HomeSearchSources.IsCurrent = { true }) {
        let request = router.claimNavigation()
        let account = model.accountScopeGeneration
        Task {
            guard request == router.navigationGeneration, isCurrent() else { return }
            if isPushRoute {
                guard model.accountScopeGeneration == account, !model.signOutInProgress else { return }
                // A renewal can start between validation and this task. Check
                // before prepareRoot claims a new navigation generation.
                guard model.pushRoutingReady, model.canOpenPushedRoom(roomID) else {
                    router.holdDeepLink(roomID: roomID, cold: stagedCold)
                    model.prepareForPushRoomIntent(roomID)
                    return
                }
            }
            _ = await routeRoom(roomID, stagedCold: stagedCold, requiringCompany: requiringCompany,
                                isCurrent: isCurrent)
        }
    }

    func openTeamSpaceChannel(_ roomID: String, companyID: String) async -> RoomOpenResult {
        guard router.matchesRoute(isTeamSpace: true, companyID: companyID),
              model.companyWorkspace.activeCompanyID == companyID else {
            return .superseded
        }
        return await routeRoom(roomID, requiringCompany: companyID)
    }

    func openTeamSpaceSearchResult(_ result: CompanySearchResult) async -> RoomOpenResult {
        guard let matrix = model.liveMatrix else { return .failed }
        let generation = router.claimNavigation()
        let confirmed = await model.openHomeSearchResult(result)
        guard !Task.isCancelled, generation == router.navigationGeneration,
              router.matchesRoute(isTeamSpace: true, companyID: result.companyID),
              model.companyWorkspace.activeCompanyID == result.companyID else { return .superseded }
        guard confirmed else { return .failed }
        return await routeRoom(result.roomID, requiringCompany: result.companyID,
                               message: ChatSearchEventTarget(roomID: result.roomID, eventID: result.eventID,
                                                              threadRootID: result.threadRootID),
                               isCurrent: { model.liveMatrix === matrix && model.homeSearchEligibility().allows(result) })
    }

    func routeFromRootDestination(_ roomID: String) {
        requestRoomOpen(roomID)
    }

    // MARK: Spaces (RD-5)

    /// The person chose a space (the switcher, or Team Space's company
    /// picker inside a company space). A company must be a confirmed
    /// membership: the workspace and the router's scope then move together
    /// (Sol R1 P1 #3). The choice is saved for this account (P1 #6) and the
    /// space's retained chat is reopened if it is no longer loaded (P1 #4).
    @discardableResult
    func chooseSpace(_ scope: SpaceScope) -> Bool {
        let confirmed = model.companyWorkspace.confirmedCompanyIDs
        if let companyID = scope.companyID {
            guard router.spaceSwitchEnabled, confirmed.contains(companyID) else { return false }
            model.companyWorkspace.selectCompany(companyID)
        } else {
            // Switching back to Personal immediately cancels any in-flight S4 onboarding poll.
            model.companyWorkspace.cancelOwnerDmOnboarding()
        }
        router.selectSpace(scope, confirmedCompanyIDs: confirmed)
        router.settleSpaceRestore()
        guard router.spaceScope == scope else { return false }
        if router.spaceSwitchEnabled, let accountID = model.accountScopeID {
            SpaceScopeMemory().save(scope, accountID: accountID)
        }
        reopenDisplayedRetainedRoom()
        return true
    }

    /// Sol R1/R2 P1 #4: Chats' stack for the shown space still names a room
    /// whose conversation is not loaded (another space's room replaced it),
    /// so reopen it. If opening fails early (before `routeRoom`'s own pop path,
    /// e.g. a room removed from the product roster), pop that stack to its root
    /// only if the same account, scope, and retained route still own the request.
    func reopenDisplayedRetainedRoom() {
        guard router.selectedTab == .home, let roomID = router.retainedRoomID(for: .home),
              model.conversation?.roomID != roomID, model.appBotRoomOpening?.roomID != roomID else { return }
        let expectedScope = router.spaceScope
        let expectedCompanyID = router.spaceSwitchEnabled ? expectedScope.companyID : nil
        let expectedAccount = router.accountScopeGeneration
        let request = router.claimNavigation()
        Task {
            guard request == router.navigationGeneration,
                  router.accountScopeGeneration == expectedAccount,
                  router.spaceScope == expectedScope,
                  router.selectedTab == .home,
                  router.retainedRoomID(for: .home) == roomID else { return }
            let result = await routeRoom(
                roomID,
                requiringCompany: expectedCompanyID,
                isCurrent: { [self] in
                    router.accountScopeGeneration == expectedAccount
                        && router.spaceScope == expectedScope
                }
            )
            if result != .opened,
               request == router.navigationGeneration,
               router.accountScopeGeneration == expectedAccount,
               router.spaceScope == expectedScope,
               router.selectedTab == .home,
               router.retainedRoomID(for: .home) == roomID {
                if expectedCompanyID != nil {
                    router.popTeamSpaceToRoot()
                } else {
                    router.popHomeToRoot()
                }
            }
        }
    }

    /// RD-5 (Sol R1/R2 P1 #6): the account's saved space, once per account
    /// scope, after the company directory has answered. A saved company that
    /// is not currently confirmed fails closed to Personal for this launch
    /// without overwriting the saved preference (writes stay in `chooseSpace`).
    /// `Router.restoreSpace` refuses it when anything has navigated since the
    /// scope began (a cold notification, a widget, a tap, search, or chooser).
    func restoreSavedSpace() {
        guard router.spaceRestorePending, router.spaceSwitchEnabled,
              let accountID = model.accountScopeID else { return }
        let workspace = model.companyWorkspace
        switch workspace.phase {
        case .ready: break
        case .hidden:
            router.settleSpaceRestore()
            return
        case .idle, .probing, .unavailable:
            return
        }
        let memory = SpaceScopeMemory()
        let confirmed = workspace.confirmedCompanyIDs
        switch SpaceScopeMemory.restore(storedValue: memory.storedValue(accountID: accountID),
                                        confirmedCompanyIDs: confirmed,
                                        loadingCompanyIDs: workspace.membersLoading) {
        case .wait:
            return
        case .none:
            router.settleSpaceRestore()
        case let .company(scope):
            // The scope moves first; the workspace follows it in the same
            // turn, and not at all when the restore is refused.
            if router.restoreSpace(scope, confirmedCompanyIDs: confirmed), let companyID = scope.companyID {
                workspace.selectCompany(companyID)
            }
        case .failClosed:
            router.settleSpaceRestore()
        }
    }

    /// Workplace's "Create company": converges directly to the owner's CoS DM
    /// when S4 onboarding is eligible (keeping a truthful preparing/retry destination
    /// until readiness), or preserves legacy #general convergence otherwise.
    func createCompany(named name: String) async -> CompanyCreateFailure? {
        let account = model.accountScopeGeneration
        let result = await model.companyWorkspace.createCompany(named: name, showCompany: { companyID in
            guard model.accountScopeGeneration == account else { return false }
            if router.spaceSwitchEnabled, !chooseSpace(.company(id: companyID)) { return false }
            return router.showTeamSpaceRoot(companyID: companyID,
                                            confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs)
        }, open: openOnboardingRoom)
        switch result {
        case let .created(roomID):
            if let roomID, model.accountScopeGeneration == account,
               let company = model.companyWorkspace.activeCompanyID {
                _ = await openRoomAndRoute(roomID, requiringCompany: company,
                                           isCurrent: { model.accountScopeGeneration == account })
            }
            return nil
        case let .failed(failure):
            return failure
        }
    }

    func openOnboardingRoom(companyID: String, roomID: String,
                            isCurrent: @escaping HomeSearchSources.IsCurrent) async -> Bool {
        await openRoomAndRoute(roomID, requiringCompany: companyID, isCurrent: {
            isCurrent() && (!router.spaceSwitchEnabled || router.spaceScope.companyID == companyID)
        })
    }

    /// Messaging slice 2: join the invitation and wait for the joined room
    /// BEFORE calling `openRoomAndRoute` (`router.showHomeRoot()`), so a failed
    /// join stays inline inside the preview sheet with Retry and never triggers
    /// premature sheet dismissal.
    func acceptInviteAndRoute(_ roomID: String) async -> Bool {
        await AppRoot.acceptInviteAndRoute(
            roomID: roomID,
            router: router,
            join: { id, stillCurrent in await model.acceptInvitationAndWait(id, stillCurrent: stillCurrent) },
            route: { id in await openRoomAndRoute(id) }
        )
    }

    func openRoomAndRoute(_ roomID: String, stagedCold: Bool = false,
                                  requiringCompany: String? = nil,
                                  isCurrent: @escaping HomeSearchSources.IsCurrent = { true }) async -> Bool {
        await routeRoom(roomID, stagedCold: stagedCold, requiringCompany: requiringCompany,
                        isCurrent: isCurrent) == .opened
    }

    /// The company a tap started in must still be selected and own the room
    /// before staging, during the open and at navigation.
    func routeRoom(_ roomID: String, stagedCold: Bool = false,
                           requiringCompany: String? = nil,
                           message: ChatSearchEventTarget? = nil,
                           clearsNotifications: Bool = true,
                           isCurrent: @escaping HomeSearchSources.IsCurrent = { true }) async -> RoomOpenResult {
        func fenceHolds() -> Bool {
            guard isCurrent() else { return false }
            guard let requiringCompany else { return true }
            return model.companyWorkspace.isSelected(companyID: requiringCompany, owning: roomID)
        }
        guard !Task.isCancelled, fenceHolds() else { return .superseded }
        // A roster row for an app with no chat yet starts that app's flow (not a company room).
        if let slug = model.startableAppSlug(forRowID: roomID) {
            startAppChat(slug)
            return .failed
        }
        guard let requestedDestination = roomDestination(for: roomID) else { return .failed }
        if teamSpaceGate.landing(routesToTeamSpace: requestedDestination == .teamSpace) == .hidden {
            return landOnHiddenTeamSpace()
        }
        if companyThreads.pending?.focusEventID != nil { companyThreads.pending = nil }
        groupThreads.clearPendingSearchReply()
        let requestedCompanyID = requestedDestination == .teamSpace
            ? model.companyWorkspace.companyID(owning: roomID)
            : nil
        guard prepareRoot(requestedDestination, roomID: roomID, companyID: requestedCompanyID, stagedCold: stagedCold) else {
            return .failed
        }
        // Sol R1 P1 #3: the workspace shows the room's company only once the
        // router has moved to it (a denied, unconfirmed company moves neither).
        if requestedDestination == .teamSpace { model.companyWorkspace.activateCompany(owning: roomID) }
        let request = router.navigationGeneration
        func ownsRoute() -> Bool {
            request == router.navigationGeneration
                && router.matchesRoute(isTeamSpace: requestedDestination == .teamSpace, companyID: requestedCompanyID)
        }
        func stillCurrent() -> Bool {
            !Task.isCancelled && ownsRoute() && fenceHolds()
        }
        let openedRoomID = await model.openRoom(roomID, stillCurrent: stillCurrent)
        guard stillCurrent() else {
            // A newer request owns its own route and conversation.
            if ownsRoute() {
                if let openedRoomID, model.conversation?.roomID == openedRoomID { model.closeConversation() }
                popRoot(requestedDestination)
            }
            return .superseded
        }
        // A room that cannot open lands on its tab's root (S2), warm or cold.
        guard let openedRoomID else {
            popRoot(requestedDestination)
            return .failed
        }

        // Canonical readback is classified again. The caller never supplies a
        // company scope; only the existing company directory can choose it.
        guard let authoritativeDestination = roomDestination(for: openedRoomID) else {
            popRoot(requestedDestination)
            return .failed
        }
        let authoritativeCompanyID = authoritativeDestination == .teamSpace
            ? model.companyWorkspace.companyID(owning: openedRoomID)
            : nil
        // The gate may have closed during the open (another account's scope, a /me answer).
        if teamSpaceGate.landing(routesToTeamSpace: authoritativeDestination == .teamSpace) == .hidden {
            if model.conversation?.roomID == openedRoomID { model.closeConversation() }
            if stagedCold, requestedDestination != .teamSpace { popRoot(requestedDestination) }
            return landOnHiddenTeamSpace()
        }
        if !router.matchesRoute(isTeamSpace: authoritativeDestination == .teamSpace,
                                companyID: authoritativeCompanyID) {
            // The requested tab kept its stack for the switch; it holds nothing now.
            if !stagedCold { popRoot(requestedDestination) }
            guard prepareRoot(authoritativeDestination, roomID: openedRoomID,
                              companyID: authoritativeCompanyID, stagedCold: false) else {
                if model.conversation?.roomID == openedRoomID { model.closeConversation() }
                return .failed
            }
        }
        if authoritativeDestination == .teamSpace { model.companyWorkspace.activateCompany(owning: openedRoomID) }
        if let message, message.roomID == openedRoomID {
            if let rootID = message.threadRootID, authoritativeDestination == .teamSpace {
                companyThreads.pending = CompanyThreadRoute(roomID: openedRoomID, rootID: rootID,
                                                            focusEventID: message.eventID)
            } else if message.threadRootID != nil,
                      model.sharedChatActions(roomID: openedRoomID) == .peopleGroup,
                      let live = model.liveMatrix {
                groupThreads.routeSearchReply(message, session: ObjectIdentifier(live))
            } else {
                model.conversation?.searchTargetEventID = message.eventID
            }
        }
        let alreadyStaged = openRoomID(for: authoritativeDestination, companyID: authoritativeCompanyID) == openedRoomID
        if model.conversation?.roomID == openedRoomID { model.conversation?.openTrace?.markNavigation() }
        // The opened room replaces the shown chat in one path write. A warm
        // switch to the room its tab already shows only selects that tab (no
        // re-push, no jump to latest); a cold-staged room completes through
        // `open`, whose same-room path clears its notifications.
        let keepsShownRoom = alreadyStaged && !stagedCold
        if !keepsShownRoom {
            open(openedRoomID, in: authoritativeDestination, companyID: authoritativeCompanyID)
        }
        if clearsNotifications, !alreadyStaged || keepsShownRoom {
            await LivePushRouting.removeDeliveredNotifications(for: openedRoomID)
        }
        return .opened
    }

    /// The Team Space beta gate for the signed-in account.
    var teamSpaceGate: TeamSpaceBetaGate {
        TeamSpaceBetaGate(betaFeatures: model.betaFeatures)
    }

    /// The redesign's availability check (plan A1). T1: the signed-in
    /// account's beta features are the rollout entitlement (false when
    /// unknown), and RD-7 `.work` additionally requires a live `/me`
    /// `capabilities.account.work_relay` matching `MobileWorkContract.workPhoneID`
    /// with `entitled == true` (fail-closed for public/App Review accounts).
    var redesignGate: RedesignGate {
        let signedIn: Bool = if case .signedIn = model.stage { true } else { false }
        let workRelay = model.mobileWorkStore.capabilities?.account.workRelay
        let negotiatedWorkContract: Int? = (workRelay?.contract == MobileWorkContract.workPhoneID
                                            && workRelay?.entitled == true) ? 1 : nil
        return RedesignGate(signedIn: signedIn, betaFeatures: model.betaFeatures,
                            negotiatedContract: negotiatedWorkContract)
    }

    /// A route into a company room without beta features (REL-B1): a
    /// notification, a room link or a selected company room opens nothing,
    /// since Team Space is hidden; no transcript or composer. It falls back
    /// to Chats at its root, the safe landing for a room that cannot open
    /// (S2), and callers report no error.
    func landOnHiddenTeamSpace() -> RoomOpenResult {
        // showHomeRoot claims navigation, which supersedes in-flight opens.
        if companyThreads.pending != nil { companyThreads.pending = nil }
        router.showHomeRoot()
        return .opened
    }

    func roomDestination(for roomID: String) -> RoomRootDestination? {
        guard let room = model.productRooms().first(where: { $0.id == roomID }) else {
            return nil
        }
        return RoomRootDestination.authoritative(
            roomKind: room.kind,
            classification: model.companyWorkspace.roomClassification(roomID)
        )
    }

    @discardableResult
    func prepareRoot(_ destination: RoomRootDestination,
                     roomID: String,
                     companyID: String? = nil,
                     stagedCold: Bool) -> Bool {
        switch (destination, stagedCold) {
        case (.personal, false):
            router.beginRoomSwitch(to: .home)
            return true
        case (.personal, true):
            router.stageColdRoom(roomID: roomID)
            return true
        case (.teamSpace, false):
            if router.spaceSwitchEnabled {
                guard let companyID else { return false }
                return router.beginCompanyRoomSwitch(
                    companyID: companyID,
                    confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs
                )
            }
            guard router.spaceRouting.allowsTeamSpaceTabSelection else { return false }
            router.beginRoomSwitch(to: .teamSpace)
            return true
        case (.teamSpace, true):
            if router.spaceSwitchEnabled {
                guard let companyID else { return false }
                return router.stageColdTeamSpaceRoom(
                    roomID: roomID,
                    companyID: companyID,
                    confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs
                )
            }
            return router.stageColdTeamSpaceRoom(roomID: roomID, companyID: companyID)
        }
    }

    func open(_ roomID: String, in destination: RoomRootDestination, companyID: String? = nil) {
        switch destination {
        case .personal:
            router.open(roomId: roomID)
        case .teamSpace:
            if router.spaceSwitchEnabled {
                router.openTeamSpace(
                    roomId: roomID,
                    companyID: companyID,
                    confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs
                )
            } else {
                router.openTeamSpace(roomId: roomID, companyID: companyID)
            }
        }
    }

    func openRoomID(for destination: RoomRootDestination, companyID: String? = nil) -> String? {
        switch destination {
        case .personal: router.homeRoomID
        case .teamSpace: router.companyRoomID(for: companyID)
        }
    }

    func popRoot(_ destination: RoomRootDestination) {
        switch destination {
        case .personal: router.popHomeToRoot()
        case .teamSpace: router.popTeamSpaceToRoot()
        }
    }

    func configureRouter() {
        // Only a validated notification calls these: it lands in its chat
        // even if something was presented while it was held.
        router.onValidatedRoom = { roomID in
            dismissPresentationsForPushTap()
            requestRoomOpen(roomID, isPushRoute: true)
        }
        router.onValidatedColdRoom = { roomID in
            dismissPresentationsForPushTap()
            requestRoomOpen(roomID, stagedCold: true, isPushRoute: true)
        }
        router.onOpenCurrentRoom = { roomID in
            model.scrollConversationToLatest()
            Task { await LivePushRouting.removeDeliveredNotifications(for: roomID) }
        }
        router.onOpenApp = { slug in requestAppOpen(slug) }
        router.onUserSelectedTab = { tab in
            // A tab return keeps that tab's stack: its open chat reopens, a
            // root stays the root. It never restores the last chat; only
            // the account scope's launch intent does.
            if let retainedRoomID = router.retainedRoomID(for: tab) {
                requestRoomOpen(retainedRoomID)
            }
        }
        router.dismissPresentation = {
            state.dismissChatPresentationRequest &+= 1
        }
    }

    /// “Start a chat” on a Store row for an app with no room: the app's own
    /// disclosure flow (guest or linked, by its catalog and status), whose
    /// finished chat the `appOnboardingReadyRoomID` handler opens on Home. An
    /// app the phone cannot start keeps the continue-on-computer sheet.
    func startAppChat(_ slug: String) {
        if !model.beginRoomlessAppOnboarding(slug),
           let app = model.appBotPresentation(slug: slug) {
            state.roomlessAppFallback = AppBotContinueRequest(app: app, kind: .setup)
        }
    }

    func requestAppOpen(_ slug: String) {
        let request = router.claimNavigation()
        Task {
            guard request == router.navigationGeneration, router.selectedTab == .home else { return }
            let openedRoomID = await model.openExistingAppBot(slug) {
                request == router.navigationGeneration && router.selectedTab == .home
            }
            guard request == router.navigationGeneration, router.selectedTab == .home else { return }
            if let openedRoomID {
                router.open(roomId: openedRoomID)
            } else if !model.beginRoomlessAppOnboarding(slug),
                      let app = model.appBotPresentation(slug: slug) {
                state.roomlessAppFallback = AppBotContinueRequest(app: app, kind: .setup)
            }
        }
    }

    /// One try of the pending restore intent. The model opens the room and
    /// Router publishes it to Chats' path in the same turn. When nothing can
    /// apply any more, the intent ends and the roster shows.
    func attemptChatRestore() {
        model.discardPreparedChatRestore(keeping: router.chatRestoreIntent?.id)
        let roomID = router.attemptChatRestore(
            hasExplicitRoute: model.appOnboardingReadyRoomID != nil
        ) { entry, intentID, hasExplicitRoute, stillCurrent in
            model.restorePersonalChat(for: entry, intentID: intentID,
                                      hasExplicitRoute: hasExplicitRoute, stillCurrent: stillCurrent)
        }
        if let roomID {
            Task { await LivePushRouting.removeDeliveredNotifications(for: roomID) }
        } else if let intent = router.chatRestoreIntent, router.chatRestoreIsCurrent(intent),
                  case .signedIn = model.stage, !model.personalChatRestoreIsWaiting {
            router.endChatRestore(intent.id)
            model.discardPreparedChatRestore(keeping: nil)
        }
    }

    /// A notification tap goes straight to its conversation: Settings, the
    /// app and legal browsers, app onboarding, the continue-on-computer sheet
    /// and the chat's own sheets close first, also for the room already open.
    func dismissPresentationsForPushTap() {
        AppRoot.dismissPresentationsForPushTap(router: router, model: model, legalLinks: legalLinks)
        state.roomlessAppFallback = nil
    }

    func handlePushRoomIntent(_ roomID: String) {
        dismissPresentationsForPushTap()
        model.prepareForPushRoomIntent(roomID, fromTap: true)
        if router.activeRoomID == roomID {
            router.clearPendingDeepLink()
            model.scrollConversationToLatest()
            Task { await LivePushRouting.removeDeliveredNotifications(for: roomID) }
            return
        }
        let isCold: Bool = if case .signedIn = model.stage { false } else { true }
        router.holdDeepLink(roomID: roomID, cold: isCold)
        validatePendingPush()
    }

    /// The signed-in room list's classification input; nil without an account.
    fileprivate var roomClassificationInput: RoomClassificationInput? {
        guard case .signedIn = model.stage else { return nil }
        let rooms = model.cachedProductRooms()
        return RoomClassificationInput(
            roomIDs: rooms.map(\.id).sorted(),
            typeClaims: rooms.filter(\.claimsConversationType).map(\.id).sorted(),
            revision: model.companyWorkspace.classificationRevision
        )
    }

    /// Registers the rooms and their conversation-type claims with the
    /// company workspace. Idempotent; it bumps the classification revision
    /// only when something changed.
    func reconcileRoomClassification() {
        guard let input = roomClassificationInput else { return }
        model.companyWorkspace.reconcileMatrixRooms(Set(input.roomIDs),
                                                    conversationTypeClaims: Set(input.typeClaims))
    }

    /// `scenePhase` is the caller's: a widget tap routes only while its scene is active.
    func routePendingWidget(scenePhase: ScenePhase) {
        guard scenePhase == .active, model.widgetRosterReady,
              let generation = model.widgetGeneration,
              let action = router.widgetAction(generation: generation, adapter: model.widgetRouteAdapter) else { return }
        if action.navigation == .askAtum, !model.chatListIsAuthoritative,
           !model.chatListHoldExpired, model.liveMatrix?.error == nil { return }
        let target: String? = switch action.navigation {
        case .home: nil
        case let .chat(roomID): roomID
        case .askAtum: model.widgetAtumRoomID
        }
        reconcileRoomClassification()
        guard let landing = router.takeWidgetLanding(action, roomID: target, decide: {
            model.liveMatrix?.roomRosterProvenance == .synced ? pendingRoomDecision($0, rosterSettled: true) : .deny
        }) else { return }

        func focusComposer(roomID: String) {
            if action.navigation == .askAtum, model.conversation?.roomID == roomID {
                model.conversation?.pendingComposerAction = .focus(action.id)
            }
        }
        let targetRoomID: String
        switch landing {
        case .home:
            router.showHomeRoot()
            return
        case let .alreadyOpen(roomID):
            router.dismissAccount()
            focusComposer(roomID: roomID)
            return
        case let .open(roomID): targetRoomID = roomID
        }
        router.dismissAccount()
        let request = router.claimNavigation()
        Task {
            guard request == router.navigationGeneration, model.widgetGeneration == generation else { return }
            let result = await routeRoom(targetRoomID, clearsNotifications: false, isCurrent: {
                model.widgetGeneration == generation && model.canOpenPushedRoom(targetRoomID)
            })
            if result == .opened, router.activeRoomID == targetRoomID { focusComposer(roomID: targetRoomID) }
        }
    }

    func pendingRoomDecision(_ roomID: String, rosterSettled: Bool) -> Router.PendingRoomDecision {
        let destination = roomDestination(for: roomID)
        let awaitsCompanyMembership: Bool
        if router.spaceSwitchEnabled, destination == .teamSpace {
            let phase = model.companyWorkspace.phase
            let workspaceStillLoading = phase != .ready && phase != .hidden
            if let companyID = model.companyWorkspace.companyID(owning: roomID) {
                let confirmed = model.companyWorkspace.confirmedCompanyIDs.contains(companyID)
                let snapshotLoading = model.companyWorkspace.membersLoading.contains(companyID)
                awaitsCompanyMembership = !confirmed && (workspaceStillLoading || snapshotLoading)
            } else {
                awaitsCompanyMembership = workspaceStillLoading
            }
        } else {
            awaitsCompanyMembership = false
        }
        return RoomPushDecision.decide(
            canOpen: model.canOpenPushedRoom(roomID),
            destination: destination,
            awaitsDirectory: model.companyWorkspace.awaitsConversationDirectory(roomID) || awaitsCompanyMembership,
            rosterSettled: rosterSettled
        )
    }

    func validatePendingPush() {
        // The claims are registered before the decision reads them, so a
        // company-typed DM is never classified before its claim is known
        // (a cold notification can validate before the classification task
        // has run).
        guard router.pendingDeepLinkRoomID != nil else { return }
        reconcileRoomClassification()
        // A sync recovery or another room's publication cannot prove this
        // room is absent. Allow immediately, but wait for the tap deadline
        // before denying a missing room or an invite still being joined.
        router.validatePendingDeepLink(
            sessionAndRosterAreReady: model.pushRoutingReady
        ) { pendingRoomDecision($0, rosterSettled: router.pendingDeepLinkRosterHoldExpired) }
    }
}

struct AppRoot: View {
    @State private var model: LiveAppModel
    @State private var reporting = LiveReporting.shared
    @State private var router: Router
    /// S3: the stable references the hosts below take. This body reads the
    /// stage, the launch cover, the consent prompt and its own sheets; nothing
    /// in it reads the room list.
    @State private var shell: RootShell
    @Environment(\.scenePhase) private var scenePhase
    @State private var signInAttempt = SignInAttemptGate()
    /// The Welcome way in that started the running sign-in, so its button
    /// keeps the wait through every busy stage. Nil for re-authentication.
    @State private var signInEntry: SignInEntry?
    @State private var confirmsStatusSignOut = false
    @State private var statusRecoverySheet = false
    @State private var showsColdCaptureHistory = false
    @State private var statusPendingRecoverySave: PendingRecoverySave?
    @State private var statusSavedPendingKey = false
    @State private var statusRecoverySignOutTimedOut = false
    @State private var statusSavedLegacyKey = false
    @State private var statusAllowUnfinishedAfterLegacySave = false
    @State private var statusSignOutError = false
    /// REL-B2: the account whose post-sign-in AI question closed this session
    /// without an answer; it is not presented again until the next launch.
    @State private var aiConsentDismissedAccount: String?
    @State private var appliedAccountScopeGeneration: UInt64?
    /// The account the applied scope belongs to; nil before the first one.
    @State private var appliedAccountScopeID: String?
    private let design: LiveDesign
    @Environment(\.colorScheme) private var scheme

    init(model: LiveAppModel? = nil) {
        let design = model == nil ? LiveCaptureRuntime.shared.design : try! LiveDesign()
        let model = model ?? LiveCaptureRuntime.shared.model
        self.design = design
        _model = State(initialValue: model)
        _router = State(initialValue: model.widgetRouter)
        _shell = State(initialValue: RootShell(model: model, router: model.widgetRouter, design: design))
    }

    var body: some View {
        withRootAlertsAndAccountBindings(
            withRootSheetPresentations(
                withRootLifecycleBindings(
                    withWidgetAndCaptureBindings(
                        withRootEnvironment(stageContent)
                    )
                )
            )
        )
    }

    @ViewBuilder
    private var stageContent: some View {
        ZStack {
            design.color("ground", scheme: scheme).ignoresSafeArea()
            switch model.stage {
            case .booting:
                S6BootWait(design: design)
            case let .signedOut(notice):
                S6WelcomeScreen(design: design,
                                presentation: signInAttempt.isInProgress
                                    ? .busy : (notice?.welcomePresentation ?? .idle),
                                busyEntry: signInEntry,
                                onSignIn: beginSignIn,
                                onOpenLegal: openLegal,
                                usageDataEnabled: reporting.usageDataEnabled,
                                setUsageDataEnabled: { reporting.setUsageDataEnabled($0) })
                // REL-DEL: a signed-out deletion receipt's progress.
                .accountDeletionReceiptEntry(design: design)
            case .authorizingMatrix, .preparingDevice, .authorizingDomain:
                S6WelcomeScreen(design: design, presentation: .busy, busyEntry: signInEntry,
                                onSignIn: { _ in }, onOpenLegal: openLegal,
                                usageDataEnabled: reporting.usageDataEnabled,
                                setUsageDataEnabled: { reporting.setUsageDataEnabled($0) })
            case let .domainRequired(notice):
                S6StatusScreen(design: design, kind: .domain(notice),
                               busy: signInAttempt.isInProgress,
                               retry: beginDomainSignIn, signOut: beginStatusSignOut)
            case let .signedIn(account):
                if router.pendingDeepLinkIsCold {
                    // A cold notification holds the boot screen no longer
                    // than a launch restore. Past it the shell mounts at its
                    // roster; the notification stays held and the mounted
                    // shell's validation still routes it once it is known.
                    S6BootWait(design: design)
                        .task {
                            do { try await Task.sleep(for: Router.coldDeepLinkHold) } catch { return }
                            router.releaseColdDeepLinkHold()
                        }
                } else {
                    // W4-V2: launch keeps the boot screen up while the last
                    // chat can still be restored, so the person lands
                    // straight in it instead of seeing the roster first.
                    let coversLaunch = router.chatRestoreIntent?.entry == .launch
                        && router.coversChatsRootForRestore
                    // REL-B2: the third-party AI question, once per account,
                    // only after sign-in has succeeded and the launch cover is
                    // gone. It never gates the shell: both answers close it.
                    // Finalize (c): it waits for the account's copy (Matrix
                    // account data), so an answer given on another device is
                    // never asked again; after 8 s the device cache decides.
                    let asksAIConsent = (!coversLaunch && AIProviderConsentPolicy.promptsAfterSignIn(
                        model.aiProviderConsent,
                        dismissedThisSession: aiConsentDismissedAccount == account.matrixUserID,
                        accountRecordSettled: model.aiProviderConsentSettled))
                        || model.aiConsentPromptRequested
                    SignedInShell(shell: shell, account: account)
                        // ML5: another own device's emoji request, as one quiet banner.
                        .deviceVerificationRequests(
                            design: design, actions: shell.securityActions,
                            ready: model.liveMatrix?.hasCompletedInitialSync == true)
                        .accessibilityHidden(coversLaunch)
                        .overlay {
                            if coversLaunch { S6BootWait(design: design) }
                        }
                        .task(id: account.matrixUserID) {
                            try? await Task.sleep(for: .seconds(8))
                            guard !Task.isCancelled else { return }
                            model.settleAIProviderConsent()
                        }
                        .atumSheet(isPresented: Binding(get: { asksAIConsent }, set: { presented in
                            // Closed without an answer: wait for the next launch.
                            if !presented {
                                model.dismissAIProviderConsentPrompt()
                                if model.aiProviderConsent == nil {
                                    aiConsentDismissedAccount = account.matrixUserID
                                }
                            }
                        })) {
                            AIProviderConsentSheet(design: design) { model.setAIProviderConsent($0) }
                        }
                }
            case .recoveryRequired, .unavailable:
                if model.launchSessionExpired {
                    S6StatusScreen(design: design, kind: .expired,
                                   busy: signInAttempt.isInProgress,
                                   retry: beginSignInAgain, signOut: beginStatusSignOut)
                } else {
                    S6StatusScreen(design: design, kind: .cannotConnect,
                                   busy: signInAttempt.isInProgress,
                                   retry: {
                                       guard signInAttempt.begin() else { return }
                                       Task {
                                           let needsConfirmation = await model.retryFromStatus()
                                           signInAttempt.finish(signInOutcome)
                                           if needsConfirmation { beginStatusSignOut() }
                                       }
                                   },
                                   signOut: beginStatusSignOut)
                }
            }
        }
    }

    private func withRootEnvironment<Content: View>(_ content: Content) -> some View {
        content
            .foregroundStyle(design.color("ink", scheme: scheme))
            .tint(design.color("ink", scheme: scheme))
            .atumDesign(design)
            // The account's beta features for every Store under the shell (W4-Z2).
            .environment(\.atumBetaFeatures, model.betaFeatures)
            // REL-B2 / OPT-3: propagate third-party AI provider consent to every
            // assistant management surface under the shell (persona, handle,
            // routines, model picker, Desk).
            .environment(\.atumAIProviderConsentAllowed,
                         AIProviderConsentPolicy.allowsAssistantContent(model.aiProviderConsent))
            .environment(\.atumAllowAIProviderConsent, { model.setAIProviderConsent(.allowed) })
            // REQ-APPLE-INTEGRATIONS-01 Wave 3: the Apple rows, card and sheets
            // exist only while `AppleSourcesFeatureFlag` is on (never in Release).
            .environment(\.atumAppleSources, model.appleSources.isFeatureEnabled ? model.appleSources : nil)
            // REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01 B-S2: Gmail / Calendar
            // approval cards, beta accounts only until the surface ships to all.
            .environment(\.atumGoogleProposals, model.betaFeatures ? model.googleProposalsStore : nil)
            // Never nil while signed in: before delivery attaches it reads the
            // owner's recordings from this iPhone, or says they are locked.
            .environment(\.voiceCaptureSettings, model.voiceCaptureHistory)
            .focusEffectDisabled()
    }

    private func withWidgetAndCaptureBindings<Content: View>(_ content: Content) -> some View {
        content
            .onOpenURL { url in
                if let route = WidgetRoute(url: url) {
                    model.holdWidgetActivation(.route(route))
                    routePendingWidget()
                } else if let id = CaptureStopURL.captureID(from: url), let controller = model.captureController {
                    Task { await controller.stopAndSend(captureID: id, trigger: .islandCompactTap) }
                } else if CaptureStopURL.statusCaptureID(from: url) != nil {
                    model.openVoiceCaptureSettings()
                }
            }
            .onChange(of: widgetRouteInput) { _, _ in routePendingWidget() }
            .onChange(of: model.stage) { _, stage in
                if case .signedOut = stage { router.cancelWidgetAction(reason: .signedOut) }
            }
            .background {
                CaptureOverlayHost(model: model, router: router, design: design)
            }
            .background { DiagnosticScreenReader(router: router, model: model) }
    }

    private func withRootLifecycleBindings<Content: View>(_ content: Content) -> some View {
        content
            .task {
                shell.configureRouter()
                LiveRemoteNotificationRelay.shared.attach(
                    onToken: { token in Task { await model.receiveRemoteNotificationToken(token) } },
                    onFailure: { error in model.remoteNotificationRegistrationFailed(error) },
                    onRoomIntent: { roomID in router.receivePushIntent(roomID: roomID) }
                )
                LiveRemoteNotificationRelay.shared.presents = { model.presentsNotification(roomID: $0) }
                LiveRemoteNotificationRelay.shared.update(screen: router.pushScreen)
                model.appLanguage = design.locale
                model.configureCompanyWorkspace(copy: CompanyCopy(design: design))
                // The scene phase reaches the model through the relay, so this
                // body never depends on it.
                model.observeScenePhase()
                await model.bootstrap()
            }
            .onChange(of: router.pushIntentGeneration, initial: true) { _, _ in
                guard let roomID = router.latestPushIntentRoomID else { return }
                shell.handlePushRoomIntent(roomID)
            }
            .onChange(of: router.pushScreen, initial: true) { _, screen in
                LiveRemoteNotificationRelay.shared.update(screen: screen)
            }
            .onChange(of: PushValidationSignal(
                pushRoutingReady: model.pushRoutingReady,
                classificationRevision: model.companyWorkspace.classificationRevision
            )) { old, new in
                if new.shouldPreparePushRoom(after: old), let roomID = router.pendingDeepLinkRoomID {
                    model.prepareForPushRoomIntent(roomID)
                }
                shell.validatePendingPush()
            }
            .task(id: PushRosterHoldKey(roomID: router.pendingDeepLinkRoomID,
                                        intent: router.pushIntentGeneration, account: model.accountScopeID)) {
                guard let roomID = router.pendingDeepLinkRoomID, model.accountScopeID != nil else { return }
                let intent = router.pushIntentGeneration
                do { try await Task.sleep(for: Router.pushRosterHold) } catch { return }
                guard !Task.isCancelled, intent == router.pushIntentGeneration else { return }
                router.expirePendingDeepLinkRosterHold(roomID: roomID)
                shell.validatePendingPush()
            }
            .onChange(of: model.captureSetupRequest, initial: true) { _, request in
                guard request > 0 else { return }
                if case .booting = model.stage {
                    showsColdCaptureHistory = true
                } else {
                    router.presentCaptureSetup(request: request)
                }
            }
            .onChange(of: model.captureChatRequest) { _, request in
                guard let request else { return }
                router.dismissAccount()
                shell.requestRoomOpen(request.roomID)
            }
            // Room classification runs whether or not the shell is mounted: a cold
            // notification is validated behind the boot screen, before the shell.
            // It reads the room list in its own body (S3), not in this one.
            .background { RoomClassificationObserver(shell: shell) }
            .onChange(of: CompanyMembershipReconciliationKey(
                phase: model.companyWorkspace.phase,
                retainedCompanyIDs: model.companyWorkspace.retainedCompanyIDs,
                confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs,
                membersLoading: model.companyWorkspace.membersLoading
            )) { _, key in
                if router.spaceSwitchEnabled, key.phase == .ready || key.phase == .hidden || key.phase == .unavailable {
                    let openCompanyRoom = router.teamSpaceRoomID
                    let wasCompany = router.spaceScope.isCompany
                    router.reconcileSpaceScope(confirmedCompanyIDs: key.retainedCompanyIDs)
                    if wasCompany, !router.spaceScope.isCompany {
                        AccessibilityNotification.Announcement(
                            RedesignCopy.text(.spaceMembershipRevokedFallback, design: design)).post()
                    }
                    if router.teamSpaceRoomID == nil, let openCompanyRoom,
                       model.conversation?.roomID == openCompanyRoom
                           || model.appBotRoomOpening?.roomID == openCompanyRoom {
                        model.closeConversation()
                    }
                    // Sol R1 P1 #4: back in Personal, its retained chat loads.
                    if wasCompany, !router.spaceScope.isCompany { shell.reopenDisplayedRetainedRoom() }
                }
                if router.pendingDeepLinkRoomID != nil {
                    shell.validatePendingPush()
                }
            }
    }

    private func withRootSheetPresentations<Content: View>(_ content: Content) -> some View {
        content
            .coldCaptureHistory(isPresented: $showsColdCaptureHistory, design: design, model: model.voiceCaptureHistory)
            .atumFullScreenCover(item: Bindable(shell.legalLinks).presented) { page in
                SafariView(url: page.url).ignoresSafeArea()
            }
            .atumFullScreenCover(item: Binding(
                get: { model.appContentPage },
                set: { if $0 == nil { model.dismissAppContent() } }
            )) { page in
                // REL-B4: a third-party app's own terms page, in the browser that
                // never reaches a checkout (`LinkPolicy.appContentDecision`). App
                // routes open in the chat's page sheet (`ChatScreen.appPageSheet`).
                AppContentBrowser(url: page.url, design: design) { model.dismissAppContent() }
                    .ignoresSafeArea()
            }
            .atumSheet(item: Binding(
                get: { model.appOnboarding },
                set: { if $0 == nil { model.cancelAppOnboarding() } }
            )) { item in
                AppOnboardingSheet(
                    presentation: model.appOnboarding ?? item,
                    design: design,
                    start: model.continueAppOnboarding,
                    retry: model.retryAppOnboarding,
                    update: model.updateAppIntake,
                    submit: model.submitAppIntake,
                    dismiss: model.cancelAppOnboarding
                )
                .atumDesign(design)
            }
            .atumSheet(item: Bindable(shell.state).roomlessAppFallback) { request in
                ContinueOnMacSheet(request: request, design: design) {
                    shell.state.roomlessAppFallback = nil
                }
                .atumDesign(design)
            }
            .atumSheet(isPresented: $statusRecoverySheet, onDismiss: {
                let allowUnfinished = statusAllowUnfinishedAfterLegacySave
                statusAllowUnfinishedAfterLegacySave = false
                guard statusSavedLegacyKey else { return }
                statusSavedLegacyKey = false
                Task { await performStatusSignOut(confirmedRecoverySaved: true, allowUnfinishedRecovery: allowUnfinished) }
            }) {
                RecoveryKeySheet(design: design, mode: .saveBeforeSignOut,
                                 load: {
                                     model.currentRecoveryKey().map(RecoveryKeyLoadResult.value)
                                         ?? .unavailable
                                 },
                                 primary: {
                                     model.markRecoveryKeySaved()
                                     statusSavedLegacyKey = true
                                     return true
                                 })
            }
            .atumSheet(item: $statusPendingRecoverySave, onDismiss: {
                guard statusSavedPendingKey else { return }
                statusSavedPendingKey = false
                if model.statusRequiresRecoverySave { statusRecoverySheet = true }
                else { Task { await performStatusSignOut() } }
            }) { pending in
                if let security = shell.securityActions {
                    NavigationStack {
                        RecoveryKeySaveView(design: design, id: pending.id, actions: security,
                                            mode: .beforeSignOut(signOut: {
                                                statusSavedPendingKey = true
                                                return true
                                            }),
                                            onSaved: {},
                                            close: { statusPendingRecoverySave = nil },
                                            keepRecoveryAndSignOut: { await model.signOutKeepingRecovery(pending.id) })
                    }
                    .atumDesign(design)
                }
            }
    }

    private func withRootAlertsAndAccountBindings<Content: View>(_ content: Content) -> some View {
        content
            .confirmationDialog(
                design.text("src.matrix.mobile-copy.mobilePhoneCopy.signOutTitle"),
                isPresented: $confirmsStatusSignOut,
                titleVisibility: .visible
            ) {
                Button(design.text("desktop.dm.signOut"), role: .destructive) {
                    Task { await performStatusSignOut() }
                }
                Button(design.text("src.matrix.chat-copy.copies.cancel")) {}
            } message: {
                Text(design.text("src.matrix.mobile-copy.mobilePhoneCopy.signOutBody"))
            }
            .recoverySignOutTimeoutAlert(design: design, isPresented: $statusRecoverySignOutTimedOut,
                                        wait: { Task { await performStatusSignOut() } }, signOut: {
                if model.statusRequiresRecoverySave {
                    statusAllowUnfinishedAfterLegacySave = true
                    statusRecoverySheet = true
                } else {
                    Task { await performStatusSignOut(allowUnfinishedRecovery: true) }
                }
            })
            .alert(design.text("src.matrix.chat-copy.copies.errorGeneric"),
                   isPresented: $statusSignOutError) {
                Button(design.text("src.matrix.chat-copy.copies.retry")) { beginStatusSignOut() }
                Button(design.text("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
            }
            .onChange(of: model.appOnboardingReadyRoomID) { _, roomID in
                guard roomID != nil, let canonical = model.consumeAppOnboardingReadyRoom() else { return }
                Task { _ = await shell.openRoomAndRoute(canonical) }
            }
            .onChange(of: model.accountScopeGeneration, initial: true) { _, _ in
                guard appliedAccountScopeGeneration != model.accountScopeGeneration else { return }
                appliedAccountScopeGeneration = model.accountScopeGeneration
                // Only a scope that replaces a signed-in account discards its
                // routes. The first account after none keeps a notification
                // tapped while booting; each scope then reopens its last chat.
                let replacesAccount = appliedAccountScopeID != nil
                if replacesAccount { showsColdCaptureHistory = false }
                appliedAccountScopeID = model.accountScopeID
                router.applyAccountScope(replacesAccount: replacesAccount)
            }
            // A listing hire belongs to the account it was picked under: a new
            // (or no) account lets it go, mid-hire included.
            .onChange(of: model.listingHireAccount, initial: true) { _, account in
                shell.listingHire.accountChanged(to: account)
            }
    }

    private func beginSignIn(_ entry: SignInEntry) {
        guard signInAttempt.begin() else { return }
        signInEntry = entry
        Task {
            await model.signIn(entry: entry)
            signInAttempt.finish(signInOutcome)
            signInEntry = nil
        }
    }

    private func beginSignInAgain() {
        if model.statusRequiresRecoverySave {
            beginStatusSignOut()
            return
        }
        guard signInAttempt.begin() else { return }
        Task {
            await model.signInAgain()
            signInAttempt.finish(signInOutcome)
        }
    }

    private func beginDomainSignIn() {
        guard !model.signOutInProgress, signInAttempt.begin() else { return }
        Task {
            await model.continueDomainSignIn()
            signInAttempt.finish(signInOutcome)
        }
    }

    private var signInOutcome: SignInAttemptGate.Outcome {
        switch model.stage {
        case .signedIn:
            .succeeded
        case let .signedOut(notice):
            notice == .cancelled ? .cancelled : .failed
        case let .domainRequired(notice):
            notice == .cancelled ? .cancelled : .failed
        default:
            .failed
        }
    }

    private func openLegal(_ url: URL) {
        shell.legalLinks.open(url.absoluteString)
    }

    private func beginStatusSignOut() {
        guard !signInAttempt.isInProgress, !model.signOutInProgress else { return }
        if model.statusRequiresRecoverySave {
            statusRecoverySheet = true
        } else {
            confirmsStatusSignOut = true
        }
    }

    private func performStatusSignOut(confirmedRecoverySaved: Bool = false, allowUnfinishedRecovery: Bool = false) async {
        switch await model.signOutFromStatus(confirmedRecoverySaved: confirmedRecoverySaved,
                                            allowUnfinishedRecovery: allowUnfinishedRecovery) {
        case .signedOut: break
        case .interrupted(.pendingSave(let id)): statusPendingRecoverySave = PendingRecoverySave(id: id)
        case .interrupted(.operationTimedOut): statusRecoverySignOutTimedOut = true
        case .failed: statusSignOutError = model.stage != .domainRequired(.phoneApprovalCleanupRequired)
        }
    }

    static func rosterSnapshot(from rooms: [LiveProductRoom],
                               founderRoomID: String? = nil) -> RosterSnapshot {
        var projectedRooms = [RosterProjection.Room]()
        var assistants = [RosterProjection.Assistant]()
        var apps = [RosterProjection.App]()
        for (index, room) in rooms.enumerated() {
            switch room.kind {
            case .agent where room.isAppBotRoom || room.id.hasPrefix("app:"):
                let appID = room.id.hasPrefix("app:") ? String(room.id.dropFirst(4)) : room.id
                projectedRooms.append(.init(id: room.id, kind: .app(appID: appID),
                                            latestEventAt: room.latestEventAt,
                                            isFavourite: room.isPinned))
                apps.append(.init(id: appID, rosterOrder: index,
                                  conversationRoomID: room.canOpen ? room.id : nil,
                                  hasChat: !room.awaitsStart))
            case .agent:
                // A room classified as an assistant chat must stay visible even
                // if `/agents` did not carry its metadata. The fallback keeps
                // the room's own ID and sorts it after the server's agents.
                let assistant = room.assistant
                    ?? LiveProductAssistantMetadata(id: room.id, isDefault: false, order: .max)
                projectedRooms.append(.init(id: room.id, kind: .assistant(agentID: assistant.id),
                                            latestEventAt: room.latestEventAt,
                                            isFavourite: room.isPinned))
                assistants.append(.init(id: assistant.id,
                                        conversationRoomID: room.canOpen ? room.id : nil,
                                        isPrimary: assistant.isDefault,
                                        agentOrder: assistant.order))
            case .people:
                projectedRooms.append(.init(id: room.id, kind: .person,
                                            membership: room.isInvitation ? .invited : .joined,
                                            latestEventAt: room.latestEventAt,
                                            isFavourite: room.isPinned,
                                            isLowPriority: room.isLowPriority))
            case .group:
                projectedRooms.append(.init(id: room.id, kind: .group,
                                            membership: room.isInvitation ? .invited : .joined,
                                            latestEventAt: room.latestEventAt,
                                            isFavourite: room.isPinned,
                                            isLowPriority: room.isLowPriority))
            }
        }
        return RosterSnapshot(rooms: projectedRooms, assistants: assistants, apps: apps,
                              founderRoomID: founderRoomID)
    }

    /// The root presentations a notification tap closes (`RootShell`
    /// adds its own continue-on-computer sheet). App onboarding is cancelled
    /// only while its sheet is up. `dismissPresentation` asks the chat and
    /// Home to close their own sheets.
    static func dismissPresentationsForPushTap(router: Router, model: LiveAppModel,
                                               legalLinks: ChatLinkRouter) {
        if !router.accountBlocksPushDismissal && !model.signOutInProgress {
            router.dismissAccount()
        }
        router.dismissSpaceSwitcher()
        if model.appContentPage != nil { model.dismissAppContent() }
        if legalLinks.presented != nil { legalLinks.presented = nil }
        if model.appOnboarding != nil { model.cancelAppOnboarding() }
        router.dismissPresentation()
    }

    static func acceptInviteAndRoute(
        roomID: String,
        router: Router,
        join: @escaping @MainActor (_ roomID: String, _ stillCurrent: @escaping @MainActor () -> Bool) async -> Bool,
        route: @escaping @MainActor (String) async -> Bool
    ) async -> Bool {
        let startGeneration = router.navigationGeneration
        let startTab = router.selectedTab
        let stillCurrent: @MainActor () -> Bool = {
            !Task.isCancelled && router.navigationGeneration == startGeneration && router.selectedTab == startTab
        }
        guard await join(roomID, stillCurrent), stillCurrent() else { return false }
        return await route(roomID)
    }

    private var widgetRouteInput: WidgetRouteInput {
        WidgetRouteInput(
            widgetArrival: router.widgetArrival,
            isSceneActive: scenePhase == .active,
            widgetGeneration: model.widgetGeneration,
            widgetRosterReady: model.widgetRosterReady,
            chatListIsAuthoritative: model.chatListIsAuthoritative,
            chatListHoldExpired: model.chatListHoldExpired,
            pushRoutingReady: model.pushRoutingReady,
            classificationRevision: model.companyWorkspace.classificationRevision
        )
    }

    private func routePendingWidget() {
        shell.routePendingWidget(scenePhase: scenePhase)
    }
}

/// The capture window's anchor. Its request lists the capture destinations,
/// which are found among the joined rooms, so it is read here (S3) and not in
/// `AppRoot.body`.
private struct CaptureOverlayHost: View {
    let model: LiveAppModel
    let router: Router
    let design: LiveDesign

    var body: some View {
        CaptureOverlayAnchor(request: request)
            .onChange(of: router.spaceScope) { previous, current in
                // Retire the personal setup ID even if the user returns to
                // Personal before the outstanding profile read finishes.
                guard !previous.isCompany, current.isCompany,
                      let controller = model.captureController, let attention = controller.attention,
                      attention.reason == .needsSetup || attention.reason == .microphoneUndetermined else { return }
                controller.dismissAttention()
            }
    }

    private var request: CaptureOverlayAnchor.Request? {
        guard let controller = model.captureController else { return nil }
        switch model.stage {
        case .recoveryRequired, .unavailable:
            return nil
        default:
            break
        }
        let scope = router.spaceScope
        let needsAIConsent = !AIProviderConsentPolicy.allowsAssistantContent(model.aiProviderConsent)
        return .init(
            state: controller.state,
            uploadFraction: VoiceCaptureStatusPresentation.liveUploadFraction(
                state: controller.state, attempt: model.liveCaptureUploadAttempt,
                measurement: model.liveCaptureUploadMeasurement),
            attention: controller.attention,
            revealToken: controller.revealToken,
            controller: controller,
            design: design,
            destinations: model.captureDestinations(in: scope),
            selectedDestination: model.selectedCaptureDestination(in: scope),
            onSelectDestination: { [weak model, weak router] assistantUserID in
                guard let model, let router else { return }
                model.selectCaptureDestination(assistantUserID, in: router.spaceScope)
            },
            onStartOrRevealFromApp: { [weak model, weak router] in
                guard let model, let router else { return }
                _ = await model.startVoiceCaptureFromApp(in: router.spaceScope)
            },
            onAllowMicrophone: { [weak model] attentionID in
                await model?.allowCaptureMicrophoneInPlace(attentionID: attentionID)
            },
            needsAIConsent: needsAIConsent,
            onPreflightSetup: { [weak model] attentionID in
                await model?.preflightCaptureSetup(attentionID: attentionID) ?? .unknown
            },
            onCompleteUnifiedSetup: { [weak model] attentionID, shown in
                await model?.completeUnifiedCaptureSetup(attentionID: attentionID, shown: shown,
                                                         disclosedAI: needsAIConsent) ?? .failed
            },
            onOpenChat: { [weak model] destination in
                model?.openCaptureChat(roomID: destination.roomID)
            },
            onOpenVoiceCaptureSettings: { [weak model] in
                model?.openVoiceCaptureSettings()
            },
            onOpenSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        )
    }
}

/// Classifies the signed-in room list (S3). An invisible leaf, mounted beside
/// the stage content whether or not the shell is: its body, not `AppRoot`'s,
/// reads the rooms, and it shares the model's one build of them.
private struct RoomClassificationObserver: View {
    let shell: RootShell
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let scenePhase = scenePhase
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: shell.roomClassificationInput) {
                shell.reconcileRoomClassification()
                shell.validatePendingPush()
                shell.routePendingWidget(scenePhase: scenePhase)
                shell.attemptChatRestore()
            }
            .onChange(of: shell.model.liveMatrix?.roomPublication) { _, _ in
                if shell.router.pendingDeepLinkRoomID != nil { shell.validatePendingPush() }
            }
    }
}

/// The S2 signed-in shell. Each tab keeps an independent navigation path;
/// Home still pushes S1's chat; Store and Workplace are distinct roots,
/// while Account keeps its existing avatar-triggered sheet. Its body reads
/// the router and a few model flags, never the room list (S3).
private struct SignedInShell: View {
    let shell: RootShell
    let account: LiveAccountSummary

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }
    private var companyThreads: CompanyThreadsCoordinator { shell.companyThreads }

    // A replacement client can finish its /me probe between two SwiftUI updates.
    // Include the generation so an uninterrupted true gate still rebinds the new account.
    private var workTabGeneration: UInt64? {
        guard router.spaceScope == .personal, shell.redesignGate.drawsWorkTab(
            teamSpaceTabShown: !shell.teamSpaceGate.isHidden && !router.spaceSwitchEnabled,
            space: router.spaceScope.redesignSpace
        ) else { return nil }
        return model.mobileWorkStore.accountGeneration
    }

    var body: some View {
        RootTabsHost(shell: shell, account: account)
            .environment(\.showsConnectionGlyph, model.showsConnectionGlyph)
            .environment(\.protonTopUp, model.protonTopUp)
            .environment(\.domainLoadRevision, model.domainLoadRevision)
            // W4-AK2: the place icon beside each assistant's name.
            .environment(\.assistantPlaces, model.assistantPlaceReads)
            .background { ShellRosterObserver(shell: shell) }
            .onDisappear { shell.assistantActivity.stopAll() }
            // The hold is bounded: past it the roster shows and the intent ends.
            .task(id: router.chatRestoreIntent?.id) {
                guard let intent = router.chatRestoreIntent else { return }
                do { try await Task.sleep(for: Router.chatRestoreHold(for: intent.entry)) } catch { return }
                router.endChatRestore(intent.id)
                model.discardPreparedChatRestore(keeping: router.chatRestoreIntent?.id)
            }
            .onChange(of: router.homePath.count) { _, count in
                if count == 0 { router.didPopHomeRoom() }
            }
            .onChange(of: router.teamSpacePath.count) { _, count in
                if count == 0 { router.didPopTeamSpaceRoom() }
            }
            // Only the popped room's conversation or joining app-bot closes: a
            // nil published while another room was being opened never closes it.
            .onChange(of: router.homeRoomID) { poppedRoomID, roomID in
                if roomID == nil, router.matchesRoute(isTeamSpace: false, companyID: nil),
                   let poppedRoomID,
                   model.conversation?.roomID == poppedRoomID
                       || model.appBotRoomOpening?.roomID == poppedRoomID {
                    model.closeConversation()
                }
            }
            .onChange(of: router.teamSpaceRoomID) { poppedRoomID, roomID in
                if roomID == nil, router.isViewingCompanyChats {
                    if companyThreads.pending?.focusEventID != nil { companyThreads.pending = nil }
                    if let poppedRoomID,
                       model.conversation?.roomID == poppedRoomID
                           || model.appBotRoomOpening?.roomID == poppedRoomID {
                        model.closeConversation()
                    }
                }
            }
            // REL-B1: beta features turned off (another account, a /me answer)
            // take an open company room off the screen and Team Space out of the
            // bar; turned on, the tab returns on the next render.
            .onChange(of: model.betaFeatures, initial: true) { _, _ in
                let teamSpaceGate = shell.teamSpaceGate
                if teamSpaceGate.closesOpenRoom(teamSpaceRoomID: router.teamSpaceRoomID) {
                    if let roomID = router.teamSpaceRoomID, model.conversation?.roomID == roomID {
                        model.closeConversation()
                    }
                    router.popTeamSpaceToRoot()
                }
                let wasCompany = router.spaceScope.isCompany
                router.setTeamSpaceHidden(teamSpaceGate.isHidden)
                if wasCompany, !router.spaceScope.isCompany { shell.reopenDisplayedRetainedRoom() }
            }
            // RD-5: avatar space switching for a signed-in beta account only
            // (`RedesignGate`, `.spaceSwitch`); everyone else keeps today's
            // Team Space tab, and turning it off returns to Personal.
            .onChange(of: shell.redesignGate.isAvailable(.spaceSwitch, space: .personal), initial: true) { _, on in
                let wasCompany = router.spaceScope.isCompany
                router.setSpaceSwitchEnabled(on)
                if wasCompany, !router.spaceScope.isCompany { shell.reopenDisplayedRetainedRoom() }
            }
            // RD-7 / REQ-SPACE-WORK-SPLIT-01: personal Work tab stays strictly
            // dark until `RedesignGate` enables `.work`, and never appears in a
            // company space or alongside the legacy Team Space tab.
            .onChange(of: workTabGeneration, initial: true) { _, generation in
                let on = generation != nil
                router.setWorkTabEnabled(on)
                model.syncWorkWebAccess(enabled: on)
                if !on { model.mobileWorkStore.closeThread() }
            }
            // Catch an access change between publishSignedIn and mounting the
            // shell, without dispatching a second initial /me request.
            .onChange(of: model.betaFeatures && model.accountConnection != .offline, initial: true) { _, enabled in
                if enabled || model.mobileWorkStore.accountID != nil || model.workMobileSyncStore.accountID != nil {
                    model.syncMobileWorkAccess()
                }
            }
            // A Work route carries the old phone's host and thread identifiers.
            .onChange(of: model.mobileWorkStore.accountGeneration) { _, _ in
                if !router.workPath.isEmpty { router.workPath = NavigationPath() }
            }
            // RD-5 (Sol R1 P1 #6): the account's saved space, once per scope.
            .onChange(of: SpaceRestoreKey(
                epoch: router.spaceRestoreEpoch,
                enabled: router.spaceSwitchEnabled,
                phase: model.companyWorkspace.phase,
                confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs,
                membersLoading: model.companyWorkspace.membersLoading
            ), initial: true) { _, _ in
                shell.restoreSavedSpace()
            }
            .onChange(of: model.companyLeftToken) { _, _ in
                if CompanyRoomRemovalFence.closes(
                    openRoomID: router.teamSpaceRoomID,
                    removedRoomIDs: model.companyLeftRooms
                ) {
                    router.popTeamSpaceToRoot()
                }
            }
    }
}

/// The roster's side effects that must run whichever tab is selected (S3):
/// assistant typing, a held notification, a pending chat restore, the share
/// sheet's rooms and the notification extension's faces. An invisible leaf, so
/// its body (not the shell's) re-runs when the rows change.
private struct ShellRosterObserver: View {
    let shell: RootShell

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }

    var body: some View {
        let read = shell.home.value
        let activityKey = shell.homeActivityKey(rows: read.home.rows)
        let rooms = model.cachedProductRooms()
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: activityKey) {
                guard !Task.isCancelled else { return }
                shell.assistantActivity.watch(activityKey, session: model.liveMatrix)
            }
            .task(id: read.roster) {
                shell.validatePendingPush()
                shell.attemptChatRestore()
            }
            // A pending restore retries under the same intent ID whenever an
            // input it reads changes.
            .onChange(of: ChatRestoreSignals(
                intentID: router.chatRestoreIntent?.id,
                matrixReady: model.personalChatRestoreMatrixReady,
                roomPublication: model.personalChatRestoreRoomPublication,
                claimRevision: model.personalChatRestoreRevision,
                hasAgentRoster: model.hasPersonalChatAgentRoster,
                classificationRevision: model.companyWorkspace.classificationRevision,
                preparedTimeline: model.preparedChatRestoreTimeline,
                waiting: model.personalChatRestoreIsWaiting
            ), initial: true) { _, _ in shell.attemptChatRestore() }
            .onChange(of: [router.homeRoomID, router.teamSpaceRoomID].compactMap { $0 }
                .filter { model.roomRouteIsUnavailable($0) }) { _, removed in
                for roomID in removed { router.removeUnavailableRoom(roomID) }
            }
            .onChange(of: model.shareIntakeInput(rooms: rooms), initial: true) { _, input in
                model.updateShareIntake(input)
            }
            // Communication notifications: what only the app knows about a room
            // (assistant/app faces, Team Space names and logos) for the extension.
            .task(id: NotificationRoomPublisher.input(ownUserID: model.notificationOwnUserID,
                                                      rooms: rooms,
                                                      workspace: model.companyWorkspace)) {
                guard let input = NotificationRoomPublisher.input(ownUserID: model.notificationOwnUserID,
                                                                  rooms: rooms,
                                                                  workspace: model.companyWorkspace) else { return }
                // Coalesce bursts of roster updates into one write.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await NotificationRoomPublisher.publish(input, design: design) { uri, side in
                    await model.avatarThumbnail(uri: uri, pixelSide: side)
                }
            }
    }
}

/// The tab bar (S3). Its body reads only what the bar itself shows: which tabs
/// exist, Team Space's badge, the voice mark's state and the bottom
/// accessory. Each tab's content is a host that reads the model in its own
/// body; the mark's destinations are read by `VoiceMarkDestinationObserver`
/// so a roster change does not re-run this body unless the list changed.
private struct RootTabsHost: View {
    let shell: RootShell
    let account: LiveAccountSummary

    @State private var markDestinations: [CaptureDestination] = []
    @State private var markSelectedID: String?
    /// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the open company's pages and theme
    /// for the bar, read by `CompanyBarObserver`.
    @State private var companyBar = CompanyBarState()

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }

    /// A10: a company space offers no way to record and no capture status.
    private var companyScope: Bool { router.spaceSwitchEnabled && router.spaceScope.isCompany }
    private var space: RedesignSpace { router.spaceScope.redesignSpace }
    private var floatingMark: Bool { shell.redesignGate.isAvailable(.floatingMark, space: space) }

    var body: some View {
        let gate = shell.redesignGate
        let showsTeamSpaceTab = !shell.teamSpaceGate.isHidden && !router.spaceSwitchEnabled
        // RD-7 / REQ-SPACE-WORK-SPLIT-01: strictly personal space and gated by
        // `RedesignGate.drawsWorkTab` (default OFF in Release builds).
        let showsWorkTab = gate.drawsWorkTab(teamSpaceTabShown: showsTeamSpaceTab, space: space)
            && router.spaceScope == .personal
        // RD-4: the owner-bound Recordings state, personal space only.
        let capture = CaptureTransferAccessory(model: model.voiceCaptureHistory, design: design,
                                               personalSpace: !companyScope,
                                               liveAttempt: model.liveCaptureUploadAttempt,
                                               measurement: model.liveCaptureUploadMeasurement)
        RootTabs(
            router: router,
            design: design,
            availability: PhoneTabAvailability(
                drive: true,
                teamSpace: model.companyWorkspace.isVisible
            ),
            badges: shell.tabBadges.value,
            teamSpaceGate: shell.teamSpaceGate,
            // A10: no in-app recording from a company space.
            onVoiceCapture: companyScope ? nil : { Task { await model.startVoiceCaptureFromHero() } },
            redesignedBar: gate.isAvailable(.labelledBar, space: space),
            floatingMark: floatingMark,
            markBadge: floatingMark ? capture.badge : .none,
            voiceMarkDestinations: floatingMark && !companyScope ? VoiceMarkDestinations(
                destinations: markDestinations,
                selectedID: markSelectedID,
                select: { model.selectCaptureDestination($0, in: .personal) },
                record: { Task { await model.startVoiceCaptureFromHero() } }) : nil,
            accessoryProviders: gate.isAvailable(.statusAccessory, space: space) ? [capture] : [],
            openAccessory: { route in
                // Settings › Voice capture, the Recordings list.
                if route == .recordings { router.presentSettings(.legacy("voiceCapture")) }
            },
            showsWorkTab: showsWorkTab,
            companyPages: companyBar.pages,
            companyTheme: companyBar.theme
        ) {
            HomeTabHost(shell: shell, account: account)
        } drive: {
            DriveScreen(design: design, router: router, model: model.drive,
                        reauthenticate: { await model.renewDriveAccountGrant() })
        } store: {
            StoreTabHost(shell: shell)
        } teamSpace: {
            TeamSpaceTabHost(shell: shell)
        } work: {
            WorkTabHost(shell: shell)
        } account: {
            AccountSheetHost(shell: shell, account: account)
        }
        .environment(\.spaceSwitch, spaceSwitchContext)
        .atumSheet(isPresented: Binding(
            get: { router.isSpaceSwitcherPresented },
            set: { if !$0, router.isSpaceSwitcherPresented { router.dismissSpaceSwitcher() } }
        ), onDismiss: { [generation = router.spaceSwitcherSheet.generation] in
            // Sol R1 P1 #5: only this sheet's dismissal (same generation,
            // same account) may hand on to Settings.
            router.spaceSwitcherDismissed(observedGeneration: generation,
                                           confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs)
        }) {
            SpaceSwitcherHost(shell: shell, account: account)
        }
        .background {
            VoiceMarkDestinationObserver(model: model, enabled: floatingMark && !companyScope,
                                         destinations: $markDestinations, selectedID: $markSelectedID)
            CompanyBarObserver(shell: shell, state: $companyBar)
        }
        // A company page the open company no longer has (another company
        // without Marketplace or Work, or Work hidden) falls back to Chats.
        .onChange(of: companyBar.pages, initial: true) { _, pages in
            router.reconcileCompanyPages(pages)
        }
        // The company a space names is the one Team Space shows.
        .onChange(of: router.spaceScope, initial: true) { _, scope in
            if let id = scope.companyID, model.companyWorkspace.activeCompanyID != id {
                model.companyWorkspace.selectCompany(id)
            } else if router.spaceSwitchEnabled, !scope.isCompany {
                model.companyWorkspace.cancelOwnerDmOnboarding()
            }
        }
        // Sol R1 P1 #3: in a company space the scope is the authority. A
        // workspace selection that moved on its own (an accepted invitation,
        // a denied route) is brought back, so the shown company and the
        // active scope never split.
        .onChange(of: model.companyWorkspace.activeCompanyID) { _, active in
            guard router.spaceSwitchEnabled, let id = router.spaceScope.companyID, active != id else { return }
            model.companyWorkspace.selectCompany(id)
        }
        // Team Space › Work (`atum.company-work/1`): switch companies or wipe to
        // `nil` immediately whenever the shell enters/leaves Team Space or switches
        // companies (zero bleed into Personal Space).
        .onChange(of: CompanyWorkContextKey(
            hidesTeamSpace: router.hidesTeamSpace,
            spaceSwitchEnabled: router.spaceSwitchEnabled,
            spaceScope: router.spaceScope,
            selectedTab: router.selectedTab,
            activeCompanyID: model.companyWorkspace.activeCompanyID,
            retainedCompanyIDs: model.companyWorkspace.retainedCompanyIDs,
            leavePending: model.companyWorkspace.leavePending,
            departedCompanies: model.companyWorkspace.departedCompanies
        ), initial: true) { _, _ in
            model.syncCompanyWork(probeCapabilities: true)
        }
    }

    /// RD-5: the root faces open the space switcher while avatar space
    /// switching is on and there is something to reach from it (a confirmed
    /// company, an invitation or the right to create one); otherwise nil and
    /// every face keeps opening Settings.
    private var spaceSwitchContext: SpaceSwitchContext? {
        guard router.spaceSwitchEnabled else { return nil }
        let workspace = model.companyWorkspace
        let member = workspace.hasConfirmedMembership
        guard member || router.spaceScope.isCompany || workspace.pendingInvitationCount > 0
                || workspace.canCreate else { return nil }
        return SpaceSwitchContext(
            scope: router.spaceScope,
            accountName: MatrixPersonName.label(name: account.displayName, handle: model.ownHandle,
                                                userID: account.matrixUserID,
                                                unnamed: PeopleNameWords.unnamed).name,
            accountAvatarURL: account.avatarURL,
            showsSwitchMark: member,
            loadMatrixThumbnail: { uri, side in await model.avatarThumbnail(uri: uri, pixelSide: side) },
            open: { router.presentSpaceSwitcher() })
    }
}

/// RD-7 / REQ-MOBILE-WORK-GRAFT-NAV-01: the personal Work tab's root view,
/// mounted only when `RedesignGate.drawsWorkTab` is enabled in personal space.
/// Mounts the real T3 Code mobile web graft directly without any phone-approval gate.
private struct WorkTabHost: View {
    let shell: RootShell

    var body: some View {
        let store = shell.model.workMobileSyncStore
        WorkT3WebGraftView(design: shell.design, store: store, priority: shell.model.workRelayPriorityStore)
            .id(store.accountGeneration)
    }
}

/// RD-3: the personal capture destinations the mark's hold offers, read in
/// this invisible leaf (the list scans the joined rooms) and handed up only
/// when it changes.
/// REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: what a company space's bar draws. Chats
/// and Board always; Work and Marketplace while the open company has them.
private struct CompanyBarState: Equatable {
    var pages: [CompanySpaceTab] = CompanySpaceTabs.ids(marketplaceAvailable: false)
    var theme: CompanyWorkspaceThemeTokens?
}

/// Reads the open company's Work, Marketplace and theme stores for the bar,
/// so `RootTabsHost`'s body re-runs only when what the bar draws changed (the
/// `VoiceMarkDestinationObserver` pattern). The answers are the displayed
/// company's own, as `TeamSpaceTabHost` reads them; Personal reads nothing.
private struct CompanyBarObserver: View {
    let shell: RootShell
    @Binding var state: CompanyBarState
    @ObservedObject private var work: CompanyWorkStore
    @ObservedObject private var marketplace: CompanyMarketplaceStore
    @ObservedObject private var theme: CompanyWorkspaceThemeStore

    init(shell: RootShell, state: Binding<CompanyBarState>) {
        self.shell = shell
        _state = state
        _work = ObservedObject(wrappedValue: shell.model.companyWorkStore)
        _marketplace = ObservedObject(wrappedValue: shell.model.companyMarketplace)
        _theme = ObservedObject(wrappedValue: shell.model.companyWorkspaceTheme)
    }

    var body: some View {
        let router = shell.router
        let companyID: String? = if router.spaceSwitchEnabled, let scopedID = router.spaceScope.companyID,
                                    shell.model.companyWorkspace.retainedCompanyIDs.contains(scopedID) {
            scopedID
        } else {
            nil
        }
        let next = CompanyBarState(
            pages: CompanySpaceTabs.ids(
                marketplaceAvailable: marketplace.isAvailable(for: companyID),
                workAvailable: companyID.flatMap { try? NativeID($0) }.map { work.isEntryVisible(for: $0) } ?? false),
            theme: theme.tokens(for: companyID))
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: next, initial: true) { _, value in
                if state != value { state = value }
            }
    }
}

private struct VoiceMarkDestinationState: Equatable {
    let destinations: [CaptureDestination]
    let selectedID: String?
}

private struct VoiceMarkDestinationObserver: View {
    let model: LiveAppModel
    let enabled: Bool
    @Binding var destinations: [CaptureDestination]
    @Binding var selectedID: String?

    var body: some View {
        let next = VoiceMarkDestinationState(
            destinations: enabled ? model.captureDestinations(in: .personal) : [],
            selectedID: enabled ? model.selectedCaptureDestination(in: .personal)?.id : nil
        )
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: next, initial: true) { _, value in
                if destinations != value.destinations { destinations = value.destinations }
                if selectedID != value.selectedID { selectedID = value.selectedID }
            }
    }
}

/// RD-5: the avatar's space switcher, read only while it is up: Personal,
/// the confirmed companies in the workspace's order, invitations, Create
/// company and Settings. Each entity row's chevron opens that entity's
/// settings (REQ-SPACE-SWITCHER-ENTITY-UX-01).
private struct SpaceSwitcherHost: View {
    let shell: RootShell
    let account: LiveAccountSummary

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }

    var body: some View {
        let workspace = model.companyWorkspace
        let rooms = model.cachedProductRooms()
        let logos = workspace.logoURIs(from: rooms)
        let confirmed = workspace.confirmedCompanyIDs
        let generation = router.spaceSwitcherSheet.generation
        let activeID = router.spaceScope.companyID
        let companies = workspace.switcherEntries(signals: workspace.roomSignals(from: rooms))
            .filter { confirmed.contains($0.id) }
            .map { entry in
                SpaceSwitcherPresentation.Company(
                    id: entry.id, title: entry.title, logoURI: logos[entry.id],
                    role: workspace.viewerRole(companyID: entry.id), badge: entry.badge,
                    isActive: entry.id == activeID,
                    // The first company-sheet tab this member may open on the
                    // phone, as Settings › Team Space offers (no dead chevron).
                    settingsTab: AccountTeamSpaceSummary.make(
                        companyName: entry.title, menu: workspace.menuAllowed(companyID: entry.id)).tabs.first)
            }
        SpaceSwitcherSheet(
            design: design,
            presentation: SpaceSwitcherPresentation(
                scope: router.spaceScope,
                accountName: MatrixPersonName.label(name: account.displayName, handle: model.ownHandle,
                                                    userID: account.matrixUserID,
                                                    unnamed: PeopleNameWords.unnamed).name,
                accountAvatarURL: account.avatarURL,
                handle: model.ownHandle,
                companies: companies,
                invitations: workspace.invitationRows(),
                canCreate: workspace.canCreate),
            actions: SpaceSwitcherActions(
                selectPersonal: {
                    let wasCompany = router.spaceScope.isCompany
                    shell.chooseSpace(.personal)
                    if wasCompany {
                        AccessibilityNotification.Announcement(
                            RedesignCopy.text(.spaceBackInPersonal, design: design)).post()
                    }
                },
                selectCompany: { companyID in
                    guard shell.chooseSpace(.company(id: companyID)) else { return }
                    if let title = companies.first(where: { $0.id == companyID })?.title,
                       router.spaceScope == .company(id: companyID) {
                        AccessibilityNotification.Announcement(
                            RedesignCopy.text(.spaceSwitchedToCompany, design: design,
                                              values: ["company": title])).post()
                    }
                },
                openSettings: { router.presentAccount() },
                openCompanySettings: { companyID, tab in
                    guard router.openTeamSpaceSettingsFromSwitcher(
                        tab, companyID: companyID, observedGeneration: generation,
                        confirmedCompanyIDs: model.companyWorkspace.confirmedCompanyIDs) else { return }
                    // The chosen space is remembered as a row tap would (P1 #6).
                    if let accountID = model.accountScopeID {
                        SpaceScopeMemory().save(router.spaceScope, accountID: accountID)
                    }
                },
                acceptInvitation: { invitationID in
                    guard let roomID = await model.companyWorkspace.accept(invitationID: invitationID) else {
                        return false
                    }
                    return await shell.openRoomAndRoute(roomID)
                },
                declineInvitation: { model.companyWorkspace.declineInvitation($0) },
                createCompany: { await shell.createCompany(named: $0) },
                createNameEdited: { model.companyWorkspace.abandonPendingCreate() },
                loadMatrixThumbnail: { uri, side in await model.avatarThumbnail(uri: uri, pixelSide: side) }))
            .atumDesign(design)
    }
}

/// The Chats tab (S3): the roster's rows, their snapshot record and their
/// preview subscriptions, read in this body.
private struct HomeTabHost: View {
    let shell: RootShell
    let account: LiveAccountSummary
    @Environment(\.colorScheme) private var scheme

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }
    private var listingHire: ListingHireFlow { shell.listingHire }
    private var personHandles: PersonHandleLookup { shell.personHandles }

    var body: some View {
        let home = shell.home.value.home
        let snapshotScope = model.chatListSnapshotScope
        let accountPresentation = AccountSheetHost.accountPresentation(account, model: model, assistants: [])
        HomeScreen(design: design, router: router,
                   accountName: accountPresentation.name(unnamed: PeopleNameWords.unnamed),
                   accountAvatarURL: accountPresentation.avatarURL,
                   presentation: home,
                   actions: homeActions,
                   dismissPresentationRequest: shell.state.dismissChatPresentationRequest,
                   onPresentationChanged: { active in
                       if router.selectedTab == .home, router.homeRoomID == nil {
                           router.presentationChanged(active)
                       }
                   })
            .onChange(of: HomeSnapshotPublication(scope: snapshotScope,
                                                  authoritative: model.chatListIsAuthoritative,
                                                  rows: home.rows, appIconCount: home.appIconCount),
                      initial: true) { _, publication in
                model.recordChatListSnapshot(scope: publication.scope, rows: publication.rows, home: home)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let count = model.voiceCaptureSettings?.confirmations.count, count > 0 {
                    Button(CaptureCopy(design: design).confirmBanner(count)) {
                        router.presentSettings(.legacy("voiceCapture"))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(design.color("cell", scheme: scheme))
                    .accessibilityIdentifier("capture.home.confirmations")
                }
            }
            .onChange(of: HomeRosterSubscriptions(session: model.liveMatrix, rows: home.rows), initial: true) {
                _, subscriptions in
                subscriptions.session?.updateRosterSubscriptions(top: subscriptions.roomIDs)
            }
            .navigationDestination(for: String.self) { roomID in
                LiveChatHost(shell: shell, roomID: roomID)
                    .toolbarVisibility(.hidden, for: .tabBar)
            }
    }

    private var homeActions: HomeActions {
        var actions = HomeActions(
            openRoom: { shell.requestRoomOpen($0) },
            joinInvitation: { await shell.openRoomAndRoute($0) },
            refresh: { await model.refreshProduct() },
            rowsShown: {
                Task { await model.chatListDidAppear() }
            },
            setAppIconBadge: { count in
                try? await UNUserNotificationCenter.current().setBadgeCount(count)
            },
            loadMatrixThumbnail: { uri, pixelSide in
                await model.avatarThumbnail(uri: uri, pixelSide: pixelSide)
            },
            answerNotificationPrompt: { allow in
                Task { await model.answerNotificationPrompt(allow: allow) }
            },
            reauthenticateDomain: {
                Task { await model.reauthenticateDomain() }
            },
            setUnread: { model.setRoomUnread($0, isUnread: $1) },
            setPinned: { model.setRoomPinned($0, isPinned: $1) },
            setMuted: { model.setRoomMuted($0, isMuted: $1) },
            deleteAppRoom: { model.hideAppRoom($0) },
            declineInvitation: { model.declineInvitation($0) },
            addFriend: model.canAddFriend ? { handle in
                await model.addFriend(handle)
            } : nil,
            peopleDiscovery: model.canAddFriend ? HomePeopleDiscoveryActions(
                search: { await model.searchPeople($0) },
                open: { await model.openPerson($0) },
                loadMatrixThumbnail: { await model.avatarThumbnail(uri: $0, pixelSide: $1) },
                // Desktop `directRoomWith`: a one-to-one room whose other
                // member is that person (`memberUserIDs` leaves this account out).
                directRoom: { userID in
                    model.liveMatrix?.rooms.first {
                        $0.isDirect && $0.memberCount <= 2 && $0.memberUserIDs == [userID]
                    }?.roomID
                },
                handles: personHandles
            ) : nil,
            newGroup: model.canCreateGroup ? HomeGroupActions(
                candidates: model.groupCandidates,
                lookup: { handle in await model.lookupGroupPerson(handle) },
                create: { name, members in await model.createGroup(name, selected: members) },
                search: { await model.searchPeople($0) },
                loadMatrixThumbnail: { await model.avatarThumbnail(uri: $0, pixelSide: $1) },
                handles: personHandles
            ) : nil,
            newAssistant: model.canCreateAssistant ? HomeAssistantActions(
                pending: model.hasPendingAssistantLifecycle,
                create: { name in await model.createAssistant(name) },
                names: model.assistantNames,
                checkHandle: model.newAssistantHandleCheck,
                followUp: { model.assistantCreateFollowUp(roomID: $0) },
                listings: { await model.openAgentListings() },
                hire: { await model.hireListing($0, name: $1, hireConfirmed: $2, account: $3) },
                hireFlow: listingHire,
                hireAccount: model.listingHireAccount,
                appNames: model.appCatalogNames,
                chatReady: { model.hiredAssistantChatReady($0) }
            ) : nil,
            founderDraft: shell.founderDraftActions(dismissAccountOnSent: false),
            exitRoom: { model.exitRoom($0, $1) },
            viewerIsFounder: model.isFounderAccount,
            appInfo: { model.appCardPresentation(rowID: $0) }
        )
        // HC-7: the long-press's Low priority, Rename and Block.
        actions.setLowPriority = { model.setRoomLowPriority($0, isLowPriority: $1) }
        actions.rename = ChatRenameActions(request: { await model.renameRequest(roomID: $0) },
                                           save: { await model.rename($0, to: $1) })
        actions.handles = personHandles
        actions.personalContacts = shell.personalContactsActions
        actions.blockablePeer = { model.blockablePeer(roomID: $0) }
        actions.blockedUserIDs = { await model.blockedUserIDs() }
        actions.setBlocked = { await model.setIgnored(userID: $0, ignored: $1) }
        // Messaging slice 2: the safe invite preview. Accept joins and waits
        // for the joined room before routing/dismissing the sheet.
        actions.invitePreview = HomeInvitePreviewActions(
            load: { await model.invitePreview($0) },
            accept: { await shell.acceptInviteAndRoute($0) },
            decline: { await model.declineInvitationAndWait($0) },
            declineAndBlock: { roomID, inviterID, onBlocked in
                await model.declineInvitationAndWait(roomID, blocking: inviterID, onBlocked: onBlocked)
            }
        )
        // Home search's Channels, Messages and Files (desktop roster global search).
        if let matrix = model.liveMatrix {
            actions.globalSearch = HomeGlobalSearchActions(
                channels: model.homeSearchChannels(),
                eligibility: model.homeSearchEligibility(),
                search: { term, tab in
                    guard model.liveMatrix === matrix else { return CompanySearchBatch() }
                    return await model.homeCompanySearch(term, tab: tab)
                },
                open: { result, navigation, isCurrent in
                    let eligible: HomeSearchSources.IsCurrent = {
                        isCurrent() && model.liveMatrix === matrix && model.homeSearchEligibility().allows(result)
                    }
                    // ML3: placed at the exact event, as Team Space search does.
                    return await HomeSearchRoute.open(
                        result, workspace: model.companyWorkspace, router: router, navigation: navigation,
                        isCurrent: eligible,
                        confirm: { await model.openHomeSearchResult(result) },
                        route: { roomID, company in
                            await shell.routeRoom(roomID, requiringCompany: company,
                                            message: ChatSearchEventTarget(roomID: roomID, eventID: result.eventID,
                                                                           threadRootID: result.threadRootID),
                                            isCurrent: eligible)
                                == .opened
                        })
                })
        }
        // ML3 S1/S2 hook (`HomeSearchLive.swift`): personal and device-only
        // message search, routed to the exact event.
        actions.messageSearch = model.homeMessageSearchActions(router: router) { target, company, isCurrent in
            await shell.routeRoom(target.roomID, requiringCompany: company, message: target, isCurrent: isCurrent) == .opened
        }
        // S9 Private at creation (ML5): hidden until this phone is ready.
        if model.liveMatrix != nil {
            actions.privateChat = PrivateChatActions(
                readiness: { await model.privateChatReady() },
                createDirect: { await model.createPrivateDirect($0) },
                createGroup: { await model.createPrivateGroup($0, selected: $1, requestID: $2) })
        }
        return actions
    }
}

/// The Store tab's content (S2a). Its body, not `AppRoot`'s, reads the Store
/// presentation, so the catalog, wallet and app reads are tracked, and the
/// shelf is built, only once the tab has been shown. It reads the model's one
/// build of the rows itself (S3), so a shell pass no longer re-runs it.
private struct StoreTabHost: View {
    let shell: RootShell

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }

    var body: some View {
        StoreScreen(
            design: design,
            store: model.storePresentation(rooms: model.cachedProductRooms()),
            onRefresh: { await model.refreshStoreSurface() },
            onOpenRoom: { shell.routeFromRootDestination($0) },
            onStartApp: { shell.startAppChat($0) },
            commerce: model.storeCommerce,
            shelfRequest: router.storeShelfRequest,
            onShelfShown: { router.storeShelfShown() },
            onOpenPurchased: { router.openStorePurchased() },
            // RD-1b: Discover's Preferences, Settings › Discover.
            onOpenPreferences: { router.presentSettings(entrance: .discover) },
            onAppearLoad: { await model.ensureStoreAndWalletLoaded() }
        )
    }
}

/// The Team Space tab (S3): the company workspace over the shared rows.
private struct TeamSpaceTabHost: View {
    let shell: RootShell
    @ObservedObject private var companyWorkStore: CompanyWorkStore
    /// Slice T: the open company's logo-derived theme (Team Space root only).
    @ObservedObject private var workspaceTheme: CompanyWorkspaceThemeStore
    /// Workspace settings: the channel policy and logos saved here (owners and admins).
    @ObservedObject private var workspaceAdmin: CompanyWorkspaceAdminStore
    /// P-4b: the open company's Marketplace (`atum.company-store/1`, browse only).
    @ObservedObject private var marketplace: CompanyMarketplaceStore
    @ObservedObject private var board: CompanyBoardStore

    init(shell: RootShell) {
        self.shell = shell
        _companyWorkStore = ObservedObject(wrappedValue: shell.model.companyWorkStore)
        _workspaceTheme = ObservedObject(wrappedValue: shell.model.companyWorkspaceTheme)
        _workspaceAdmin = ObservedObject(wrappedValue: shell.model.companyWorkspaceAdmin)
        _marketplace = ObservedObject(wrappedValue: shell.model.companyMarketplace)
        _board = ObservedObject(wrappedValue: shell.model.companyBoard)
    }

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }
    private var companyThreads: CompanyThreadsCoordinator { shell.companyThreads }

    var body: some View {
        let rooms = model.cachedProductRooms()
        let companySignals = model.companyWorkspace.roomSignals(from: rooms)
        let roomLogos = model.companyWorkspace.logoURIs(from: rooms)
        let adminGeneration = workspaceAdmin.generation
        let roomActivity = rooms.reduce(into: [String: Date]()) { result, room in
            if let date = room.latestEventAt { result[room.id] = date }
        }
        let home = shell.home.value.home
        // RD-5 (Sol R2 P1 #3): in a scoped company space, build presentation
        // strictly from the router's company ID while it remains retained so
        // a directory refresh cannot flash another company under A's scope or
        // blank the screen during a transient refresh error.
        // The legacy Team Space tab keeps using `activeCompanyID`.
        let displayedCompanyID: String? = if router.spaceSwitchEnabled,
                                             let scopedID = router.spaceScope.companyID {
            model.companyWorkspace.retainedCompanyIDs.contains(scopedID) ? scopedID : nil
        } else {
            model.companyWorkspace.activeCompanyID
        }
        let companyWorkVisible: Bool = {
            guard let displayedCompanyID,
                  let nativeCompanyID = try? NativeID(displayedCompanyID) else { return false }
            return companyWorkStore.isEntryVisible(for: nativeCompanyID)
        }()
        TeamSpaceScreen(
            design: design,
            presentation: TeamSpacePresentation(
                isLoading: model.companyWorkspace.phase == .idle
                    || model.companyWorkspace.phase == .probing,
                isUnavailable: model.companyWorkspace.phase == .unavailable,
                invitations: model.companyWorkspace.invitationRows(),
                workspace: displayedCompanyID.flatMap {
                    model.companyWorkspace.workspace(companyID: $0, signals: companySignals,
                                                     activity: roomActivity,
                                                     favourites: model.companyWorkspace.favouriteChannelRooms(
                                                         from: rooms))
                },
                switcher: model.companyWorkspace.switcherEntries(signals: companySignals),
                canCreate: model.companyWorkspace.canCreate,
                appIconCount: home.appIconCount,
                // A logo saved here shows at once, until the company's rooms catch up.
                logos: workspaceAdmin.logoURIs(merging: roomLogos),
                menu: model.companyWorkspace.menuAllowed(
                    companyID: displayedCompanyID,
                    inviteAvailable: model.companyWorkspace.inviteAbilities(
                        companyID: displayedCompanyID).invite,
                    // Slice T `T-M2`: Company settings once the displayed company's theme answered,
                    // or its administration read did (logo and channel policy).
                    workspaceThemeAvailable: workspaceAdmin.state(for: displayedCompanyID)?.role.canManage
                        ?? (workspaceTheme.theme(for: displayedCompanyID) != nil)),
                viewerRole: displayedCompanyID.flatMap {
                    model.companyWorkspace.viewerRole(companyID: $0)
                },
                // P-4b: only the displayed company's own answer, never another's.
                marketplaceAvailable: marketplace.isAvailable(for: displayedCompanyID),
                workAvailable: companyWorkVisible,
                inviteAbilities: model.companyWorkspace.inviteAbilities(
                    companyID: displayedCompanyID),
                canCreateChannel: model.companyWorkspace.channelCreationAllowed(
                    companyID: displayedCompanyID),
                sectionsChannels: model.companyWorkspace.teamSpaceProfile.channels,
                boardLinkRequest: model.companyWorkspace.boardLinkRequest,
                activeRoomID: router.teamSpaceRoomID,
                settingsRequest: router.teamSpaceSettingsRequest
            ),
            actions: TeamSpaceActions(
                refresh: { await model.refreshCompanyWorkspace() },
                selectCompany: { companyID in
                    // RD-5: in a company space the scope and the company Team
                    // Space shows move together, and only to a confirmed
                    // membership (Sol R1 P1 #3).
                    if router.spaceSwitchEnabled, router.spaceScope.isCompany {
                        shell.chooseSpace(.company(id: companyID))
                    } else {
                        model.companyWorkspace.selectCompany(companyID)
                    }
                },
                openRoom: { roomID in
                    if case let .privateCos(companyID) = model.companyWorkspace.roomClassification(roomID) {
                        guard displayedCompanyID == companyID else { return }
                        shell.requestRoomOpen(roomID, requiringCompany: companyID)
                    } else {
                        shell.routeFromRootDestination(roomID)
                    }
                },
                acceptInvitation: { invitationID in
                    guard let roomID = await model.companyWorkspace.accept(
                        invitationID: invitationID
                    ) else { return false }
                    return await shell.openRoomAndRoute(roomID)
                },
                declineInvitation: { model.companyWorkspace.declineInvitation($0) },
                leave: { await model.companyWorkspace.leave(companyID: $0) },
                setMuted: { model.setRoomMuted($0, isMuted: $1) },
                createCompany: { await shell.createCompany(named: $0) },
                createNameEdited: { model.companyWorkspace.abandonPendingCreate() },
                setAppIconBadge: { count in
                    try? await UNUserNotificationCenter.current().setBadgeCount(count)
                },
                conversations: conversationListActions,
                loadMatrixThumbnail: { uri, side in
                    await model.avatarThumbnail(uri: uri, pixelSide: side)
                },
                directMessages: directMessagesActions,
                loadActivity: { await model.companyActivity(companyID: $0) },
                loadSavedPointers: { await model.companySavedPointers() },
                loadSavedRows: { await model.companySavedRows($0) },
                invites: companyInviteActions,
                clearBoardLink: { model.companyWorkspace.clearBoardLink($0) },
                threads: CompanyThreadsActions(
                    load: { await model.companyThreadRows(companyID: $0) },
                    follow: { thread, followed in
                        await model.setCompanyThreadFollow(roomID: thread.roomID, rootID: thread.root.eventID,
                                                           followed: followed)
                    },
                    markRead: { await model.readCompanyThread($0) },
                    open: { roomID, rootID in
                        // Desktop `onOpenCompanyThread`: the room opens with its thread on top.
                        companyThreads.pending = CompanyThreadRoute(roomID: roomID, rootID: rootID)
                        shell.routeFromRootDestination(roomID)
                    }),
                messageSearch: model.liveMatrix == nil ? nil : TeamSpaceMessageSearchActions(
                    search: { await model.teamSpaceCompanySearch(companyID: $0, term: $1, continuation: $2) },
                    eligibility: { _ in model.homeSearchEligibility() },
                    open: { await shell.openTeamSpaceSearchResult($0) },
                    observeMembership: { rooms, onChange in
                        model.liveMatrix?.observeCompanySearchMembership(rooms, onChange: onChange)
                    }),
                openChannel: { roomID, companyID in await shell.openTeamSpaceChannel(roomID, companyID: companyID) },
                settingsRequestShown: { router.teamSpaceSettingsShown($0) },
                channelAdmission: model.companyWorkspace.channelListHooks,
                // RD-1b: Team Space's Preferences, Settings › Team Space.
                openPreferences: { router.presentSettings(entrance: .teamSpace) },
                peopleRoles: CompanyPeopleRolesActions(
                    store: model.companyPeopleRoles,
                    sync: { model.syncCompanyPeopleRoles() },
                    prepare: { model.companyPeopleRolesScope(companyID: $0) },
                    isCurrent: { model.isCompanyPeopleRolesScopeCurrent($0) },
                    currentScope: { model.currentCompanyPeopleRolesScope(companyID: $0) }),
                botProfile: shell.companyBotProfileActions,
                workspaceTheme: CompanyWorkspaceThemeActions(store: workspaceTheme),
                workspaceAdmin: CompanyWorkspaceAdminActions(
                    store: workspaceAdmin,
                    isActiveAdmin: { workspaceTheme.activeCompanyID?.rawValue == $0
                        && model.companyWorkspace.viewerIsActiveAdmin(companyID: $0) },
                    uploadLogo: { await model.uploadCompanyLogo($0, mimeType: $1) },
                    roomLogoURI: { model.companyWorkspace.logoURIs(from: model.cachedProductRooms())[$0] },
                    onLogoUpdated: { companyID, _ in model.companyLogoUpdated(companyID: companyID) }),
                companyWork: CompanyWorkActions(
                    store: companyWorkStore,
                    roster: { model.companyWorkRoster(companyID: $0) }),
                companyMarketplace: CompanyMarketplaceActions(store: marketplace),
                companyBoard: CompanyBoardActions(store: board, generation: board.generation),
                retryOwnerDmOnboarding: { companyID in
                    await model.companyWorkspace.retryOwnerDmOnboarding(companyID: companyID,
                                                                        open: shell.openOnboardingRoom)
                },
                dismissOwnerDmOnboarding: {
                    model.companyWorkspace.cancelOwnerDmOnboarding()
                }
            )
        )
        // Slice T: only the displayed company's own theme, never another
        // company's, and nil (neutral) whenever no company is displayed.
        .companyWorkspaceTheme(workspaceTheme.tokens(for: displayedCompanyID), design: design)
        // Workspace settings: an active owner or admin opening a company reads its
        // administration snapshot, so Company settings can offer the channel policy
        // even where the theme route is absent. Everyone else sends nothing.
        .task(id: "\(adminGeneration).\(displayedCompanyID ?? "")"
                  + ".\(model.companyWorkspace.viewerIsActiveAdmin(companyID: displayedCompanyID))") {
            guard !Task.isCancelled, workspaceAdmin.isCurrent(generation: adminGeneration),
                  model.companyWorkspace.viewerIsActiveAdmin(companyID: displayedCompanyID),
                  let company = displayedCompanyID.flatMap({ try? NativeID($0) }) else { return }
            await workspaceAdmin.refresh(companyID: company)?.value
        }
        .onChange(of: roomLogos, initial: true) { _, logos in
            guard workspaceAdmin.isCurrent(generation: adminGeneration) else { return }
            workspaceAdmin.reconcileRoomLogos(logos)
        }
        .navigationDestination(for: String.self) { roomID in
            LiveChatHost(shell: shell, roomID: roomID)
                .toolbarVisibility(.hidden, for: .tabBar)
        }
    }

    /// TS-11/TS-13: the invite sheet, invite links, join with a link and channel create.
    private var companyInviteActions: CompanyInviteActions {
        let company = model.companyWorkspace
        return CompanyInviteActions(
            standing: { company.inviteStanding(companyID: $0, handle: $1) },
            invite: { await company.invite(companyID: $0, handle: $1) },
            loadLinks: { await company.inviteLinks(companyID: $0) },
            createLink: { await company.createInviteLink(companyID: $0) },
            revokeLink: { await company.revokeInviteLink(companyID: $0, linkID: $1) },
            preview: { await company.previewInviteLink($0) },
            redeem: { await company.redeemInviteLink($0, requestID: $1, preview: $2) },
            createChannel: { await company.createChannel(companyID: $0, named: $1) },
            inviteEmail: { await company.inviteByEmail(companyID: $0, email: $1) },
            offersDirectory: { company.offersDirectoryInvitations(companyID: $0) },
            searchPeople: { await model.searchPeople($0) },
            inviteMatrixUser: { await company.invite(companyID: $0, matrixUserID: $1) })
    }

    /// Direct messages on the Workplace list. Every call goes to the company
    /// authority through the model's conversation store.
    private var conversationListActions: ConversationListActions {
        let store = model.companyWorkspace.conversations
        return ConversationListActions(
            people: { model.companyWorkspace.conversationPeople(companyID: $0) },
            start: { companyID, others in
                await model.companyWorkspace.startConversation(companyID: companyID, others: others)
            },
            open: { companyID, item in
                // The company is the one the person tapped in; every await below can outlive it.
                guard model.companyWorkspace.activeCompanyID == companyID else { return }
                // A hidden conversation is shown again by opening it.
                await store.prepareToOpen(companyID: companyID, conversationID: item.id)
                guard let roomID = item.row.roomID else { return }
                _ = await shell.openRoomAndRoute(roomID, requiringCompany: companyID)
            },
            hide: { companyID, conversationID, hidden in
                _ = await store.setHidden(companyID: companyID, conversationID: conversationID, hidden: hidden)
            },
            routeToRoom: { companyID, roomID in shell.requestRoomOpen(roomID, requiringCompany: companyID) })
    }

    /// "You" and the Chief of Staff in Direct messages. Each is fenced to the company tapped in.
    private var directMessagesActions: DirectMessagesActions {
        DirectMessagesActions(
            openNotes: { companyID in
                guard model.companyWorkspace.activeCompanyID == companyID,
                      let roomID = await model.companyNotesSelfRoom(companyID: companyID) else { return false }
                return await shell.openRoomAndRoute(roomID, requiringCompany: companyID)
            },
            openChiefOfStaff: { companyID in await shell.openCompanyBotDirectMessage(companyID: companyID) },
            retryChiefOfStaff: { companyID in
                await model.companyWorkspace.retryPrivateCos(companyID: companyID)
            })
    }
}

/// The Account sheet's content (S2a): Settings reads the Store presentation,
/// and since S3 everything else it shows, only while the sheet is up.
private struct AccountSheetHost: View {
    let shell: RootShell
    let account: LiveAccountSummary
    /// Slice T `T-M2`: Settings › Team Space offers Workspace once the open company's theme answered.
    @ObservedObject private var workspaceTheme: CompanyWorkspaceThemeStore
    /// … or its administration read did (logo and channel policy).
    @ObservedObject private var workspaceAdmin: CompanyWorkspaceAdminStore

    init(shell: RootShell, account: LiveAccountSummary) {
        self.shell = shell
        self.account = account
        _workspaceTheme = ObservedObject(wrappedValue: shell.model.companyWorkspaceTheme)
        _workspaceAdmin = ObservedObject(wrappedValue: shell.model.companyWorkspaceAdmin)
    }

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }
    private var reporting: LiveReporting { .shared }

    var body: some View {
        let rooms = model.cachedProductRooms()
        let home = shell.home.value.home
        let companySignals = model.companyWorkspace.roomSignals(from: rooms)
        let teamSpaceGate = shell.teamSpaceGate
        // Settings > Assistants lists the assistants Home lists, in Home's order.
        let accountPresentation = Self.accountPresentation(
            account, model: model,
            assistants: AccountAssistantRoster.summaries(
                readyRoomIDs: home.rows.filter(\.kind.isAssistant).map(\.roomID),
                rooms: rooms,
                titles: model.assistantTitles,
                cached: model.assistantDisplayRoster.entry?.value ?? []
            )
        )
        AccountScreen(design: design,
                      presentation: accountPresentation,
                      actions: accountActions,
                      store: model.storePresentation(rooms: rooms),
                      storeCommerce: model.storeCommerce,
                      refreshStore: { await model.refreshStoreSurface() },
                      onLoadStore: { await model.ensureStoreAndWalletLoaded() },
                      onLoadWallet: { force in await model.ensureWalletLoaded(force: force) },
                      openStoreRoom: { roomID in
                          router.dismissAccount()
                          shell.requestRoomOpen(roomID)
                      },
                      shareActivity: model.shareActivity,
                      setShareActivity: { await model.setShareActivity($0) },
                      crashReportsEnabled: reporting.crashReportsEnabled,
                      setCrashReportsEnabled: { reporting.setCrashReportsEnabled($0) },
                      usageDataEnabled: reporting.usageDataEnabled,
                      setUsageDataEnabled: { reporting.setUsageDataEnabled($0) },
                      founderContactAvailable: model.founderContactAvailable,
                      founderContactTitle: model.founderContactTitle,
                      founderDraft: shell.founderDraftActions(dismissAccountOnSent: true),
                      contactFounder: { await model.contactFounder() },
                      openFounderRoom: { roomID in
                          router.dismissAccount()
                          shell.requestRoomOpen(roomID)
                      },
                      assistantCard: { assistant in
                          // The chat's own assistant card, with the same
                          // per-assistant actions the chat info sheet gives it.
                          AnyView(AssistantCard(
                              design: design,
                              identity: AssistantCardIdentity(
                                  roomID: assistant.roomID,
                                  name: assistant.name,
                                  title: assistant.title,
                                  botHandle: assistant.botHandle,
                                  isPrimary: assistant.isPrimary,
                                  avatar: assistant.avatarURL.map {
                                      .photo(url: $0, fallback: assistant.name)
                                  },
                                  matrixAvatarURI: assistant.matrixAvatarURL,
                                  avatarSHA256: assistant.avatarSHA256
                              ),
                              entry: .settingsRoster,
                              definition: model.assistantDefinitionActions(roomID: assistant.roomID),
                              models: model.assistantModelActions(roomID: assistant.roomID),
                              home: model.assistantHomeActions(roomID: assistant.roomID),
                              modelDestinations: model.assistantModelDestinationActions(roomID: assistant.roomID),
                              avatar: model.assistantAvatarActions(roomID: assistant.roomID),
                              routines: model.assistantRoutineActions(roomID: assistant.roomID),
                              loadMatrixThumbnail: { uri, side in
                                  await model.avatarThumbnail(uri: uri, pixelSide: side)
                              },
                              onMessage: {
                                  router.dismissAccount()
                                  shell.requestRoomOpen(assistant.roomID)
                              },
                              onOpenStore: { shelf in
                                  router.dismissAccount()
                                  router.openStore(shelf: shelf)
                              },
                              handles: model.assistantHandleActions(roomID: assistant.roomID),
                              retire: model.assistantRetireActions(roomID: assistant.roomID),
                              onRetired: { router.dismissAccount() }
                          ))
                      },
                      route: router.settingsRoute,
                      routeGeneration: router.settingsRouteGeneration,
                      // Settings › Chat: Home's own muted rows, opened by
                      // normal room routing once Settings closes.
                      mutedChats: AccountMutedChat.from(home.rows),
                      openRoom: { roomID in
                          router.dismissAccount()
                          shell.requestRoomOpen(roomID)
                      },
                      teamSpace: AccountTeamSpaceSummary.make(
                          companyName: model.companyWorkspace.switcherEntries(signals: companySignals)
                              .first(where: \.isActive)?.title,
                          menu: model.companyWorkspace.menuAllowed(
                              companyID: model.companyWorkspace.activeCompanyID,
                              workspaceThemeAvailable: workspaceAdmin.state(
                                  for: model.companyWorkspace.activeCompanyID)?.role.canManage
                                  ?? (workspaceTheme.theme(for: model.companyWorkspace.activeCompanyID) != nil)))
                          .gated(by: teamSpaceGate),
                      // The hand-off is bound to the company the section shows.
                      openTeamSpace: { tab in
                          // Sol R1 P1 #3: with space switching the company must
                          // be confirmed; the scope then follows it.
                          router.openTeamSpaceSettings(
                              tab, companyID: model.companyWorkspace.activeCompanyID,
                              confirmedCompanyIDs: router.spaceSwitchEnabled
                                  ? model.companyWorkspace.confirmedCompanyIDs : nil)
                      },
                      openStorePurchased: StoreScreen.showsPurchasedEntry(model.storeCommerce)
                          ? { router.openStorePurchasedFromSettings() } : nil,
                      onPushDismissalBlockedChanged: { blocked in
                          router.accountBlocksPushDismissal = blocked
                      })
    }

    /// Home draws the account's name and photo from the same value.
    static func accountPresentation(_ account: LiveAccountSummary, model: LiveAppModel,
                                    assistants: [AccountAssistantSummary]) -> AccountPresentation {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        return AccountPresentation(
            matrixUserID: account.matrixUserID,
            displayName: account.displayName,
            offersHistoryRecovery: model.offersHistoryRecovery,
            holdsRecoveryKey: model.holdsRecoveryKey,
            recoveryKeySavedOnThisPhone: model.recoveryKeySavedOnThisPhone,
            signOutInProgress: model.signOutInProgress,
            signOutFailureToken: model.signOutFailureToken,
            version: build.isEmpty ? version : version + " (" + build + ")",
            assistants: assistants,
            founderContactAvailable: model.founderContactAvailable,
            founderContactTitle: model.founderContactTitle,
            avatarURL: account.avatarURL,
            connection: model.accountConnection,
            // The owner's own @handle (desktop account menu and settings).
            directoryHandle: model.ownHandle,
            recoveryStatus: model.accountRecoveryStatus
        )
    }

    private var accountActions: AccountActions {
        AccountActions(
            readNotificationState: {
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                return Self.notificationState(settings.authorizationStatus)
            },
            requestNotifications: {
                _ = try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .badge, .sound])
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                if settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional
                    || settings.authorizationStatus == .ephemeral {
                    UIApplication.shared.registerForRemoteNotifications()
                }
                return Self.notificationState(settings.authorizationStatus)
            },
            openNotificationSettings: {
                UIApplication.shared.open(URL(string: UIApplication.openNotificationSettingsURLString)!)
            },
            openAppSettings: {
                UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
            },
            loadRecoveryKey: {
                model.currentRecoveryKey().map(RecoveryKeyLoadResult.value) ?? .unavailable
            },
            markRecoveryKeySaved: { model.markRecoveryKeySaved() },
            restoreMessages: { await model.restoreMessages(using: $0) },
            signOut: { await model.signOut(confirmedRecoverySaved: $0, allowUnfinishedRecovery: $1) },
            openWebPage: { shell.legalLinks.open($0.absoluteString) },
            saveProfileName: { await model.saveProfileName($0) },
            saveProfilePhoto: { await model.saveProfilePhoto($0) },
            loadAvatarThumbnail: { uri, pixelSide in
                await model.avatarThumbnail(uri: uri, pixelSide: pixelSide)
            },
            ignoredPeople: { await model.ignoredPeople() },
            setIgnored: { await model.setIgnored(userID: $0, ignored: $1) },
            loadDevices: { await model.ownDevices() },
            deviceSignOutURL: { await model.deviceSignOutURL(deviceID: $0) },
            phoneApprovals: model.phoneApprovals,
            accountConnections: model.accountConnectionsActions(),
            googleConnection: model.betaFeatures ? model.googleConnectionStore : nil,
            security: shell.securityActions,
            signOutKeepingRecovery: { await model.signOutKeepingRecovery($0) },
            aiProviderConsent: AccountAIProviderConsent(
                allowed: AIProviderConsentPolicy.allowsAssistantContent(model.aiProviderConsent),
                set: { model.setAIProviderConsent($0 ? .allowed : .declined) }),
            accountDeletion: AccountDeletionActions(
                makeService: { model.accountDeletionService() },
                // The server ended every session at acceptance; the recovery
                // key belongs to an account that is going away.
                signOut: { await model.signOutAfterAccountDeletion(owner: account.matrixUserID) },
                open: { UIApplication.shared.open($0) },
                onAccepted: { model.accountDeletionAccepted(owner: account.matrixUserID) }),
            publicHandle: model.accountHandleActions(),
            macPriority: model.workRelayPriorityStore
        )
    }

    private static func notificationState(_ status: UNAuthorizationStatus) -> AccountNotificationState {
        switch status {
        case .authorized, .provisional, .ephemeral: .on
        case .denied: .off
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }
}

// MARK: The Team Space company bot (REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01)

@MainActor
extension RootShell {
    /// The bot profile store's hooks (M2b), shared by Team Space settings and its chats.
    var companyBotProfileActions: CompanyBotProfileActions {
        CompanyBotProfileActions(store: model.companyBotProfile,
                                 sync: { model.syncCompanyBotProfile() },
                                 uploadPortrait: { await model.uploadCompanyBotPortrait($0) })
    }

    /// Opens the company bot's private DM, fenced to the company it was asked from.
    func openCompanyBotDirectMessage(companyID: String) async -> Bool {
        let account = model.accountScopeGeneration
        guard model.companyWorkspace.activeCompanyID == companyID,
              let roomID = await model.companyWorkspace.privateCosRoomToOpen(companyID: companyID),
              model.accountScopeGeneration == account
        else { return false }
        return await openRoomAndRoute(roomID, requiringCompany: companyID,
                                      isCurrent: { model.accountScopeGeneration == account })
    }

    /// The bot's context for one chat: only a verified Team Space channel or the
    /// bot's private DM of the open company (`CompanyBotChatPolicy.admits`); never
    /// an unverified bot-DM claim, a company conversation, "You", a Personal
    /// chat or another company's room.
    func companyBotChatContext(roomID: String, neutralRoomFace: Bool) -> CompanyBotChatContext? {
        let workspace = model.companyWorkspace
        let companyID: String
        let isPrivateBotDM: Bool
        switch workspace.roomClassification(roomID) {
        case let .privateCos(company):
            companyID = company
            isPrivateBotDM = true
        case let .company(claim):
            companyID = claim.companyID
            isPrivateBotDM = false
        case .conversation, .notesSelf, .quarantined, .personal, .unknown:
            return nil
        }
        guard CompanyBotChatPolicy.admits(roomCompanyID: companyID, activeCompanyID: workspace.activeCompanyID,
                                          neutralRoomFace: neutralRoomFace) else { return nil }
        let scope = CompanyBotChatPolicy.Scope(accountGeneration: model.accountScopeGeneration,
                                               companyID: companyID, roomID: roomID)
        let open: @MainActor () async -> Bool = {
            guard model.accountScopeGeneration == scope.accountGeneration,
                  model.conversation?.roomID == roomID,
                  workspace.isSelected(companyID: companyID, owning: roomID) else { return false }
            return await openCompanyBotDirectMessage(companyID: companyID)
        }
        return CompanyBotChatContext(
            scope: scope,
            companyName: workspace.companyName(companyID),
            identity: workspace.botIdentity(roomID: roomID),
            fallbackName: DirectMessagesCopy(design: design)
                .chiefOfStaff(platformName: workspace.privateCosPlatformName),
            actions: companyBotProfileActions,
            isPrivateBotDM: isPrivateBotDM,
            openDirectMessage: isPrivateBotDM ? nil : open)
    }
}

/// The pushed chat (B31): `ChatScreen` on the open chat's own store, with
/// the system navigation bar (back button and edge swipe). Popping it
/// closes the chat when Router observes the pop.
///
/// S3: a view of its own, so the chat is no longer rebuilt by a root pass.
/// Its body still reads the room list (the info sheet, the header seed and
/// the assistant's bundles all look the room up), so a room-list publication
/// re-runs this body, and `ChatScreen` with it, but nothing above it.
private struct LiveChatHost: View {
    let shell: RootShell
    let roomID: String
    @Environment(\.colorScheme) private var scheme

    private var model: LiveAppModel { shell.model }
    private var router: Router { shell.router }
    private var design: LiveDesign { shell.design }
    private var companyThreads: CompanyThreadsCoordinator { shell.companyThreads }
    private var groupThreads: GroupThreadsCoordinator { shell.groupThreads }
    private var personHandles: PersonHandleLookup { shell.personHandles }
    private var teamSpaceGate: TeamSpaceBetaGate { shell.teamSpaceGate }

    @ViewBuilder var body: some View {
        if let store = model.conversation, store.roomID == roomID {
            let classification = model.companyWorkspace.roomClassification(roomID)
            let botDMClaim = model.presentationBotDMClaim(roomID: roomID)
            let neutralBotDMFace = RoomRootDestination.usesNeutralBotDMFace(classification, botDMClaim: botDMClaim)
            let companyBot = shell.companyBotChatContext(roomID: roomID, neutralRoomFace: neutralBotDMFace)
            ChatScreen(
                store: store, design: design, avatar: neutralBotDMFace ? nil : model.conversationAvatar,
                info: model.chatInfoPresentation(roomID: roomID),
                teamSpaceChat: RoomRootDestination.flatTeamSpaceChat(classification, botDMClaim: botDMClaim),
                neutralRoomFace: neutralBotDMFace,
                infoActions: ChatInfoActions(
                    setPinned: { model.setRoomPinned($0, isPinned: $1) },
                    setMuted: { model.setRoomMuted($0, isMuted: $1) },
                    deleteAppRoom: { roomID in
                        model.hideAppRoom(roomID)
                        router.popHomeToRoot()
                    },
                    leaveCompany: { companyID in
                        Task { await model.companyWorkspace.leave(companyID: companyID) }
                    },
                    assistantDefinition: model.assistantDefinitionActions(roomID: roomID),
                    assistantModels: model.assistantModelActions(roomID: roomID),
                    assistantModelDestinations: model.assistantModelDestinationActions(roomID: roomID),
                    assistantHome: model.assistantHomeActions(roomID: roomID),
                    assistantAvatar: model.assistantAvatarActions(roomID: roomID),
                    assistantPresentation: model.assistantPresentationActions(roomID: roomID),
                    assistantRoutines: model.assistantRoutineActions(roomID: roomID),
                    assistantHandles: model.assistantHandleActions(roomID: roomID),
                    assistantRetire: model.assistantRetireActions(roomID: roomID),
                    onAssistantRetired: { router.popHomeToRoot() },
                    openStore: { router.openStore(shelf: $0) },
                    // The Chief of Staff and "You" offer no Delete chat, Leave or Ignore (lane 2 D5).
                    exitRoom: model.offersPersonalExits(roomID: roomID) ? { roomID, action in
                        model.exitRoom(roomID, action)
                        router.popHomeToRoot()
                    } : nil,
                    setIgnored: model.offersPersonalExits(roomID: roomID)
                        ? { await model.setIgnored(userID: $0, ignored: $1) } : nil,
                    viewerIsFounder: model.isFounderAccount,
                    setLowPriority: { model.setRoomLowPriority($0, isLowPriority: $1) },
                    loadDetails: { await model.chatPanelDetails(roomID: $0) },
                    moderateMember: { await model.moderateMember(roomID: $0, userID: $1, action: $2) },
                    assistantTurnStop: model.assistantTurnStopActions(roomID: roomID),
                    sharedCollections: model.sharedCollectionsOpener(roomID: roomID),
                    companyChannel: CompanyChannelActions(
                        loadFacts: { await model.companyChannelFacts(roomID: $0) },
                        loadPinned: { await model.companyPinnedRows(roomID: $0) },
                        // Wave 1: the channel's admission controls; leaving closes the channel.
                        admission: model.companyWorkspace.channelHooks(
                            roomID: roomID,
                            openRoom: { shell.routeFromRootDestination($0) },
                            onExit: { router.popHomeToRoot() })),
                    appPanel: model.appPanelActions(roomID: roomID),
                    appManage: model.appManageActions(roomID: roomID),
                    agentDesk: model.agentDeskActions(roomID: roomID),
                    // HC-7: Rename from the panel (desktop conversation menu).
                    rename: model.offersPersonalExits(roomID: roomID)
                        ? ChatRenameActions(request: { await model.renameRequest(roomID: $0) },
                                            save: { await model.rename($0, to: $1) }) : nil,
                    // S3: the four-choice room notification menu.
                    notifications: model.chatNotificationActions,
                    handles: personHandles,
                    groupThreads: groupThreads.panelThreads(roomID: roomID),
                    roomPins: groupThreads.panelPins(roomID: roomID),
                    personalContact: model.personalContactPeer(roomID: roomID).flatMap { peer in
                        shell.personalContactsActions.map { PersonalContactInfoActions(peerUserID: peer, contacts: $0) }
                    },
                    assistantReachability: model.assistantReachabilityContext(roomID: roomID)
                ),
                appBot: model.appBotPresentation(roomID: roomID),
                loadAppBotComposerActions: { await model.loadAppComposerActions(roomID: roomID) },
                appBotComposerReadKey: model.appComposerReadKey(roomID: roomID),
                appBotCatalog: model.appBotCatalogPresentation(),
                appBotChatChips: model.appBotChatChipsContext(roomID: roomID),
                onOpenAppBot: { router.open(app: $0) },
                // A first-party board link stays in Atum (desktop `openMatrixMarkdownLink`):
                // Team space → that company → Board, and the card.
                onOpenCompanyBoard: { target in
                    // REL-B1: without beta features Team Space is hidden, so a board
                    // link opens nothing and no board request waits for a later account.
                    guard !teamSpaceGate.isHidden else { return }
                    if router.spaceSwitchEnabled {
                        // Sol R1 P1 #3: the board's company becomes the scope
                        // and the workspace together. Staying inside the
                        // already-active company survives transient staleness;
                        // switching into another company requires fresh confirmation.
                        let eligibleCompanyIDs = router.spaceScope.companyID == target.companyID
                            ? model.companyWorkspace.retainedCompanyIDs
                            : model.companyWorkspace.confirmedCompanyIDs
                        guard eligibleCompanyIDs.contains(target.companyID),
                              model.companyWorkspace.requestBoardLink(target) else { return }
                        // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: the company's Board tab,
                        // whose root opens the card; the chat stays under Chats.
                        router.showCompanyPage(.board, companyID: target.companyID,
                                               confirmedCompanyIDs: eligibleCompanyIDs)
                    } else if model.companyWorkspace.requestBoardLink(target) {
                        router.showTeamSpaceRoot()
                    }
                },
                onBeginAppBotSetup: model.beginAppOnboarding,
                onOpenAppBotPage: { model.appRoutePage($0, routeID: $1, startParam: $2) },
                onOpenAppBotTerms: model.openAppTerms,
                appOnboardingPresented: model.appOnboarding != nil,
                mediaAccess: .live { [model] in model },
                voiceNotes: ChatVoiceNotes(available: { model.admitsVoiceNotes(for: $0) },
                                           engine: { model.voiceNoteEngine(for: $0) }),
                loadMatrixThumbnail: { uri, pixelSide in
                    await model.avatarThumbnail(uri: uri, pixelSide: pixelSide)
                },
                firstRunContext: model.firstRunContext(roomID: roomID),
                founderIntro: model.founderIntroPresentation(roomID: roomID),
                companyNotice: model.companyChatNotice(roomID: roomID),
                conversationChat: model.conversationChat(roomID: roomID),
                conversationActions: conversationChatActions,
                dismissPresentationRequest: shell.state.dismissChatPresentationRequest,
                onPresentationChanged: { active in
                    if router.activeRoomID == roomID { router.presentationChanged(active) }
                },
                openThreads: model.offersCompanyThreads(roomID: roomID)
                    ? { rootID in companyThreads.open(roomID: roomID, rootID: rootID) }
                    : groupThreads.panelThreads(roomID: roomID) == nil ? nil : { rootID in
                        groupThreads.open(rootID.map { .thread(roomID: roomID, rootID: $0, focusEventID: nil) }
                            ?? .list(roomID: roomID))
                    },
                threadPanelPresented: companyThreads.panel?.roomID == roomID,
                lookActions: model.chatLookActions(roomID: roomID),
                agentScreen: model.agentScreenEntry(roomID: roomID),
                headerSeed: model.chatHeaderSeed(roomID: roomID),
                transcriptAvailability: store.initialTimelineState == .unavailable ? .unavailable : .automatic,
                // REL-B2: any chat an assistant reads (its own chat, a group
                // or team room with an assistant member) asks before anything
                // reaches it.
                aiConsentAllow: model.aiConsentGatesRoom(roomID: roomID, focusedContext: store.aiConsentContext)
                    ? { model.setAIProviderConsent(.allowed) } : nil,
                macPairingPresence: model.macPairingPresence,
                chatMemory: model.chatMemoryContext(roomID: roomID),
                companyBot: companyBot,
                thumbnailLoader: model.chatThumbnailLoader
            )
            .modifier(CompanyThreadPanelHost(model: model, design: design, coordinator: companyThreads,
                                             roomID: roomID))
            // The channel's thread sheet draws the same bot (its face and name open its card).
            .environment(\.companyBotChatContext, companyBot)
            // REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: opening the bot's DM or a
            // channel reads the bot profile again, so a rename made elsewhere
            // (another device, Settings, the server) shows here without first
            // visiting Settings › AI. Single-flight in the store.
            .task(id: companyBot?.scope) {
                guard let companyBot else { return }
                await companyBot.actions.refresh(companyID: companyBot.companyID)
            }
            .modifier(GroupThreadsHost(model: model, design: design, coordinator: groupThreads, roomID: roomID))
            // Chat parity ML6: Forward, link cards and the room-upgrade band.
            .modifier(ChatActionsHost(model: model, design: design, roomID: roomID,
                                      dismissPresentationRequest: shell.state.dismissChatPresentationRequest,
                                      openRoom: { await shell.openRoomAndRoute($0) }))
            .task(id: model.privateCosTurnKey(roomID: roomID)) {
                await model.refreshPrivateCosTurnPresentation(roomID: roomID)
            }
            .task(id: "\(roomID)|\(model.presentationBotDMClaimScope ?? "")") {
                guard model.presentationBotDMClaimScope != nil else { return }
                let classification = model.companyWorkspace.roomClassification(roomID)
                if RoomRootDestination.shouldCheckBotDMClaim(classification) {
                    await model.checkPresentationBotDMClaim(roomID: roomID)
                }
            }
        } else if let opening = model.appBotRoomOpening, opening.roomID == roomID {
            AppBotRoomOpeningView(opening: opening, design: design) {
                model.retryAppBotJoin(roomID: roomID)
            }
        } else {
            design.color("ground", scheme: scheme).ignoresSafeArea()
        }
    }

    /// Add people and Hide from inside an open conversation.
    private var conversationChatActions: ConversationChatActions {
        let store = model.companyWorkspace.conversations
        return ConversationChatActions(
            people: { companyID, kept in model.companyWorkspace.conversationPeople(companyID: companyID, excluding: kept) },
            addPeople: { companyID, sourceID, others in
                await model.companyWorkspace.addConversationPeople(
                    companyID: companyID, sourceConversationID: sourceID, others: others)
            },
            convert: { companyID, conversationID, memberRef, name in
                await model.companyWorkspace.convertGroupConversation(
                    companyID: companyID, conversationID: conversationID, memberRef: memberRef, name: name)
            },
            hide: { companyID, conversationID in
                if await store.setHidden(companyID: companyID, conversationID: conversationID, hidden: true),
                   model.companyWorkspace.activeCompanyID == companyID {
                    router.popTeamSpaceToRoot()
                }
            },
            routeToRoom: { companyID, roomID in shell.requestRoomOpen(roomID, requiringCompany: companyID) })
    }
}

/// Single presentation state machine for the scene-local capture window.
/// Opens immediately from `.starting` or `.attention` so the underlying screen
/// never flashes and setup transitions straight into recording in one window.
struct CaptureOverlayPresentation {
    enum Target: Equatable {
        case capture(UUID)
        case attention(UUID)
    }

    private(set) var target: Target?
    private var lastRevealToken: UInt64 = 0
    private var dismissedCaptureID: UUID?

    var presentedID: UUID? {
        switch target {
        case let .capture(id), let .attention(id): id
        case nil: nil
        }
    }

    var isPresented: Bool { target != nil }

    private static func requiresForegroundAttention(_ phase: CaptureActivityState.Phase) -> Bool {
        switch phase {
        case .failed, .micBusy, .needsAction:
            true
        case .recording, .saving, .sent, .savedOnPhone, .sending, .tooShort:
            false
        }
    }

    mutating func update(_ state: CaptureController.State,
                         attention: CaptureController.Attention? = nil,
                         revealToken: UInt64 = 0,
                         isBackground: Bool) {
        guard !isBackground else { suspendForBackground(); return }
        let revealed = revealToken != lastRevealToken
        lastRevealToken = revealToken
        switch state {
        case let .starting(capture), let .recording(capture), let .saving(capture):
            if dismissedCaptureID != capture.id {
                dismissedCaptureID = nil
            }
            target = .capture(capture.id)
        case let .completed(capture, phase):
            if case .capture(capture.id) = target {
                break
            } else if revealed {
                dismissedCaptureID = nil
                target = .capture(capture.id)
            } else if Self.requiresForegroundAttention(phase), dismissedCaptureID != capture.id {
                target = .capture(capture.id)
            } else if let attention {
                target = .attention(attention.id)
            } else {
                target = nil
            }
        case .idle:
            dismissedCaptureID = nil
            if let attention {
                target = .attention(attention.id)
            } else {
                target = nil
            }
        }
    }

    mutating func suspendForBackground() {
        target = nil
    }

    mutating func end() {
        if case let .capture(id) = target {
            dismissedCaptureID = id
        }
        target = nil
    }
}

/// A single scene-local window owns the recorder, in-place setup, and error
/// states directly as its `UIHostingController` root view so there is no
/// intermediate cover delay, flash, or conflict with underlying sheets.
private struct CaptureOverlayAnchor: UIViewRepresentable {
    struct Request {
        let state: CaptureController.State
        /// This capture's measured upload while `.sending`; nil otherwise.
        let uploadFraction: Double?
        let attention: CaptureController.Attention?
        let revealToken: UInt64
        let controller: CaptureController
        let design: LiveDesign
        let destinations: [CaptureDestination]
        let selectedDestination: CaptureDestination?
        let onSelectDestination: @MainActor (String) -> Void
        let onStartOrRevealFromApp: @MainActor () async -> Void
        let onAllowMicrophone: @MainActor (UUID) async -> Void
        let needsAIConsent: Bool
        let onPreflightSetup: @MainActor (UUID) async -> VoiceCaptureSetupPreflight
        let onCompleteUnifiedSetup: @MainActor (UUID, CaptureTranscriptionConsentRequest?) async
            -> VoiceCaptureSetupResult
        let onOpenChat: @MainActor (CaptureDestination) -> Void
        let onOpenVoiceCaptureSettings: @MainActor () -> Void
        let onOpenSystemSettings: @MainActor () -> Void
    }

    var request: Request?

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        let center = NotificationCenter.default
        center.addObserver(view, selector: #selector(Anchor.sceneDidEnterBackground(_:)),
                           name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(view, selector: #selector(Anchor.sceneDidReturnToForeground(_:)),
                           name: UIScene.willEnterForegroundNotification, object: nil)
        center.addObserver(view, selector: #selector(Anchor.sceneDidReturnToForeground(_:)),
                           name: UIScene.didActivateNotification, object: nil)
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.request = request
        view.updatePresentation()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Void) {
        let center = NotificationCenter.default
        center.removeObserver(view, name: UIScene.didEnterBackgroundNotification, object: nil)
        center.removeObserver(view, name: UIScene.willEnterForegroundNotification, object: nil)
        center.removeObserver(view, name: UIScene.didActivateNotification, object: nil)
        view.endPresentation()
    }

    final class Anchor: UIView {
        var request: Request?
        private var overlayWindow: UIWindow?
        private var hostController: UIHostingController<WindowRoot>?
        private weak var previousKeyWindow: UIWindow?
        private var presentation = CaptureOverlayPresentation()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updatePresentation()
        }

        @objc func sceneDidEnterBackground(_ notification: Notification) {
            guard let scene = notification.object as? UIWindowScene, scene === window?.windowScene else { return }
            // UIKit can background the scene before SwiftUI updates the anchor.
            suspendPresentation()
        }

        @objc func sceneDidReturnToForeground(_ notification: Notification) {
            guard let scene = notification.object as? UIWindowScene, scene === window?.windowScene else { return }
            // Re-evaluate on both willEnterForeground and didActivate so a SwiftUI
            // scenePhase vs UIWindowScene.activationState race never strands an
            // active capture or actionable error overlay unshown.
            updatePresentation(forceForeground: true)
        }

        func updatePresentation(forceForeground: Bool = false) {
            guard let request, let scene = window?.windowScene else { suspendPresentation(); return }
            let isBackground = forceForeground ? false : (scene.activationState == .background)
            presentation.update(request.controller.state,
                                attention: request.controller.attention,
                                revealToken: request.controller.revealToken,
                                isBackground: isBackground)
            guard let target = presentation.target else {
                hideOverlayWindow()
                return
            }
            let root = WindowRoot(
                request: request,
                onFinished: { [weak self] in
                    guard let self, self.presentation.target == target else { return }
                    self.endPresentation()
                },
                onDismissAttention: { [weak self] in
                    guard let self, self.presentation.target == target else { return }
                    self.endPresentation()
                }
            )
            if let hostController, let overlayWindow {
                overlayWindow.overrideUserInterfaceStyle = window?.overrideUserInterfaceStyle
                    ?? AtumAppearance.current().interfaceStyle
                hostController.rootView = root
                if overlayWindow.isHidden {
                    overlayWindow.makeKeyAndVisible()
                }
                return
            }
            previousKeyWindow = scene.keyWindow
            let overlay = UIWindow(windowScene: scene)
            overlay.windowLevel = .alert
            overlay.overrideUserInterfaceStyle = window?.overrideUserInterfaceStyle
                ?? AtumAppearance.current().interfaceStyle
            let host = UIHostingController(rootView: root)
            host.view.backgroundColor = .clear
            overlay.rootViewController = host
            hostController = host
            overlayWindow = overlay
            overlay.makeKeyAndVisible()
        }

        func suspendPresentation() {
            presentation.suspendForBackground()
            hideOverlayWindow()
        }

        func endPresentation() {
            presentation.end()
            hideOverlayWindow()
        }

        private func hideOverlayWindow() {
            let wasKey = overlayWindow?.isKeyWindow == true
            overlayWindow?.isHidden = true
            overlayWindow?.rootViewController = nil
            hostController = nil
            overlayWindow = nil
            if wasKey { previousKeyWindow?.makeKey() }
            previousKeyWindow = nil
        }
    }

    private struct WindowRoot: View {
        let request: Request
        let onFinished: () -> Void
        let onDismissAttention: () -> Void

        var body: some View {
            Group {
                if let phase = VoiceCaptureOverlay.Phase(
                    request.controller.state,
                    hasLocalCopy: request.controller.completedHasLocalCopy
                ) {
                    VoiceCaptureOverlay(
                        design: request.design,
                        phase: phase,
                        audioLevel: request.controller.audioLevel,
                        uploadFraction: request.uploadFraction,
                        destinations: request.destinations,
                        selectedDestination: request.selectedDestination,
                        onSelectDestination: { assistantUserID in
                            request.onSelectDestination(assistantUserID)
                        },
                        showsActionButtonHint: request.controller.lastCaptureSource != .inApp,
                        stop: { id in
                            Task { await request.controller.stopFromUser(captureID: id, trigger: .inAppOverlay) }
                        },
                        cancel: { id in
                            Task { await request.controller.cancel(captureID: id) }
                        },
                        onFinished: {
                            request.controller.dismissCompleted()
                            onFinished()
                        },
                        onRetry: {
                            Task { await request.onStartOrRevealFromApp() }
                        },
                        onOpenVoiceCaptureSettings: {
                            request.controller.dismissCompleted()
                            onFinished()
                            request.onOpenVoiceCaptureSettings()
                        },
                        onOpenChat: { destination in
                            request.controller.dismissCompleted()
                            onFinished()
                            request.onOpenChat(destination)
                        }
                    )
                } else if let attention = request.controller.attention {
                    VoiceCaptureAttentionOverlay(
                        design: request.design,
                        attention: attention,
                        actions: .init(
                            allowMicrophone: {
                                await request.onAllowMicrophone(attention.id)
                            },
                            needsAIConsent: request.needsAIConsent,
                            isCurrent: { request.controller.attention?.id == attention.id },
                            preflightSetup: {
                                await request.onPreflightSetup(attention.id)
                            },
                            completeUnifiedSetup: { shown in
                                await request.onCompleteUnifiedSetup(attention.id, shown)
                            },
                            recordNow: {
                                await request.onStartOrRevealFromApp()
                            },
                            openSystemSettings: {
                                request.onOpenSystemSettings()
                            },
                            dismiss: {
                                guard request.controller.attention?.id == attention.id else { return }
                                request.controller.dismissAttention()
                                onDismissAttention()
                            },
                            openRecordings: {
                                guard request.controller.attention?.id == attention.id else { return }
                                request.controller.dismissAttention()
                                onDismissAttention()
                                request.onOpenVoiceCaptureSettings()
                            }
                        )
                    )
                    .id(attention.id)
                }
            }
            .atumDesign(request.design)
        }
    }
}
