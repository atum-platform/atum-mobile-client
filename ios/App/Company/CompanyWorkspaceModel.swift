import AtumChat
import AtumNativeAPI
import Foundation
import MatrixRustSDK
import Observation

// The phone's Team Space state (B19 S4): one probe, the company list, each
// company's channel directory and member snapshot, the join/leave
// convergence, and the room classification. It holds no authority: every
// value comes from the 1.1 wire and every action re-reads the platform.

/// A company invitation waiting at the top of Workplace.
struct CompanyHomeRow: Identifiable, Equatable {
    let id: String
    let companyID: String
    /// The platform invitation ID.
    let invitationID: String
    let title: String
    let subtitle: String?
}

struct CompanyChannelRow: Identifiable, Equatable {
    let id: String
    let title: String
    let state: String
    let roomID: String?
    let memberCount: Int
    let canOpen: Bool
    /// Unread and mention mark from the Matrix room, by Home's `Badge` rule.
    var badge: Badge = .none
    var isMuted = false
    /// The person's own Matrix `m.favourite` tag on the channel room (TS-13 Favorites).
    var isFavourite = false
    /// The platform's channel state is archived (TS-13 Archived, collapsed).
    var isArchived = false
    /// Wave 1: a private channel (channel admission on); drawn with a lock instead of "#".
    var isPrivate = false

    var isBold: Bool { TeamSpaceBadges.isBold(badge) }
}

/// How one create ended. `roomID` is the new company's default channel once
/// the phone could open it; nil while the channel is still being prepared (the
/// list says so).
enum CompanyCreateResult: Equatable {
    case created(roomID: String?)
    case failed(CompanyCreateFailure)
}

/// One company in the switcher sheet.
struct CompanySwitcherEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let badge: Badge
    let isActive: Bool
}

struct CompanyMemberRow: Identifiable, Equatable {
    let id: String
    let name: String
    let handle: String?
    let role: String
    let state: String?
    let memberState: CompanyMemberState
    let isSelf: Bool
    /// The member's photo (`mxc://`), from the platform snapshot.
    var avatarURI: String? = nil
    /// Admins' pill is a shade stronger (desktop `RoleBadge`).
    var isAdmin = false
}

/// The private Chief of Staff row of Direct messages (desktop
/// `conversation-sections.tsx:238–275`): never a channel, never a room name.
struct ChiefOfStaffRowPresentation: Equatable {
    let status: CompanyPrivateCosRowStatus
    /// The bound room, once the platform has made one.
    let roomID: String?
    /// The platform's frozen display name from the 1.3 capability, until the export has the word.
    let platformName: String?
    var badge: Badge = .none
    var isMuted = false
    /// The company bot's canonical identity (M2b): its owner-set name, handle and
    /// portrait, or the legacy label while the profile is unavailable.
    var bot: CompanyBotIdentity = .legacyFallback
    /// S4 server-supplied `agentDisplayName`, used before the bot profile store answers.
    var onboardingDisplayName: String? = nil

    /// Ready (or bound) opens; not available and paused ask again; a served pair still
    /// setting up may be tapped too (it ensures, as on the desktop).
    var isActionable: Bool { status != .settingUp || isServed }
    /// A strict view is held (not only discovery).
    var isServed = false
}

/// The Direct messages section, present for every loaded company (desktop
/// `company-workspace.tsx:2996–3030`): "You", then the Chief of Staff, then the
/// platform's conversations. Only the conversation rows and "+" depend on the
/// conversations family being on (`conversations`).
struct DirectMessagesPresentation: Equatable {
    enum Entry: Equatable {
        case notes
        case chiefOfStaff
        case conversation(String)
    }

    /// The person's own name and face for "You".
    var selfName: String?
    var selfAvatarURI: String?
    /// The notes room already known for this company, so the row can show as current.
    var notesRoomID: String?
    var chief: ChiefOfStaffRowPresentation?
    /// Nil while the server, the feature or the tenant keeps company DMs off: no rows, no "+".
    var conversations: ConversationSectionPresentation?

    /// The rows in the order they are drawn (hidden conversations fold away after these).
    var order: [Entry] {
        [.notes] + (chief == nil ? [] : [.chiefOfStaff])
            + (conversations?.rows.map { .conversation($0.id) } ?? [])
    }
}

/// The active company's Workplace root: its channel list and header state.
struct CompanyWorkspacePresentation: Identifiable, Equatable {
    let id: String
    let title: String
    let channels: [CompanyChannelRow]
    let members: [CompanyMemberRow]
    let channelsLoading: Bool
    let membersLoading: Bool
    let leavePending: Bool
    let notice: String?
    let error: String?
    /// True when the last member-snapshot refresh failed while retaining a cached snapshot.
    var membersStale = false
    /// Company DMs and group DMs; nil unless the server, the feature and the tenant all say yes.
    var conversations: ConversationSectionPresentation?
    /// The whole Direct messages section, which is always there for a loaded company.
    var directMessages = DirectMessagesPresentation()
    /// S4: truthful CoS DM preparing/retry destination active right after creating this company.
    var ownerDmOnboarding: CompanyOwnerDmOnboardingDestination? = nil
}

/// The Matrix unread state of every company channel room, by room ID. The app
/// derives it from the live room list; the model never reads Matrix itself.
typealias CompanyRoomSignals = [String: Badge.Input]

/// A tapped board link waiting for Team space (desktop `$companyBoardLinkRequest`,
/// `team-space/board-links.ts`): the serial makes a second tap on the same link a new request.
struct CompanyBoardLinkRequest: Equatable {
    let serial: UInt64
    let target: CompanyBoardLinkTarget
}

enum CompanyRoomClassification: Equatable {
    case company(CompanyRoomClaim)
    /// A company DM or group DM, believed because the conversation directory lists it.
    case conversation(ConversationRoomClaim)
    case privateCos(companyID: String)
    /// The person's own notes room for a company ("You"), proven by its create content.
    case notesSelf(companyID: String)
    /// Claims to be a company conversation and is not listed: shown nowhere.
    case quarantined
    case personal
    case unknown
}

@MainActor
@Observable
final class CompanyWorkspaceModel {
    enum Phase: Equatable {
        case idle
        case probing
        /// The server speaks 1.1. `list` may still be empty.
        case ready
        /// A v1 server (or a rolled-back Shell): hide every 1.1 surface.
        case hidden
        case unavailable
    }

    private(set) var phase = Phase.idle
    private(set) var list: CompanyList?
    private(set) var channelsByCompany = [String: CompanyChannelDirectory]()
    private var snapshotCache = CompanySnapshotCache()
    var snapshotsByCompany: [String: CompanySnapshot] { snapshotCache.snapshots }
    var staleSnapshotCompanyIDs: Set<String> { snapshotCache.staleCompanyIDs }
    func isSnapshotStale(companyID: String) -> Bool { snapshotCache.isStale(companyID: companyID) }
    private(set) var channelsLoading = Set<String>()
    private(set) var membersLoading = Set<String>()
    private(set) var leavePending = Set<String>()
    /// Companies whose leave was acknowledged while the company list still
    /// names them (its refresh is asynchronous). Dropped once the list no
    /// longer lists them, and with the account.
    private(set) var departedCompanies = Set<String>()

    func clearDepartedCompany(_ companyID: String) {
        departedCompanies.remove(companyID)
    }
    private(set) var actionFailureToken: UInt64 = 0
    private(set) var roomDirectory = CompanyRoomDirectory()
    private(set) var classificationComplete = false
    private(set) var classificationBase: UInt64 = 0
    /// Re-run room classification when this changes: the company directories, the type claims
    /// and the conversation claims all feed it.
    var classificationRevision: UInt64 { classificationBase &+ conversations.revision }
    /// Company DMs and group DMs (wire 1.5). The directory it keeps is the only authority for
    /// "this Matrix room is a conversation".
    let conversations = CompanyConversationStore()
    /// Team Space wave 1: channel admission (wire 1.4). While it is on, its admitted
    /// directory is the only authority for which channels this person sees.
    let channelAdmission = TeamSpaceChannelStore()
    private(set) var privateCosBindings = CompanyPrivateCosBindings()
    /// The latest board link tapped in any chat, until Team space shows its board.
    private(set) var boardLinkRequest: CompanyBoardLinkRequest?
    @ObservationIgnored private var boardLinkSerial: UInt64 = 0
    /// The last strict view per company and its availability (desktop `$companyPrivateCos`).
    private(set) var privateCosStates = [String: CompanyPrivateCosState]()
    /// Before a view is served: still asking, or asked and nothing usable came back.
    private(set) var privateCosDiscovery = [String: CompanyPrivateCosDiscovery]()
    /// The 1.3 capability's frozen display name.
    private(set) var privateCosPlatformName: String?
    /// Company → the person's notes room for it, from Matrix create content (`CompanyNotesSelf`).
    private(set) var notesSelfRooms = [String: String]()
    /// REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 M2b: the open company's bot identity from
    /// `CompanyBotProfileStore`, set by the root. One company at a time; every other
    /// company (and every room outside it) reads the legacy fallback.
    private(set) var botIdentityCompanyID: String?
    private(set) var openCompanyBotIdentity: CompanyBotIdentity = .legacyFallback

    /// Set by the root: the production client, the Matrix presence the
    /// convergence asks about, and the existing chat's join.
    @ObservationIgnored var clientProvider: () -> CompanyWorkspaceAPI? = { nil }
    /// Read-only private-CoS discovery and views, using the same account client.
    @ObservationIgnored var privateCosProvider: () -> CompanyPrivateCosAPI? = { nil }
    /// S4 owner-DM onboarding probe and retry (`GET/POST /companies/{id}/onboarding`).
    @ObservationIgnored var onboardingProvider: () -> CompanyOnboardingAPI? = { nil }
    /// Fires when background S4 onboarding convergence verifies a joined, ready CoS DM room.
    @ObservationIgnored var onOwnerDmOnboardingReady: ((_ companyID: String, _ roomID: String) -> Void)?
    /// Truthful S4 CoS DM preparing/retry destination active for a newly created company.
    private(set) var ownerDmOnboarding: CompanyOwnerDmOnboardingDestination?
    /// Server-supplied S4 `agentDisplayName` per company for immediate named-bot display.
    private(set) var ownerDmAgentDisplayNames = [String: String]()
    /// Existing Matrix room content, never a new untranslated label.
    @ObservationIgnored var privateCosRoomTitle: (String) -> String? = { _ in nil }
    /// The same client's 1.3 discovery and 1.5 conversation calls; nil keeps Direct messages off.
    @ObservationIgnored var conversationsProvider: () -> CompanyConversationsAPI? = { nil }
    /// The same client's invite, invite-link and channel-create calls (TS-11, TS-13).
    @ObservationIgnored var invitesProvider: () -> CompanyInvitesAPI? = { nil }
    /// The same client's channel admission and email invitation calls (wave 1).
    @ObservationIgnored var channelAdmissionProvider: () -> CompanyChannelAdmissionAPI? = { nil }
    /// Invite readiness profile 1, read after each probe that says team admin is on.
    var inviteReadiness: CompanyInviteReadiness?
    /// Wire 1.10 discovery: owners and admins may invite an existing account picked
    /// from the people directory (by Matrix user ID, no handle needed).
    var directoryInvitations = false
    /// A channel create in flight or whose answer was lost, by company and name, so the
    /// same press replays the same request instead of making a second channel.
    @ObservationIgnored var channelCreateRequests = [String: String]()
    /// Bumped with every account scope; an invite or create answer from an older scope is dropped.
    @ObservationIgnored var inviteEpoch: UInt64 = 0
    @ObservationIgnored var presence: (String) -> CompanyRoomPresence = { _ in .unknown }
    @ObservationIgnored var join: (String) async -> Bool = { _ in false }
    /// The one join a company conversation's room may have: its invitation is accepted only by the
    /// directory-confirmed conversation convergence. `join` (channels) never joins such a room.
    @ObservationIgnored var conversationJoin: (String) async -> Bool = { _ in false }
    @ObservationIgnored var copy: CompanyCopy?
    /// Rooms that belonged to a company the person just left, so the open
    /// chat can close instead of reading a banned room.
    @ObservationIgnored var onLeft: (Set<String>) -> Void = { _ in }
    /// The open company may have changed (a selection, a list read, a leave
    /// starting, finishing or failing). Company-scoped stores bound to the open
    /// company (Team Space People & roles) re-bind here instead of waiting for
    /// a view to notice.
    @ObservationIgnored var onActiveCompanyMayChange: () -> Void = {}

