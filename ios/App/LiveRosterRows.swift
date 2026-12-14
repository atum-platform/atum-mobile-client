import AtumNativeAPI
import AtumChat
import Foundation

enum HomeAddFriendResult: Equatable, Sendable {
    case openRoom(String)
    case notFound(String)
    case notMessageable
    case rateLimited(Int?)
    case searchFailed
    case startFailed
}

/// Pure input and reuse rules for Add friend. The directory accepts exact
/// handles and emails, and an existing direct conversation always wins over room
/// creation so the phone cannot fork someone's chat merely because it was
/// started on another device.
enum HomeAddFriendPolicy {
    static func handle(_ raw: String) -> NativeHandle? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.first == "@" { value.removeFirst() }
        return try? NativeHandle(value)
    }

    static func email(_ raw: String) -> String? {
        NativeEmailAddress.normalized(raw)
    }

    static func existingRoomID(in rooms: [LiveMatrixRoomRow], matrixUserID: String) -> String? {
        rooms
            .filter {
                $0.isDirect && $0.memberCount <= 2 && $0.memberUserIDs.contains(matrixUserID)
                    && !TeamSpaceRoomType.isClaimed($0.roomType)
            }
            .sorted {
                let left = $0.latestTimestamp ?? 0
                let right = $1.latestTimestamp ?? 0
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

/// Exact email matches stand alone. Public handle assignments add to the directory.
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
            if let profile { return [profile] }
            let name = PeopleNameWords.person(nil, userID: userID)
            return [HomeGroupCandidate(id: userID, name: name, kind: .person)]
        }

        var term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.first == "@" { term.removeFirst() }
        guard term.count >= 2, term.count <= 200 else { return [] }
        var exact: HomeGroupCandidate?
        if let handle = HomeAddFriendPolicy.handle(term),
           let response = try? await lookup(handle),
           case let .assigned(assignment) = response,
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
    case candidate(HomeGroupCandidate)
    case notFound(String)
    case notMessageable
    case rateLimited(Int?)
    case failed
}

enum HomeGroupCreateResult: Equatable, Sendable {
    case openRoom(String)
    case failed
}

enum HomeAssistantCreateResult: Equatable, Sendable {
    case openRoom(String)
    case starting
    case unavailable
    case name(AssistantNameRefusal)
    case failed
}

struct HomeAssistantActions {
    let pending: Bool
    let create: (String) async -> HomeAssistantCreateResult
    /// The owner's assistants' names, so a second "Lan" is refused before
    /// anything is created (desktop `checkAssistantName`).
    var names: [String] = []
    /// Checks a bot handle before the assistant exists; nil hides the field
    /// (desktop draws it only where the directory is reachable).
    var checkHandle: (@MainActor (NativeHandle) async throws -> AgentAliasCheck)?
    /// The persona, handle and photo writes for the new assistant's room.
    var followUp: (@MainActor (String) -> AssistantCreateFollowUp?)?
    /// Open listings (desktop D9): read each time the sheet opens; nil or an
    /// empty answer hides the "Ready to hire" shelf.
    var listings: (@MainActor () async -> [OpenAgentListing])?
    /// One listing hire, under its persisted request (`hireListing`).
    var hire: ListingHireFlow.Run?
    /// The hire in progress, owned above the sheet so leaving it never drops one.
    var hireFlow: ListingHireFlow?
    /// The signed-in account (its Matrix ID) a pick belongs to; nil hides the shelf.
    var hireAccount: String?
    /// The names the catalog's apps go by, so a hired assistant is never named
    /// as an app (desktop `appCatalogNames`).
    var appNames: [String] = []
    /// Whether a hired assistant's chat is open on this phone yet.
    var chatReady: (@MainActor (NativeID) -> Bool)?
}

/// The lifecycle endpoint identifies the operation, assistant and canonical
/// room; `/agents` and the live Matrix room list independently prove that the
/// identity was published and the exact assistant actually joined. Nothing
/// outside this relation is safe to navigate to as the new assistant chat.
enum HomeAssistantLifecyclePolicy {
    static func authoritativeAgent(for snapshot: AgentLifecycleSnapshot,
                                   in agents: [AgentsResponse.Agent]) -> AgentsResponse.Agent? {
        guard let expected = snapshot.assistant,
              expected.status == .active,
              expected.answering == .cloud,
              expected.matrixUser != nil else { return nil }
        return agents.first {
            $0.id == expected.id
                && $0.principal == expected.principal
                && $0.matrixUser == expected.matrixUser
                && $0.status == .active
                && $0.answering == .cloud
        }
    }

    static func joinedRoomID(for snapshot: AgentLifecycleSnapshot,
                             authoritativeAgent: AgentsResponse.Agent?,
                             rooms: [LiveMatrixRoomRow]) -> String? {
        guard snapshot.isAuthoritativeReady,
              let expected = snapshot.assistant,
              let authoritativeAgent,
              authoritativeAgent.id == expected.id,
              authoritativeAgent.principal == expected.principal,
              authoritativeAgent.matrixUser == expected.matrixUser,
              authoritativeAgent.status == .active,
              authoritativeAgent.answering == .cloud,
              let matrixUser = authoritativeAgent.matrixUser?.rawValue,
              let roomID = snapshot.roomID,
              rooms.contains(where: {
                  $0.roomID == roomID && $0.memberUserIDs.contains(matrixUser)
                      && !TeamSpaceRoomType.isClaimed($0.roomType)
              }) else { return nil }
        return roomID
    }
}

/// Directory-verified handles for the people a list shows (desktop
/// `useMatrixHandles` + `useMatrixHandleContacts`). `handle` reads the
/// model's observable cache, so a view that calls it in `body` repaints when
/// a later contacts read answers; `request` is fire-and-forget and pooled.
struct PersonHandleLookup {
    let handle: (String) -> String?
    let request: ([String]) -> Void
}

/// How a handle is shown under a name (desktop `person-handle-line.tsx`).
enum PersonHandleText {
    /// `@handle`, or nil when it would only repeat the name above it.
    static func line(_ handle: String?, name: String) -> String? {
        guard let valid = MatrixPersonName.validHandle(handle) else { return nil }
        let text = "@" + valid
        return text == name.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : text
    }

    /// A one-to-one chat row's second line (desktop `chatRowHandle`): the
    /// handle while nobody has written yet, and always while searching;
    /// once the chat has a message, the line is the conversation's own.
    static func chatRow(_ handle: String?, name: String, hasMessages: Bool, searching: Bool) -> String? {
        searching || !hasMessages ? line(handle, name: name) : nil
    }

