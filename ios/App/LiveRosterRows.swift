import AtumNativeAPI
import AtumChat
import Foundation

enum HomeAddFriendResult: Equatable, Sendable {
    case openRoom(String), notFound(String), notMessageable, rateLimited(Int?), searchFailed, startFailed
}

enum HomeAddFriendPolicy {
    static func handle(_ raw: String) -> NativeHandle? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.first == "@" { value.removeFirst() }
        return try? NativeHandle(value)
    }

    static func email(_ raw: String) -> String? { NativeEmailAddress.normalized(raw) }

    static func existingRoomID(in rooms: [LiveMatrixRoomRow], matrixUserID: String) -> String? {
        rooms
            .filter {
                $0.isDirect && $0.memberCount <= 2 && $0.memberUserIDs.contains(matrixUserID)
                    && !TeamSpaceRoomType.isClaimed($0.roomType)
            }
            .sorted {
                let left = $0.latestTimestamp ?? 0, right = $1.latestTimestamp ?? 0
                return left == right ? $0.roomID < $1.roomID : left > right
            }
            .first?.roomID
    }
}

struct HomeGroupCandidate: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case person, assistant }
    let id: String
    let name: String
    let kind: Kind
    var avatarURL: String? = nil
    var handle: String? = nil
}

enum HomePeopleSearch {
    @MainActor static func search(
        _ query: String, ownUserID: String, excluded: Set<String>,
        lookup: (NativeHandle) async throws -> AliasLookupResponse?,
        emailSearch: (String) async throws -> AliasSearchResponse?,
        directory: (String) async -> [HomeGroupCandidate]?
    ) async -> [HomeGroupCandidate]? {
        if let email = HomeAddFriendPolicy.email(query) {
            guard let match = try? await emailSearch(email), !Task.isCancelled else { return nil }
            guard let userID = match.matrixUser?.rawValue,
                  userID != ownUserID, !excluded.contains(userID) else { return [] }
            let profile = await directory(userID)?.first { $0.id == userID }
            guard !Task.isCancelled else { return nil }
            return [profile ?? HomeGroupCandidate(id: userID, name: PeopleNameWords.person(nil, userID: userID), kind: .person)]
        }

        var term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.first == "@" { term.removeFirst() }
        guard term.count >= 2, term.count <= 200 else { return [] }
        var exact: HomeGroupCandidate?
        if let handle = HomeAddFriendPolicy.handle(term),
           case let .assigned(assignment)? = try? await lookup(handle),
           assignment.kind == .human, let target = assignment.matrixUser,
           target.rawValue != ownUserID, !excluded.contains(target.rawValue) {
            exact = HomeGroupCandidate(id: target.rawValue, name: "@" + assignment.handle.rawValue,
                                       kind: .person, handle: assignment.handle.rawValue)
        }
        let results = await directory(term)
        guard !Task.isCancelled else { return nil }
        guard let results else { return exact.map { [$0] } }
        var people = results.filter { $0.id != ownUserID && !excluded.contains($0.id) }
        if let exact {
            if let index = people.firstIndex(where: { $0.id == exact.id }) {
                people[index].handle = exact.handle
            } else {
                people.insert(exact, at: 0)
                people = Array(people.prefix(30))
            }
        }
        return people
    }
}

enum HomeGroupLookupResult: Equatable, Sendable {
    case candidate(HomeGroupCandidate), notFound(String), notMessageable, rateLimited(Int?), failed
}

enum HomeGroupCreateResult: Equatable, Sendable { case openRoom(String), failed }

enum HomeAssistantCreateResult: Equatable, Sendable {
    case openRoom(String), starting, unavailable, name(AssistantNameRefusal), failed
}

struct HomeAssistantActions {
    let pending: Bool
    let create: (String) async -> HomeAssistantCreateResult
    var names: [String] = []
    var checkHandle: (@MainActor (NativeHandle) async throws -> AgentAliasCheck)?
    var followUp: (@MainActor (String) -> AssistantCreateFollowUp?)?
    var listings: (@MainActor () async -> [OpenAgentListing])?
    var hire: ListingHireFlow.Run?
    var hireFlow: ListingHireFlow?
    var hireAccount: String?
    var appNames: [String] = []
    var chatReady: (@MainActor (NativeID) -> Bool)?
}

enum HomeAssistantLifecyclePolicy {
    static func authoritativeAgent(for snapshot: AgentLifecycleSnapshot,
                                   in agents: [AgentsResponse.Agent]) -> AgentsResponse.Agent? {
        guard let expected = snapshot.assistant,
              expected.status == .active, expected.answering == .cloud, expected.matrixUser != nil else { return nil }
        return agents.first {
            $0.id == expected.id && $0.principal == expected.principal && $0.matrixUser == expected.matrixUser
                && $0.status == .active && $0.answering == .cloud
        }
    }

    static func joinedRoomID(for snapshot: AgentLifecycleSnapshot,
                             authoritativeAgent: AgentsResponse.Agent?,
                             rooms: [LiveMatrixRoomRow]) -> String? {
        guard snapshot.isAuthoritativeReady, let expected = snapshot.assistant, let authoritativeAgent,
              authoritativeAgent.id == expected.id, authoritativeAgent.principal == expected.principal,
              authoritativeAgent.matrixUser == expected.matrixUser,
              authoritativeAgent.status == .active, authoritativeAgent.answering == .cloud,
              let matrixUser = authoritativeAgent.matrixUser?.rawValue, let roomID = snapshot.roomID,
              rooms.contains(where: {
                  $0.roomID == roomID && $0.memberUserIDs.contains(matrixUser)
                      && !TeamSpaceRoomType.isClaimed($0.roomType)
              }) else { return nil }
        return roomID
    }
}