    @ObservationIgnored private var leaveTracker = CompanyLeaveTracker()
    /// The create in flight, kept until its outcome is known so a retry after
    /// a lost answer replays the same request instead of making a second company.
    @ObservationIgnored private var createTracker = CompanyCreateTracker()
    @ObservationIgnored private var isCreating = false
    /// The create in flight, so sign-out can cancel it.
    @ObservationIgnored private var createTask: Task<CompanyCreateResult, Never>?
    /// Bumped whenever the account scope ends or changes. A create captures it
    /// when it starts and every completion path checks it, so a create that was
    /// started for one account can never write into the next one.
    @ObservationIgnored private var accountEpoch: UInt64 = 0
    @ObservationIgnored private var journal = CompanyLeaveJournal()
    /// "Not now" answers and the company last shown, kept per account.
    @ObservationIgnored private var prefs = CompanyLocalPrefs()
    @ObservationIgnored private var prefsJournal = CompanyLocalPrefsJournal()
    private(set) var prefsRevision: UInt64 = 0
    @ObservationIgnored private var noticeCompanies = Set<String>()
    @ObservationIgnored private var actionError: String?
    @ObservationIgnored private var actionErrorCompany: String?
    @ObservationIgnored private(set) var generation: UInt64 = 0
    @ObservationIgnored private var leaveTasks = [String: Task<Void, Never>]()
    @ObservationIgnored private var hasLoadedJournal = false
    @ObservationIgnored private var knownPersonalRoomIDs = Set<String>()
    @ObservationIgnored private var quarantinedCompanyRoomIDs = Set<String>()
    /// Rooms whose create event claims the company conversation type. A display hint
    /// only (anyone can create a room of any type): such a room shows nowhere unless the
    /// conversation directory lists it with that room id.
    @ObservationIgnored private var conversationTypeClaims = Set<String>()
    @ObservationIgnored private var accountScopeID: String?
    /// Companies whose first visit already asked the platform to make an uncreated pair.
    @ObservationIgnored private var privateCosVisited = Set<String>()
    @ObservationIgnored private var privateCosEnsures = [String: Task<Void, Never>]()
    /// Active S4 post-create onboarding poll/retry task and monotonic fence epoch.
    @ObservationIgnored private var ownerDmOnboardingTask: Task<Void, Never>?
    @ObservationIgnored private var ownerDmOnboardingEpoch: UInt64 = 0

    private func client() -> CompanyWorkspaceAPI? { clientProvider() }

    init() {
        conversations.clientProvider = { [weak self] in self?.conversationsProvider() }
        conversations.selfRef = { [weak self] companyID in
            self?.snapshotsByCompany[companyID]?.members.first(where: \.isSelf)?.memberRef
        }
        conversations.onAuthorityLost = { [weak self] rooms in self?.onLeft(rooms) }
        conversations.presence = { [weak self] in self?.presence($0) ?? .unknown }
        conversations.join = { [weak self] in await self?.conversationJoin($0) ?? false }
        conversations.fallbackName = { [weak self] in
            self?.copy?.text(CompanyCopyKey("someone")) ?? "…"
        }
        channelAdmission.clientProvider = { [weak self] in self?.channelAdmissionProvider() }
        channelAdmission.profile = { [weak self] in self?.teamSpaceProfile ?? .legacy }
        channelAdmission.viewer = { [weak self] companyID in
            let me = self?.snapshotsByCompany[companyID]?.members.first(where: \.isSelf)
            return (me?.memberRef, me?.role == .admin && me?.state == .active)
        }
        channelAdmission.applyDirectory = { [weak self] companyID, directory in
            self?.applyAdmittedDirectory(directory, companyID: companyID)
        }
        channelAdmission.presence = { [weak self] in self?.presence($0) ?? .unknown }
        channelAdmission.join = { [weak self] roomID in
            guard let self else { return false }
            // The store joins only a room the current admitted directory claims. A group DM
            // converted to a private channel keeps its conversation create type (group DM
            // addendum), so that join is directory-confirmed, as the conversation convergence's is.
            if self.roomDirectory.isCompanyChannel(roomID) { return await self.conversationJoin(roomID) }
            return await self.join(roomID)
        }
        channelAdmission.afterChange = { [weak self] companyID in await self?.refreshCompany(companyID) }
    }

    // MARK: Reads

    func refresh() async {
        guard phase != .hidden, let client = client() else {
            if client() == nil { phase = .idle }
            return
        }
        generation &+= 1
        let scope = generation
        invalidateClassification()
        if phase == .idle || phase == .unavailable { phase = .probing }
        do {
            let read = try await client.companyList()
            guard scope == generation, self.client() === client else { return }
            switch read {
            case .v1:
                hideForDowngrade()
            case let .v1_1(value):
                await applyList(value, client: client, scope: scope)
            }
        } catch {
            guard scope == generation, self.client() === client else { return }
            if CompanyWireDegrade.shouldDegrade(error) {
                hideForDowngrade()
            } else if Self.accessRefused(error) {
                // End directory and search authority too. Unlike a wire downgrade,
                // a refusal can recover on a subsequent list read.
                list = nil
                phase = .unavailable
                retainCompanyData([])
                onActiveCompanyMayChange()
            } else {
                if list == nil { phase = .unavailable }
                snapshotCache.markAllRefreshFailed()
            }
            // A stale list stays; the next foreground retries.
        }
    }

    private static func accessRefused(_ error: Error) -> Bool {
        // NativeDomainClient already retried an unauthenticated request once.
        guard case let .refused(reason, _, _) = error as? CompanyAPIError else { return false }
        return reason == .denied || reason == .authentication
    }

    /// The channels sheet's refresh: one company, both reads.
    func refreshCompany(_ companyID: String) async {
        guard let client = client(), let id = try? NativeID(companyID),
              list?.companies.contains(where: { $0.id == id }) == true else { return }
        actionError = nil
        actionErrorCompany = nil
        generation &+= 1
        let scope = generation
        let wasComplete = classificationComplete
        invalidateClassification()
        async let channels = readChannels(id: id, companyID: companyID, client: client, scope: scope)
        async let snapshot = readSnapshot(id: id, companyID: companyID, client: client, scope: scope)
        let (directory, _) = await (channels, snapshot)
        guard scope == generation, self.client() === client,
              list?.companies.contains(where: { $0.id == id }) == true else { return }
        // Wave 1: after the members (the viewer's own ref), the admitted directory takes
        // over the company's channel rooms; a removed device loses them here. A transient
        // failure leaves classification incomplete (never "settled" on old authority); a
        // definitive refusal settles it with no channel admitted.
        var admittedRead = true
        if teamSpaceProfile.channels {
            await channelAdmission.refresh(companyID: companyID)
            admittedRead = channelAdmission.isSettled(companyID: companyID)
        }
        guard scope == generation, self.client() === client else { return }
        // The members are read first: a conversation's title needs to know who "me" is.
        let conversationsRead = await conversations.read(companyID: companyID)
        guard scope == generation, self.client() === client else { return }
        await readPrivateCos(companies: [companyID], scope: scope)
        guard scope == generation, self.client() === client else { return }
        if wasComplete, directory != nil, admittedRead, conversationsRead { setClassificationComplete(true) }
    }

    private func retainCompanyData(_ companies: Set<String>) {
        let removedCompanies = roomDirectory.companyIDs.subtracting(companies)
        var removedRooms = Set<String>()
        for companyID in removedCompanies {
            let rooms = roomDirectory.roomIDs(companyID: companyID)
            removedRooms.formUnion(rooms)
            quarantinedCompanyRoomIDs.formUnion(rooms)
        }
        for (company, view) in privateCosBindings.views where !companies.contains(company) {
            if let room = view.binding?.roomId { removedRooms.insert(room) }
        }
        removedRooms.formUnion(notesSelfRooms.compactMap { companies.contains($0.key) ? nil : $0.value })
        privateCosBindings.retain(companies: companies)
        privateCosStates = privateCosStates.filter { companies.contains($0.key) }
        privateCosDiscovery = privateCosDiscovery.filter { companies.contains($0.key) }
        ownerDmAgentDisplayNames = ownerDmAgentDisplayNames.filter { companies.contains($0.key) }
        if let activeOnboarding = ownerDmOnboarding, !companies.contains(activeOnboarding.companyID) {
            cancelOwnerDmOnboarding()
        }
        notesSelfRooms = notesSelfRooms.filter { companies.contains($0.key) }
        classificationBase &+= 1
        roomDirectory.retain(companies: companies)
        for companyID in conversations.roomDirectory.companyIDs.subtracting(companies) {
            removedRooms.formUnion(conversations.roomDirectory.roomIDs(companyID: companyID))
        }
        quarantinedCompanyRoomIDs.formUnion(removedRooms)
        conversations.retain(companies: companies)
        channelAdmission.retain(companies: companies)
        if !removedRooms.isEmpty { onLeft(removedRooms) }
        channelsByCompany = channelsByCompany.filter { companies.contains($0.key) }
        snapshotCache.retain(companies: companies)
    }

    private func applyList(_ value: CompanyList, client: CompanyWorkspaceAPI, scope: UInt64) async {
        list = value
        prunePrefs(value)
        if phase != .ready { phase = .probing }
        let companies = Set(value.companies.map(\.id.rawValue))
        retainCompanyData(companies)
        leavePending.formIntersection(companies)
        departedCompanies.formIntersection(companies)
        noticeCompanies.formIntersection(companies)
        onActiveCompanyMayChange()

        var directoriesComplete = true
        // One probe per refresh: Direct messages exist only while the server says so.
        await conversations.probe()
        guard scope == generation, self.client() === client else { return }
        await readInviteReadiness(scope: scope)
        guard scope == generation, self.client() === client else { return }
        for company in value.companies {
            let directory = await readChannels(id: company.id, companyID: company.id.rawValue,
                                               client: client, scope: scope)
            if directory == nil { directoriesComplete = false }
            guard scope == generation, self.client() === client else { return }
            _ = await readSnapshot(id: company.id, companyID: company.id.rawValue,
                                   client: client, scope: scope)
            guard scope == generation, self.client() === client else { return }
            guard list?.companies.contains(where: { $0.id == company.id }) == true else { continue }
            if teamSpaceProfile.channels {
                await channelAdmission.refresh(companyID: company.id.rawValue)
                if !channelAdmission.isSettled(companyID: company.id.rawValue) { directoriesComplete = false }
            }
            // After the members: the picker and the titles need the caller's own ref.
            if !(await conversations.read(companyID: company.id.rawValue)) { directoriesComplete = false }
        }
        guard scope == generation, self.client() === client, phase != .hidden else { return }
        // Publish company access before any positive binding removes a Home row.
        phase = .ready
        await readPrivateCos(companies: list?.companies.map { $0.id.rawValue } ?? [], scope: scope)
        guard scope == generation, self.client() === client, phase != .hidden else { return }
        setClassificationComplete(directoriesComplete)
        await resumePendingLeaveIfNeeded(client: client, listedCompanies: companies)
    }