    /// A chat member's name and second line (desktop `matrixPersonLabel`):
    /// someone with no name of their own is called by their @handle.
    static func member(name: String, handle: String?, unnamed: String) -> (name: String, line: String?) {
        guard let valid = MatrixPersonName.validHandle(handle) else { return (name, nil) }
        if name == unnamed { return ("@" + valid, nil) }
        return (name, line(valid, name: name))
    }

    /// Home and Start chat find a person's chat by their verified handle too
    /// (desktop `filterMatrixRoster`, `start-chat.tsx`), a leading @ ignored.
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
    /// The direct chat already held with a person, if any: Home search's
    /// People section leaves those people out (desktop `directRoomWith`).
    var directRoom: ((String) -> String?)? = nil
    /// Verified handles for rows whose search answer carried none.
    var handles: PersonHandleLookup? = nil
}

struct HomeGroupActions {
    let candidates: [HomeGroupCandidate]
    let lookup: (String) async -> HomeGroupLookupResult
    let create: (String, [HomeGroupCandidate]) async -> HomeGroupCreateResult
    var search: ((String) async -> [HomeGroupCandidate]?)? = nil
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil
    /// Verified handles for candidates whose answer carried none.
    var handles: PersonHandleLookup? = nil
}

enum HomeGroupPolicy {
    static let maximumInvites = 20
    static let maximumAssistants = 5

    static func name(typed: String, selected: [HomeGroupCandidate]) -> String? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            guard typed.unicodeScalars.count <= 200,
                  !typed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            return typed
        }
        let joined = selected.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        guard !joined.isEmpty else { return nil }
        let scalars = Array(joined.unicodeScalars)
        return scalars.count <= 200
            ? joined
            : String(String.UnicodeScalarView(scalars.prefix(199))) + "…"
    }

    static func canSelect(_ candidate: HomeGroupCandidate,
                          selected: [HomeGroupCandidate]) -> Bool {
        if selected.contains(where: { $0.id == candidate.id }) { return true }
        guard selected.count < maximumInvites else { return false }
        if candidate.kind == .assistant {
            return selected.filter { $0.kind == .assistant }.count < maximumAssistants
        }
        return true
    }

    static func fingerprint(name: String, selected: [HomeGroupCandidate]) -> String {
        name + "\n" + selected.map(\.id).sorted().joined(separator: "\n")
    }

    /// A newly visible group (not in `baseline`) with this name AND exactly the
    /// selected participants. A name alone never identifies a group: another
    /// group with the same display name must never be opened in its place.
    static func matchingRoomID(
        in rooms: [LiveMatrixRoomRow],
        named name: String,
        participants: Set<String>,
        excluding baseline: Set<String>
    ) -> String? {
        rooms.first(where: {
            !baseline.contains($0.roomID) && $0.displayName == name
                && hasExactParticipants($0, participants)
        })?.roomID
    }

    /// New groups (outside `baseline`) with this name and the exact member
    /// count whose member list is not confirmed yet and shows no one outside
    /// the selection, or is confirmed but not current (a roster retained by
    /// `retainConfirmedMembers` that may be stale). Each may be the attempt's
    /// room, so a retry keeps observing (and asks for its full membership)
    /// instead of creating a second group. A known outsider in a fresh sample,
    /// or a wrong count, rules a room out.
    static func unresolvedCandidateIDs(
        in rooms: [LiveMatrixRoomRow],
        named name: String,
        participants: Set<String>,
        excluding baseline: Set<String>
    ) -> [String] {
        guard !participants.isEmpty else { return [] }
        return rooms.filter {
            guard !baseline.contains($0.roomID), !$0.isDirect, $0.displayName == name,
                  $0.memberCount == UInt64(participants.count + 1) else { return false }
            if $0.membersConfirmed {
                // A retained roster may be stale; a fresh sample showing an
                // outsider rules the room out at once.
                return !$0.membersCurrent && Set($0.sampledMemberUserIDs).isSubset(of: participants)
            }
            return Set($0.memberUserIDs).union($0.sampledMemberUserIDs).isSubset(of: participants)
        }.map(\.roomID)
    }

    static func hasUnresolvedCandidate(
        in rooms: [LiveMatrixRoomRow],
        named name: String,
        participants: Set<String>,
        excluding baseline: Set<String>
    ) -> Bool {
        !unresolvedCandidateIDs(in: rooms, named: name, participants: participants, excluding: baseline).isEmpty
    }

    /// The room's other joined/invited members are exactly `participants`,
    /// from a confirmed and current member list. `memberCount` includes this
    /// account. An unconfirmed partial sample never matches (a sample of
    /// `{Alice}` cannot tell `{Alice, Bob}` from `{Alice, Eve}`), and neither
    /// does a retained roster that is no longer current.
    static func hasExactParticipants(_ room: LiveMatrixRoomRow, _ participants: Set<String>) -> Bool {
        !room.isDirect && !participants.isEmpty
            && room.memberCount == UInt64(participants.count + 1)
            && room.membersConfirmed && room.membersCurrent && Set(room.memberUserIDs) == participants
    }
}