struct PersonHandleLookup {
    let handle: (String) -> String?
    let request: ([String]) -> Void
}

enum PersonHandleText {
    static func line(_ handle: String?, name: String) -> String? {
        guard let valid = MatrixPersonName.validHandle(handle) else { return nil }
        let text = "@" + valid
        return text == name.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : text
    }

    static func chatRow(_ handle: String?, name: String, hasMessages: Bool, searching: Bool) -> String? {
        searching || !hasMessages ? line(handle, name: name) : nil
    }

    static func member(name: String, handle: String?, unnamed: String) -> (name: String, line: String?) {
        guard let valid = MatrixPersonName.validHandle(handle) else { return (name, nil) }
        return name == unnamed ? ("@" + valid, nil) : (name, line(valid, name: name))
    }

    static func matches(_ handle: String?, needle: String) -> Bool {
        guard let handle = MatrixPersonName.validHandle(handle) else { return false }
        let stripped = needle.hasPrefix("@") ? String(needle.dropFirst()) : needle
        return !stripped.isEmpty && handle.contains(stripped.lowercased())
    }
}

struct HomePeopleDiscoveryActions {
    let search: (String) async -> [HomeGroupCandidate]?
    let open: (String) async -> HomeAddFriendResult
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    var directRoom: ((String) -> String?)? = nil
    var handles: PersonHandleLookup? = nil
}

struct HomeGroupActions {
    let candidates: [HomeGroupCandidate]
    let lookup: (String) async -> HomeGroupLookupResult
    let create: (String, [HomeGroupCandidate]) async -> HomeGroupCreateResult
    var search: ((String) async -> [HomeGroupCandidate]?)? = nil
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil
    var handles: PersonHandleLookup? = nil
}

enum HomeGroupPolicy {
    static let maximumInvites = 20
    static let maximumAssistants = 5

    static func name(typed: String, selected: [HomeGroupCandidate]) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            guard typed.unicodeScalars.count <= 200,
                  !typed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return typed
        }
        let joined = selected.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
        guard !joined.isEmpty else { return nil }
        let scalars = Array(joined.unicodeScalars)
        return scalars.count <= 200 ? joined : String(String.UnicodeScalarView(scalars.prefix(199))) + "…"
    }

    static func canSelect(_ candidate: HomeGroupCandidate, selected: [HomeGroupCandidate]) -> Bool {
        if selected.contains(where: { $0.id == candidate.id }) { return true }
        guard selected.count < maximumInvites else { return false }
        return candidate.kind != .assistant || selected.filter { $0.kind == .assistant }.count < maximumAssistants
    }

    static func fingerprint(name: String, selected: [HomeGroupCandidate]) -> String {
        name + "\n" + selected.map(\.id).sorted().joined(separator: "\n")
    }

    static func matchingRoomID(in rooms: [LiveMatrixRoomRow], named name: String,
                               participants: Set<String>, excluding baseline: Set<String>) -> String? {
        rooms.first(where: {
            !baseline.contains($0.roomID) && $0.displayName == name && hasExactParticipants($0, participants)
        })?.roomID
    }

    static func unresolvedCandidateIDs(in rooms: [LiveMatrixRoomRow], named name: String,
                                       participants: Set<String>, excluding baseline: Set<String>) -> [String] {
        guard !participants.isEmpty else { return [] }
        return rooms.filter {
            guard !baseline.contains($0.roomID), !$0.isDirect, $0.displayName == name,
                  $0.memberCount == UInt64(participants.count + 1) else { return false }
            if $0.membersConfirmed {
                return !$0.membersCurrent && Set($0.sampledMemberUserIDs).isSubset(of: participants)
            }
            return Set($0.memberUserIDs).union($0.sampledMemberUserIDs).isSubset(of: participants)
        }.map(\.roomID)
    }

    static func hasUnresolvedCandidate(in rooms: [LiveMatrixRoomRow], named name: String,
                                       participants: Set<String>, excluding baseline: Set<String>) -> Bool {
        !unresolvedCandidateIDs(in: rooms, named: name, participants: participants, excluding: baseline).isEmpty
    }

    static func hasExactParticipants(_ room: LiveMatrixRoomRow, _ participants: Set<String>) -> Bool {
        !room.isDirect && !participants.isEmpty && room.memberCount == UInt64(participants.count + 1)
            && room.membersConfirmed && room.membersCurrent && Set(room.memberUserIDs) == participants
    }
}

struct RoomCreationRetryGate: Equatable, Sendable {
    static let ambiguousCooldown: TimeInterval = 15

    struct PendingAmbiguousCreate: Equatable, Sendable {
        let baseline: Set<String>
        let failedAt: TimeInterval
    }

    enum Entry: Equatable, Sendable {
        case created(roomID: String, baseline: Set<String>)
        case ambiguous(PendingAmbiguousCreate)
    }

    typealias Token = UInt64

    enum Decision: Equatable, Sendable {
        case openExisting(String)
        case create
        case awaitCreated(roomID: String, baseline: Set<String>, token: Token)
        case observeAmbiguous(baseline: Set<String>, token: Token)
    }

    private struct Record: Equatable, Sendable { let token: Token; let entry: Entry }
    private var records: [String: Record] = [:]
    private var lastToken: Token = 0

    var entries: [String: Entry] { records.mapValues(\.entry) }
    func token(for key: String) -> Token? { records[key]?.token }