    /// A positive GET binding is the only private-CoS classification input.
    /// Failures retain prior positive knowledge and retry on every refresh.
    /// The same reads keep each company's row state (desktop `loadCompanyPrivateCos`):
    /// a failed read keeps the last view as paused or not available, a refusal that
    /// ends the scope drops it, and a company never served says not available.
    private func readPrivateCos(companies: [String], scope: UInt64) async {
        guard !companies.isEmpty, let api = privateCosProvider(), let account = accountScopeID else { return }
        for company in companies where privateCosStates[company] == nil {
            privateCosDiscovery[company] = .checking
        }
        func current() -> Bool { scope == generation && privateCosProvider() === api && accountScopeID == account }
        do {
            let capability = try await api.companyPrivateCosCapability()
            guard current() else { return }
            privateCosPlatformName = capability.displayName
            for company in companies {
                if privateCosStates[company] != nil { privateCosStates[company]?.loading = true }
                do {
                    let view = try await api.companyPrivateCosView(companyID: NativeID(company))
                    guard current() else { return }
                    guard view.pair.companyPrincipal.rawValue == company,
                          list?.companies.contains(where: { $0.id.rawValue == company }) == true
                    else { throw CompanyAPIError.invalid }
                    absorbPrivateCos(view, companyID: company, accountID: account)
                    LiveFlowLog.privateCosRead(view.binding == nil ? .unbound : .bound)
                } catch {
                    guard current() else { return }
                    privateCosReadFailed(company: company, error: error)
                    LiveFlowLog.privateCosRead(.unclassified)
                }
            }
        } catch {
            guard current() else { return }
            for company in companies { privateCosReadFailed(company: company, error: error) }
            LiveFlowLog.privateCosRead(.unclassified)
        }
        // The desktop's first admitted visit: an uncreated pair of the company on screen is
        // asked for once (`admitCompanyPrivateCosVisit`, trigger `first_company_visit`).
        if let active = activeCompanyID, companies.contains(active), !privateCosVisited.contains(active),
           privateCosStates[active]?.isUncreated == true {
            privateCosVisited.insert(active)
            await ensurePrivateCos(companyID: active, trigger: .firstCompanyVisit)
        }
    }

    private func absorbPrivateCos(_ view: CompanyPrivateCosView, companyID: String, accountID: String) {
        let oldRooms = privateCosBindings.roomIDs
        privateCosBindings.apply(view, companyID: companyID, accountID: accountID)
        knownPersonalRoomIDs.subtract(privateCosBindings.roomIDs)
        classificationBase &+= 1
        let removed = oldRooms.subtracting(privateCosBindings.roomIDs)
        if !removed.isEmpty { onLeft(removed) }
        if var state = privateCosStates[companyID] {
            state.served(view)
            privateCosStates[companyID] = state
        } else {
            privateCosStates[companyID] = CompanyPrivateCosState(view: view)
        }
        privateCosDiscovery[companyID] = nil
    }

    private func privateCosReadFailed(company: String, error: Error) {
        if privateCosStates[company] == nil || CompanyPrivateCosRowProjection.endsScope(error) {
            privateCosStates[company] = nil
            privateCosDiscovery[company] = .notAvailable
        } else {
            privateCosStates[company]?.failed(error)
        }
    }