/// Bounded retry policy for Matrix direct-room and group creation.
/// Replaces permanent session-wide latches so definite failures retry
/// immediately, confirmed-but-unsynced rooms reuse their known room ID without
/// creating duplicates, and ambiguous post-dispatch transport failures observe
/// sync for a bounded window before expiring.
///
/// Every recorded entry carries an attempt token. Code that finishes waiting
/// later clears an entry only when the token still matches, so an older
/// attempt can never erase a newer attempt's record (for example a confirmed
/// room ID recorded while the older attempt was still observing sync).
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

    private struct Record: Equatable, Sendable {
        let token: Token
        let entry: Entry
    }

    private var records: [String: Record] = [:]
    private var lastToken: Token = 0

    var entries: [String: Entry] { records.mapValues(\.entry) }

    func token(for key: String) -> Token? { records[key]?.token }

    /// Evaluates whether a retry for `key` should open a synced room, await a
    /// known created room ID, observe sync for a still-active ambiguous create,
    /// or issue a fresh creation attempt.
    ///
    /// A confirmed room ID is authoritative: it is opened only once that exact
    /// room is visible and never swapped for another room that merely matches.
    /// An ambiguous record first checks whether sync already delivered a
    /// matching room. It expires only once `ambiguousCooldown` has passed AND
    /// no unresolved candidate is visible (`unresolvedCandidate`: a new room
    /// that may be this attempt's but whose members have not loaded yet). An
    /// unrelated roster update never expires it.
    mutating func nextAction(
        for key: String,
        uptime: TimeInterval,
        existingRoom: (_ baseline: Set<String>) -> String?,
        unresolvedCandidate: (_ baseline: Set<String>) -> Bool = { _ in false },
        containsRoom: (_ roomID: String) -> Bool
    ) -> Decision {
        guard let record = records[key] else { return .create }
        switch record.entry {
        case let .created(roomID, baseline):
            if containsRoom(roomID) {
                records[key] = nil
                return .openExisting(roomID)
            }
            return .awaitCreated(roomID: roomID, baseline: baseline, token: record.token)
        case let .ambiguous(pending):
            if let matched = existingRoom(pending.baseline) {
                records[key] = nil
                return .openExisting(matched)
            }
            if uptime - pending.failedAt >= Self.ambiguousCooldown,
               !unresolvedCandidate(pending.baseline) {
                records[key] = nil
                return .create
            }
            return .observeAmbiguous(baseline: pending.baseline, token: record.token)
        }
    }

    /// A confirmed room ID always supersedes an ambiguous record.
    @discardableResult
    mutating func recordCreatedAwaitingSync(
        key: String,
        roomID: String,
        baseline: Set<String>
    ) -> Token {
        record(.created(roomID: roomID, baseline: baseline), for: key)
    }

    /// Records an ambiguous outcome unless the key already holds a confirmed
    /// room ID, which an ambiguous result must never replace. Returns nil then.
    @discardableResult
    mutating func recordAmbiguousFailure(
        key: String,
        baseline: Set<String>,
        failedAt: TimeInterval
    ) -> Token? {
        if case .created? = records[key]?.entry { return nil }
        return record(.ambiguous(PendingAmbiguousCreate(baseline: baseline, failedAt: failedAt)), for: key)
    }

    /// Clears `key` only while it still holds the record `token` names.
    mutating func clear(key: String, token: Token) {
        if records[key]?.token == token { records[key] = nil }
    }

    mutating func clear(key: String) {
        records[key] = nil
    }

    mutating func reset() {
        records.removeAll()
    }

    private mutating func record(_ entry: Entry, for key: String) -> Token {
        lastToken &+= 1
        records[key] = Record(token: lastToken, entry: entry)
        return lastToken
    }
}

/// Shared orchestration between `RoomCreationRetryGate`, a room-creation
/// operation returning `RoomCreationOutcome`, and sync observation.
@MainActor
final class RoomCreationRetryController {
    private(set) var gate = RoomCreationRetryGate()

    func clear(key: String) {
        gate.clear(key: key)
    }

    func reset() {
        gate.reset()
    }