    mutating func nextAction(
        for key: String, uptime: TimeInterval,
        existingRoom: (_ baseline: Set<String>) -> String?,
        unresolvedCandidate: (_ baseline: Set<String>) -> Bool = { _ in false },
        containsRoom: (_ roomID: String) -> Bool
    ) -> Decision {
        guard let record = records[key] else { return .create }
        switch record.entry {
        case let .created(roomID, baseline):
            if containsRoom(roomID) { records[key] = nil; return .openExisting(roomID) }
            return .awaitCreated(roomID: roomID, baseline: baseline, token: record.token)
        case let .ambiguous(pending):
            if let matched = existingRoom(pending.baseline) { records[key] = nil; return .openExisting(matched) }
            if uptime - pending.failedAt >= Self.ambiguousCooldown, !unresolvedCandidate(pending.baseline) {
                records[key] = nil
                return .create
            }
            return .observeAmbiguous(baseline: pending.baseline, token: record.token)
        }
    }

    @discardableResult
    mutating func recordCreatedAwaitingSync(key: String, roomID: String, baseline: Set<String>) -> Token {
        record(.created(roomID: roomID, baseline: baseline), for: key)
    }

    @discardableResult
    mutating func recordAmbiguousFailure(key: String, baseline: Set<String>, failedAt: TimeInterval) -> Token? {
        if case .created? = records[key]?.entry { return nil }
        return record(.ambiguous(PendingAmbiguousCreate(baseline: baseline, failedAt: failedAt)), for: key)
    }

    mutating func clear(key: String, token: Token) { if records[key]?.token == token { records[key] = nil } }
    mutating func clear(key: String) { records[key] = nil }
    mutating func reset() { records.removeAll() }

    private mutating func record(_ entry: Entry, for key: String) -> Token {
        lastToken &+= 1
        records[key] = Record(token: lastToken, entry: entry)
        return lastToken
    }
}

@MainActor
final class RoomCreationRetryController {
    private(set) var gate = RoomCreationRetryGate()
    func clear(key: String) { gate.clear(key: key) }
    func reset() { gate.reset() }

    func run(
        key: String,
        uptime: @escaping @MainActor () -> TimeInterval,
        currentRoomIDs: @escaping @MainActor () -> Set<String>,
        existingRoom: @escaping @MainActor (_ baseline: Set<String>) -> String?,
        unresolvedCandidate: @escaping @MainActor (_ baseline: Set<String>) -> Bool = { _ in false },
        containsRoom: @escaping @MainActor (_ roomID: String) -> Bool,
        isSessionCurrent: @escaping @MainActor () -> Bool,
        create: @escaping @MainActor () async -> RoomCreationOutcome,
        waitForRoom: @escaping @MainActor (_ preferredRoomID: String?, _ baseline: Set<String>) async -> String?
    ) async -> String? {
        switch gate.nextAction(for: key, uptime: uptime(), existingRoom: existingRoom,
                               unresolvedCandidate: unresolvedCandidate, containsRoom: containsRoom) {
        case let .openExisting(roomID): return roomID
        case let .awaitCreated(roomID, baseline, token):
            guard let published = await waitForRoom(roomID, baseline) else { return nil }
            if isSessionCurrent() { gate.clear(key: key, token: token) }
            return published
        case let .observeAmbiguous(baseline, token):
            guard let roomID = await waitForRoom(nil, baseline) else { return nil }
            if isSessionCurrent() { gate.clear(key: key, token: token) }
            return roomID
        case .create:
            guard !Task.isCancelled else { return nil }
            let baseline = currentRoomIDs()
            switch await create() {
            case let .created(roomID):
                guard isSessionCurrent() else { return nil }
                let token = gate.recordCreatedAwaitingSync(key: key, roomID: roomID, baseline: baseline)
                guard let published = await waitForRoom(roomID, baseline) else { return nil }
                if isSessionCurrent() { gate.clear(key: key, token: token) }
                return published
            case .definiteFailure: return nil
            case .ambiguousFailure:
                guard isSessionCurrent() else { return nil }
                guard let token = gate.recordAmbiguousFailure(key: key, baseline: baseline, failedAt: uptime()) else {
                    guard case let .created(roomID, createdBaseline)? = gate.entries[key] else { return nil }
                    return await waitForRoom(roomID, createdBaseline)
                }
                guard let roomID = await waitForRoom(nil, baseline) else { return nil }
                if isSessionCurrent() { gate.clear(key: key, token: token) }
                return roomID
            }
        }
    }
}

@MainActor
final class RoomCreationSessionState {
    var attemptedInvites = Set<String>()
    var loggedPersonInvites = Set<String>()
    let direct = RoomCreationRetryController()
    let group = RoomCreationRetryController()
    let appBot = RoomCreationRetryController()
    var createdAppBotChats = [String: String]()
    var attemptedAppBotChatTargets = Set<String>()
    var confirmedCreatedAppBotRooms = Set<String>()
    private(set) var recordedAppBotChatRecords = Set<String>()
    private(set) var dispatchedAppBotChatTargets = Set<String>()
    private(set) var generation: UInt64 = 0

    var isEmpty: Bool {
        attemptedInvites.isEmpty && loggedPersonInvites.isEmpty && direct.gate.entries.isEmpty
            && group.gate.entries.isEmpty && appBot.gate.entries.isEmpty && createdAppBotChats.isEmpty
            && attemptedAppBotChatTargets.isEmpty && confirmedCreatedAppBotRooms.isEmpty
            && recordedAppBotChatRecords.isEmpty && dispatchedAppBotChatTargets.isEmpty
    }