    /// One ensure per company at a time; a retry of the same trigger replays its request ID
    /// (desktop `ensureCompanyPrivateCos`). Only a served, not-yet-ready pair is ensured.
    func ensurePrivateCos(companyID: String,
                          trigger: CompanyPrivateCosEnsureRequest.Trigger = .dmOpen) async {
        if let running = privateCosEnsures[companyID] { return await running.value }
        guard let api = privateCosProvider(), let account = accountScopeID,
              let id = try? NativeID(companyID), var state = privateCosStates[companyID],
              state.view.state != "ready" else { return }
        let requestID = state.ensureTrigger == trigger ? state.ensureRequestID : nil
        guard let request = try? NativeID(requestID ?? UUID().uuidString.lowercased()) else { return }
        state.loading = true
        state.availability = .preparing
        state.ensureRequestID = request.rawValue
        state.ensureTrigger = trigger
        privateCosStates[companyID] = state
        let locale = copy?.design.locale
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let view = try await api.ensureCompanyPrivateCos(
                    companyID: id, request: CompanyPrivateCosEnsureRequest(requestId: request, trigger: trigger,
                                                                          locale: locale))
                guard self.privateCosProvider() === api, self.accountScopeID == account,
                      self.list?.companies.contains(where: { $0.id == id }) == true else { return }
                self.absorbPrivateCos(view, companyID: companyID, accountID: account)
            } catch {
                guard self.privateCosProvider() === api, self.accountScopeID == account else { return }
                self.privateCosReadFailed(company: companyID, error: error)
            }
        }
        privateCosEnsures[companyID] = task
        await task.value
        privateCosEnsures[companyID] = nil
    }

    /// Retry on a not-available or paused row: the desktop's forced recheck
    /// (`recheckCompanyPrivateCos` with `force`): read again, and ask for an uncreated pair
    /// as a first visit does.
    func retryPrivateCos(companyID: String) async {
        privateCosVisited.remove(companyID)
        await readPrivateCos(companies: [companyID], scope: generation)
    }

    /// The room to open for the Chief of Staff row, after asking for a pair that is still
    /// being set up. Nil while there is no room yet (the row says why).
    func privateCosRoomToOpen(companyID: String) async -> String? {
        if let state = privateCosStates[companyID], state.view.state != "ready" {
            await ensurePrivateCos(companyID: companyID, trigger: .dmOpen)
        }
        guard activeCompanyID == companyID else { return nil }
        return privateCosBindings.views[companyID]?.binding?.roomId
    }

    // MARK: Notes to self

    /// The app's Matrix pass names each company's notes room (`CompanyNotesSelf.inspect`).
    /// A room proven to be one is a Team Space room, never Personal.
    func reconcileNotesSelf(_ rooms: [String: String]) {
        let companies = Set(list?.companies.map(\.id.rawValue) ?? [])
        let next = rooms.filter { companies.contains($0.key) }
        guard next != notesSelfRooms else { return }
        notesSelfRooms = next
        knownPersonalRoomIDs.subtract(next.values)
        classificationBase &+= 1
    }

    @discardableResult
    private func readChannels(id: NativeID, companyID: String, client: CompanyWorkspaceAPI,
                              scope: UInt64) async -> CompanyChannelDirectory? {
        channelsLoading.insert(companyID)
        defer { if scope == generation { channelsLoading.remove(companyID) } }
        do {
            let read = try await client.companyChannels(companyID: id)
            guard scope == generation, self.client() === client else { return nil }
            switch read {
            case .v1:
                hideForDowngrade()
                return nil
            case let .v1_1(value):
                // A concurrent snapshot may already have revoked this company.
                guard list?.companies.contains(where: { $0.id == id }) == true else { return nil }
                channelsByCompany[companyID] = value
                roomDirectory.absorb(value, companyID: id)
                // Channel admission on: the 1.1 list never widens what the admitted directory allows.
                if let admitted = channelAdmission.directory(companyID: companyID) {
                    roomDirectory.replaceAdmitted(admitted, companyID: id)
                }
                let rooms = Set(value.channels.compactMap { entry in
                    entry.room.state == "ready" ? entry.room.roomId : nil
                })
                knownPersonalRoomIDs.subtract(rooms)
                quarantinedCompanyRoomIDs.subtract(rooms)
                classificationBase &+= 1
                return value
            }
        } catch {
            guard scope == generation, self.client() === client else { return nil }
            if CompanyWireDegrade.shouldDegrade(error) { hideForDowngrade() }
            return nil
        }
    }

    /// Wave 1: a fresh admitted directory (wire 1.4) for a company. It replaces the
    /// company's channel claims (a private channel becomes a company room for its
    /// members; a channel this person was removed from, or left, stops being one)
    /// and closes any open chat of a room whose admission ended (Mattermost
    /// `handleKickFromChannel`: the removed member is taken out of the channel).
    func applyAdmittedDirectory(_ directory: CompanyAdmittedChannelDirectory, companyID: String) {
        guard let id = try? NativeID(companyID), list?.companies.contains(where: { $0.id == id }) == true else { return }
        let revoked = roomDirectory.replaceAdmitted(directory, companyID: id)
        let admitted = roomDirectory.roomIDs(companyID: companyID)
        knownPersonalRoomIDs.subtract(admitted)
        quarantinedCompanyRoomIDs.subtract(admitted)
        // A room this person no longer belongs to is never shown as personal either.
        quarantinedCompanyRoomIDs.formUnion(revoked)
        classificationBase &+= 1
        if !revoked.isEmpty { onLeft(revoked) }
    }

    /// The channel rows while channel admission is on: only admitted channels,
    /// private ones included (with their lock), the default channel first. Nil
    /// keeps the 1.1 rows (admission off, or its directory not read yet).
    private func admittedRows(companyID: String, signals: CompanyRoomSignals, favourites: Set<String>,
                              copy: CompanyCopy) -> [CompanyChannelRow]? {
        guard let directory = channelAdmission.directory(companyID: companyID) else { return nil }
        return directory.channels
            .filter { $0.selfAdmission.state == .active }
            .sorted { left, right in
                if left.channel.isDefault != right.channel.isDefault { return left.channel.isDefault }
                return left.channel.displayName.compare(right.channel.displayName,
                                                        options: [.caseInsensitive, .diacriticInsensitive],
                                                        locale: Locale(identifier: copy.design.locale))
                    == .orderedAscending
            }
            .map { snapshot in
                let roomID = snapshot.readyRoomID
                let input = roomID.flatMap { signals[$0] }
                return CompanyChannelRow(
                    id: snapshot.channel.id.rawValue,
                    title: copy.channelName(snapshot.channel.displayName, isDefault: snapshot.channel.isDefault),
                    state: copy.channelState(snapshot.channel.state.rawValue),
                    roomID: roomID,
                    memberCount: snapshot.memberCount,
                    canOpen: roomID != nil,
                    badge: input.map(Badge.mark(for:)) ?? .none,
                    isMuted: input?.isMuted ?? false,
                    isFavourite: roomID.map(favourites.contains) ?? false,
                    isArchived: snapshot.channel.state == .archived,
                    isPrivate: snapshot.channel.visibility == .private)
            }
    }

    @discardableResult
    private func readSnapshot(id: NativeID, companyID: String, client: CompanyWorkspaceAPI,
                              scope: UInt64) async -> CompanySnapshot? {
        membersLoading.insert(companyID)
        defer { if scope == generation { membersLoading.remove(companyID) } }
        do {
            let read = try await client.companySnapshot(companyID: id)
            guard scope == generation, self.client() === client else { return nil }
            switch read {
            case .v1:
                hideForDowngrade()
                return nil
            case let .v1_1(value):
                guard value.company.id == id, value.members.first(where: \.isSelf)?.state == .active else {
                    revokeMembership(id)
                    return nil
                }
                snapshotCache.apply(value, companyID: companyID)
                return value
            }
        } catch {
            guard scope == generation, self.client() === client else { return nil }
            if CompanyWireDegrade.shouldDegrade(error) {
                hideForDowngrade()
            } else if Self.accessRefused(error) {
                revokeMembership(id)
            } else {
                snapshotCache.markRefreshFailed(companyID: companyID)
            }
            return nil
        }
    }

    private func revokeMembership(_ id: NativeID) {
        list?.removeCompany(id)
        retainCompanyData(Set(list?.companies.map(\.id.rawValue) ?? []))
        onActiveCompanyMayChange()
    }

    private func hideForDowngrade() {
        generation &+= 1
        phase = .hidden
        cancelOwnerDmOnboarding()
        ownerDmAgentDisplayNames.removeAll()
        privateCosBindings = CompanyPrivateCosBindings()
        privateCosBindings.beginAccount(accountScopeID)
        clearPrivateCosStates()
        notesSelfRooms.removeAll()
        list = nil
        channelsByCompany.removeAll()
        snapshotCache.clear()
        classificationComplete = false
        classificationBase &+= 1
        // A downgrade ends every conversation's authority: their open chats close.
        conversations.reset(notify: true)
        channelAdmission.reset()
        leavePending.removeAll()
        departedCompanies.removeAll()
        noticeCompanies.removeAll()
        channelsLoading.removeAll()
        membersLoading.removeAll()
        for task in leaveTasks.values { task.cancel() }
        leaveTasks.removeAll()
    }

    /// Starts one account scope. A reconnect to the same account keeps the
    /// directory and per-room cache; a different account gets a clean model
    /// and its own leave journal.
    func beginAccountScope(_ accountID: String) {
        guard accountScopeID != accountID else { return }
        resetAccountState()
        accountScopeID = accountID
        privateCosBindings.beginAccount(accountID)
        journal = CompanyLeaveJournal(
            key: "atum.company-leave.v1." + LiveFlowLog.fingerprint(accountID)
        )
        hasLoadedJournal = false
        // A saved space can restore as soon as the directory becomes ready.
        loadJournalIfNeeded()
        prefsJournal = CompanyLocalPrefsJournal(key: CompanyLocalPrefsJournal.key(forAccount: accountID))
        prefs = prefsJournal.load()
        // A create whose answer was never seen, from before a relaunch.
        createTracker = CompanyCreateTracker(pending: prefs.pendingCreate)
        prefsRevision &+= 1
    }

    /// Sign-out, stranded-session archive and account replacement end the
    /// in-memory scope without deleting another account's pending journal.
    func clear() {
        resetAccountState()
        accountScopeID = nil
        journal = CompanyLeaveJournal()
        hasLoadedJournal = false
        prefsJournal = CompanyLocalPrefsJournal()
    }

    private func clearPrivateCosStates() {
        for task in privateCosEnsures.values { task.cancel() }
        privateCosEnsures.removeAll()
        privateCosStates.removeAll()
        privateCosDiscovery.removeAll()
        privateCosPlatformName = nil
    }

    private func resetAccountState() {
        generation &+= 1
        accountEpoch &+= 1
        cancelOwnerDmOnboarding()
        ownerDmAgentDisplayNames.removeAll()
        createTask?.cancel()
        createTask = nil
        phase = .idle
        list = nil
        channelsByCompany.removeAll()
        snapshotCache.clear()
        roomDirectory.clear()
        privateCosBindings = CompanyPrivateCosBindings()
        clearPrivateCosStates()
        privateCosVisited.removeAll()
        notesSelfRooms.removeAll()
        conversations.reset()
        channelAdmission.reset()
        inviteReadiness = nil
        directoryInvitations = false
        channelCreateRequests.removeAll()
        inviteEpoch &+= 1
        conversationTypeClaims.removeAll()
        classificationComplete = false
        knownPersonalRoomIDs.removeAll()
        quarantinedCompanyRoomIDs.removeAll()
        classificationBase &+= 1
        leavePending.removeAll()
        departedCompanies.removeAll()
        noticeCompanies.removeAll()
        channelsLoading.removeAll()
        membersLoading.removeAll()
        prefs = CompanyLocalPrefs()
        prefsRevision &+= 1
        botIdentityCompanyID = nil
        openCompanyBotIdentity = .legacyFallback
        actionError = nil
        actionErrorCompany = nil
        leaveTracker = CompanyLeaveTracker(pending: nil)
        createTracker = CompanyCreateTracker()
        isCreating = false
        for task in leaveTasks.values { task.cancel() }
        leaveTasks.removeAll()
    }

    // MARK: Room classification

    func reconcileMatrixRooms(_ roomIDs: Set<String>, conversationTypeClaims claims: Set<String> = []) {
        let before = knownPersonalRoomIDs
        let claimsBefore = conversationTypeClaims
        conversationTypeClaims = claims.intersection(roomIDs)
        quarantinedCompanyRoomIDs.formIntersection(roomIDs)
        knownPersonalRoomIDs.formIntersection(roomIDs)
        // A room that claims the conversation type is never Personal, listed or not.
        knownPersonalRoomIDs.subtract(conversationTypeClaims)
        defer {
            if knownPersonalRoomIDs != before || conversationTypeClaims != claimsBefore {
                classificationBase &+= 1
            }
        }
        guard classificationComplete else { return }
        var companyRooms = quarantinedCompanyRoomIDs.union(conversationTypeClaims)
            .union(privateCosBindings.roomIDs).union(notesSelfRooms.values)
        for companyID in roomDirectory.companyIDs {
            companyRooms.formUnion(roomDirectory.roomIDs(companyID: companyID))
        }
        for companyID in conversations.roomDirectory.companyIDs {
            companyRooms.formUnion(conversations.roomDirectory.roomIDs(companyID: companyID))
        }
        knownPersonalRoomIDs.formUnion(roomIDs.subtracting(companyRooms))
    }

    func roomClassification(_ roomID: String) -> CompanyRoomClassification {
        if let company = privateCosBindings.companyID(owning: roomID) { return .privateCos(companyID: company) }
        if let company = notesSelfRooms.first(where: { $0.value == roomID })?.key { return .notesSelf(companyID: company) }
        if let claim = roomDirectory.claim(roomID: roomID) { return .company(claim) }
        // Only the platform's directory makes a room a conversation.
        if let claim = conversations.claim(roomID: roomID) { return .conversation(claim) }
        // A room whose company or channel admission ended is never shown as Personal.
        if quarantinedCompanyRoomIDs.contains(roomID) { return .quarantined }
        if conversationTypeClaims.contains(roomID) { return .quarantined }
        if knownPersonalRoomIDs.contains(roomID) { return .personal }
        return .unknown
    }

    func personalChatRestoreClassification(_ roomID: String) -> CompanyRoomClassification {
        if quarantinedCompanyRoomIDs.contains(roomID) { return .quarantined }
        let classification = roomClassification(roomID)
        // An explicit v1 capability downgrade settles directory discovery.
        // Restore still requires the Matrix state check for each candidate.
        return phase == .hidden && classification == .unknown ? .personal : classification
    }

    private func invalidateClassification() {
        if classificationComplete {
            classificationComplete = false
            classificationBase &+= 1
        }
    }

    private func setClassificationComplete(_ value: Bool) {
        guard classificationComplete != value else { return }
        classificationComplete = value
        classificationBase &+= 1
    }

    // MARK: Home

    /// Workplace has something to show or do: a company, an invitation, or the
    /// platform's say-so that this person may create one. Without any of them
    /// the tab stays subdued.
    var isVisible: Bool {
        guard phase == .ready, let list else { return false }
        return !list.companies.isEmpty || !visibleInvitations(list).isEmpty || list.canCreate
    }

    /// Listed companies where a fresh (non-stale) member snapshot confirms the
    /// viewer's own member state is `.active` and no leave is pending (RD-5).
    /// Empty for invitation-only, create-only, leaving, stale, or unconfirmed
    /// accounts.
    var confirmedCompanyIDs: Set<String> {
        guard phase == .ready, let list else { return [] }
        var leaving = leavePending
        if let pendingCompanyID = leaveTracker.pending?.companyID {
            leaving.insert(pendingCompanyID)
        }
        return snapshotCache.confirmedActiveCompanyIDs(
            listedCompanyIDs: list.companies.map(\.id.rawValue),
            leavingCompanyIDs: leaving
        )
    }

    /// Listed companies whose cached member snapshot still confirms `.active`
    /// membership and no pending leave, retaining an already-active company
    /// space across transient refresh failures (`isStale`) while still evicting
    /// immediately on authoritative removal, `403 denied`, non-active member
    /// state, leaving, or `phase != .ready`.
    var retainedCompanyIDs: Set<String> {
        guard phase == .ready, let list else { return [] }
        var leaving = leavePending
        if let pendingCompanyID = leaveTracker.pending?.companyID {
            leaving.insert(pendingCompanyID)
        }
        return snapshotCache.retainedActiveCompanyIDs(
            listedCompanyIDs: list.companies.map(\.id.rawValue),
            leavingCompanyIDs: leaving
        )
    }

    /// True only when this account holds a confirmed active membership in at
    /// least one listed company (redesign plan RD-5). Unlike `isVisible`, this
    /// is false for invitation-only or create-only accounts.
    var hasConfirmedMembership: Bool {
        !confirmedCompanyIDs.isEmpty
    }

    /// Whether to offer "Create company". The platform decides who may create
    /// (`canCreate` is its advisory answer); a refused create still lands as
    /// `.closed`, so hiding the button is a courtesy, not the enforcement.
    var canCreate: Bool {
        phase == .ready && list?.canCreate == true
    }

    /// The invitations waiting at the top of Workplace.
    func invitationRows() -> [CompanyHomeRow] {
        guard phase == .ready, let list else { return [] }
        let copy = self.copy
        return visibleInvitations(list).map { invitation in
            let inviter = invitation.inviter.displayName ?? invitation.inviter.handle.map { "@" + $0 }
            return CompanyHomeRow(
                id: "invitation:" + invitation.id.rawValue,
                companyID: invitation.companyId.rawValue,
                invitationID: invitation.id.rawValue,
                title: invitation.displayName,
                subtitle: copy?.joinInvitation(inviter: inviter, company: invitation.displayName))
        }
    }

    private func visibleInvitations(_ list: CompanyList) -> [CompanyInvitation] {
        list.invitations.filter { !prefs.isLater($0.id.rawValue) }
    }

    /// Invitations still waiting for an answer: the Workplace tab's badge.
    var pendingInvitationCount: Int {
        guard phase == .ready, let list else { return 0 }
        return visibleInvitations(list).count
    }

    /// "Not now": the invitation leaves the list and the badge, and stays
    /// away across restarts (account-scoped). It is not a decline on the
    /// platform; the platform still lists it until it is answered or expires.
    func declineInvitation(_ invitationID: String) {
        prefs.later(invitationID)
        prefsJournal.save(prefs)
        prefsRevision &+= 1
    }

    /// Forgets "Not now" answers for invitations the platform no longer lists.
    private func prunePrefs(_ list: CompanyList) {
        var next = prefs
        next.prune(keeping: Set(list.invitations.map(\.id.rawValue)))
        guard next != prefs else { return }
        prefs = next
        prefsJournal.save(prefs)
        prefsRevision &+= 1
    }

    // MARK: Active company

    /// The company the Workplace root shows: the last one chosen while it is
    /// still in the list, else the most recently used one still in it, else
    /// the first by name whose default channel can be opened, else the first by
    /// name (see `CompanyLocalPrefs.resolvedCompanyID`). The platform list's own
    /// order is never the answer.
    var activeCompanyID: String? {
        guard phase == .ready, let list else { return nil }
        let candidates = list.companies.map { company in
            CompanyCandidate(id: company.id.rawValue, name: company.displayName,
                             hasReachableDefaultChannel: CompanyCandidate.reachable(
                                 channelsByCompany[company.id.rawValue]))
        }
        return prefs.resolvedCompanyID(candidates: candidates,
                                       locale: Locale(identifier: copy?.design.locale ?? "en"))
    }

    /// A board link was tapped (desktop `requestCompanyBoardLink`). True when the
    /// company is listed for this account, so Team space can show its board now;
    /// otherwise the request waits, as on desktop, until the list names it.
    @discardableResult
    func requestBoardLink(_ target: CompanyBoardLinkTarget) -> Bool {
        boardLinkSerial &+= 1
        boardLinkRequest = CompanyBoardLinkRequest(serial: boardLinkSerial, target: target)
        guard list?.companies.contains(where: { $0.id.rawValue == target.companyID }) == true else { return false }
        selectCompany(target.companyID)
        return true
    }

    /// Team space showed the board (desktop `clearCompanyBoardLink`): only this request is cleared.
    func clearBoardLink(_ request: CompanyBoardLinkRequest) {
        if boardLinkRequest == request { boardLinkRequest = nil }
    }

    func selectCompany(_ companyID: String) {
        guard list?.companies.contains(where: { $0.id.rawValue == companyID }) == true,
              prefs.activeCompanyID != companyID || prefs.recentCompanyIDs.first != companyID else { return }
        if let activeOnboarding = ownerDmOnboarding, activeOnboarding.companyID != companyID {
            cancelOwnerDmOnboarding()
        }
        prefs.use(company: companyID)
        prefsJournal.save(prefs)
        prefsRevision &+= 1
        onActiveCompanyMayChange()
    }

    /// Cancels any in-flight S4 onboarding poll/retry and clears its destination immediately
    /// (called on account switch, sign-out, or switching to another company / Personal space).
    func cancelOwnerDmOnboarding() {
        ownerDmOnboardingEpoch &+= 1
        ownerDmOnboardingTask?.cancel()
        ownerDmOnboardingTask = nil
        ownerDmOnboarding = nil
    }

    func ownerDmAgentDisplayName(companyID: String) -> String? {
        ownerDmAgentDisplayNames[companyID]
    }

    /// Returns the authoritative company ID that owns `roomID`, or `nil` if
    /// `roomID` is personal, quarantined, or unknown.
    func companyID(owning roomID: String) -> String? {
        switch roomClassification(roomID) {
        case let .company(claim): claim.companyID
        case let .conversation(claim): claim.companyID
        case let .privateCos(company), let .notesSelf(company): company
        case .quarantined, .personal, .unknown: nil
        }
    }

    /// Home search: a confirmed result's own company becomes the active one
    /// before routing, so the selection fence (`isSelected`) then holds for its
    /// room. Only when the directory says that company owns the room. True when
    /// that company is now active.
    @discardableResult
    func activateCompany(_ companyID: String, owning roomID: String) -> Bool {
        guard self.companyID(owning: roomID) == companyID else { return false }
        selectCompany(companyID)
        return activeCompanyID == companyID
    }

    /// A route into a company room makes that room's company the Workplace
    /// root, so Back from the chat lands on the same company's list. A room
    /// that is not a company channel changes nothing.
    func activateCompany(owning roomID: String) {
        if let companyID = companyID(owning: roomID) {
            selectCompany(companyID)
        }
    }

    // MARK: Accept and converge

    /// Returns the room to open, or nil after showing the bounded-retry line.
    func accept(invitationID: String) async -> String? {
        guard phase == .ready, let client = client(), let list,
              let invitation = list.invitations.first(where: { $0.id.rawValue == invitationID })
        else { return nil }
        let requestID = UUID().uuidString.lowercased()
        guard let request = try? NativeID(requestID) else { return nil }
        do {
            let snapshot = try await client.acceptCompanyInvitation(
                companyID: invitation.companyId, requestID: request,
                invitationID: invitation.id)
            guard self.client() === client else { return nil }
            clearDepartedCompany(invitation.companyId.rawValue)
            snapshotCache.apply(snapshot, companyID: invitation.companyId.rawValue)
            await refresh()
            selectCompany(invitation.companyId.rawValue)
            return await converge(companyID: invitation.companyId.rawValue,
                                  preferredChannelID: snapshot.defaultChannelId?.rawValue)
        } catch {
            if CompanyWireDegrade.shouldDegrade(error) { hideForDowngrade() }
            actionFailure()
            return nil
        }
    }

    /// Accept → directory ready → invitation synced → join → open, bounded.
    func converge(companyID: String, preferredChannelID: String?) async -> String? {
        guard let client = client(), let id = try? NativeID(companyID) else { return nil }
        noticeCompanies.remove(companyID)
        for attempt in 0..<CompanyConvergence.attempts {
            if Task.isCancelled { return nil }
            var directory = channelsByCompany[companyID]
            if let refreshed = await readChannels(id: id, companyID: companyID,
                                                  client: client, scope: generation) {
                directory = refreshed
            }
            guard self.client() === client else { return nil }
            let roomID = directory.flatMap {
                CompanyConvergence.targetRoomID(in: $0, preferredChannelID: preferredChannelID)
            }
            let step = CompanyConvergence.step(
                attempt: attempt, directory: directory, preferredChannelID: preferredChannelID,
                presence: roomID.map(presence) ?? .unknown)
            switch step {
            case let .open(room):
                return room
            case let .join(room):
                if await join(room) { continue }
            case .wait:
                break
            case .giveUp:
                noticeCompanies.insert(companyID)
                return nil
            }
            if attempt + 1 < CompanyConvergence.attempts {
                do { try await Task.sleep(for: .milliseconds(CompanyConvergence.delayMilliseconds)) }
                catch { return nil }
            }
        }
        noticeCompanies.insert(companyID)
        return nil
    }

    // MARK: Create

    /// Creates a company the way the desktop does (`POST /companies` under
    /// wire 1.1), then shows it: it becomes the active company and the phone
    /// waits, bounded, for its default channel the same way an accepted
    /// invitation does. A retry of the same name after a lost answer replays
    /// the same request, also after the app was relaunched (the attempt is
    /// kept in the account's prefs until the platform answers or refuses it,
    /// or the person edits the name).
    func createCompany(named typed: String) async -> CompanyCreateResult {
        guard phase == .ready, let client = client(), !isCreating else { return .failed(.unavailable) }
        guard let name = CompanyName.normalized(typed) else { return .failed(.invalidName) }
        // The platform's advisory answer is read again at submit: the right can
        // be lost after the form was opened (a list refresh took it away).
        guard list?.canCreate == true else { return .failed(.closed) }
        isCreating = true
        let epoch = accountEpoch
        // Only the scope that started the create may end it: a later account
        // may already be creating.
        defer {
            if epoch == accountEpoch {
                isCreating = false
                createTask = nil
            }
        }
        let task = Task { @MainActor in
            await self.runCreate(name: name, client: client, epoch: epoch)
        }
        createTask = task
        return await task.value
    }

    private func runCreate(name: String, client: CompanyWorkspaceAPI,
                           epoch: UInt64) async -> CompanyCreateResult {
        let attempt = createTracker.attempt(for: name) { UUID().uuidString.lowercased() }
        persistPendingCreate()
        guard let requestID = try? NativeID(attempt.requestID) else { return .failed(.unavailable) }
        do {
            let snapshot = try await client.createCompany(requestID: requestID, displayName: name)
            guard epoch == accountEpoch, self.client() === client else { return .failed(.unavailable) }
            createTracker.succeeded()
            persistPendingCreate()
            let companyID = snapshot.company.id.rawValue
            snapshotCache.apply(snapshot, companyID: companyID)
            await refresh()
            guard epoch == accountEpoch else { return .failed(.unavailable) }
            selectCompany(companyID)
            let room = await convergeAfterCreate(
                companyID: companyID,
                preferredChannelID: snapshot.defaultChannelId?.rawValue,
                epoch: epoch
            )
            guard epoch == accountEpoch else { return .failed(.unavailable) }
            return .created(roomID: room)
        } catch is CompanyWireRefusal {
            guard epoch == accountEpoch else { return .failed(.unavailable) }
            // A v1 answer: this server has no 1.1 Workplace. Hide it rather
            // than blame the name. The attempt stays, because a v1 server
            // still creates the company and only the answer is unreadable.
            hideForDowngrade()
            return .failed(.unavailable)
        } catch {
            guard epoch == accountEpoch else { return .failed(.unavailable) }
            let failure = (error as? CompanyAPIError).map(CompanyCreateFailure.init) ?? .unavailable
            createTracker.failed(failure)
            persistPendingCreate()
            actionFailure()
            return .failed(failure)
        }
    }

    /// The person edited the name after a failed try: that attempt is no longer
    /// the one they mean to retry, so the next create is a new request.
    func abandonPendingCreate() {
        guard !isCreating, createTracker.pending != nil else { return }
        createTracker.abandoned()
        persistPendingCreate()
    }

    /// The name of the create that is waiting for an answer, if any.
    var pendingCreateName: String? { createTracker.pending?.displayName }

    // MARK: S4 owner-DM onboarding convergence (create-only)

    /// Replaces ONLY post-create convergence: probes S4 `/onboarding` and converges
    /// directly to the owner's CoS DM when eligible; preserves exact legacy default-channel
    /// convergence on `404`/`503` or `held_legacy`/`not_applicable`/`suppressed`.
    private func convergeAfterCreate(companyID: String, preferredChannelID: String?,
                                     epoch: UInt64) async -> String? {
        guard let onboardingAPI = onboardingProvider(), let nativeID = try? NativeID(companyID) else {
            return await converge(companyID: companyID, preferredChannelID: preferredChannelID)
        }
        cancelOwnerDmOnboarding()
        let onboardingScope = ownerDmOnboardingEpoch
        let isStillFenced: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.accountEpoch == epoch
                && self.ownerDmOnboardingEpoch == onboardingScope
                && self.activeCompanyID == companyID
        }

        let initialStatus: CompanyOwnerDmOnboardingStatus?
        do {
            initialStatus = try await onboardingAPI.companyOnboardingStatus(companyID: nativeID)
        } catch is CancellationError {
            return nil
        } catch {
            guard isStillFenced() else { return nil }
            ownerDmOnboarding = CompanyOwnerDmOnboardingDestination(
                companyID: companyID,
                phase: .retryRequired(canRetry: true),
                status: nil
            )
            return nil
        }
        guard isStillFenced() else { return nil }
        if let preferredName = initialStatus?.preferredBotDisplayName {
            ownerDmAgentDisplayNames[companyID] = preferredName
        }

        let initialPresence = initialStatus?.roomId.map(presence) ?? .unknown
        let firstStep = CompanyOwnerDmConvergence.evaluate(
            status: initialStatus, presence: initialPresence, attempt: 0
        )
        switch firstStep {
        case .fallbackToLegacyChannel:
            ownerDmOnboarding = nil
            return await converge(companyID: companyID, preferredChannelID: preferredChannelID)
        case let .openRoom(roomID, _):
            await readPrivateCos(companies: [companyID], scope: generation)
            guard isStillFenced() else { return nil }
            ownerDmOnboarding = nil
            return roomID
        case let .retryRequired(status):
            ownerDmOnboarding = CompanyOwnerDmOnboardingDestination(
                companyID: companyID,
                phase: .retryRequired(canRetry: status?.canRetry ?? true),
                status: status
            )
            return nil
        case let .joinAndPoll(_, status), let .poll(status):
            ownerDmOnboarding = CompanyOwnerDmOnboardingDestination(
                companyID: companyID,
                phase: .preparing,
                status: status
            )
            startOwnerDmOnboardingPoll(
                companyID: companyID,
                nativeID: nativeID,
                initialStatus: status,
                api: onboardingAPI,
                preferredChannelID: preferredChannelID,
                epoch: epoch,
                onboardingScope: onboardingScope
            )
            return nil
        }
    }

    private func startOwnerDmOnboardingPoll(companyID: String,
                                            nativeID: NativeID,
                                            initialStatus: CompanyOwnerDmOnboardingStatus,
                                            api: CompanyOnboardingAPI,
                                            preferredChannelID: String?,
                                            epoch: UInt64,
                                            onboardingScope: UInt64) {
        let isStillFenced: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.accountEpoch == epoch
                && self.ownerDmOnboardingEpoch == onboardingScope
                && self.activeCompanyID == companyID
        }
        ownerDmOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await CompanyOwnerDmConvergence.continueConvergence(
                companyID: nativeID,
                initialStatus: initialStatus,
                api: api,
                presence: { [weak self] roomID in self?.presence(roomID) ?? .unknown },
                join: { [weak self] roomID in await self?.join(roomID) ?? false },
                isCurrent: isStillFenced,
                onStateChange: { [weak self] destination in
                    guard let self, isStillFenced() else { return }
                    if let botName = destination.botDisplayName {
                        self.ownerDmAgentDisplayNames[companyID] = botName
                    }
                    self.ownerDmOnboarding = destination
                }
            )
            await self.finishOwnerDmOnboarding(
                outcome: outcome,
                companyID: companyID,
                preferredChannelID: preferredChannelID,
                isStillFenced: isStillFenced
            )
        }
    }

    /// Retries post-create onboarding ONLY via `retryCompanyOnboarding(companyID:requestID:)`
    /// with a fresh UUID `requestId` — NEVER re-calling `createCompany`.
    func retryOwnerDmOnboarding(companyID: String) async {
        guard let onboardingAPI = onboardingProvider(), let nativeID = try? NativeID(companyID),
              activeCompanyID == companyID else { return }
        cancelOwnerDmOnboarding()
        let epoch = accountEpoch
        let onboardingScope = ownerDmOnboardingEpoch
        let preferredChannelID = snapshotsByCompany[companyID]?.defaultChannelId?.rawValue
        let isStillFenced: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.accountEpoch == epoch
                && self.ownerDmOnboardingEpoch == onboardingScope
                && self.activeCompanyID == companyID
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await CompanyOwnerDmConvergence.retryOnboarding(
                companyID: nativeID,
                api: onboardingAPI,
                presence: { [weak self] roomID in self?.presence(roomID) ?? .unknown },
                join: { [weak self] roomID in await self?.join(roomID) ?? false },
                isCurrent: isStillFenced,
                onStateChange: { [weak self] destination in
                    guard let self, isStillFenced() else { return }
                    if let botName = destination.botDisplayName {
                        self.ownerDmAgentDisplayNames[companyID] = botName
                    }
                    self.ownerDmOnboarding = destination
                }
            )
            await self.finishOwnerDmOnboarding(
                outcome: outcome,
                companyID: companyID,
                preferredChannelID: preferredChannelID,
                isStillFenced: isStillFenced
            )
        }
        ownerDmOnboardingTask = task
        await task.value
    }

    private func finishOwnerDmOnboarding(outcome: CompanyOwnerDmConvergenceOutcome,
                                         companyID: String,
                                         preferredChannelID: String?,
                                         isStillFenced: @MainActor () -> Bool) async {
        guard isStillFenced() else { return }
        ownerDmOnboardingTask = nil
        switch outcome {
        case let .openCosDM(roomID, status):
            if let botName = status.preferredBotDisplayName {
                ownerDmAgentDisplayNames[companyID] = botName
            }
            await readPrivateCos(companies: [companyID], scope: generation)
            guard isStillFenced() else { return }
            ownerDmOnboarding = nil
            onOwnerDmOnboardingReady?(companyID, roomID)
        case let .awaitingRetry(destination):
            ownerDmOnboarding = destination
        case .fallbackToLegacyChannel:
            ownerDmOnboarding = nil
            if let room = await converge(companyID: companyID, preferredChannelID: preferredChannelID),
               isStillFenced() {
                onOwnerDmOnboardingReady?(companyID, room)
            }
        case .cancelled:
            break
        }
    }

    private func persistPendingCreate() {
        guard prefs.pendingCreate != createTracker.pending else { return }
        prefs.pendingCreate = createTracker.pending
        prefsJournal.save(prefs)
    }

    // MARK: Leave

    func leave(companyID: String) async {
        guard let client = client(), (try? NativeID(companyID)) != nil else { return }
        loadJournalIfNeeded()
        if leaveTracker.pending?.companyID != companyID {
            let requestID = UUID().uuidString.lowercased()
            guard (try? NativeID(requestID)) != nil else { return }
            leaveTracker.begin(companyID: companyID, requestID: requestID)
            journal.save(leaveTracker)
        }
        leavePending.insert(companyID)
        onActiveCompanyMayChange()
        actionError = nil
        actionErrorCompany = companyID
        await replayLeave(companyID: companyID, client: client)
    }

    private func replayLeave(companyID: String, client: CompanyWorkspaceAPI) async {
        guard let pending = leaveTracker.pending, pending.companyID == companyID,
              let company = try? NativeID(companyID),
              let request = try? NativeID(pending.requestID) else { return }
        for attempt in 0..<CompanyConvergence.attempts {
            if Task.isCancelled { return }
            do {
                let acknowledgement = try await client.leaveCompany(companyID: company,
                                                                    requestID: request)
                guard self.client() === client else { return }
                if leaveTracker.apply(acknowledgement) {
                    finishLeave(companyID: companyID)
                    return
                }
                // Authority ended at `revoking`; the same request is replayed
                // until the ban is witnessed.
                await refresh()
            } catch let error as CompanyAPIError {
                guard self.client() === client else { return }
                leaveTracker.apply(error)
                if !leaveTracker.isPending {
                    leavePending.remove(companyID)
                    onActiveCompanyMayChange()
                    journal.save(leaveTracker)
                    actionError = error.isLastAdmin ? "lastAdmin" : "unavailable"
                    actionErrorCompany = companyID
                    if error.isLastAdmin { actionFailure() }
                    await refresh()
                    return
                }
                actionError = "unavailable"
                actionErrorCompany = companyID
            } catch {
                guard self.client() === client else { return }
                if CompanyWireDegrade.shouldDegrade(error) {
                    hideForDowngrade()
                    return
                }
                actionError = "unavailable"
                actionErrorCompany = companyID
            }
            if attempt + 1 < CompanyConvergence.attempts {
                do { try await Task.sleep(for: .milliseconds(CompanyConvergence.delayMilliseconds)) }
                catch { return }
            }
        }
        // A still-`revoking` company keeps its request; the next foreground
        // or list refresh replays it.
        journal.save(leaveTracker)
    }

    private func finishLeave(companyID: String) {
        let rooms = roomDirectory.roomIDs(companyID: companyID)
            .union(conversations.roomDirectory.roomIDs(companyID: companyID))
            .union(privateCosBindings.views[companyID]?.binding.map { [$0.roomId] } ?? [])
        privateCosBindings.retain(companies: Set(privateCosBindings.views.keys).subtracting([companyID]))
        privateCosStates[companyID] = nil
        privateCosDiscovery[companyID] = nil
        ownerDmAgentDisplayNames[companyID] = nil
        if ownerDmOnboarding?.companyID == companyID { cancelOwnerDmOnboarding() }
        notesSelfRooms[companyID] = nil
        classificationBase &+= 1
        leavePending.remove(companyID)
        departedCompanies.insert(companyID)
        onActiveCompanyMayChange()
        journal.save(leaveTracker)
        noticeCompanies.remove(companyID)
        roomDirectory.remove(companyID: companyID)
        conversations.remove(companyID: companyID)
        channelsByCompany.removeValue(forKey: companyID)
        snapshotCache.remove(companyID: companyID)
        if !rooms.isEmpty { onLeft(rooms) }
        Task { await refresh() }
    }

    private func resumePendingLeaveIfNeeded(client: CompanyWorkspaceAPI, listedCompanies: Set<String>) async {
        loadJournalIfNeeded()
        guard let pending = leaveTracker.pending else { return }
        guard listedCompanies.contains(pending.companyID) else {
            // No longer a member: the acknowledgement was lost, the list is
            // the authority.
            leaveTracker = CompanyLeaveTracker()
            journal.save(leaveTracker)
            leavePending.remove(pending.companyID)
            return
        }
        leavePending.insert(pending.companyID)
        guard leaveTasks[pending.companyID] == nil else { return }
        leaveTasks[pending.companyID] = Task { @MainActor [weak self] in
            defer { self?.leaveTasks[pending.companyID] = nil }
            await self?.replayLeave(companyID: pending.companyID, client: client)
        }
    }

    private func loadJournalIfNeeded() {
        guard !hasLoadedJournal else { return }
        hasLoadedJournal = true
        leaveTracker = journal.load()
        if let pending = leaveTracker.pending { leavePending.insert(pending.companyID) }
    }

    private func actionFailure() { actionFailureToken &+= 1 }

    // MARK: Chat

    func claim(roomID: String) -> CompanyRoomClaim? { roomDirectory.claim(roomID: roomID) }
    func isCompanyChannel(_ roomID: String) -> Bool { roomDirectory.isCompanyChannel(roomID) }
    func conversationClaim(roomID: String) -> ConversationRoomClaim? { conversations.claim(roomID: roomID) }

    /// A room that claims the company conversation type and has no directory record matching its
    /// company, conversation and room. Its transcript, composer, header, badges and notifications
    /// are all closed; it is only kept out of Personal.
    func isQuarantinedConversation(_ roomID: String) -> Bool {
        !privateCosBindings.roomIDs.contains(roomID)
            && conversationTypeClaims.contains(roomID) && conversations.claim(roomID: roomID) == nil
            && !roomDirectory.isCompanyChannel(roomID)
    }

    /// A Team Space room this account holds no current authority for: a room
    /// whose channel admission or company ended on this phone, or a room whose
    /// Matrix create type claims a company channel or conversation that no
    /// directory confirms (a cold or not yet classified room). Nothing of it
    /// opens, notifies in the foreground or is searched.
    func isWithheldTeamSpaceRoom(_ roomID: String) -> Bool {
        if privateCosBindings.roomIDs.contains(roomID) || notesSelfRooms.values.contains(roomID)
            || roomDirectory.isCompanyChannel(roomID) || conversations.claim(roomID: roomID) != nil {
            return false
        }
        return quarantinedCompanyRoomIDs.contains(roomID) || conversationTypeClaims.contains(roomID)
    }

    /// Every room `isWithheldTeamSpaceRoom` holds back, for the notification extension.
    func withheldTeamSpaceRoomIDs() -> Set<String> {
        quarantinedCompanyRoomIDs.union(conversationTypeClaims).filter(isWithheldTeamSpaceRoom)
    }

    /// A channel room may be searched only while its company's admitted directory
    /// is current (admission off: the 1.1 claim is the authority, as before).
    func channelContentAllowed(_ roomID: String) -> Bool {
        guard let claim = roomDirectory.claim(roomID: roomID) else { return false }
        return !channelAdmission.isOn || channelAdmission.isVerified(companyID: claim.companyID)
    }

    /// A quarantined conversation-type room whose directory has not settled
    /// yet: it may still be a company conversation, so a notification for it
    /// waits (it never opens under Chats). A downgrade or an unavailable
    /// directory settles it as quarantined.
    func awaitsConversationDirectory(_ roomID: String) -> Bool {
        isQuarantinedConversation(roomID) && !classificationComplete
            && phase != .hidden && phase != .unavailable
    }

    // MARK: Conversation actions, fenced to the selected company

    /// New message. The company the person is in is captured before the call and checked again
    /// after it: if they have moved to another company while the room was being made, the new
    /// conversation is listed ("Setting up…" or ready) but nothing is opened.
    func startConversation(companyID: String, others: [String]) async -> ConversationStartOutcome {
        let selected = activeCompanyID
        let outcome = await conversations.start(
            companyID: companyID, others: others,
            isCurrent: { [weak self] in self?.isStillSelected(companyID, captured: selected) ?? false })
        return fenced(outcome, companyID: companyID, selected: selected)
    }

    func addConversationPeople(companyID: String, sourceConversationID: String,
                               others: [String]) async -> ConversationStartOutcome {
        let selected = activeCompanyID
        let outcome = await conversations.addPeople(
            companyID: companyID, sourceConversationID: sourceConversationID, others: others,
            isCurrent: { [weak self] in self?.isStillSelected(companyID, captured: selected) ?? false })
        return fenced(outcome, companyID: companyID, selected: selected)
    }

    /// Group DM addendum: add one person by converting the group to a private
    /// channel in place, then refresh both directories until the *same* room is
    /// this company's admitted channel (bounded; "setting up" after that).
    func convertGroupConversation(companyID: String, conversationID: String, memberRef: String,
                                  name: String) async -> ConversationStartOutcome {
        let selected = activeCompanyID
        let result = await conversations.convert(companyID: companyID, conversationID: conversationID,
                                                 memberRef: memberRef, name: name)
        let roomID: String
        switch result {
        case let .failed(refusal): return .failed(refusal)
        case let .converted(room): roomID = room
        }
        for attempt in 0..<CompanyConvergence.attempts {
            guard isStillSelected(companyID, captured: selected), !Task.isCancelled else { return .settingUp }
            await refreshCompany(companyID)
            if claim(roomID: roomID)?.companyID == companyID { return .opened(roomID: roomID) }
            if attempt + 1 < CompanyConvergence.attempts {
                do { try await Task.sleep(for: .milliseconds(CompanyConvergence.delayMilliseconds)) }
                catch { return .settingUp }
            }
        }
        return .settingUp
    }

    /// The company the person was in when they acted is still the one shown, after every await.
    private func isStillSelected(_ companyID: String, captured: String?) -> Bool {
        captured == companyID && activeCompanyID == companyID
    }

    private func fenced(_ outcome: ConversationStartOutcome, companyID: String,
                        selected: String?) -> ConversationStartOutcome {
        guard case let .opened(roomID) = outcome else { return outcome }
        guard selected == companyID, activeCompanyID == companyID,
              conversations.claim(roomID: roomID)?.companyID == companyID,
              conversations.canMutate(companyID: companyID) else { return .settingUp }
        return outcome
    }

    /// Whether `companyID` is still the company Workplace shows and the room is still that
    /// company's conversation (or channel). Navigation checks this after every await.
    func isSelected(companyID: String, owning roomID: String) -> Bool {
        guard activeCompanyID == companyID else { return false }
        switch roomClassification(roomID) {
        case let .conversation(claim): return claim.companyID == companyID
        case let .privateCos(owner), let .notesSelf(owner): return owner == companyID
        case let .company(claim): return claim.companyID == companyID
        case .quarantined, .personal, .unknown: return false
        }
    }
    func isConversationRoom(_ roomID: String) -> Bool { conversations.claim(roomID: roomID) != nil }

    /// Each listed company's rooms on this phone (its channels and your
    /// conversations in it), by company ID: what the panel's "Team Spaces in
    /// common" reads (desktop `matrixSharedCompanies`).
    func companyRooms() -> [(companyID: String, name: String, roomIDs: [String])] {
        (list?.companies ?? []).compactMap { company in
            let id = company.id.rawValue
            let rooms = roomDirectory.roomIDs(companyID: id).union(conversations.roomDirectory.roomIDs(companyID: id))
            guard !rooms.isEmpty else { return nil }
            return (id, company.displayName, rooms.sorted())
        }
    }

    func companyName(_ companyID: String) -> String? {
        list?.companies.first(where: { $0.id.rawValue == companyID })?.displayName
    }

    /// The company's Workplace root. `signals` carries the Matrix unread state
    /// of its channel rooms; a channel the SDK does not know yet has no mark.
    func workspace(companyID: String, signals: CompanyRoomSignals = [:],
                   activity: [String: Date] = [:],
                   favourites: Set<String> = []) -> CompanyWorkspacePresentation? {
        guard let copy, let companyIDValue = try? NativeID(companyID),
              let company = list?.companies.first(where: { $0.id == companyIDValue })
        else { return nil }
        let directory = channelsByCompany[companyID]
        let channels = admittedRows(companyID: companyID, signals: signals, favourites: favourites, copy: copy)
            ?? (directory?.channels ?? [])
            .sorted { left, right in
                if left.channel.isDefault != right.channel.isDefault { return left.channel.isDefault }
                return left.channel.displayName.compare(right.channel.displayName,
                                                         options: [.caseInsensitive, .diacriticInsensitive],
                                                         locale: Locale(identifier: copy.design.locale))
                    == .orderedAscending
            }
            .map { entry in
                let input = entry.room.roomId.flatMap { signals[$0] }
                return CompanyChannelRow(
                    id: entry.channel.id.rawValue,
                    title: copy.channelName(entry.channel.displayName, isDefault: entry.channel.isDefault),
                    state: copy.channelState(entry.channel.state.rawValue),
                    roomID: entry.room.roomId,
                    memberCount: Int(entry.memberCount),
                    canOpen: entry.room.state == "ready" && entry.room.roomId != nil,
                    badge: input.map(Badge.mark(for:)) ?? .none,
                    isMuted: input?.isMuted ?? false,
                    isFavourite: entry.room.roomId.map(favourites.contains) ?? false,
                    isArchived: entry.channel.state == .archived)
            }
        let members = members(companyID: companyID, copy: copy)
        let conversations = conversationSection(companyID: companyID, signals: signals, activity: activity,
                                                copy: copy)
        return CompanyWorkspacePresentation(
            id: companyID,
            title: company.displayName,
            channels: channels,
            members: members,
            channelsLoading: channelsLoading.contains(companyID) && directory == nil
                && channelAdmission.directory(companyID: companyID) == nil,
            membersLoading: membersLoading.contains(companyID) && snapshotsByCompany[companyID] == nil,
            leavePending: leavePending.contains(companyID),
            notice: noticeCompanies.contains(companyID) ? copy.convergeFailed : nil,
            error: actionErrorCompany == companyID
                ? actionError.map { companyErrorText($0, copy: copy) }
                : nil,
            membersStale: isSnapshotStale(companyID: companyID),
            conversations: conversations,
            directMessages: directMessages(companyID: companyID, signals: signals, members: members,
                                           conversations: conversations),
            ownerDmOnboarding: ownerDmOnboarding?.companyID == companyID ? ownerDmOnboarding : nil)
    }

    private func directMessages(companyID: String, signals: CompanyRoomSignals, members: [CompanyMemberRow],
                                conversations: ConversationSectionPresentation?) -> DirectMessagesPresentation {
        let me = members.first(where: \.isSelf)
        return DirectMessagesPresentation(selfName: me?.name, selfAvatarURI: me?.avatarURI,
                                          notesRoomID: notesSelfRooms[companyID],
                                          chief: chiefOfStaffRow(companyID: companyID, signals: signals),
                                          conversations: conversations)
    }

    /// Adopts the bot profile store's identity for `companyID` (nil: no open company).
    func setBotIdentity(_ identity: CompanyBotIdentity, companyID: String?) {
        let next = companyID == nil ? CompanyBotIdentity.legacyFallback : identity
        guard botIdentityCompanyID != companyID || openCompanyBotIdentity != next else { return }
        botIdentityCompanyID = companyID
        openCompanyBotIdentity = next
    }

    /// The bot identity for one company: the store's only when it is that company.
    func botIdentity(companyID: String) -> CompanyBotIdentity {
        botIdentityCompanyID == companyID ? openCompanyBotIdentity : .legacyFallback
    }

    /// The bot identity for a Team Space room (channel, private pair or
    /// conversation) of the open company; any other room reads the fallback.
    func botIdentity(roomID: String) -> CompanyBotIdentity {
        guard let company = botIdentityCompanyID, isSelected(companyID: company, owning: roomID),
              !leavePending.contains(company), !departedCompanies.contains(company) else { return .legacyFallback }
        return openCompanyBotIdentity
    }

    /// Desktop: the row shows its honest state as soon as the company asks; with no
    /// private-CoS client at all there is no row.
    func chiefOfStaffRow(companyID: String, signals: CompanyRoomSignals = [:]) -> ChiefOfStaffRowPresentation? {
        let state = privateCosStates[companyID]
        let discovery = privateCosDiscovery[companyID]
        guard state != nil || discovery != nil else { return nil }
        let roomID = privateCosBindings.views[companyID]?.binding?.roomId
        let input = roomID.flatMap { signals[$0] }
        return ChiefOfStaffRowPresentation(
            status: CompanyPrivateCosRowProjection.status(state: state, discovery: discovery),
            roomID: roomID, platformName: privateCosPlatformName,
            badge: input.map(Badge.mark(for:)) ?? .none, isMuted: input?.isMuted ?? false,
            bot: botIdentity(companyID: companyID),
            onboardingDisplayName: ownerDmAgentDisplayNames[companyID],
            isServed: state != nil)
    }

    private func conversationSection(companyID: String, signals: CompanyRoomSignals,
                                     activity: [String: Date], copy: CompanyCopy) -> ConversationSectionPresentation? {
        guard let section = conversations.section(companyID: companyID, signals: signals, activity: activity,
                                                  locale: Locale(identifier: copy.design.locale)) else { return nil }
        let notice = conversations.refusal(companyID: companyID)
            .map { ConversationCopy(design: copy.design).refusal($0) }
        let people = Dictionary((snapshotsByCompany[companyID]?.members ?? []).map { ($0.memberRef, $0) },
                                uniquingKeysWith: { first, _ in first })
        func faced(_ rows: [ConversationListRow]) -> [ConversationListRow] {
            rows.map { item in
                var item = item
                item.faces = item.row.otherMemberRefs.prefix(2).map { ref in
                    let member = people[ref]
                    return ConversationFace(
                        name: member?.displayName ?? member?.handle.map { "@" + $0 }
                            ?? copy.text(CompanyCopyKey("someone")),
                        avatarURI: member?.avatarUri)
                }
                return item
            }
        }
        return ConversationSectionPresentation(rows: faced(section.rows), hidden: faced(section.hidden),
                                               isLoading: section.isLoading, failed: section.failed,
                                               isStale: section.isStale, notice: notice)
    }

    /// The people the New message / Add people picker offers for a company.
    func conversationPeople(companyID: String, excluding kept: Set<String> = []) -> [ConversationPerson] {
        guard let snapshot = snapshotsByCompany[companyID] else { return [] }
        return conversations.candidates(members: snapshot.members, companyID: companyID, excluding: kept)
    }

    // MARK: Unread and mentions

    /// The Matrix unread state of the rooms that are company channels, from
    /// the live room list.
    /// Each company's logo: the `m.room.avatar` of one of its joined channels.
    /// The platform writes the same logo to every channel, and the desktop
    /// reads it the same way (atum-app `team-space/company-avatar.ts`). A
    /// member's photo (the room's hero) is never a company's logo.
    func logoURIs(from rooms: [LiveProductRoom]) -> [String: String] {
        var logos = [String: String]()
        for companyID in roomDirectory.companyIDs {
            let channels = roomDirectory.roomIDs(companyID: companyID)
            let uri = rooms
                .filter { channels.contains($0.id) && !$0.isInvitation }
                .sorted { $0.id < $1.id }
                .compactMap(\.roomAvatarURL)
                .first { $0.hasPrefix("mxc://") }
            if let uri { logos[companyID] = uri }
        }
        return logos
    }

    func roomSignals(from rooms: [LiveProductRoom]) -> CompanyRoomSignals {
        var signals = CompanyRoomSignals()
        for room in rooms where isTeamSpaceRoom(room.id) && !room.isInvitation {
            signals[room.id] = Badge.Input(highlights: room.highlightCount,
                                           notifications: room.notificationCount,
                                           hasUnreadActivity: room.unreadCount > 0,
                                           isMarkedUnread: room.isMarkedUnread,
                                           isMuted: room.isMuted)
        }
        return signals
    }

    private func channelInputs(companyID: String, signals: CompanyRoomSignals) -> [Badge.Input] {
        // A conversation counts toward its company's mark by the same rule as a channel
        // (hidden ones too: the room list does not know the hidden flag).
        roomDirectory.roomIDs(companyID: companyID)
            .union(conversations.roomDirectory.roomIDs(companyID: companyID))
            .union(privateCosBindings.views[companyID]?.binding.map { [$0.roomId] } ?? [])
            .union(notesSelfRooms[companyID].map { [$0] } ?? [])
            .compactMap { signals[$0] }
    }

    /// A company channel or a conversation the directory lists.
    private func isTeamSpaceRoom(_ roomID: String) -> Bool {
        privateCosBindings.roomIDs.contains(roomID) || notesSelfRooms.values.contains(roomID)
            || roomDirectory.isCompanyChannel(roomID) || conversations.claim(roomID: roomID) != nil
    }

    func companyBadge(companyID: String, signals: CompanyRoomSignals) -> Badge {
        TeamSpaceBadges.company(channels: channelInputs(companyID: companyID, signals: signals))
    }

    /// The switcher sheet's companies: every one, with its own mark (none on
    /// the active one, which is flagged instead). A single company is listed
    /// too: the sheet is also where a person creates another.
    func switcherEntries(signals: CompanyRoomSignals) -> [CompanySwitcherEntry] {
        guard let list, !list.companies.isEmpty else { return [] }
        let active = activeCompanyID
        return list.companies.map { company in
            CompanySwitcherEntry(id: company.id.rawValue, title: company.displayName,
                                 badge: TeamSpaceBadges.switcherMark(
                                     companyBadge(companyID: company.id.rawValue, signals: signals),
                                     isActive: company.id.rawValue == active),
                                 isActive: company.id.rawValue == active)
        }
    }

    /// The Workplace tab's mark: company mentions, then invitations waiting,
    /// then plain unread.
    func tabBadge(signals: CompanyRoomSignals) -> Badge {
        guard phase == .ready, let list else { return .none }
        return TeamSpaceBadges.tab(
            companies: list.companies.map { companyBadge(companyID: $0.id.rawValue, signals: signals) },
            pendingInvitations: pendingInvitationCount)
    }

    /// Company channels' share of the app-icon count, by Home's rule.
    func appIconRows(signals: CompanyRoomSignals) -> [Badge.AppIconRow] {
        signals.values.map { Badge.AppIconRow(input: $0) }
    }

    /// People a mention can name in this channel: the company roster's
    /// handles and names, matched to the room's members by handle.
    func mentionRoster(roomID: String) -> [MentionRosterEntry] {
        guard let companyID = roomDirectory.companyID(roomID: roomID),
              let snapshot = snapshotsByCompany[companyID] else { return [] }
        return snapshot.members.compactMap { member in
            member.handle.map { MentionRosterEntry(handle: $0, name: member.displayName) }
        }
    }

    func members(companyID: String) -> [CompanyMemberRow] {
        guard let copy else { return [] }
        return members(companyID: companyID, copy: copy)
    }

    private func members(companyID: String, copy: CompanyCopy) -> [CompanyMemberRow] {
        guard let snapshot = snapshotsByCompany[companyID] else { return [] }
        return snapshot.members
            .map { member in
                let name = member.displayName
                    ?? member.handle.map { "@" + $0 }
                    ?? copy.text(CompanyCopyKey("someone"))
                return CompanyMemberRow(
                    id: member.memberRef,
                    name: name,
                    handle: member.handle,
                    role: copy.role(member.role),
                    state: copy.memberState(member.state),
                    memberState: member.state,
                    isSelf: member.isSelf,
                    avatarURI: member.avatarUri,
                    isAdmin: member.role == .admin)
            }
            .sorted { left, right in
                if left.isSelf != right.isSelf { return left.isSelf }
                let order = left.name.compare(right.name,
                                              options: [.caseInsensitive, .diacriticInsensitive],
                                              range: nil, locale: Locale(identifier: copy.design.locale))
                if order != .orderedSame { return order == .orderedAscending }
                return left.id < right.id
            }
    }

    func isLeavePending(companyID: String) -> Bool { leavePending.contains(companyID) }

    // MARK: Wave 2 structure (TS-6..TS-9)

    /// What one Team Space room is called in Activity, Saved and Pinned rows:
    /// "# channel", the conversation's platform title, "You" or the Chief of
    /// Staff. Nil for a room no company directory lists (desktop
    /// `authorizedCompanyActivity`: such a row is never shown).
    func teamSpaceRoomLabel(roomID: String) -> (companyID: String, name: String)? {
        guard let copy else { return nil }
        if let claim = roomDirectory.claim(roomID: roomID) {
            return (claim.companyID, "# " + copy.channelName(claim.displayName, isDefault: claim.isDefault))
        }
        if let claim = conversations.claim(roomID: roomID) { return (claim.companyID, claim.title) }
        if let company = notesSelfRooms.first(where: { $0.value == roomID })?.key {
            return (company, DirectMessagesCopy(design: copy.design).you)
        }
        if let company = privateCosBindings.views.first(where: { $0.value.binding?.roomId == roomID })?.key {
            return (company, DirectMessagesCopy(design: copy.design).companyBotName(
                bot: botIdentity(companyID: company),
                platformName: privateCosPlatformName,
                onboardingDisplayName: ownerDmAgentDisplayNames[company]
            ))
        }
        return nil
    }

    /// Every room of one company the inbox may show.
    func teamSpaceRoomIDs(companyID: String) -> Set<String> {
        roomDirectory.roomIDs(companyID: companyID)
            .union(conversations.roomDirectory.roomIDs(companyID: companyID))
            .union(privateCosBindings.views[companyID]?.binding.map { [$0.roomId] } ?? [])
            .union(notesSelfRooms[companyID].map { [$0] } ?? [])
    }

    /// The company menu's entries for the open company (desktop `menuAllowed`).
    /// An entry the phone cannot open yet is not drawn rather than drawn dead.
    /// Company settings opens the workspace accent (Slice T `T-M2`), so it is
    /// there only once `/theme` answered for the open company, and only for an
    /// active owner or admin.
    func menuAllowed(companyID: String?, inviteAvailable: Bool = false,
                     workspaceThemeAvailable: Bool = false) -> CompanyMenuAllowed {
        let snapshot = companyID.flatMap { snapshotsByCompany[$0] }
        let me = snapshot?.members.first(where: \.isSelf)
        return CompanyMenuAllowed.resolve(
            companySelected: companyID != nil,
            snapshotLoaded: snapshot != nil,
            viewerIsAdmin: me?.role == .admin,
            inviteAvailable: inviteAvailable,
            // `resolve` also requires the admin role; an invited or removed admin row never edits.
            teamAdminAvailable: workspaceThemeAvailable && me?.state == .active,
            walletAvailable: false,
            canCreate: canCreate,
            canLeave: companyID.map { !leavePending.contains($0) } ?? false)
    }

    /// An active owner or admin of `companyID` (owners are admins on the 1.1 wire):
    /// the viewer whose Workspace settings read `/administration`.
    func viewerIsActiveAdmin(companyID: String?) -> Bool {
        guard let me = companyID.flatMap({ snapshotsByCompany[$0] })?.members.first(where: \.isSelf) else { return false }
        return me.role == .admin && me.state == .active
    }

    /// The open company's own role, for the overview header.
    func viewerRole(companyID: String) -> String? {
        guard let copy, let me = snapshotsByCompany[companyID]?.members.first(where: \.isSelf) else { return nil }
        return copy.role(me.role)
    }

    /// Decision 7: desktop's `mentionRoom` platform half for a company
    /// channel (channel owner, or company owner/admin). The phone's channel
    /// directory (wire 1.1) carries no channel owner, so only the company
    /// admin role can open it here; anything unknown stays closed.
    func viewerMayMentionChannel(roomID: String) -> Bool {
        guard isCompanyChannel(roomID), let claim = roomDirectory.claim(roomID: roomID),
              let me = snapshotsByCompany[claim.companyID]?.members.first(where: \.isSelf) else { return false }
        // Channel admission names the channel's owner (its creator), who may mention it too.
        if me.state == .active,
           channelAdmission.snapshot(roomID: roomID)?.snapshot.channel.ownerMemberRef == me.memberRef { return true }
        return me.role == .admin && me.state == .active
    }

    /// A company channel's platform member count (desktop's capsule count).
    func channelMemberCount(roomID: String) -> Int? {
        if let admitted = channelAdmission.snapshot(roomID: roomID) { return admitted.snapshot.memberCount }
        guard let claim = roomDirectory.claim(roomID: roomID),
              let entry = channelsByCompany[claim.companyID]?.channels.first(where: { $0.room.roomId == roomID })
        else { return nil }
        return Int(entry.memberCount)
    }

    private func companyErrorText(_ key: String, copy: CompanyCopy) -> String {
        switch key {
        case "lastAdmin": copy.lastAdmin
        case "denied": copy.text(CompanyCopyKey("denied"))
        case "conflict": copy.text(CompanyCopyKey("conflict"))
        case "limit": copy.text(CompanyCopyKey("limit"))
        case "invalid": copy.text(CompanyCopyKey("invalid"))
        case "missing": copy.text(CompanyCopyKey("missing"))
        case "authentication": copy.text(CompanyCopyKey("authentication"))
        default: copy.text(CompanyCopyKey("unavailable"))
        }
    }
}