    /// `waitForRoom(preferredRoomID, baseline)` must, when `preferredRoomID`
    /// is non-nil, wait for that exact room only; with nil it may match a new
    /// room (outside `baseline`) by the caller's exact identity rule.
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
        let decision = gate.nextAction(
            for: key,
            uptime: uptime(),
            existingRoom: existingRoom,
            unresolvedCandidate: unresolvedCandidate,
            containsRoom: containsRoom
        )
        switch decision {
        case let .openExisting(roomID):
            return roomID
        case let .awaitCreated(roomID, baseline, token):
            guard let published = await waitForRoom(roomID, baseline) else { return nil }
            if isSessionCurrent() { gate.clear(key: key, token: token) }
            return published
        case let .observeAmbiguous(baseline, token):
            guard let roomID = await waitForRoom(nil, baseline) else { return nil }
            if isSessionCurrent() { gate.clear(key: key, token: token) }
            return roomID
        case .create:
            // A caller that is already cancelled never dispatches a create.
            guard !Task.isCancelled else { return nil }
            let baseline = currentRoomIDs()
            switch await create() {
            case let .created(roomID):
                guard isSessionCurrent() else { return nil }
                let token = gate.recordCreatedAwaitingSync(key: key, roomID: roomID, baseline: baseline)
                guard let published = await waitForRoom(roomID, baseline) else { return nil }
                if isSessionCurrent() { gate.clear(key: key, token: token) }
                return published
            case .definiteFailure:
                // Nothing was recorded for this attempt, so there is nothing
                // to clear; a concurrent attempt's record stays intact.
                return nil
            case .ambiguousFailure:
                guard isSessionCurrent() else { return nil }
                guard let token = gate.recordAmbiguousFailure(
                    key: key,
                    baseline: baseline,
                    failedAt: uptime()
                ) else {
                    // Another attempt already confirmed a room ID: wait for
                    // that exact room and leave its record to its owner.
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

/// Room-creation and invite-join memory for one signed-in account: the
/// retry gates for people DMs, groups and arbitrated app-bot chats, the bot
/// chats this session made or tried to make, and the invites it tried to
/// join. `LiveAppModel` clears it when a product session begins and on every
/// local sign-out path, so nothing carries over to the next account.
@MainActor
final class RoomCreationSessionState {
    var attemptedInvites = Set<String>()
    /// Invites already logged as `"left_for_person"` (log deduplication only;
    /// never blocks auto-accept once a newer `/agents` or `/apps` read arrives).
    var loggedPersonInvites = Set<String>()
    /// Bounded retry gate for people DMs, keyed by user ID.
    let direct = RoomCreationRetryController()
    /// Bounded retry gate for groups, keyed by group fingerprint.
    let group = RoomCreationRetryController()
    /// Retry gate for the platform-arbitrated bot create (`createPlainChat`),
    /// keyed by bot user ID.
    let appBot = RoomCreationRetryController()
    /// App-bot chats this session created (bot user ID to room ID), and the
    /// bots it already tried to create one for. A retry reuses the room, and a
    /// bot is never sent a second create while the first may still be landing.
    var createdAppBotChats = [String: String]()
    var attemptedAppBotChatTargets = Set<String>()
    /// Rooms an arbitrated bot create (`createPlainChat`) got back as a
    /// confirmed `.created` ID. Arbitration may leave only these: a room
    /// learned any other way is never this phone's to leave.
    var confirmedCreatedAppBotRooms = Set<String>()
    /// Room IDs whose bot chat records (room marker and account pointer) were
    /// both written in this session. Keyed by room, not bot, so records
    /// written for one room never vouch for another room of the same bot. A
    /// bot chat room without them gets its records written on the next start.
    private(set) var recordedAppBotChatRecords = Set<String>()
    /// Bots whose legacy (`createChat`) create reached `createRoom` in this
    /// session. The room may exist before the create returns (or before it
    /// is reported), so a room for such a bot that reaches sync still gets
    /// its records repaired.
    private(set) var dispatchedAppBotChatTargets = Set<String>()
    /// Bumped by every `clear()`. Work that awaited across a sign-out or a
    /// new product session compares the generation it started in before it
    /// writes anything back, so a stale call never refills the next
    /// session's memory.
    private(set) var generation: UInt64 = 0

    var isEmpty: Bool {
        attemptedInvites.isEmpty && loggedPersonInvites.isEmpty && direct.gate.entries.isEmpty && group.gate.entries.isEmpty
            && appBot.gate.entries.isEmpty && createdAppBotChats.isEmpty
            && attemptedAppBotChatTargets.isEmpty && confirmedCreatedAppBotRooms.isEmpty
            && recordedAppBotChatRecords.isEmpty && dispatchedAppBotChatTargets.isEmpty
    }

    /// Notes that a legacy bot create dispatched `createRoom`, only within the
    /// generation the caller started in.
    func noteAppBotCreateDispatched(for botUserID: String, generation: UInt64) {
        guard generation == self.generation else { return }
        dispatchedAppBotChatTargets.insert(botUserID)
    }

    /// Notes that a bot chat room's records were written, only within the
    /// generation the writer started in.
    func noteAppBotRecordsWritten(_ roomID: String, generation: UInt64) {
        guard generation == self.generation else { return }
        recordedAppBotChatRecords.insert(roomID)
    }

    /// Remembers a bot chat this session made, only while `generation` is
    /// still the one the caller started in. Returns false for a stale caller.
    /// `confirmedCreated` marks a room the create call itself returned, which
    /// is what makes it eligible for arbitration's leave.
    func recordAppBotChat(_ roomID: String, for botUserID: String, generation: UInt64,
                          confirmedCreated: Bool) -> Bool {
        guard generation == self.generation else { return false }
        createdAppBotChats[botUserID] = roomID
        if confirmedCreated { confirmedCreatedAppBotRooms.insert(roomID) }
        return true
    }

    /// Applies the outcome of a legacy (`createChat`) bot create made in
    /// `generation`. A created room is remembered unless the bot already has
    /// one, so a late callback never replaces a recorded room. An ambiguous outcome latches
    /// the bot, so a retry observes sync instead of creating again. A definite
    /// failure, including a stop before dispatch, means no room exists and
    /// latches nothing.
    func noteLegacyAppBotCreate(_ outcome: RoomCreationOutcome, for botUserID: String, generation: UInt64) {
        guard generation == self.generation else { return }
        switch outcome {
        case let .created(roomID):
            if createdAppBotChats[botUserID] == nil { createdAppBotChats[botUserID] = roomID }
        case .ambiguousFailure: attemptedAppBotChatTargets.insert(botUserID)
        case .definiteFailure: break
        }
    }

    /// Arbitration's leave applies only to a room this session confirmed it
    /// created.
    func mayLeaveAppBotRoom(_ roomID: String) -> Bool {
        confirmedCreatedAppBotRooms.contains(roomID)
    }

    /// Forgets a bot room after arbitration left it.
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

/// The chat list's rows from plain values (revamp plan §4.2 items 1–2): the
/// owner's agents, the app catalog, this phone's rooms and invitations, the
/// desktop's bot pointers and the rooms hidden on this phone. Pure: the same
/// inputs give the same rows. `LiveAppModel` feeds it the live values; the
/// Debug scripted roster (`-AtumScripted bot.moon-no-room`) feeds it
/// synthetic ones, so a UI test proves this composition, not a copy of it.
enum LiveRosterRows {
    /// The vendored line for an active agent whose room has not reached this
    /// phone yet (`uiDeliveryPending`: "Getting ready" / "Đang chuẩn bị").
    static let waitingCopyKey = "src.matrix.mobile-device-copy.mobileDeviceCopy.uiDeliveryPending"

    struct Input {
        /// `/agents`, every status; only active agents are listed.
        var agents: [AgentsResponse.Agent]
        var retiredAgentUsers = Set<String>()
        var retiredAgentRoomIDs = Set<String>()
        var retiredCaptureRoomIDs = Set<String>()
        var departedAssistantIDs = Set<String>()
        /// Positive platform bindings, before any personal bot/agent choice.
        var privateCosBindings = CompanyPrivateCosBindings()
        /// Company notes rooms proven by their create content (`CompanyNotesSelf`): plain rows
        /// only Team Space opens ("You"); Home never lists them.
        var notesSelfRoomIDs = Set<String>()
        /// Their title, "You", instead of the SDK's "Empty Room".
        var notesSelfTitle: String? = nil
        /// `/apps`.
        var apps: [AppDescriptor]
        var rooms: [LiveMatrixRoomRow]
        var invites: [LiveMatrixInvite]
        /// The desktop's pointer room per app ID (`io.atum.app_bot.dm.<appId>`).
        var pointers: [String: String]
        var hiddenRooms: MobileHiddenRoomLedger
        /// The person's explicit `io.atum.app_shortcut.<appId>` choice. A
        /// missing entry is `unknown`; callers must pass a successful read's
        /// result, never guess a default.
        var appShortcuts: [AppCatalogID: MobileAppShortcutState] = [:]
        /// Tri-state `<slug>TermsURL` validation from the bundled copy export,
        /// keyed by app slug, so Store, Roster, and `AppOnboardingCopy` share
        /// identical absent/valid/invalid semantics.
        var copyTerms: [String: AppCopyTermsState] = [:]
        /// The language for catalog names (`Locale.current`'s, as the model).
        var locale: String
        /// The localized "Getting ready" line for an agent whose room is not
        /// on this phone yet. Nil keeps the agent's title.
        var waitingDetail: String? = nil
        /// The one joined room named by this account's `io.atum.founder_chat`
        /// record, and the platform-named Founder it contains. Only that exact
        /// room may carry the ordinary human Founder row and official mark.
        var founderRoomID: String? = nil
        var founderUserID: String? = nil
        var founderName: String? = nil
        /// The localized identity line used while the exact Founder chat has
        /// no message preview.
        var founderSubtitle: String? = nil
        /// Matrix profile metadata for the exact Founder member. Atum renders
        /// the bundled raven for the marked row; this remains available to
        /// non-Founder presentation paths without granting identity.
        var founderAvatarURL: String? = nil
    }

    struct Output {
        let rows: [LiveProductRoom]
        /// The chat chosen for each agent, for the model's log.
        let agentChoices: [String: MobileAgentRoomChoice]
        /// Agent keys rejected because more than one plain room exists.
        let agentDuplicatePlainRoomCounts: [String: Int]
    }

    /// Applied after cache merging too, so a cached joined/invited row cannot
    /// re-enter Home while catalog or Matrix reads are still settling.
    static func isPrivateCosHomeRow(_ room: ChatListSnapshot.Room,
                                    agents: [AgentsResponse.Agent],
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

    /// Applied after cache merging too, so a retired `io.atum.capture_room`
    /// cached from v1.0.7 never re-enters Home, badges, or widgets.
    static func isRetiredCaptureHomeRow(_ room: ChatListSnapshot.Room,
                                        retiredCaptureRoomIDs: Set<String>) -> Bool {
        guard !retiredCaptureRoomIDs.isEmpty else { return false }
        if let roomID = room.previewRoomID, retiredCaptureRoomIDs.contains(roomID) { return true }
        return retiredCaptureRoomIDs.contains(room.roomID) || retiredCaptureRoomIDs.contains(room.id)
    }

    /// Live rows are hidden as retired capture rooms only when positively proven
    /// by SDK state (`isCaptureRoom`) or when confirmed in `retiredCaptureRoomIDs`
    /// AND still satisfying solo encrypted untyped capture-room invariants. A
    /// multi-member human DM, group chat, agent DM, or app-bot room is never hidden.
    static func isRetiredCaptureLiveRoom(_ room: LiveMatrixRoomRow,
                                         retiredCaptureRoomIDs: Set<String>) -> Bool {
        if room.isCaptureRoom { return true }
        return retiredCaptureRoomIDs.contains(room.roomID)
            && RetiredCaptureRoomClassifier.satisfiesCaptureRoomInvariants(room)
    }

    static func rows(_ input: Input) -> Output {
        struct IndexedAgent {
            let value: AgentsResponse.Agent
            let order: Int

            var metadata: LiveProductAssistantMetadata {
                LiveProductAssistantMetadata(id: value.id.rawValue,
                                             isDefault: value.isDefault,
                                             order: order,
                                             botHandle: value.slug)
            }
        }
        let privateRoomIDs = input.privateCosBindings.roomIDs
        let privateAgentUsers = input.privateCosBindings.agentUserIDs
        let privatePrincipals = input.privateCosBindings.agentPrincipals
        let agents = input.agents.enumerated().compactMap { order, agent in
            agent.status == .active
                && !privatePrincipals.contains(agent.principal.rawValue)
                && !privateAgentUsers.contains(agent.matrixUser?.rawValue ?? "")
                ? IndexedAgent(value: agent, order: order) : nil
        }
        // Every agent, not only an active one, is an agent sender for the
        // invitation guard below: a retired agent's lingering task-room invite
        // must not turn into a person row.
        let agentSenders = Set(input.agents.compactMap { $0.matrixUser?.rawValue }).union(input.retiredAgentUsers)
        // Agent task rooms, retired Voice capture rooms (`io.atum.capture_room`),
        // and the desktop's notes-to-self rooms are never Chats rows.
        let rooms = input.rooms.filter {
            !isRetiredCaptureLiveRoom($0, retiredCaptureRoomIDs: input.retiredCaptureRoomIDs)
                && (!MobileRoomTypePolicy.isHiddenFromChats($0.roomType) || input.notesSelfRoomIDs.contains($0.roomID))
        }
        let invites = input.invites.filter {
            !MobileRoomTypePolicy.isHiddenFromChats($0.roomType)
                && !input.retiredCaptureRoomIDs.contains($0.roomID)
        }
        // A room or invitation that claims the company conversation type is never a bot's or an
        // agent's: the choosers below see only these. The claim still rides on the plain row, so
        // Home leaves it out and only the directory can open it.
        let botAndAgentRooms = rooms.filter { !privateRoomIDs.contains($0.roomID)
            && !TeamSpaceRoomType.isClaimed($0.roomType) }
        let botAndAgentInvites = invites.filter { !privateRoomIDs.contains($0.roomID)
            && !TeamSpaceRoomType.isClaimed($0.roomType) }
        let catalogApps = input.apps
            .sorted { left, right in
                left.rosterOrder == right.rosterOrder
                    ? left.appID.rawValue < right.appID.rawValue
                    : left.rosterOrder < right.rosterOrder
            }
        // A presentation-only entry never contributes a bot identity, even if
        // a malformed producer supplied one. Only executable entries do.
        let availableApps = catalogApps.filter { $0.effectiveRosterState == .available }
        var agentByMatrixUser = [String: IndexedAgent]()
        for agent in agents {
            if let matrixUser = agent.value.matrixUser?.rawValue {
                agentByMatrixUser[matrixUser] = agent
            }
        }
        var appByMatrixUser = [String: AppDescriptor]()
        for app in availableApps {
            guard let bot = app.bot else { continue }
            appByMatrixUser[bot.userID.rawValue] = app
        }
        let catalogBots = Set(appByMatrixUser.keys)
        let botChoices = botChatChoices(for: availableApps, rooms: botAndAgentRooms, invites: botAndAgentInvites,
                                        pointers: input.pointers, catalogBotUserIDs: catalogBots)

        var consumedAgentIDs = Set<NativeID>()
        var consumedAppIDs = Set<AppCatalogID>()
        var rows = [LiveProductRoom]()

        // Classify each joined room. Only a room with the owner plus one other
        // member (joined or invited) can be an agent's or bot's chat; a group
        // stays its own people row even when an agent is in it or spoke last.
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
            // A Founder race loser that could not be safely left is hidden by
            // the same account-scoped ledger as other phone-hidden rooms. A
            // newer message reveals it again; trust is never inferred from
            // the hidden state.
            if !privateRoomIDs.contains(room.roomID),
               input.hiddenRooms.isHidden(roomID: room.roomID,
                                          latestTimestamp: room.latestTimestamp) {
                continue
            }
            // A conversation-type room stays a plain row (carrying its claim), whoever is in it.
            if privateRoomIDs.contains(room.roomID)
                || TeamSpaceRoomType.isClaimed(room.roomType) {
                classified.append((room, nil))
                continue
            }
            let isBotRoom = botUserID(for: room, catalogBotUserIDs: catalogBots) != nil
            // A hidden bot room gives its app row back, so tapping Moon or
            // Andy reopens this same room.
            if isBotRoom, isHidden(room, by: input.hiddenRooms) {
                continue
            }
            let candidateIDs = MobileAgentRoomPolicy.candidateUserIDs(memberCount: room.memberCount,
                                                                      heroes: room.memberUserIDs,
                                                                      latestSenderID: room.membersConfirmed || room.latestIsOwn
                                                                          ? nil : room.latestSenderID)
            let agent = candidateIDs.lazy.compactMap { agentByMatrixUser[$0] }.first
            let app = agent == nil
                ? candidateIDs.lazy.compactMap { appByMatrixUser[$0] }.first
                : nil
            let groupKey = agent.map { "agent:" + $0.value.id.rawValue }
                ?? app.map { "app:" + $0.appID.rawValue }
            guard let groupKey else {
                classified.append((room, nil))
                continue
            }
            classified.append((room, AgentRoom(room: room, groupKey: groupKey, agent: agent, app: app,
                                               isBotRoom: isBotRoom)))
        }

        // One conversation per agent: the room without encryption is its chat
        // and the only room listed for it. Its other rooms (with encryption,
        // or not known yet) are not listed anywhere; they stay on the server.
        // With no plain room yet, the most recent room is listed. More than
        // one plain room has no choice: every duplicate stays hidden and the
        // active-agent pass below emits its disabled row instead of guessing.
        // A bot's rooms are not in this listing: its chat is `botChoices`
        // (plain rooms only, desktop's order).
        let listing = MobileAgentRoomPolicy.listing(classified.filter { $0.agentRoom?.app == nil }.map { entry in
            MobileRosterRoomEntry(roomID: entry.room.roomID, agentKey: entry.agentRoom?.groupKey,
                                  encrypted: entry.room.isEncrypted,
                                  latestTimestamp: entry.room.latestTimestamp)
        })
        let listedRoomIDs = Set(listing.listedRoomIDs).union(botChoices.values.map(\.roomID))

        var emittedRoomIDs = Set<String>()
        for entry in classified where listedRoomIDs.contains(entry.room.roomID) {
            guard emittedRoomIDs.insert(entry.room.roomID).inserted else { continue }
            guard let agentRoom = entry.agentRoom else {
                let room = entry.room
                let isFounder: Bool = {
                    guard let founderRoomID = input.founderRoomID,
                          founderRoomID == room.roomID,
                          let founderUserID = input.founderUserID else { return false }
                    return room.memberCount <= 2
                        && (room.memberUserIDs.isEmpty || room.memberUserIDs.contains(founderUserID))
                }()
                // HC-7: your own name for the chat comes first (desktop
                // `matrixChatTitle`); the Founder's and your notes' are the app's.
                let title = isFounder
                    ? (input.founderName ?? room.displayName)
                    : input.notesSelfRoomIDs.contains(room.roomID)
                        ? (input.notesSelfTitle ?? room.displayName)
                        : (room.privateTitle ?? room.displayName)
                let previewContent: RowPreview.Content = if isFounder,
                                                           room.latestPreviewContent == .none,
                                                           let subtitle = input.founderSubtitle {
                    .text(subtitle)
                } else {
                    room.latestPreviewContent
                }
                rows.append(LiveProductRoom(
                    id: room.roomID,
                    kind: room.isDirect && room.memberCount <= 2 ? .people : .group,
                    title: title,
                    detail: isFounder && room.latestText == nil ? input.founderSubtitle : room.latestText,
                    previewContent: previewContent,
                    latestEventAt: hasSemanticPreview(room.latestPreviewContent)
                        ? room.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) } : nil,
                    latestSenderName: room.latestSenderName,
                    latestIsOwn: room.latestIsOwn,
                    latestSendState: room.latestSendState,
                    latestWasDeliveryNotice: room.latestWasDeliveryNotice,
                    avatar: .monogram(monogram(for: title)),
                    matrixAvatarURL: MobileFounderPolicy.presentedAvatarURL(
                        roomAvatarURL: room.avatarURL,
                        roomName: room.displayName,
                        founderName: input.founderName,
                        founderAvatarURL: input.founderAvatarURL,
                        isFounder: isFounder
                    ) ?? room.heroAvatarURL,
                    appVerification: isFounder ? .official : nil,
                    unreadCount: Int(min(room.unreadCount, UInt64(Int.max))),
                    notificationCount: Int(min(room.notificationCount, UInt64(Int.max))),
                    highlightCount: Int(min(room.highlightCount, UInt64(Int.max))),
                    isMarkedUnread: room.isMarkedUnread,
                    isPinned: room.isFavourite,
                    isMuted: room.isMuted,
                    isLowPriority: room.isLowPriority,
                    isFounder: isFounder,
                    claimsConversationType: TeamSpaceRoomType.isClaimed(room.roomType),
                    roomAvatarURL: room.avatarURL,
                    previewState: room.previewState, previewIdentity: room.previewIdentity,
                    localPreviewFallbackState: room.localPreviewFallbackState
                ))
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
            rows.append(agentRow(agentRoom.room, title: title, avatar: avatar,
                                 app: agentRoom.app,
                                 assistant: agentRoom.agent?.metadata,
                                 isBotRoom: agentRoom.isBotRoom, locale: input.locale))
        }

        for agent in agents where !consumedAgentIDs.contains(agent.value.id)
            && !input.departedAssistantIDs.contains(agent.value.id.rawValue) {
            let groupKey = "agent:" + agent.value.id.rawValue
            // A duplicate plain room is an invariant failure, not a room still
            // on its way: it keeps the agent's title and gets no spinner.
            let duplicatePlainRoom = listing.duplicatePlainRoomCounts[groupKey] != nil
            let detail = duplicatePlainRoom ? agent.value.title : (input.waitingDetail ?? agent.value.title)
            rows.append(LiveProductRoom(
                id: groupKey,
                kind: .agent,
                title: agent.value.displayName,
                detail: detail,
                previewContent: detail.map(RowPreview.Content.text) ?? .none,
                avatar: productAvatar(for: agent.value),
                assistant: agent.metadata,
                canOpen: false,
                isAwaitingRoom: !duplicatePlainRoom
            ))
        }
        // Human invitations remain actionable Home rows. Agent and catalog
        // bot invitations are handled by the existing automatic acceptance
        // path and never appear as a dead-end person chat. This also covers an
        // `io.atum.agent_task.v1` invite whose stripped create state is
        // unreadable (so `roomType` is nil): its sender still proves it is not
        // a person invitation.
        for invite in invites {
            // An agent's or bot's invitation to a conversation-type room is not theirs to hide:
            // it stays a plain, flagged row that Home leaves out.
            if !privateRoomIDs.contains(invite.roomID),
               let inviter = invite.inviterID,
               !TeamSpaceRoomType.isClaimed(invite.roomType),
               agentSenders.contains(inviter) || catalogBots.contains(inviter) {
                continue
            }
            // Stripped invite state may arrive before profiles. Keep the invite
            // actionable even then, under the unnamed words, never the room ID.
            let title = [invite.displayName, invite.inviterDisplayName]
                .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) ?? PeopleNameWords.room(nil, isDirect: invite.isDirect)
            rows.append(LiveProductRoom(
                id: invite.roomID,
                kind: invite.isDirect ? .people : .group,
                title: title,
                previewContent: .none,
                latestEventAt: invite.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) },
                matrixAvatarURL: invite.avatarURL,
                isInvitation: true,
                claimsConversationType: TeamSpaceRoomType.isClaimed(invite.roomType)
            ))
        }
        // Mirror the desktop roster's default discovery rule. A bot row
        // reopens the bot's chat on this phone when it has one (hidden here,
        // or the bot's invitation). A bot with no chat is listed too when the
        // phone can start it (`AppStartPolicy.canStartChat`), and its row
        // runs that app's own disclosure flow; a bot the phone cannot start
        // has no row.
        // `m.favourite` on the chosen chat is an explicit person choice, so it
        // keeps that app's row across a server default change.
        let pinnedApps = Set(botChoices.compactMap { appID, choice -> AppCatalogID? in
            guard botAndAgentRooms.first(where: { $0.roomID == choice.roomID })?.isFavourite == true else {
                return nil
            }
            return appID
        })
        for entry in MobileAppRosterPolicy.entries(from: catalogApps,
                                                   excluding: consumedAppIDs,
                                                   pinned: pinnedApps,
                                                   shortcuts: input.appShortcuts) {
            let app = entry.app
            // A coming-soon catalog entry never reaches here: the roster
            // policy gives it no row (owner, 30 Nov 2026).
            switch entry {
            case .shortcut:
                // A bot with a chat on this phone reopens it. One without a
                // chat is listed only when the phone can start it (a running,
                // published bot with a disclosure the phone reads): the row
                // opens that app's own flow, whatever the app is.
                guard app.bot != nil else { continue }
                let awaitsStart = botChoices[app.appID] == nil
                if awaitsStart,
                   !AppStartPolicy.canStartChat(app, copyTerms: input.copyTerms[app.app] ?? .absent) {
                    continue
                }
                let backingRoom = botChoices[app.appID].flatMap { choice in
                    botAndAgentRooms.first(where: { $0.roomID == choice.roomID })
                }
                let title = app.name.localized(locale: input.locale, fallback: app.app)
                let roomPreview = backingRoom.map { actualRoomPreview(for: $0, isBotRoom: true) } ?? .none
                let preview = appPreview(roomPreview, app: app, locale: input.locale)
                rows.append(LiveProductRoom(
                    id: "app:" + app.appID.rawValue,
                    kind: .agent,
                    title: title,
                    detail: hasSemanticPreview(roomPreview)
                        ? backingRoom?.latestText
                        : appDescriptionOrSubtitle(app, locale: input.locale),
                    previewContent: preview,
                    latestEventAt: hasSemanticPreview(roomPreview) ? backingRoom?.latestTimestamp.map {
                        Date(timeIntervalSince1970: Double($0) / 1_000)
                    } : nil,
                    latestWasDeliveryNotice: backingRoom?.latestWasDeliveryNotice ?? false,
                    avatar: productAvatar(for: app, locale: input.locale),
                    matrixAvatarURL: memberAvatarFallback(
                        room: backingRoom,
                        avatar: productAvatar(for: app, locale: input.locale)
                    ),
                    avatarSHA256: app.displayAvatarCandidates.first?.sha256,
                    avatarCandidates: remoteArt(for: app),
                    appAccent: app.accent,
                    appVerification: productVerification(for: app),
                    isPinned: backingRoom?.isFavourite ?? false,
                    isMuted: backingRoom?.isMuted ?? false,
                    canOpen: true,
                    awaitsStart: awaitsStart,
                    previewRoomID: backingRoom?.roomID, previewState: backingRoom?.previewState,
                    previewIdentity: backingRoom?.previewIdentity,
                    localPreviewFallbackState: backingRoom?.localPreviewFallbackState
                ))
            }
        }
        return Output(rows: rows, agentChoices: listing.choices,
                      agentDuplicatePlainRoomCounts: listing.duplicatePlainRoomCounts)
    }

    static func catalogBotUserIDs(_ apps: [AppDescriptor]) -> Set<String> {
        Set(apps
            .filter { $0.effectiveRosterState == .available }
            .compactMap { $0.bot?.userID.rawValue })
    }

    static func botUserID(for room: LiveMatrixRoomRow, catalogBotUserIDs: Set<String>) -> String? {
        MobileAppBotRoomPolicy.botUserID(heroes: room.memberUserIDs,
                                         latestSenderID: room.latestSenderID,
                                         isDirect: room.isDirect,
                                         memberCount: room.memberCount,
                                         catalogBotUserIDs: catalogBotUserIDs)
    }

    /// Matrix milliseconds of the room's latest message; 0 when nobody has written.
    static func lastMessageAt(_ room: LiveMatrixRoomRow) -> UInt64 {
        room.latestText == nil ? 0 : room.latestTimestamp ?? 0
    }

    /// A bot chat is out of sight when it was deleted on this phone or on the
    /// desktop (`io.atum.app_bot.hidden`): in both cases only a newer message
    /// brings it back. Its app row stays, and opens the same room.
    static func isHidden(_ room: LiveMatrixRoomRow, by ledger: MobileHiddenRoomLedger) -> Bool {
        ledger.isHidden(roomID: room.roomID, latestTimestamp: room.latestTimestamp)
            || MobileAppBotRoomAccountData.isHidden(hiddenAt: room.appBotHiddenAt,
                                                    lastMessageAt: lastMessageAt(room))
    }

    /// The bot's one chat in desktop's order (`MobileAppBotRoomPolicy.chooseChat`,
    /// §4.2 item 2): the same rule lists the room and reopens it from the app
    /// row, so the phone and the Mac use the same room. Plain rooms only; a
    /// bot with no plain room has no row and nothing opens (§4.2 item 1).
    static func botChatChoice(forBot bot: String, appID: String, rooms: [LiveMatrixRoomRow],
                              invites: [LiveMatrixInvite], pointers: [String: String],
                              catalogBotUserIDs: Set<String>) -> MobileAppBotChatChoice? {
        chooseMatchedChat(forBot: bot, appID: appID,
                          rooms: rooms.lazy.filter { botUserID(for: $0, catalogBotUserIDs: catalogBotUserIDs) == bot },
                          invites: invites.lazy.filter { $0.inviterID == bot }, pointers: pointers)
    }

    /// Classify each room once when an entire catalog needs its chat choices.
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
                                          rooms: some Sequence<LiveMatrixRoomRow>, invites: some Sequence<LiveMatrixInvite>,
                                          pointers: [String: String]) -> MobileAppBotChatChoice? {
        var candidates = [MobileAppBotChatCandidate]()
        // The one place every bot-chat caller goes through: a conversation-type room or invitation is
        // never a bot's chat, whoever invited you to it.
        for room in rooms where !TeamSpaceRoomType.isClaimed(room.roomType) {
            // A chat the desktop retired ("moved") is never the bot's chat.
            if let move = room.legacyAppBotMove, move.botUserID == bot, move.appID == appID { continue }
            candidates.append(MobileAppBotChatCandidate(
                roomID: room.roomID, membership: .joined, isOneToOneWithBot: true, invitedByBot: false,
                encrypted: room.isEncrypted, lastMessageAt: lastMessageAt(room),
                lastActiveAt: room.latestTimestamp ?? 0))
        }
        for invite in invites where !TeamSpaceRoomType.isClaimed(invite.roomType) {
            candidates.append(MobileAppBotChatCandidate(
                roomID: invite.roomID, membership: .invited, isOneToOneWithBot: false, invitedByBot: true,
                encrypted: invite.isEncrypted, lastMessageAt: 0, lastActiveAt: 0))
        }
        return MobileAppBotRoomPolicy.chooseChat(pointerRoomID: pointers[appID], candidates: candidates)
    }