    func noteAppBotCreateDispatched(for botUserID: String, generation: UInt64) {
        if generation == self.generation { dispatchedAppBotChatTargets.insert(botUserID) }
    }

    func noteAppBotRecordsWritten(_ roomID: String, generation: UInt64) {
        if generation == self.generation { recordedAppBotChatRecords.insert(roomID) }
    }

    func recordAppBotChat(_ roomID: String, for botUserID: String, generation: UInt64,
                          confirmedCreated: Bool) -> Bool {
        guard generation == self.generation else { return false }
        createdAppBotChats[botUserID] = roomID
        if confirmedCreated { confirmedCreatedAppBotRooms.insert(roomID) }
        return true
    }

    func noteLegacyAppBotCreate(_ outcome: RoomCreationOutcome, for botUserID: String, generation: UInt64) {
        guard generation == self.generation else { return }
        switch outcome {
        case let .created(roomID): if createdAppBotChats[botUserID] == nil { createdAppBotChats[botUserID] = roomID }
        case .ambiguousFailure: attemptedAppBotChatTargets.insert(botUserID)
        case .definiteFailure: break
        }
    }

    func mayLeaveAppBotRoom(_ roomID: String) -> Bool { confirmedCreatedAppBotRooms.contains(roomID) }

    func forgetAppBotRoom(_ roomID: String) {
        createdAppBotChats = createdAppBotChats.filter { $0.value != roomID }
        confirmedCreatedAppBotRooms.remove(roomID)
        recordedAppBotChatRecords.remove(roomID)
    }

    func clear() {
        generation &+= 1
        attemptedInvites = []
        loggedPersonInvites = []
        direct.reset()
        group.reset()
        appBot.reset()
        createdAppBotChats = [:]
        attemptedAppBotChatTargets = []
        confirmedCreatedAppBotRooms = []
        recordedAppBotChatRecords = []
        dispatchedAppBotChatTargets = []
    }
}

/// Pure chat-list row projection from agents, apps, Matrix rooms/invites,
/// bot pointers, and hidden-room ledgers.
enum LiveRosterRows {
    static let waitingCopyKey = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiDeliveryPending"

    struct Input {
        var agents: [AgentsResponse.Agent]
        var retiredAgentUsers = Set<String>()
        var retiredAgentRoomIDs = Set<String>()
        var retiredCaptureRoomIDs = Set<String>()
        var departedAssistantIDs = Set<String>()
        var privateCosBindings = CompanyPrivateCosBindings()
        var notesSelfRoomIDs = Set<String>()
        var notesSelfTitle: String? = nil
        var apps: [AppDescriptor]
        var rooms: [LiveMatrixRoomRow]
        var invites: [LiveMatrixInvite]
        var pointers: [String: String]
        var hiddenRooms: MobileHiddenRoomLedger
        var appShortcuts: [AppCatalogID: MobileAppShortcutState] = [:]
        var copyTerms: [String: AppCopyTermsState] = [:]
        var locale: String
        var waitingDetail: String? = nil
        var founderRoomID: String? = nil
        var founderUserID: String? = nil
        var founderName: String? = nil
        var founderSubtitle: String? = nil
        var founderAvatarURL: String? = nil
    }

    struct Output {
        let rows: [LiveProductRoom]
        let agentChoices: [String: MobileAgentRoomChoice]
        let agentDuplicatePlainRoomCounts: [String: Int]
    }

    static func isPrivateCosHomeRow(_ room: ChatListSnapshot.Room, agents: [AgentsResponse.Agent],
                                    bindings: CompanyPrivateCosBindings) -> Bool {
        if let roomID = room.previewRoomID, bindings.roomIDs.contains(roomID) { return true }
        if bindings.roomIDs.contains(room.roomID) || bindings.roomIDs.contains(room.id) { return true }
        if let principal = room.assistantPrincipal, bindings.agentPrincipals.contains(principal) { return true }
        if let user = room.assistantMatrixUserID, bindings.agentUserIDs.contains(user) { return true }
        return agents.contains { agent in
            room.id == "agent:" + agent.id.rawValue
                && (bindings.agentPrincipals.contains(agent.principal.rawValue)
                    || bindings.agentUserIDs.contains(agent.matrixUser?.rawValue ?? ""))
        }
    }

    static func isRetiredCaptureHomeRow(_ room: ChatListSnapshot.Room, retiredCaptureRoomIDs: Set<String>) -> Bool {
        guard !retiredCaptureRoomIDs.isEmpty else { return false }
        if let roomID = room.previewRoomID, retiredCaptureRoomIDs.contains(roomID) { return true }
        return retiredCaptureRoomIDs.contains(room.roomID) || retiredCaptureRoomIDs.contains(room.id)
    }

    static func isRetiredCaptureLiveRoom(_ room: LiveMatrixRoomRow, retiredCaptureRoomIDs: Set<String>) -> Bool {
        room.isCaptureRoom
            || (retiredCaptureRoomIDs.contains(room.roomID)
                && RetiredCaptureRoomClassifier.satisfiesCaptureRoomInvariants(room))
    }