// MARK: Notes to self, Matrix side

/// The immutable facts of one notes-typed room's `m.room.create`.
struct CompanyNotesSelfCreateFacts: Equatable {
    let contentJSON: String
    let sender: String
    let timestamp: Int64?
}

extension LiveMatrixSession {
    /// The cached create event of a room (the room list already asks for it).
    func notesSelfCreateFacts(roomID: String) async -> CompanyNotesSelfCreateFacts? {
        guard let room = try? room(id: roomID),
              let create = (try? await room.stateEvents(eventType: .roomCreate))?.first(where: { $0.stateKey.isEmpty })
        else { return nil }
        return CompanyNotesSelfCreateFacts(contentJSON: create.contentJson, sender: create.sender,
                                           timestamp: create.timestamp.flatMap { Int64(exactly: $0) })
    }

    /// One server read of global account data when a room can carry it (the pinned SDK's
    /// one-shot bridge), else the client's synced copy.
    func freshGlobalAccountData(eventType: String) async throws -> String? {
        try runtime.requireCurrent()
        if let anchor = rooms.first {
            return try await room(id: anchor.roomID).fetchGlobalAccountDataRaw(eventType: eventType)
        }
        return try await runtime.client.accountData(eventType: eventType)
    }

    func writeGlobalAccountData(eventType: String, content: String) async throws {
        try runtime.requireCurrent()
        try await runtime.client.setAccountData(eventType: eventType, content: content)
        try runtime.requireCurrent()
    }