    static func agentRow(_ room: LiveMatrixRoomRow, title: String, avatar: LiveProductAvatar,
                         app: AppDescriptor?,
                         assistant: LiveProductAssistantMetadata? = nil,
                         isBotRoom: Bool,
                         locale: String = Locale.current.identifier) -> LiveProductRoom {
        let roomPreview = actualRoomPreview(for: room, isBotRoom: isBotRoom)
        let preview = app.map { appPreview(roomPreview, app: $0, locale: locale) }
            ?? roomPreview
        let detail = hasSemanticPreview(roomPreview)
            ? room.latestText
            : app.flatMap { appDescriptionOrSubtitle($0, locale: locale) }
                ?? room.latestText
        return LiveProductRoom(
            id: room.roomID,
            kind: .agent,
            title: title,
            detail: detail,
            previewContent: preview,
            latestEventAt: hasSemanticPreview(roomPreview)
                ? room.latestTimestamp.map { Date(timeIntervalSince1970: Double($0) / 1_000) } : nil,
            latestSenderName: room.latestSenderName,
            latestIsOwn: room.latestIsOwn,
            latestSendState: room.latestSendState,
            latestWasDeliveryNotice: room.latestWasDeliveryNotice,
            avatar: avatar,
            matrixAvatarURL: memberAvatarFallback(room: room, avatar: avatar),
            avatarSHA256: app?.displayAvatarCandidates.first?.sha256,
            avatarCandidates: app.map { remoteArt(for: $0) } ?? [],
            appAccent: app?.accent,
            appVerification: app.flatMap { productVerification(for: $0) },
            assistant: assistant,
            unreadCount: Int(min(room.unreadCount, UInt64(Int.max))),
            notificationCount: Int(min(room.notificationCount, UInt64(Int.max))),
            highlightCount: Int(min(room.highlightCount, UInt64(Int.max))),
            isMarkedUnread: room.isMarkedUnread,
            isPinned: room.isFavourite,
            isMuted: room.isMuted,
            isAppBotRoom: isBotRoom,
            appBotUserID: isBotRoom ? app?.bot?.userID.rawValue : nil,
            claimsConversationType: TeamSpaceRoomType.isClaimed(room.roomType),
            previewState: room.previewState, previewIdentity: room.previewIdentity,
            localPreviewFallbackState: room.localPreviewFallbackState
        )
    }