    static func rows(_ input: Input) -> Output {
        struct IndexedAgent {
            let value: AgentsResponse.Agent
            let order: Int
            var metadata: LiveProductAssistantMetadata {
                .init(id: value.id.rawValue, isDefault: value.isDefault, order: order, botHandle: value.slug)
            }
        }
        let privateRoomIDs = input.privateCosBindings.roomIDs
        let privateAgentUsers = input.privateCosBindings.agentUserIDs
        let privatePrincipals = input.privateCosBindings.agentPrincipals
        let agents = input.agents.enumerated().compactMap { order, agent -> IndexedAgent? in
            agent.status == .active
                && !privatePrincipals.contains(agent.principal.rawValue)
                && !privateAgentUsers.contains(agent.matrixUser?.rawValue ?? "")
                ? IndexedAgent(value: agent, order: order) : nil
        }
        let agentSenders = Set(input.agents.compactMap { $0.matrixUser?.rawValue }).union(input.retiredAgentUsers)
        let rooms = input.rooms.filter {
            !isRetiredCaptureLiveRoom($0, retiredCaptureRoomIDs: input.retiredCaptureRoomIDs)
                && (!MobileRoomTypePolicy.isHiddenFromChats($0.roomType) || input.notesSelfRoomIDs.contains($0.roomID))
        }
        let invites = input.invites.filter {
            !MobileRoomTypePolicy.isHiddenFromChats($0.roomType) && !input.retiredCaptureRoomIDs.contains($0.roomID)
        }
        let botAndAgentRooms = rooms.filter { !privateRoomIDs.contains($0.roomID) && !TeamSpaceRoomType.isClaimed($0.roomType) }
        let botAndAgentInvites = invites.filter { !privateRoomIDs.contains($0.roomID) && !TeamSpaceRoomType.isClaimed($0.roomType) }
        let catalogApps = input.apps.sorted {
            $0.rosterOrder == $1.rosterOrder ? $0.appID.rawValue < $1.appID.rawValue : $0.rosterOrder < $1.rosterOrder
        }
        let availableApps = catalogApps.filter { $0.effectiveRosterState == .available }
        var agentByMatrixUser = [String: IndexedAgent]()
        for agent in agents { if let user = agent.value.matrixUser?.rawValue { agentByMatrixUser[user] = agent } }
        var appByMatrixUser = [String: AppDescriptor]()
        for app in availableApps { if let bot = app.bot { appByMatrixUser[bot.userID.rawValue] = app } }
        let catalogBots = Set(appByMatrixUser.keys)
        let botChoices = botChatChoices(for: availableApps, rooms: botAndAgentRooms, invites: botAndAgentInvites,
                                        pointers: input.pointers, catalogBotUserIDs: catalogBots)

        struct AgentRoom {
            let room: LiveMatrixRoomRow
            let groupKey: String
            let agent: IndexedAgent?
            let app: AppDescriptor?
            let isBotRoom: Bool
        }
        var classified = [(room: LiveMatrixRoomRow, agentRoom: AgentRoom?)]()
        for room in rooms {
            if (input.retiredAgentRoomIDs.contains(room.roomID) && (!room.membersCurrent || room.memberCount <= 2))
                || (room.memberCount <= 2 && room.memberUserIDs.count == 1
                    && input.retiredAgentUsers.contains(room.memberUserIDs[0])) { continue }
            if !privateRoomIDs.contains(room.roomID),
               input.hiddenRooms.isHidden(roomID: room.roomID, latestTimestamp: room.latestTimestamp) { continue }
            if privateRoomIDs.contains(room.roomID) || TeamSpaceRoomType.isClaimed(room.roomType) {
                classified.append((room, nil)); continue
            }
            let isBotRoom = botUserID(for: room, catalogBotUserIDs: catalogBots) != nil
            if isBotRoom, isHidden(room, by: input.hiddenRooms) { continue }
            let candidateIDs = MobileAgentRoomPolicy.candidateUserIDs(
                memberCount: room.memberCount, heroes: room.memberUserIDs,
                latestSenderID: room.membersConfirmed || room.latestIsOwn ? nil : room.latestSenderID)
            let agent = candidateIDs.lazy.compactMap { agentByMatrixUser[$0] }.first
            let app = agent == nil ? candidateIDs.lazy.compactMap { appByMatrixUser[$0] }.first : nil
            guard let groupKey = agent.map({ "agent:" + $0.value.id.rawValue }) ?? app.map({ "app:" + $0.appID.rawValue }) else {
                classified.append((room, nil)); continue
            }
            classified.append((room, AgentRoom(room: room, groupKey: groupKey, agent: agent, app: app, isBotRoom: isBotRoom)))
        }

        let listing = MobileAgentRoomPolicy.listing(classified.filter { $0.agentRoom?.app == nil }.map {
            MobileRosterRoomEntry(roomID: $0.room.roomID, agentKey: $0.agentRoom?.groupKey,
                                  encrypted: $0.room.isEncrypted, latestTimestamp: $0.room.latestTimestamp)
        })
        let listedRoomIDs = Set(listing.listedRoomIDs).union(botChoices.values.map(\.roomID))

        var consumedAgentIDs = Set<NativeID>()
        var consumedAppIDs = Set<AppCatalogID>()
        var emittedRoomIDs = Set<String>()
        var rows = [LiveProductRoom]()

        for entry in classified where listedRoomIDs.contains(entry.room.roomID) {
            guard emittedRoomIDs.insert(entry.room.roomID).inserted else { continue }
            guard let agentRoom = entry.agentRoom else {
                rows.append(plainRow(entry.room, input: input))
                continue
            }
            if let agent = agentRoom.agent { consumedAgentIDs.insert(agent.value.id) }
            if let app = agentRoom.app { consumedAppIDs.insert(app.appID) }
            let title = agentRoom.agent?.value.displayName
                ?? agentRoom.app?.name.localized(locale: input.locale, fallback: agentRoom.app?.app ?? "")
                ?? agentRoom.room.displayName
            let avatar = agentRoom.agent.map { productAvatar(for: $0.value) }
                ?? agentRoom.app.map { productAvatar(for: $0, locale: input.locale) }
                ?? .monogram(monogram(for: title))
            rows.append(agentRow(agentRoom.room, title: title, avatar: avatar, app: agentRoom.app,
                                 assistant: agentRoom.agent?.metadata, isBotRoom: agentRoom.isBotRoom, locale: input.locale))
        }

        for agent in agents where !consumedAgentIDs.contains(agent.value.id)
            && !input.departedAssistantIDs.contains(agent.value.id.rawValue) {
            let groupKey = "agent:" + agent.value.id.rawValue
            let duplicatePlainRoom = listing.duplicatePlainRoomCounts[groupKey] != nil
            let detail = duplicatePlainRoom ? agent.value.title : (input.waitingDetail ?? agent.value.title)
            rows.append(LiveProductRoom(
                id: groupKey, kind: .agent, title: agent.value.displayName, detail: detail,
                previewContent: detail.map(RowPreview.Content.text) ?? .none,
                avatar: productAvatar(for: agent.value), assistant: agent.metadata,
                canOpen: false, isAwaitingRoom: !duplicatePlainRoom
            ))
        }

        for invite in invites {
            if !privateRoomIDs.contains(invite.roomID), let inviter = invite.inviterID,
               !TeamSpaceRoomType.isClaimed(invite.roomType),
               agentSenders.contains(inviter) || catalogBots.contains(inviter) { continue }
            let title = [invite.displayName, invite.inviterDisplayName]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? PeopleNameWords.room(nil, isDirect: invite.isDirect)
            rows.append(LiveProductRoom(
                id: invite.roomID, kind: invite.isDirect ? .people : .group, title: title, previewContent: .none,
                latestEventAt: invite.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) },
                matrixAvatarURL: invite.avatarURL, isInvitation: true,
                claimsConversationType: TeamSpaceRoomType.isClaimed(invite.roomType)
            ))
        }

        let pinnedApps = Set(botChoices.compactMap { appID, choice -> AppCatalogID? in
            botAndAgentRooms.first(where: { $0.roomID == choice.roomID })?.isFavourite == true ? appID : nil
        })
        for entry in MobileAppRosterPolicy.entries(from: catalogApps, excluding: consumedAppIDs,
                                                   pinned: pinnedApps, shortcuts: input.appShortcuts) {
            switch entry {
            case .shortcut:
                let app = entry.app
                guard app.bot != nil else { continue }
                let awaitsStart = botChoices[app.appID] == nil
                if awaitsStart, !AppStartPolicy.canStartChat(app, copyTerms: input.copyTerms[app.app] ?? .absent) {
                    continue
                }
                let backingRoom = botChoices[app.appID].flatMap { choice in
                    botAndAgentRooms.first(where: { $0.roomID == choice.roomID })
                }
                let avatar = productAvatar(for: app, locale: input.locale)
                let roomPreview = backingRoom.map { actualRoomPreview(for: $0, isBotRoom: true) } ?? .none
                rows.append(LiveProductRoom(
                    id: "app:" + app.appID.rawValue, kind: .agent,
                    title: app.name.localized(locale: input.locale, fallback: app.app),
                    detail: hasSemanticPreview(roomPreview) ? backingRoom?.latestText : appDescriptionOrSubtitle(app, locale: input.locale),
                    previewContent: appPreview(roomPreview, app: app, locale: input.locale),
                    latestEventAt: hasSemanticPreview(roomPreview)
                        ? backingRoom?.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) } : nil,
                    latestWasDeliveryNotice: backingRoom?.latestWasDeliveryNotice ?? false,
                    avatar: avatar, matrixAvatarURL: memberAvatarFallback(room: backingRoom, avatar: avatar),
                    avatarSHA256: app.displayAvatarCandidates.first?.sha256,
                    avatarCandidates: remoteArt(for: app), appAccent: app.accent,
                    appVerification: productVerification(for: app),
                    isPinned: backingRoom?.isFavourite ?? false, isMuted: backingRoom?.isMuted ?? false,
                    canOpen: true, awaitsStart: awaitsStart,
                    previewRoomID: backingRoom?.roomID, previewState: backingRoom?.previewState,
                    previewIdentity: backingRoom?.previewIdentity,
                    localPreviewFallbackState: backingRoom?.localPreviewFallbackState
                ))
            }
        }
        return Output(rows: rows, agentChoices: listing.choices,
                      agentDuplicatePlainRoomCounts: listing.duplicatePlainRoomCounts)
    }

    private static func plainRow(_ room: LiveMatrixRoomRow, input: Input) -> LiveProductRoom {
        let isFounder = input.founderRoomID == room.roomID && input.founderUserID != nil
            && room.memberCount <= 2
            && (room.memberUserIDs.isEmpty || room.memberUserIDs.contains(input.founderUserID!))
        let title = isFounder ? (input.founderName ?? room.displayName)
            : input.notesSelfRoomIDs.contains(room.roomID) ? (input.notesSelfTitle ?? room.displayName)
            : (room.privateTitle ?? room.displayName)
        let previewContent: RowPreview.Content = if isFounder, room.latestPreviewContent == .none,
                                                    let subtitle = input.founderSubtitle {
            .text(subtitle)
        } else { room.latestPreviewContent }
        return LiveProductRoom(
            id: room.roomID, kind: room.isDirect && room.memberCount <= 2 ? .people : .group, title: title,
            detail: isFounder && room.latestText == nil ? input.founderSubtitle : room.latestText,
            previewContent: previewContent,
            latestEventAt: hasSemanticPreview(room.latestPreviewContent)
                ? room.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) } : nil,
            latestSenderName: room.latestSenderName, latestIsOwn: room.latestIsOwn,
            latestSendState: room.latestSendState, latestWasDeliveryNotice: room.latestWasDeliveryNotice,
            avatar: .monogram(monogram(for: title)),
            matrixAvatarURL: MobileFounderPolicy.presentedAvatarURL(
                roomAvatarURL: room.avatarURL, roomName: room.displayName,
                founderName: input.founderName, founderAvatarURL: input.founderAvatarURL, isFounder: isFounder
            ) ?? room.heroAvatarURL,
            appVerification: isFounder ? .official : nil,
            unreadCount: Int(min(room.unreadCount, UInt64(Int.max))),
            notificationCount: Int(min(room.notificationCount, UInt64(Int.max))),
            highlightCount: Int(min(room.highlightCount, UInt64(Int.max))),
            isMarkedUnread: room.isMarkedUnread, isPinned: room.isFavourite, isMuted: room.isMuted,
            isLowPriority: room.isLowPriority, isFounder: isFounder,
            claimsConversationType: TeamSpaceRoomType.isClaimed(room.roomType),
            roomAvatarURL: room.avatarURL, previewState: room.previewState,
            previewIdentity: room.previewIdentity, localPreviewFallbackState: room.localPreviewFallbackState
        )
    }

    static func catalogBotUserIDs(_ apps: [AppDescriptor]) -> Set<String> {
        Set(apps.filter { $0.effectiveRosterState == .available }.compactMap { $0.bot?.userID.rawValue })
    }

    static func botUserID(for room: LiveMatrixRoomRow, catalogBotUserIDs: Set<String>) -> String? {
        MobileAppBotRoomPolicy.botUserID(heroes: room.memberUserIDs, latestSenderID: room.latestSenderID,
                                         isDirect: room.isDirect, memberCount: room.memberCount,
                                         catalogBotUserIDs: catalogBotUserIDs)
    }

    static func lastMessageAt(_ room: LiveMatrixRoomRow) -> UInt64 {
        room.latestText == nil ? 0 : room.latestTimestamp ?? 0
    }

    static func isHidden(_ room: LiveMatrixRoomRow, by ledger: MobileHiddenRoomLedger) -> Bool {
        ledger.isHidden(roomID: room.roomID, latestTimestamp: room.latestTimestamp)
            || MobileAppBotRoomAccountData.isHidden(hiddenAt: room.appBotHiddenAt, lastMessageAt: lastMessageAt(room))
    }

    static func botChatChoice(forBot bot: String, appID: String, rooms: [LiveMatrixRoomRow],
                              invites: [LiveMatrixInvite], pointers: [String: String],
                              catalogBotUserIDs: Set<String>) -> MobileAppBotChatChoice? {
        chooseMatchedChat(forBot: bot, appID: appID,
                          rooms: rooms.lazy.filter { botUserID(for: $0, catalogBotUserIDs: catalogBotUserIDs) == bot },
                          invites: invites.lazy.filter { $0.inviterID == bot }, pointers: pointers)
    }

    static func botChatChoices(for apps: [AppDescriptor], rooms: [LiveMatrixRoomRow],
                               invites: [LiveMatrixInvite], pointers: [String: String],
                               catalogBotUserIDs: Set<String>) -> [AppCatalogID: MobileAppBotChatChoice] {
        guard apps.contains(where: { $0.bot != nil }) else { return [:] }
        var roomsByBot = [String: [LiveMatrixRoomRow]]()
        for room in rooms {
            if let bot = botUserID(for: room, catalogBotUserIDs: catalogBotUserIDs) {
                roomsByBot[bot, default: []].append(room)
            }
        }
        let invitesBySender = Dictionary(grouping: invites, by: \.inviterID)
        var choices = [AppCatalogID: MobileAppBotChatChoice]()
        for app in apps {
            guard let bot = app.bot?.userID.rawValue else { continue }
            if let choice = chooseMatchedChat(forBot: bot, appID: app.appID.rawValue, rooms: roomsByBot[bot] ?? [],
                                              invites: invitesBySender[bot] ?? [], pointers: pointers) {
                choices[app.appID] = choice
            }
        }
        return choices
    }

    private static func chooseMatchedChat(forBot bot: String, appID: String,
                                          rooms: some Sequence<LiveMatrixRoomRow>,
                                          invites: some Sequence<LiveMatrixInvite>,
                                          pointers: [String: String]) -> MobileAppBotChatChoice? {
        var candidates = [MobileAppBotChatCandidate]()
        for room in rooms where !TeamSpaceRoomType.isClaimed(room.roomType) {
            if let move = room.legacyAppBotMove, move.botUserID == bot, move.appID == appID { continue }
            candidates.append(.init(roomID: room.roomID, membership: .joined, isOneToOneWithBot: true,
                                    invitedByBot: false, encrypted: room.isEncrypted,
                                    lastMessageAt: lastMessageAt(room), lastActiveAt: room.latestTimestamp ?? 0))
        }
        for invite in invites where !TeamSpaceRoomType.isClaimed(invite.roomType) {
            candidates.append(.init(roomID: invite.roomID, membership: .invited, isOneToOneWithBot: false,
                                    invitedByBot: true, encrypted: invite.isEncrypted, lastMessageAt: 0, lastActiveAt: 0))
        }
        return MobileAppBotRoomPolicy.chooseChat(pointerRoomID: pointers[appID], candidates: candidates)
    }

    static func agentRow(_ room: LiveMatrixRoomRow, title: String, avatar: LiveProductAvatar,
                         app: AppDescriptor?, assistant: LiveProductAssistantMetadata? = nil,
                         isBotRoom: Bool, locale: String = Locale.current.identifier) -> LiveProductRoom {
        let roomPreview = actualRoomPreview(for: room, isBotRoom: isBotRoom)
        return LiveProductRoom(
            id: room.roomID, kind: .agent, title: title,
            detail: hasSemanticPreview(roomPreview)
                ? room.latestText : app.flatMap { appDescriptionOrSubtitle($0, locale: locale) } ?? room.latestText,
            previewContent: app.map { appPreview(roomPreview, app: $0, locale: locale) } ?? roomPreview,
            latestEventAt: hasSemanticPreview(roomPreview)
                ? room.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) } : nil,
            latestSenderName: room.latestSenderName, latestIsOwn: room.latestIsOwn,
            latestSendState: room.latestSendState, latestWasDeliveryNotice: room.latestWasDeliveryNotice,
            avatar: avatar, matrixAvatarURL: memberAvatarFallback(room: room, avatar: avatar),
            avatarSHA256: app?.displayAvatarCandidates.first?.sha256,
            avatarCandidates: app.map { remoteArt(for: $0) } ?? [],
            appAccent: app?.accent, appVerification: app.flatMap { productVerification(for: $0) },
            assistant: assistant,
            unreadCount: Int(min(room.unreadCount, UInt64(Int.max))),
            notificationCount: Int(min(room.notificationCount, UInt64(Int.max))),
            highlightCount: Int(min(room.highlightCount, UInt64(Int.max))),
            isMarkedUnread: room.isMarkedUnread, isPinned: room.isFavourite, isMuted: room.isMuted,
            isAppBotRoom: isBotRoom, appBotUserID: isBotRoom ? app?.bot?.userID.rawValue : nil,
            claimsConversationType: TeamSpaceRoomType.isClaimed(room.roomType),
            previewState: room.previewState, previewIdentity: room.previewIdentity,
            localPreviewFallbackState: room.localPreviewFallbackState
        )
    }

    static func appPreview(_ roomPreview: RowPreview.Content, app: AppDescriptor, locale: String) -> RowPreview.Content {
        guard !hasSemanticPreview(roomPreview), let fallback = appDescriptionOrSubtitle(app, locale: locale) else {
            return roomPreview
        }
        return .text(fallback)
    }

    static func hasSemanticPreview(_ preview: RowPreview.Content) -> Bool {
        switch preview {
        case .none: false
        case let .text(text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: true
        }
    }

    static func actualRoomPreview(for room: LiveMatrixRoomRow, isBotRoom: Bool) -> RowPreview.Content {
        let preview = productPreview(for: room, isBotRoom: isBotRoom)
        guard !hasSemanticPreview(preview),
              let text = room.latestText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return preview
        }
        return .text(text)
    }

    static func appDescriptionOrSubtitle(_ app: AppDescriptor, locale: String) -> String? {
        for copy in [app.description, app.subtitle] {
            if let value = copy?.localized(locale: locale).trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty { return value }
        }
        return nil
    }

    static func productPreview(for room: LiveMatrixRoomRow, isBotRoom: Bool) -> RowPreview.Content {
        guard isBotRoom, room.latestIsNotice, case let .text(body) = room.latestPreviewContent else {
            return room.latestPreviewContent
        }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count == 2 else { return room.latestPreviewContent }
        return .appNotice([.init(localeIdentifier: "vi", text: lines[0]), .init(localeIdentifier: "en", text: lines[1])])
    }

    static func productVerification(for app: AppDescriptor) -> LiveProductAppVerification? {
        switch app.verification {
        case .official: .official
        case .verified: .verified
        case nil: nil
        }
    }

    static func monogram(for value: String) -> String {
        let result = value.split(whereSeparator: { $0.isWhitespace }).prefix(2).compactMap(\.first).map(String.init).joined()
        return result.isEmpty ? "?" : result.uppercased()
    }

    static func memberAvatarFallback(room: LiveMatrixRoomRow?, avatar: LiveProductAvatar) -> String? {
        guard let room, case .monogram = avatar else { return nil }
        return room.avatarURL ?? room.heroAvatarURL
    }

    static func productAvatar(for agent: AgentsResponse.Agent) -> LiveProductAvatar {
        let fallback = agent.avatar.isEmpty ? monogram(for: agent.displayName) : agent.avatar
        if let rawURL = agent.avatarURL, let url = URL(string: rawURL) { return .photo(url: url, fallback: fallback) }
        if agent.isDefault { return .eclipse }
        return agent.mark.map(LiveProductAvatar.mark) ?? .monogram(fallback)
    }

    static func productAvatar(for app: AppDescriptor, locale: String) -> LiveProductAvatar {
        let fallback = monogram(for: app.name.localized(locale: locale, fallback: app.app))
        guard let icon = app.displayAvatarCandidates.first else { return .monogram(fallback) }
        return .photo(url: icon.url, fallback: fallback)
    }

    static func remoteArt(for app: AppDescriptor) -> [LiveProductRemoteArt] {
        app.displayAvatarCandidates.map { LiveProductRemoteArt(url: $0.url, sha256: $0.sha256) }
    }
}

extension HomeRow: ChatListPreviewRow {}