    /// `POST /_matrix/client/v3/createRoom` with the desktop's typed create content. The
    /// pinned SDK's `CreateRoomParameters` has no `creation_content`, so this one request goes
    /// to the session's own homeserver with the session's bearer (HTTPS only, no cookies, no
    /// redirects followed). Callers make it only after `CompanyNotesSelf.openDecision` says
    /// `.create`.
    func createCompanyNotesSelfRoom(companyID: String) async throws -> String {
        try runtime.requireCurrent()
        guard let body = CompanyNotesSelf.createRoomBody(companyID: companyID) else {
            throw CompanyNotesSelfFailure.invalid
        }
        let session = try runtime.client.session()
        let response: MatrixHomeserverHTTP.Response
        do {
            response = try await MatrixHomeserverHTTP.send(
                homeserver: session.homeserverUrl,
                percentEncodedPath: "/_matrix/client/v3/createRoom",
                method: "POST",
                accessToken: session.accessToken,
                body: body,
                contentType: "application/json",
                acceptedStatuses: [200]
            )
        } catch MatrixHomeserverHTTP.Error.invalidEndpoint,
                MatrixHomeserverHTTP.Error.invalidPath,
                MatrixHomeserverHTTP.Error.invalidToken {
            throw CompanyNotesSelfFailure.invalid
        } catch MatrixHomeserverHTTP.Error.unexpectedStatus,
                MatrixHomeserverHTTP.Error.redirectRefused,
                MatrixHomeserverHTTP.Error.responseTooLarge {
            throw CompanyNotesSelfFailure.refused
        }
        try runtime.requireCurrent()
        guard let roomID = CompanyNotesSelf.createdRoomID(responseJSON: response.body) else {
            throw CompanyNotesSelfFailure.refused
        }
        return roomID
    }
}