    /// App-authored metadata is a roster fallback only. Event content remains
    /// authoritative whenever it carries a semantic preview.
    static func appPreview(_ roomPreview: RowPreview.Content, app: AppDescriptor,
                           locale: String) -> RowPreview.Content {
        guard !hasSemanticPreview(roomPreview),
              let fallback = appDescriptionOrSubtitle(app, locale: locale) else {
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

    static func actualRoomPreview(for room: LiveMatrixRoomRow,
                                  isBotRoom: Bool) -> RowPreview.Content {
        let preview = productPreview(for: room, isBotRoom: isBotRoom)
        guard !hasSemanticPreview(preview),
              let text = room.latestText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return preview }
        return .text(text)
    }

    static func appDescriptionOrSubtitle(_ app: AppDescriptor, locale: String) -> String? {
        for copy in [app.description, app.subtitle] {
            guard let value = copy?.localized(locale: locale)
                .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { continue }
            return value
        }
        return nil
    }

    static func productPreview(for room: LiveMatrixRoomRow, isBotRoom: Bool) -> RowPreview.Content {
        guard isBotRoom, room.latestIsNotice,
              case let .text(body) = room.latestPreviewContent else {
            return room.latestPreviewContent
        }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count == 2 else { return room.latestPreviewContent }
        return .appNotice([
            .init(localeIdentifier: "vi", text: lines[0]),
            .init(localeIdentifier: "en", text: lines[1]),
        ])
    }

    static func productVerification(for app: AppDescriptor) -> LiveProductAppVerification? {
        switch app.verification {
        case .official: .official
        case .verified: .verified
        case nil: nil
        }
    }

    static func monogram(for value: String) -> String {
        let words = value.split(whereSeparator: { $0.isWhitespace })
        let result = words.prefix(2).compactMap { $0.first }.map(String.init).joined()
        return result.isEmpty ? "?" : result.uppercased()
    }

    /// A Matrix profile photo is the last face to try when the platform and
    /// the catalog expose none. It is never allowed to override a canonical
    /// assistant photo or app icon.
    static func memberAvatarFallback(room: LiveMatrixRoomRow?,
                                     avatar: LiveProductAvatar) -> String? {
        guard let room else { return nil }
        switch avatar {
        case .monogram: return room.avatarURL ?? room.heroAvatarURL
        case .photo, .eclipse, .mark, .symbol: return nil
        }
    }

    static func productAvatar(for agent: AgentsResponse.Agent) -> LiveProductAvatar {
        let fallback = agent.avatar.isEmpty ? monogram(for: agent.displayName) : agent.avatar
        if let rawURL = agent.avatarURL, let url = URL(string: rawURL) {
            return .photo(url: url, fallback: fallback)
        }
        if agent.isDefault { return .eclipse }
        return agent.mark.map(LiveProductAvatar.mark) ?? .monogram(fallback)
    }

    static func productAvatar(for app: AppDescriptor, locale: String) -> LiveProductAvatar {
        let displayName = app.name.localized(locale: locale, fallback: app.app)
        let fallback = monogram(for: displayName)
        guard let icon = app.displayAvatarCandidates.first else { return .monogram(fallback) }
        return .photo(url: icon.url, fallback: fallback)
    }

    static func remoteArt(for app: AppDescriptor) -> [LiveProductRemoteArt] {
        app.displayAvatarCandidates.map {
            LiveProductRemoteArt(url: $0.url, sha256: $0.sha256)
        }
    }
}

extension HomeRow: ChatListPreviewRow {}