enum CompanyNotesSelfFailure: Error { case invalid, refused }

// MARK: - Team Space › People: member admin role and ownership transfer

/// REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01: the owner's admin toggle and atomic
/// ownership transfer, fenced on the admin store's scope before and after the
/// write. A saved change re-reads People & roles for the same company so the
/// directory's role pills move with it.
extension CompanyWorkspaceAdminActions {
    @MainActor
    func changeMemberRole(companyID: String, memberRef: String, role: CompanyAssignableRole,
                          peopleRoles: CompanyPeopleRolesActions,
                          peopleScope: CompanyPeopleRolesScope) async
        -> CompanyWorkspaceAdminOutcome<CompanyRoleChangeResponse> {
        let current = accessGate(companyID: companyID, people: peopleRoles, scope: peopleScope)
        guard current(), isCurrent(companyID: companyID) else { return .failed }
        let outcome = await store.changeMemberRole(companyID: peopleScope.companyID, memberRef: memberRef,
                                                   role: role, isActive: current)
        guard current() else { return .failed }
        if case .saved = outcome { peopleRoles.store.refreshAfterAccessChange() }
        return outcome
    }

    @MainActor
    func transferOwnership(companyID: String, targetMemberRef: String,
                           peopleRoles: CompanyPeopleRolesActions,
                           peopleScope: CompanyPeopleRolesScope) async
        -> CompanyWorkspaceAdminOutcome<CompanyOwnershipTransferResponse> {
        let current = accessGate(companyID: companyID, people: peopleRoles, scope: peopleScope)
        guard current(), isCurrent(companyID: companyID) else { return .failed }
        let outcome = await store.transferOwnership(companyID: peopleScope.companyID, targetMemberRef: targetMemberRef,
                                                    isActive: current)
        guard current() else { return .failed }
        if case .saved = outcome { peopleRoles.store.refreshAfterAccessChange() }
        return outcome
    }

    /// Recheck the sheet's binding at dispatch (including after bearer lookup)
    /// and on return. A successful transfer leaves the viewer an active admin.
    @MainActor
    func accessGate(companyID: String, people: CompanyPeopleRolesActions,
                    scope: CompanyPeopleRolesScope) -> NativeDispatchGate {
        { [store, generation, isActiveAdmin, directory = people.store, isLive = people.isCurrent] in
            store.isCurrent(generation: generation) && store.accountID == directory.owner
                && scope.companyID.rawValue == companyID && directory.activeCompanyID == scope.companyID
                && isLive(scope) && isActiveAdmin(companyID)
        }
    }
}
