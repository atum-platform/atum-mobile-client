import Foundation
import os
import AtumChat
import AtumNativeAPI
import MatrixRustSDK
import Observation

/// SDK-neutral room data for the live roster.
struct LiveMatrixRoomRow: Equatable, Identifiable, Sendable {
    let roomID: String
    let displayName: String
    let avatarURL: String?
    var heroAvatarURL: String? = nil
    var latestText: String?
    var latestWasDeliveryNotice: Bool = false
    var previewState: RosterPreview.State = .unresolved
    var previewIdentity: RosterPreview.Identity?
    var localPreviewFallbackState: RosterPreview.State?
    var latestPreviewContent: RowPreview.Content
    var latestSenderID: String?
    var latestSenderName: String?
    var latestIsOwn: Bool
    var latestIsNotice: Bool
    var latestSendState: RowPreview.SendState
    var latestTimestamp: UInt64?
    var unreadCount: UInt64
    var notificationCount: UInt64
    var highlightCount: UInt64
    let isMarkedUnread: Bool
    let isFavourite: Bool
    let isMuted: Bool
    let isDirect: Bool
    var memberUserIDs: [String]
    var sampledMemberUserIDs: [String] = []
    let memberCount: UInt64
    var roomType: String?
    var hasCreateState = true
    var isEncrypted: Bool?
    var appBotHiddenAt: UInt64? = nil
    var legacyAppBotMove: MobileLegacyAppBotMove? = nil
    var memberProfiles: [LiveMatrixMemberRow] = []
    var isLowPriority: Bool = false
    var favouriteOrder: Double? = nil
    var topic: String? = nil
    var privateTitle: String? = nil
    var membersConfirmed = false
    var membersCurrent = false
    var isCaptureRoom = false

    var id: String { roomID }

    mutating func applyRosterPreview(_ result: RosterPreview.Resolution) {
        let preview = result.preview
        latestText = preview.text
        latestPreviewContent = preview.content
        latestSenderID = preview.senderID
        latestSenderName = preview.senderName
        latestIsOwn = preview.isOwn
        latestIsNotice = preview.isNotice
        latestSendState = preview.sendState
        latestTimestamp = preview.timestamp
        previewState = result.state
        previewIdentity = result.entry?.identity
        localPreviewFallbackState = result.entry?.isLocalEcho == true ? result.stateWithoutLocalEcho : nil
        latestWasDeliveryNotice = result.latestWasDeliveryNotice
        if result.suppressedUnread > 0 {
            unreadCount -= min(unreadCount, result.suppressedUnread)
            notificationCount = min(notificationCount, unreadCount)
            highlightCount = min(highlightCount, unreadCount)
        }
    }

    func conversationCandidates(ownUserID: String) -> [String] {
        MobileAgentRoomPolicy.candidateUserIDs(
            memberCount: memberCount, heroes: memberUserIDs, latestSenderID: provisionalPeer(ownUserID: ownUserID))
    }

    func provisionalPeer(ownUserID: String) -> String? {
        membersConfirmed || latestIsOwn || latestSenderID == ownUserID ? nil : latestSenderID
    }

    static func sampledMembers(read: [LiveMatrixMemberRow]?, heroes: [String], ownUserID: String) -> [String] {
        Set((read ?? []).map(\.userID) + heroes).subtracting([ownUserID]).sorted()
    }

    static func completeMembers(_ read: [LiveMatrixMemberRow]?, ownUserID: String,
                                memberCount: UInt64) -> [LiveMatrixMemberRow]? {
        guard let read, UInt64(read.count) == memberCount, read.contains(where: { $0.userID == ownUserID }) else {
            return nil
        }
        return read.sorted { $0.userID < $1.userID }
    }

    mutating func retainConfirmedMembers(from previous: Self?) {
        guard !membersConfirmed, let previous, previous.membersConfirmed,
              previous.roomID == roomID, previous.memberCount == memberCount else { return }
        memberUserIDs = previous.memberUserIDs
        memberProfiles = previous.memberProfiles
        heroAvatarURL = previous.heroAvatarURL
        membersConfirmed = true
    }

    /// Retains immutable create state and ratchets confirmed `isEncrypted == true`
    /// and `isCaptureRoom == true`. Never caches `isEncrypted == false` over a
    /// live `true` transition.
    mutating func retainRoomMetadata(from previous: Self?) {
        retainConfirmedMembers(from: previous)
        if !hasCreateState, let previous, previous.hasCreateState {
            roomType = previous.roomType
            hasCreateState = true
        }
        if previous?.isEncrypted == true { isEncrypted = true }
        if previous?.isCaptureRoom == true { isCaptureRoom = true }
    }
}

struct LiveMatrixPanelDetails: Equatable, Sendable {
    struct Member: Equatable, Sendable {
        let userID: String
        let displayName: String
        let avatarURL: String?
        let power: Int64
        let membership: ChatMemberModeration.Membership
    }

    let createdAt: UInt64?
    let ownPower: Int64?
    let kickLevel: Int64?
    let banLevel: Int64?
    let members: [Member]
    let ignoredUserIDs: Set<String>
}

struct LiveMatrixInvite: Equatable, Sendable {
    let roomID: String
    let inviterID: String?
    let displayName: String?
    let inviterDisplayName: String?
    let latestTimestamp: UInt64?
    var isEncrypted: Bool? = nil
    var roomType: String? = nil
    var avatarURL: String? = nil
    var isDirect: Bool = false
    var inviterAvatarURL: String? = nil

    init(roomID: String, inviterID: String?, displayName: String? = nil,
         inviterDisplayName: String? = nil, latestTimestamp: UInt64? = nil,
         isEncrypted: Bool? = nil, roomType: String? = nil,
         avatarURL: String? = nil, isDirect: Bool = false, inviterAvatarURL: String? = nil) {
        self.roomID = roomID
        self.inviterID = inviterID
        self.displayName = displayName
        self.inviterDisplayName = inviterDisplayName
        self.latestTimestamp = latestTimestamp
        self.isEncrypted = isEncrypted
        self.roomType = roomType
        self.avatarURL = avatarURL
        self.isDirect = isDirect
        self.inviterAvatarURL = inviterAvatarURL
    }
}

struct LiveMatrixMemberRow: Equatable, Identifiable, Sendable {
    let userID: String
    let displayName: String
    let avatarURL: String?
    var id: String { userID }
}

enum RoomCreationOutcome: Equatable, Sendable {
    case created(String)
    case definiteFailure
    case ambiguousFailure

    var roomID: String? {
        if case let .created(roomID) = self { return roomID }
        return nil
    }
}

enum RoomCreationFailureClassifier {
    static func isDefinite(_ error: Error, dispatchedCreateRoom: Bool) -> Bool {
        if !dispatchedCreateRoom { return true }
        if case .MatrixApi = error as? ClientError { return true }
        return error is MatrixSecurityFailure || error is LiveMatrixAdapterFailure
    }

    static func outcome(for error: Error, dispatchedCreateRoom: Bool) -> RoomCreationOutcome {
        isDefinite(error, dispatchedCreateRoom: dispatchedCreateRoom) ? .definiteFailure : .ambiguousFailure
    }
}

enum RoomCreationFlightResolution: Equatable, Sendable {
    case settled(RoomCreationOutcome)
    case stoppedBeforeDispatch
}

@MainActor
final class RoomCreationSingleFlight<Key: Hashable & Sendable> {
    @MainActor
    private final class Attempt {
        var waiters: [CheckedContinuation<RoomCreationFlightResolution, Never>] = []
    }

    private var inFlight: [Key: Attempt] = [:]
    private let onWaiterEnqueued: (@MainActor (Key) -> Void)?

    init(onWaiterEnqueued: (@MainActor (Key) -> Void)? = nil) {
        self.onWaiterEnqueued = onWaiterEnqueued
    }

    var activeCount: Int { inFlight.count }

    func run(key: Key, operation: @MainActor () async -> RoomCreationOutcome) async -> RoomCreationOutcome {
        await run(key: key, isCurrent: { true }) { .settled(await operation()) }
    }

    func run(key: Key, isCurrent: @MainActor () -> Bool,
             resolving operation: @MainActor () async -> RoomCreationFlightResolution) async -> RoomCreationOutcome {
        while true {
            guard !Task.isCancelled, isCurrent() else { return .definiteFailure }
            if let pending = inFlight[key] {
                let resolution = await withCheckedContinuation { continuation in
                    pending.waiters.append(continuation)
                    onWaiterEnqueued?(key)
                }
                if case let .settled(outcome) = resolution { return outcome }
                continue
            }
            let attempt = Attempt()
            inFlight[key] = attempt
            let resolution = await operation()
            if inFlight[key] === attempt { inFlight[key] = nil }
            let waiters = attempt.waiters
            attempt.waiters = []
            for waiter in waiters { waiter.resume(returning: resolution) }
            switch resolution {
            case let .settled(outcome): return outcome
            case .stoppedBeforeDispatch: return .definiteFailure
            }
        }
    }

    func reset() { inFlight.removeAll() }
}

enum RoomCreationCancellation {
    static func value<Value: Sendable>(of task: Task<Value, Error>, cancelsWithCaller: Bool) async throws -> Value {
        guard cancelsWithCaller else { return try await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

enum LiveMatrixSessionError: Equatable, Sendable {
    case currentSessionInvalid, startupFailed, offline, roomUnavailable
    case timelineUnavailable, sendUnavailable, callbackFailed
}

struct LiveMatrixSessionDisplaySnapshot: Equatable, Sendable {
    let accountID: String
    let rooms: [LiveMatrixRoomRow]
    let previews: RosterPreview
}

enum LiveMatrixRosterProvenance {
    case awaitingCache, sdkCache, synced
}

/// Main-actor bridge between the custody-checked Matrix client and SwiftUI,
/// backed directly by `RoomListService` and `SessionLifecycle`.
@MainActor
@Observable
final class LiveMatrixSession {
    private(set) var rooms = [LiveMatrixRoomRow]()
    private(set) var invites = [LiveMatrixInvite]()
    var onInvitesChanged: (([LiveMatrixInvite]) -> Void)?
    var onRoomsChanged: (([LiveMatrixRoomRow]) -> Void)?
    var onRoomMutationAcknowledged: ((String) -> Void)?
    var onSessionInvalid: (() -> Void)?
    var onRosterAuthorizationWithdrawn: (() -> Void)?
    private(set) var rosterAuthorizationWithdrawn = false
    var onSessionReady: (() -> Void)?
    var onSyncRecovered: (() -> Void)?
    var onSyncHealthChanged: ((Bool) -> Void)?
    var onForegroundReturn: (() -> Void)?
    var sendQueueWakeScope: (@MainActor (_ readsServer: Bool) async -> SendQueueWakeScope)?
    var onInitialSyncCompleted: (() -> Void)?
    private(set) var hasCompletedInitialSync = false
    var hasPublishedRooms: Bool { roomRosterProvenance != .awaitingCache }
    private(set) var roomPublication: UInt64 = 0
    @ObservationIgnored private var roomUpdateWaiters = [UUID: AsyncStream<Void>.Continuation]()
    private(set) var roomRosterProvenance = LiveMatrixRosterProvenance.awaitingCache
    private(set) var lifecycle: SessionLifecycle?
    private(set) var isLoadingRooms = false
    private(set) var error: LiveMatrixSessionError?

    let sharedCollectionsRegistry = SharedCollectionsRegistry()
    var cachedMSC4133ProfilePrefix: String?
    var cachedMaxMediaUploadSize: UInt64?
    let runtime: MatrixLiveRuntime
    let avatarThumbnailScope: MatrixAvatarThumbnailCache.Scope
    private var syncService: SyncService?
    private var roomList: RoomList?
    @ObservationIgnored private let roomLookObservation = RoomLookObservation()
    private var roomEntries: RoomListEntriesWithDynamicAdaptersResult?
    private var roomEntriesController: RoomListDynamicEntriesController?
    private var roomEntriesStream: TaskHandle?
    @ObservationIgnored var appleSources: AppleSourcesEngine? {
        didSet {
            guard appleSources !== oldValue else { return }
            _ = appleBridge?.beginGracefulStop()
            appleBridge = nil
        }
    }
    @ObservationIgnored private var appleBridge: AppleDeviceBridge?
    @ObservationIgnored private var appleBridgeEpoch: UInt64?
    var hasAppleBridge: Bool { appleBridge != nil }
    var hasPendingAppleRequests: Bool { (appleBridge?.pendingRequestCount ?? 0) > 0 }
    private var roomListener: LiveMatrixRoomListListener?
    @ObservationIgnored private var rosterPhaseToken: LiveScenePhaseRelay.Token?
    @ObservationIgnored private var rosterIgnoredUsers: TypingIgnoredUsers?
    @ObservationIgnored private var rosterPreviews = RosterPreview()
    @ObservationIgnored private var cachedRosterRoomIDs = Set<String>()
    @ObservationIgnored private var cachedRosterOrder: [String] = []
    @ObservationIgnored private var pendingOpenRosterTimeline: (roomID: String, timeline: Timeline)?
    @ObservationIgnored private var topRosterRoomIDs: [String] = []
    @ObservationIgnored private var openRosterRoomID: String?
    @ObservationIgnored private var lookRoomID: String?
    @ObservationIgnored private var appliedRoomSubscriptions: Set<String> = []
    @ObservationIgnored private var rosterSubscriptionTask: Task<Void, Never>?
    @ObservationIgnored private var pushRemoteEchoTask: Task<Void, Never>?
    private var roomLoadingListener: LiveMatrixRoomLoadingListener?
    private var roomLoadingStream: TaskHandle?
    private var roomListStateObserver: LiveRoomListStateObserver?
    private var roomListStateStream: TaskHandle?
    private(set) var sessionEpoch: UInt64 = 0
    private var latestRoomPublication: UInt64 = 0
    private var roomListMaximum: UInt32?
    private var roomListIsSyncing = false
    private var lastReportedSyncHealthy = false
    private var publishedRoomIDs: Set<String>?
    private var confirmedRosterExits = Set<String>()
    private var rosterDisplaySuspended = false
    private var requestedRoomPages = 1
    private let directCreations = RoomCreationSingleFlight<String>()
    private let groupCreations = RoomCreationSingleFlight<String>()
    private var privateDirectCreations: [NativeMatrixUser: PrivateDirectCreation] = [:]
    private var privateGroupCreations: [UUID: PrivateGroupCreation] = [:]
    private var maximumMediaUploadSizeTask: Task<UInt64?, Never>?
    @ObservationIgnored private var personalChatClaimChecks = PersonalChatClaimChecks()
    private(set) var personalChatClaimRevision: UInt64 = 0
    @ObservationIgnored private var presentationBotDMClaims = [String: PersonalChatCompanyClaim]()
    @ObservationIgnored private var presentationBotDMClaimEpoch: UInt64 = 0
    private(set) var presentationBotDMClaimRevision: UInt64 = 0

    init(runtime: MatrixLiveRuntime,
         avatarThumbnailScope: MatrixAvatarThumbnailCache.Scope,
         displaySnapshot: LiveMatrixSessionDisplaySnapshot? = nil,
         cachedRoster: [ChatListSnapshot.Room] = []) {
        self.runtime = runtime
        self.avatarThumbnailScope = avatarThumbnailScope
        if let displaySnapshot, displaySnapshot.accountID == runtime.ticket.session.userID {
            rooms = displaySnapshot.rooms
            rosterPreviews = displaySnapshot.previews
        }
        for row in cachedRoster {
            guard row.kind != .invitation, let roomID = row.previewRoomKey, roomID.hasPrefix("!") else { continue }
            if cachedRosterRoomIDs.insert(roomID).inserted { cachedRosterOrder.append(roomID) }
            guard !row.hasOwnFirstRunGreetingSeedPreview(accountID: runtime.ticket.session.userID) else { continue }
            if let identity = row.previewIdentity {
                rosterPreviews.restoreCachedIdentity(identity, for: roomID)
            } else if row.hasSemanticPreview, row.latestEventAt != nil {
                rosterPreviews.restoreCachedIdentity(.init(senderID: nil, backingEventIDs: []), for: roomID)
            }
        }
    }

    var displaySnapshot: LiveMatrixSessionDisplaySnapshot {
        LiveMatrixSessionDisplaySnapshot(accountID: runtime.ticket.session.userID,
                                         rooms: rooms, previews: rosterPreviewEvidence)
    }

    var rosterPreviewEvidence: RosterPreview { roomListener?.previewSnapshot() ?? rosterPreviews }
    var isReady: Bool { syncService != nil && roomList != nil }
    var isSyncHealthy: Bool { isReady && error == nil && lifecycle?.syncState == .running && roomListIsSyncing }

    func cancelPushRoomObservation() {
        pushRemoteEchoTask?.cancel()
        pushRemoteEchoTask = nil
    }

    /// Push-tap fast path: wakes sync and observes `subscribeToRoomInfo` until joined.
    func wakeSyncForPushTap(roomID: String) {
        lifecycle?.wakeSyncNow()
        cancelPushRoomObservation()
        guard !rosterAuthorizationWithdrawn, !rosterDisplaySuspended, isReady,
              !runtime.isPaused, (try? runtime.requireCurrent()) != nil else { return }
        if let existing = try? runtime.client.getRoom(roomId: roomID) {
            roomListener?.observePushedRoom(existing)
            if existing.membership() == .joined { return }
        }
        let client = runtime.client
        let epoch = sessionEpoch
        pushRemoteEchoTask = Task { @MainActor [weak self] in
            let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            guard !Task.isCancelled,
                  let handle = try? await client.subscribeToRoomInfo(
                    roomId: roomID, listener: PushRoomInfoListener(signal)) else { return }
            let timeout = Task { try? await Task.sleep(for: .seconds(10)); signal.finish() }
            defer { timeout.cancel(); handle.cancel() }
            signal.yield()
            for await _ in events {
                guard let self, !Task.isCancelled, self.sessionEpoch == epoch,
                      !self.rosterAuthorizationWithdrawn, !self.rosterDisplaySuspended,
                      !self.runtime.isPaused, (try? self.runtime.requireCurrent()) != nil else { return }
                guard let room = try? client.getRoom(roomId: roomID) else { continue }
                self.roomListener?.observePushedRoom(room)
                if room.membership() == .joined { break }
            }
        }
    }

    func room(id roomID: String) throws -> Room {
        try runtime.requireCurrent()
        if let roomList, let room = try? roomList.room(roomId: roomID) { return room }
        guard let room = try runtime.client.getRoom(roomId: roomID) else { throw LiveMatrixAdapterFailure.unavailable }
        return room
    }

    func cachedJoinedRoomRow(_ roomID: String) -> LiveMatrixRoomRow? {
        guard roomMembership(roomID) == .joined else { return nil }
        return rooms.first { $0.roomID == roomID }
    }

    func attachJoinedConversation(_ conversation: LiveConversationStore,
                                  isCurrent: @escaping @MainActor () -> Bool = { true }) async {
        guard let room = try? room(id: conversation.roomID), room.membership() == .joined else {
            conversation.attachFailed()
            return
        }
        let epoch = sessionEpoch
        let roomID = conversation.roomID
        openRosterRoomID = roomID
        pendingOpenRosterTimeline = nil
        roomListener?.observeOpenTimeline(roomID: roomID, timeline: nil)
        scheduleRosterSubscriptions()
        conversation.onRosterTimeline = { [weak self] timeline in
            guard let self, self.sessionEpoch == epoch, self.openRosterRoomID == roomID, isCurrent() else { return }
            if let listener = self.roomListener {
                listener.observeOpenTimeline(roomID: roomID, timeline: timeline)
            } else {
                self.pendingOpenRosterTimeline = (roomID, timeline)
            }
        }
        conversation.parkedTokenRecovered = { [weak self] in
            guard let self, let authority = self.runtime.refreshAuthority else { return false }
            let observed = Date()
            // A second 401 can park the item *after* the adoption event.
            // Wait for a later verified recovery, bounded to one retry.
            for _ in 0..<45 {
                guard self.sessionEpoch == epoch, !Task.isCancelled, !self.runtime.isPaused,
                      isCurrent(), room.membership() == .joined else { return false }
                if let recovery = authority.lastRecovery, recovery > observed,
                   LiveScenePhaseRelay.shared.phase == .active, (try? authority.stored()) != nil { return true }
                try? await Task.sleep(for: .seconds(1))
            }
            return false
        }
        await conversation.attach(room: room) { [weak self] in
            guard let self, self.sessionEpoch == epoch, self.error != .currentSessionInvalid, isCurrent() else {
                return false
            }
            return room.membership() == .joined
        }
    }

    func clearOpenRosterTimeline() {
        openRosterRoomID = nil
        scheduleRosterSubscriptions()
        pendingOpenRosterTimeline = nil
        roomListener?.observeOpenTimeline(roomID: nil, timeline: nil)
    }

    func personProfile(userID: String) async -> HomeGroupCandidate? {
        do {
            try runtime.requireCurrent()
            let profile = try await runtime.client.getProfile(userId: userID)
            try runtime.requireCurrent()
            return HomeGroupCandidate(id: userID, name: PeopleNameWords.person(profile.displayName, userID: userID),
                                      kind: .person, avatarURL: profile.avatarUrl)
        } catch { return nil }
    }

    func searchPeople(_ query: String) async -> [HomeGroupCandidate]? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else { return [] }
        do {
            try runtime.requireCurrent()
            let result = try await runtime.client.searchUsers(searchTerm: term, limit: 30)
            try runtime.requireCurrent()
            return result.results.filter { $0.userId != runtime.ticket.session.userID }.map {
                HomeGroupCandidate(id: $0.userId, name: PeopleNameWords.person($0.displayName, userID: $0.userId),
                                   kind: .person, avatarURL: $0.avatarUrl)
            }
        } catch { return nil }
    }

    func createDirectRoom(inviting target: NativeMatrixUser,
                          reuseExisting: Bool = true,
                          isCurrent: @escaping @MainActor () -> Bool = { true },
                          onDispatchCreateRoom: (@MainActor () -> Void)? = nil,
                          onRoomCreated: (@MainActor (String) -> Void)? = nil) async -> RoomCreationOutcome {
        let key = reuseExisting ? target.rawValue : target.rawValue + "\nfresh"
        return await directCreations.run(key: key, isCurrent: isCurrent) {
            await self.runDirectRoomCreation(inviting: target, reuseExisting: reuseExisting, isCurrent: isCurrent,
                                             onDispatchCreateRoom: onDispatchCreateRoom, onRoomCreated: onRoomCreated)
        }
    }

    func knownRoomIDs() -> Set<String> {
        let listed = Set(rooms.map(\.roomID))
        guard (try? runtime.requireCurrent()) != nil else { return listed }
        return listed.union(runtime.client.rooms().map { $0.id() })
    }

    private func runDirectRoomCreation(inviting target: NativeMatrixUser, reuseExisting: Bool,
                                       isCurrent: @escaping @MainActor () -> Bool = { true },
                                       onDispatchCreateRoom: (@MainActor () -> Void)? = nil,
                                       onRoomCreated: (@MainActor (String) -> Void)? = nil)
        async -> RoomCreationFlightResolution {
        var dispatchedCreateRoom = false
        do {
            let roomID = try await reuseOrCreateDirectRoom(
                inviting: target, reuseExisting: reuseExisting, isCurrent: isCurrent,
                onDispatchCreateRoom: { dispatchedCreateRoom = true; onDispatchCreateRoom?() },
                onRoomCreated: onRoomCreated
            )
            return .settled(.created(roomID))
        } catch {
            if error is CancellationError && !dispatchedCreateRoom { return .stoppedBeforeDispatch }
            return .settled(RoomCreationFailureClassifier.outcome(for: error, dispatchedCreateRoom: dispatchedCreateRoom))
        }
    }

    private struct PrivateDirectCreation {
        let id: UUID
        let task: Task<String, Error>
    }

    func createPrivateDirectRoom(inviting lookup: AliasLookupResponse) async throws -> String {
        let targets = try PrivatePeopleChat.people([lookup], ownUserID: runtime.ticket.session.userID)
        guard let target = targets.first else { throw MatrixSecurityFailure.notHuman }
        try await requirePrivateCreation()
        try Task.checkCancellation()
        let task: Task<String, Error>
        let ownsAttempt = privateDirectCreations[target] == nil
        if let existing = privateDirectCreations[target] {
            task = existing.task
        } else {
            let attemptID = UUID()
            task = Task { @MainActor [weak self] in
                guard let self else { throw MatrixSecurityFailure.sessionUnavailable }
                var dispatched = false
                do {
                    return try await self.reuseOrCreateDirectRoom(inviting: target, encrypted: true,
                                                                  onDispatchCreateRoom: { dispatched = true })
                } catch {
                    if RoomCreationFailureClassifier.isDefinite(error, dispatchedCreateRoom: dispatched),
                       self.privateDirectCreations[target]?.id == attemptID {
                        self.privateDirectCreations[target] = nil
                    }
                    throw error
                }
            }
            privateDirectCreations[target] = PrivateDirectCreation(id: attemptID, task: task)
        }
        let roomID: String
        do { roomID = try await RoomCreationCancellation.value(of: task, cancelsWithCaller: ownsAttempt) }
        catch let error as MatrixSecurityFailure { throw error }
        catch { throw MatrixSecurityFailure.roomUnavailable }
        try await requirePrivateCreation()
        return roomID
    }

    private func reuseOrCreateDirectRoom(inviting target: NativeMatrixUser,
                                         encrypted: Bool = false, reuseExisting: Bool = true,
                                         isCurrent: @escaping @MainActor () -> Bool = { true },
                                         onDispatchCreateRoom: (() -> Void)? = nil,
                                         onRoomCreated: (@MainActor (String) -> Void)? = nil) async throws -> String {
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        try runtime.requireCurrent()
        if reuseExisting {
            let reused = try await reusableDirectRoom(with: target, encrypted: encrypted)
            guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
            if let reused { return reused }
        }
        if encrypted { try await requirePrivateCreation() }
        let request = PrivatePeopleChat.parameters(name: nil, isDirect: true, targets: [target], encrypted: encrypted)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        onDispatchCreateRoom?()
        let roomID = try await runtime.client.createRoom(request: request)
        try runtime.requireCurrent()
        onRoomCreated?(roomID)
        if !Task.isCancelled && isCurrent() {
            try? await rememberDirectRoom(roomID, for: target.rawValue, isCurrent: isCurrent)
        }
        try runtime.requireCurrent()
        return roomID
    }

    func fetchFreshGlobalAccountData(eventType: String, preferredRoomID: String? = nil) async throws -> String? {
        try runtime.requireCurrent()
        if let preferredRoomID, let targetRoom = try runtime.client.getRoom(roomId: preferredRoomID) {
            let raw = try await targetRoom.fetchGlobalAccountDataRaw(eventType: eventType)
            try runtime.requireCurrent()
            return raw
        }
        if let anchor = rooms.first {
            let raw = try await room(id: anchor.roomID).fetchGlobalAccountDataRaw(eventType: eventType)
            try runtime.requireCurrent()
            return raw
        }
        return try await serverGlobalAccountData(eventType: eventType)
    }

    private func reusableDirectRoom(with target: NativeMatrixUser, encrypted: Bool) async throws -> String? {
        let raw: String?
        if let anchor = rooms.first {
            raw = try await room(id: anchor.roomID).fetchGlobalAccountDataRaw(eventType: "m.direct")
        } else {
            guard hasCompletedInitialSync else { throw LiveMatrixAdapterFailure.unavailable }
            raw = try await runtime.client.accountData(eventType: "m.direct")
        }
        try runtime.requireCurrent()
        for roomID in try MobileDirectRoomPolicy.roomIDs(accountData: raw, userID: target.rawValue) {
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            let info = try await room.roomInfo()
            guard info.membership == .joined, !info.isSpace, info.activeMembersCount <= 2 else { continue }
            if encrypted {
                switch info.encryptionState {
                case .encrypted: break
                case .notEncrypted: continue
                case .unknown: throw LiveMatrixAdapterFailure.unavailable
                }
            }
            let members = try await Self.cachedMembers(from: room, synchronize: true, includeInvited: true)
            let create = try await room.stateEvents(eventType: .roomCreate)
            guard MobileDirectRoomPolicy.canReuse(
                isJoined: info.membership == .joined, isSpace: info.isSpace,
                activeMemberCount: info.activeMembersCount, activeMemberIDs: members.map(\.userID),
                target: target.rawValue,
                hasCustomRoomType: create.contains { MobileRoomTypePolicy.roomType(createContentJSON: $0.contentJson) != nil }
            ) else { continue }
            try runtime.requireCurrent()
            if encrypted { try await requirePrivateCreation() }
            return roomID
        }
        if !encrypted, let existing = HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: target.rawValue) {
            return existing
        }
        return nil
    }

    func createAppBotChat(appID: String, bot: NativeMatrixUser,
                          isCurrent: @escaping @MainActor () -> Bool = { true },
                          onCreated: (@MainActor (String) -> Void)? = nil,
                          onRecordsWritten: (@MainActor (String) -> Void)? = nil,
                          onDispatchCreateRoom: (@MainActor () -> Void)? = nil) async -> RoomCreationOutcome {
        guard !Task.isCancelled, isCurrent() else { return .definiteFailure }
        let outcome = await createDirectRoom(inviting: bot, reuseExisting: false, isCurrent: isCurrent,
                                             onDispatchCreateRoom: onDispatchCreateRoom, onRoomCreated: onCreated)
        guard case let .created(roomID) = outcome else { return outcome }
        guard (try? runtime.requireCurrent()) != nil else { return outcome }
        onCreated?(roomID)
        guard !Task.isCancelled, isCurrent() else { return .created(roomID) }
        if await writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot, isCurrent: isCurrent) {
            onRecordsWritten?(roomID)
        }
        return .created(roomID)
    }

    @discardableResult
    func writeAppBotChatRecords(roomID: String, appID: String, bot: NativeMatrixUser,
                                isCurrent: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        let outcome = await AppBotChatRecipe.finalize(
            roomID: roomID, appID: appID, botUserID: bot.rawValue,
            writer: AppBotChatRecords(session: self, appID: appID, isCurrent: isCurrent),
            log: { LiveFlowLog.botRoom(.pointer, outcome: $0, roomID: roomID) }
        )
        return !Task.isCancelled && isCurrent() && (try? runtime.requireCurrent()) != nil
            && outcome.markerWritten && outcome.pointerWritten
    }

    func leave(roomID: String) async -> Bool {
        await exit(roomID: roomID, forget: false)
    }

    func exit(roomID: String, forget: Bool) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else { throw LiveMatrixAdapterFailure.unavailable }
            try await room.leave()
            try runtime.requireCurrent()
            rosterLeaveConfirmed(roomID)
            if forget {
                try await room.forget()
                try runtime.requireCurrent()
            }
            return true
        } catch { return false }
    }

    func reportRoom(roomID: String, reason: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID), room.membership() == .joined else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            try await room.reportRoom(reason: reason)
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    func setIgnored(userID: String, ignored: Bool) async -> Bool {
        do {
            try runtime.requireCurrent()
            if ignored { try await runtime.client.ignoreUser(userId: userID) }
            else { try await runtime.client.unignoreUser(userId: userID) }
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    func ignoredPeople() async -> [IgnoredPerson]? {
        do {
            try runtime.requireCurrent()
            let users = try await runtime.client.ignoredUsers()
            try runtime.requireCurrent()
            roomListener?.updateIgnored(Set(users))
            var people: [IgnoredPerson] = []
            for userID in users {
                let name = try? await runtime.client.getProfile(userId: userID).displayName
                people.append(IgnoredPerson(userID: userID, name: name))
            }
            try runtime.requireCurrent()
            return people
        } catch { return nil }
    }

    func leaveAndForgetFounderRoom(roomID: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else { throw LiveMatrixAdapterFailure.unavailable }
            try await room.leave()
            try runtime.requireCurrent()
            try await room.forget()
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    @MainActor private struct AppBotChatRecords: AppBotChatWriter {
        let session: LiveMatrixSession
        let appID: String
        let isCurrent: @MainActor () -> Bool

        private func requireCaller() throws {
            guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        }

        func writeMarker(roomID: String, content: String) async throws {
            try requireCaller()
            try session.runtime.requireCurrent()
            guard let room = try session.runtime.client.getRoom(roomId: roomID) else {
                try requireCaller()
                throw LiveMatrixAdapterFailure.unavailable
            }
            try requireCaller()
            do {
                _ = try await room.sendStateEventRaw(eventType: MobileAppBotRoomPolicy.markerEventType,
                                                     stateKey: "", content: content)
            } catch { try requireCaller(); throw error }
            try requireCaller()
            try session.runtime.requireCurrent()
        }

        func writePointer(content: String) async throws {
            try requireCaller()
            try session.runtime.requireCurrent()
            do {
                try await session.runtime.client.setAccountData(
                    eventType: MobileAppBotRoomPolicy.pointerEventType(appID: appID), content: content)
            } catch { try requireCaller(); throw error }
            try requireCaller()
            try session.runtime.requireCurrent()
        }
    }

    func join(roomID: String, isCurrent: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        if rooms.contains(where: { $0.roomID == roomID }) { return true }
        if await acceptInvite(roomID: roomID) { return !Task.isCancelled && isCurrent() }
        do {
            try runtime.requireCurrent()
            guard !Task.isCancelled, isCurrent() else { return false }
            _ = try await runtime.client.joinRoomById(roomId: roomID)
            try runtime.requireCurrent()
            return !Task.isCancelled && isCurrent()
        } catch { return false }
    }

    func createGroup(name: String, inviting targets: [NativeMatrixUser]) async -> RoomCreationOutcome {
        guard !name.isEmpty, name.unicodeScalars.count <= 200,
              targets.count <= HomeGroupPolicy.maximumInvites,
              Set(targets.map(\.rawValue)).count == targets.count else { return .definiteFailure }
        let key = name + "\n" + targets.map(\.rawValue).sorted().joined(separator: "\n")
        return await groupCreations.run(key: key) { await self.runGroupCreation(name: name, inviting: targets) }
    }

    private func runGroupCreation(name: String, inviting targets: [NativeMatrixUser]) async -> RoomCreationOutcome {
        var dispatched = false
        do {
            try runtime.requireCurrent()
            let request = PrivatePeopleChat.parameters(name: name, isDirect: false, targets: targets)
            try Task.checkCancellation()
            dispatched = true
            let roomID = try await runtime.client.createRoom(request: request)
            try runtime.requireCurrent()
            return .created(roomID)
        } catch {
            return RoomCreationFailureClassifier.outcome(for: error, dispatchedCreateRoom: dispatched)
        }
    }

    private struct PrivateGroupCreation {
        let id: UUID
        let name: String
        let targets: Set<NativeMatrixUser>
        let task: Task<String, Error>
    }

    func createPrivateGroup(name: String, inviting lookups: [AliasLookupResponse],
                            requestID: UUID) async throws -> String {
        guard !name.isEmpty, name.unicodeScalars.count <= 200,
              lookups.count <= HomeGroupPolicy.maximumInvites else {
            throw MatrixSecurityFailure.invalidParticipants
        }
        let targets = try PrivatePeopleChat.people(lookups, ownUserID: runtime.ticket.session.userID)
        try await requirePrivateCreation()
        try Task.checkCancellation()
        let task: Task<String, Error>
        let ownsAttempt = privateGroupCreations[requestID] == nil
        if let existing = privateGroupCreations[requestID] {
            guard existing.name == name, existing.targets == Set(targets) else {
                throw MatrixSecurityFailure.invalidParticipants
            }
            task = existing.task
        } else {
            let attemptID = UUID()
            task = Task { @MainActor [weak self, runtime] in
                guard let self else { throw MatrixSecurityFailure.sessionUnavailable }
                var dispatched = false
                do {
                    try await self.requirePrivateCreation()
                    let request = PrivatePeopleChat.parameters(name: name, isDirect: false, targets: targets, encrypted: true)
                    try Task.checkCancellation()
                    dispatched = true
                    return try await runtime.client.createRoom(request: request)
                } catch {
                    if RoomCreationFailureClassifier.isDefinite(error, dispatchedCreateRoom: dispatched),
                       self.privateGroupCreations[requestID]?.id == attemptID {
                        self.privateGroupCreations[requestID] = nil
                    }
                    throw error
                }
            }
            privateGroupCreations[requestID] = PrivateGroupCreation(
                id: attemptID, name: name, targets: Set(targets), task: task)
        }
        let roomID: String
        do { roomID = try await RoomCreationCancellation.value(of: task, cancelsWithCaller: ownsAttempt) }
        catch let error as MatrixSecurityFailure { throw error }
        catch { throw MatrixSecurityFailure.roomUnavailable }
        try await requirePrivateCreation()
        return roomID
    }

    private func requirePrivateCreation() async throws {
        let epoch = sessionEpoch
        guard isReady, hasCompletedInitialSync else { throw MatrixSecurityFailure.sessionUnavailable }
        try await runtime.requirePrivateChatReadiness()
        guard sessionEpoch == epoch, isReady, hasCompletedInitialSync, !Task.isCancelled else {
            throw MatrixSecurityFailure.sessionUnavailable
        }
    }

    private func rememberDirectRoom(_ roomID: String, for userID: String,
                                    isCurrent: @escaping @MainActor () -> Bool = { true }) async throws {
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        let raw = try await runtime.client.accountData(eventType: "m.direct") ?? "{}"
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        guard raw.utf8.count <= 262_144, let data = raw.data(using: .utf8),
              var direct = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            throw LiveMatrixAdapterFailure.unavailable
        }
        direct[userID] = Array(Set((direct[userID] ?? []) + [roomID])).sorted()
        let encoded = try JSONEncoder().encode(direct)
        guard encoded.count <= 262_144, let content = String(data: encoded, encoding: .utf8) else {
            throw LiveMatrixAdapterFailure.unavailable
        }
        try runtime.requireCurrent()
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        try await runtime.client.setAccountData(eventType: "m.direct", content: content)
        try runtime.requireCurrent()
    }

    func rememberFounderDirect(roomID: String, founderUserID: String) async {
        try? await rememberDirectRoom(roomID, for: founderUserID)
    }

    func start() async {
        do {
            try runtime.requireCurrent()
            guard syncService == nil, !rosterAuthorizationWithdrawn else { return }
            let epoch = beginSessionEpoch()
            async let restored: Void = publishRestoredRooms(sessionEpoch: epoch)
            await establishSession(sessionEpoch: epoch)
            await restored
        } catch {
            await failSessionStart(after: error)
        }
    }

    func restartAfterFailedSync() async {
        guard !rosterAuthorizationWithdrawn else { return }
        guard error == .offline || error == .startupFailed || error == .callbackFailed
                || error == .roomUnavailable || error == .timelineUnavailable
                || error == .sendUnavailable else { return }
        let epoch = fenceCallbacksForTeardown()
        isLoadingRooms = true
        error = nil
        await discardLiveResources()
        guard sessionEpoch == epoch, !rosterAuthorizationWithdrawn else { return }
        await establishSession(sessionEpoch: epoch)
    }

    func suspendForRuntimeReplacement(
        retaining forcedError: LiveMatrixSessionError? = nil
    ) async -> LiveMatrixSessionDisplaySnapshot {
        let snapshot = displaySnapshot
        let retainedError = forcedError ?? error ?? .startupFailed
        let replies = appleBridge?.beginGracefulStop()
        let epoch = fenceCallbacksForTeardown()
        await replies?.value
        guard sessionEpoch == epoch else { return snapshot }
        runtime.stopObservingRosterAuthentication(for: self)
        await discardLiveResources()
        guard sessionEpoch == epoch else { return snapshot }
        isLoadingRooms = false
        error = retainedError
        return snapshot
    }

    private var custodyRetry: Task<Void, Never>?

    private func custodyUnavailable() {
        guard !runtime.isPaused, !rosterAuthorizationWithdrawn, custodyRetry == nil else { return }
        let epoch = sessionEpoch
        custodyRetry = Task { @MainActor [weak self] in
            defer { self?.custodyRetry = nil }
            for delay in [1, 3, 10, 30] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.sessionEpoch == epoch, !self.runtime.isPaused,
                      !self.rosterAuthorizationWithdrawn, LiveScenePhaseRelay.shared.phase == .active else { return }
                if (try? self.runtime.requireCurrent()) != nil {
                    if let lifecycle = self.lifecycle { lifecycle.wakeSyncNow() }
                    else { await self.start() }
                    return
                }
            }
        }
    }

    private func markSessionInvalid() {
        roomListener?.setSyncRunning(false)
        error = .currentSessionInvalid
        onSessionInvalid?()
    }

    func rosterAuthenticationWasWithdrawn() {
        guard !rosterAuthorizationWithdrawn else { return }
        rosterAuthorizationWithdrawn = true
        appleSources = nil
        cancelPushRoomObservation()
        isLoadingRooms = false
        onRosterAuthorizationWithdrawn?()
        _ = roomListener?.deactivate()
        markSessionInvalid()
    }

    func acceptInvite(roomID: String, directoryConfirmedConversation: Bool = false) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else { throw LiveMatrixAdapterFailure.unavailable }
            let listed: String?? = invites.first(where: { $0.roomID == roomID }).map(\.roomType)
                ?? rooms.first(where: { $0.roomID == roomID }).map(\.roomType)
            if let listed {
                guard ConversationTypeGuard.mayJoin(roomType: listed,
                                                    directoryConfirmed: directoryConfirmedConversation) else { return false }
            } else if !directoryConfirmedConversation {
                return false
            }
            try await room.join()
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    func declineInvite(roomID: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else { return true }
            let info = try await room.roomInfo()
            try runtime.requireCurrent()
            switch info.membership {
            case .invited:
                try await room.leave()
                try runtime.requireCurrent()
                return true
            case .left: return true
            default: return false
            }
        } catch { return false }
    }

    enum InviteDeclineState: Equatable, Sendable {
        case invited(inviterID: String?), leftOrAbsent, joined, unavailable
    }

    nonisolated static func inviteDeclineState(membership: Membership, sdkInviterID: String?) -> InviteDeclineState {
        switch membership {
        case .invited: .invited(inviterID: sdkInviterID)
        case .left: .leftOrAbsent
        case .joined: .joined
        default: .unavailable
        }
    }

    func inviteDeclineState(roomID: String) async -> InviteDeclineState {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else { return .leftOrAbsent }
            let info = try await room.roomInfo()
            try runtime.requireCurrent()
            return Self.inviteDeclineState(membership: info.membership, sdkInviterID: info.inviter?.userId)
        } catch { return .unavailable }
    }

    func invitePreview(roomID: String) async -> InvitePreview.LoadResult {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else { return .failure(.unavailable) }
            let info = try await room.roomInfo()
            try runtime.requireCurrent()
            guard info.membership == .invited else { return .failure(.noLongerInvited) }
            let listed = invites.first { $0.roomID == roomID }
            let inviterID = info.inviter?.userId ?? listed?.inviterID
            return .success(InvitePreview.Details(
                roomID: roomID,
                roomName: [info.displayName, info.rawName, listed?.displayName]
                    .lazy.compactMap(MatrixPersonName.readableRoomName).first,
                isDirect: info.isDirect,
                inviterID: inviterID,
                inviterName: info.inviter.flatMap { MatrixPersonName.name($0.displayName, userID: $0.userId) }
                    ?? listed?.inviterDisplayName,
                inviterAvatarURL: info.inviter?.avatarUrl ?? listed?.inviterAvatarURL,
                roomAvatarURL: info.avatarUrl ?? listed?.avatarURL
            ))
        } catch { return .failure(.unavailable) }
    }

    func setUnread(roomID: String, isUnread: Bool, shareActivity: Bool = true) async -> Bool {
        do {
            let room = try room(id: roomID)
            if isUnread {
                try await room.setUnreadFlag(newValue: true)
            } else {
                try await room.markAsRead(receiptType: shareActivity ? .read : .readPrivate)
                try await room.setUnreadFlag(newValue: false)
            }
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    func readShareActivity() async -> Bool {
        do {
            try runtime.requireCurrent()
            let content = try await runtime.client.accountData(eventType: ShareActivityPreference.eventType)
            try runtime.requireCurrent()
            return ShareActivityPreference.value(fromAccountData: content)
        } catch { return true }
    }

    func setShareActivity(_ sharing: Bool) async -> Bool {
        do {
            try runtime.requireCurrent()
            try await runtime.client.setAccountData(
                eventType: ShareActivityPreference.eventType,
                content: ShareActivityPreference.accountDataJSON(sharing: sharing)
            )
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    func setPinned(roomID: String, isPinned: Bool) async -> Bool {
        do {
            let room = try room(id: roomID)
            try await room.setIsFavourite(isFavourite: isPinned, tagOrder: nil)
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    @ObservationIgnored var changingRoomNotificationModes = Set<String>()

    func setMuted(roomID: String, isMuted: Bool) async -> Bool {
        do {
            try await setRoomNotificationChoice(roomID: roomID, choice: isMuted ? .set(.off) : .restoreDefault)
            return true
        } catch { return false }
    }

    func setLowPriority(roomID: String, isLowPriority: Bool) async -> Bool {
        do {
            let room = try room(id: roomID)
            try await room.setIsLowPriority(isLowPriority: isLowPriority, tagOrder: nil)
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    // MARK: Names, Topics & Room Looks

    func setPrivateTitle(roomID: String, title: String) async -> Bool {
        let content = ChatPrivateTitle.content(title)
        do {
            let body = try JSONSerialization.data(withJSONObject: content)
            try await putRoomAccountData(roomID: roomID, eventType: ChatPrivateTitle.eventType, body: body)
            if let index = rooms.firstIndex(where: { $0.roomID == roomID }) {
                rooms[index].privateTitle = content["title"]
            }
            return true
        } catch { return false }
    }

    func observeRoomLook(roomID: String, onChange: @escaping @MainActor (RoomLookSelection) -> Void) {
        guard isReady else { return }
        let epoch = sessionEpoch
        roomLookObservation.start(roomID: roomID) { [weak self] in
            guard let self, self.sessionEpoch == epoch else { throw CancellationError() }
            self.lookRoomID = roomID
            self.scheduleRosterSubscriptions()
            await self.rosterSubscriptionTask?.value
            guard self.sessionEpoch == epoch, self.appliedRoomSubscriptions.contains(roomID) else {
                throw LiveMatrixAdapterFailure.unavailable
            }
        } release: { [weak self] in
            guard let self, self.sessionEpoch == epoch, self.lookRoomID == roomID else { return }
            self.lookRoomID = nil
            self.scheduleRosterSubscriptions()
        } read: { [weak self] in
            guard let self, self.sessionEpoch == epoch else { throw CancellationError() }
            let room = try self.room(id: roomID)
            guard room.membership() == .joined else { return nil }
            let data = try await room.accountDataRaw(eventType: RoomLookSelection.eventType)
            try self.runtime.requireCurrent()
            guard self.sessionEpoch == epoch else { throw CancellationError() }
            return data
        } onChange: { onChange($0) }
    }

    func stopObservingRoomLook() {
        roomLookObservation.stop()
        lookRoomID = nil
        scheduleRosterSubscriptions()
    }

    func updateRosterSubscriptions(top: [String]) {
        topRosterRoomIDs = top
        roomListener?.updatePreferredWatchRooms(top)
        scheduleRosterSubscriptions()
    }

    private func scheduleRosterSubscriptions() {
        guard rosterSubscriptionTask == nil, isReady, let service = syncService?.roomListService(),
              desiredRoomSubscriptions != appliedRoomSubscriptions else { return }
        let epoch = sessionEpoch
        rosterSubscriptionTask = Task { @MainActor [weak self] in
            guard let self, self.sessionEpoch == epoch, !Task.isCancelled else { return }
            defer { if self.sessionEpoch == epoch { self.rosterSubscriptionTask = nil } }
            while self.desiredRoomSubscriptions != self.appliedRoomSubscriptions {
                let desired = self.desiredRoomSubscriptions
                do {
                    try self.runtime.requireCurrent()
                    if desired.isEmpty {
                        try service.removeRoomSubscriptions(roomIds: self.appliedRoomSubscriptions.sorted())
                    } else {
                        try await service.setRoomSubscriptions(roomIds: desired.sorted())
                    }
                    guard self.sessionEpoch == epoch, !Task.isCancelled else { return }
                    self.appliedRoomSubscriptions = desired
                } catch { return }
            }
        }
    }

    private var desiredRoomSubscriptions: Set<String> {
        let look = lookRoomID.map { [$0] } ?? []
        let top = topRosterRoomIDs.filter { roomMembership($0) == .joined }
        let open = openRosterRoomID.flatMap { roomMembership($0) == .joined ? $0 : nil }
        return Set(RosterPreview.subscriptionRoomIDs(top: look + top, openRoomID: open))
    }

    func setRoomLook(roomID: String, selection: RoomLookSelection) async throws {
        guard isReady, try room(id: roomID).membership() == .joined else {
            throw LiveMatrixAdapterFailure.unavailable
        }
        try await putRoomAccountData(roomID: roomID, eventType: RoomLookSelection.eventType,
                                     body: JSONEncoder().encode(selection))
    }

    func readRoomLookFromServer(roomID: String, timeout: TimeInterval = 5) async throws -> RoomLookSelection {
        guard isReady, try room(id: roomID).membership() == .joined else {
            throw LiveMatrixAdapterFailure.unavailable
        }
        let response = try await roomAccountData(roomID: roomID, eventType: RoomLookSelection.eventType,
                                                 method: "GET", body: nil, timeout: timeout)
        switch response.status {
        case 200: return RoomLookSelection.read(eventJSON: String(data: response.body, encoding: .utf8))
        case 404: return .default
        default: throw LiveMatrixAdapterFailure.unavailable
        }
    }

    private func putRoomAccountData(roomID: String, eventType: String, body: Data) async throws {
        let response = try await roomAccountData(roomID: roomID, eventType: eventType, method: "PUT",
                                                 body: body, timeout: 30)
        guard response.status == 200 else { throw LiveMatrixAdapterFailure.unavailable }
    }

    private func roomAccountData(roomID: String, eventType: String, method: String, body: Data?,
                                 timeout: TimeInterval) async throws -> MatrixHomeserverHTTP.Response {
        try runtime.requireCurrent()
        let userID = try runtime.client.userId()
        guard let user = Self.pathSegment(userID), let room = Self.pathSegment(roomID),
              let type = Self.pathSegment(eventType) else { throw LiveMatrixAdapterFailure.unavailable }
        return try await homeserverRequest(
            path: "/_matrix/client/v3/user/\(user)/rooms/\(room)/account_data/\(type)",
            method: method, body: body, timeout: timeout
        )
    }

    /// Authenticated HTTPS homeserver call backed directly by `MatrixHomeserverHTTP.send`
    /// (pooled ephemeral `AtumHTTPTransport`, no cookies, strict redirect refusal,
    /// session-currency dispatch gate).
    func homeserverRequest(
        path: String, method: String = "GET", queryItems: [URLQueryItem] = [],
        body: Data? = nil, timeout: TimeInterval = MatrixHomeserverHTTP.defaultTimeout,
        acceptedStatuses: Set<Int>? = nil
    ) async throws -> MatrixHomeserverHTTP.Response {
        try Task.checkCancellation()
        try runtime.requireCurrent()
        let response = try await MatrixHomeserverHTTP.sendAuthorized(
            timeout: timeout, acceptedStatuses: acceptedStatuses,
            replaySafe: ["GET", "HEAD", "PUT", "DELETE"].contains(method),
            dispatchGate: { (try? self.runtime.requireCurrent()) != nil },
            authorize: { [runtime] in try await runtime.accessToken(rejecting: $0) }
        ) { token in
            try MatrixHomeserverHTTP.makeRequest(
                homeserver: runtime.ticket.session.homeserver, percentEncodedPath: path, method: method,
                accessToken: token, queryItems: queryItems, body: body,
                contentType: body == nil ? nil : "application/json", timeout: timeout)
        }
        try Task.checkCancellation()
        try runtime.requireCurrent()
        return response
    }

    /// Convenience wrapper mapping `MatrixHomeserverHTTP` validation and refusal
    /// errors onto a caller-specific `(invalid, refused)` failure pair.
    func homeserverRequest<Failure: Error>(
        path: String, method: String = "GET", queryItems: [URLQueryItem] = [],
        body: Data? = nil, timeout: TimeInterval = MatrixHomeserverHTTP.defaultTimeout,
        acceptedStatuses: Set<Int>? = nil,
        invalid: Failure, refused: Failure
    ) async throws -> MatrixHomeserverHTTP.Response {
        do {
            return try await homeserverRequest(
                path: path, method: method, queryItems: queryItems,
                body: body, timeout: timeout, acceptedStatuses: acceptedStatuses
            )
        } catch MatrixHomeserverHTTP.Error.invalidEndpoint,
                MatrixHomeserverHTTP.Error.invalidPath,
                MatrixHomeserverHTTP.Error.invalidToken {
            throw invalid
        } catch MatrixHomeserverHTTP.Error.unexpectedStatus,
                MatrixHomeserverHTTP.Error.redirectRefused,
                MatrixHomeserverHTTP.Error.responseTooLarge {
            throw refused
        }
    }

    // MARK: Private assistant screen

    func requireAgentScreenRoom(_ scope: AgentScreenScope, agentUserID: String,
                                requireJoinedAgent: Bool = false) async throws -> Room {
        let room = try room(id: scope.roomID)
        guard room.ownUserId() == scope.ownerUserID,
              try runtime.client.deviceId() == scope.deviceID,
              scope.ownerUserID != agentUserID, room.membership() == .joined,
              room.activeMembersCount() == 2,
              try await room.roomInfo().joinRule == .invite else { throw AgentScreenFailure.forbidden }
        let members = try await Self.cachedMembers(from: room, synchronize: true, includeInvited: !requireJoinedAgent)
        guard members.count == 2, Set(members.map(\.userID)) == [scope.ownerUserID, agentUserID],
              room.activeMembersCount() == 2 else { throw AgentScreenFailure.forbidden }
        switch await readPersonalChatCompanyClaim(scope.roomID) {
        case .absent: break
        case .claimed: throw AgentScreenFailure.forbidden
        default: throw AgentScreenFailure.unavailable
        }
        try Task.checkCancellation()
        try runtime.requireCurrent()
        return room
    }

    func sendAgentScreenContinuation(scope: AgentScreenScope, agentUserID: String, body: String,
                                     transactionID: String, canSend: @MainActor () -> Bool) async throws {
        guard canSend() else { throw AgentScreenFailure.forbidden }
        let room = try await requireAgentScreenRoom(scope, agentUserID: agentUserID, requireJoinedAgent: true)
        guard try await room.latestEncryptionState() == .notEncrypted,
              room.membership() == .joined, room.activeMembersCount() == 2, canSend()
        else { throw AgentScreenFailure.forbidden }
        try Task.checkCancellation()
        try runtime.requireCurrent()
        let session = runtime.ticket.session
        guard session.userID == scope.ownerUserID, session.deviceID == scope.deviceID else {
            throw AgentScreenFailure.forbidden
        }
        let response = try await MatrixHomeserverHTTP.sendAuthorized(
            timeout: 27, resourceTimeout: 27, replaySafe: true,
            dispatchGate: {
                canSend() && (try? self.runtime.requireCurrent()) != nil
                    && room.membership() == .joined && room.activeMembersCount() == 2
                    && room.encryptionState() == .notEncrypted
            }, authorize: { [runtime] in try await runtime.accessToken(rejecting: $0) }
        ) { token in
            try AgentScreenMatrixContinuation.request(
                homeserver: session.homeserver, accessToken: token, roomID: scope.roomID,
                body: body, transactionID: transactionID)
        }
        try AgentScreenMatrixContinuation.confirm(status: response.status, body: response.body)
    }

    // MARK: Personal chat restore

    func roomMembership(_ roomID: String) -> Membership? {
        guard (try? runtime.requireCurrent()) != nil else { return nil }
        return (try? runtime.client.getRoom(roomId: roomID))?.membership()
    }

    /// Event-driven waiter woken immediately whenever `rooms` or `invites`
    /// publishes a new snapshot, replacing fixed-interval polling loops.
    func waitForRoomUpdate<T>(
        timeout: Duration = .seconds(10),
        stillCurrent: @escaping @MainActor () -> Bool = { true },
        match: @escaping @MainActor () async -> T?
    ) async -> T? {
        guard stillCurrent(), !Task.isCancelled else { return nil }
        // Subscribe before matching. A match can suspend during roster enrichment.
        let token = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        roomUpdateWaiters[token] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in self?.roomUpdateWaiters.removeValue(forKey: token) }
        }
        let timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.roomUpdateWaiters.removeValue(forKey: token)?.finish()
        }
        defer {
            timer.cancel()
            roomUpdateWaiters.removeValue(forKey: token)?.finish()
        }
        continuation.yield(())
        for await _ in stream {
            guard stillCurrent(), !Task.isCancelled else { return nil }
            let value = await match()
            guard stillCurrent(), !Task.isCancelled else { return nil }
            if let value { return value }
        }
        guard stillCurrent(), !Task.isCancelled else { return nil }
        let value = await match()
        return stillCurrent() && !Task.isCancelled ? value : nil
    }

    private func notifyRoomUpdateWaiters() {
        for continuation in roomUpdateWaiters.values { continuation.yield(()) }
    }

    private func finishRoomUpdateWaiters() {
        let waiters = roomUpdateWaiters.values
        roomUpdateWaiters.removeAll()
        for continuation in waiters { continuation.finish() }
    }

    func isRoomAuthoritativelyUnavailable(_ roomID: String) -> Bool {
        rosterMembershipWasLost(roomID)
    }

    func rosterMembershipWasLost(_ roomID: String) -> Bool {
        if confirmedRosterExits.contains(roomID) { return true }
        guard let membership = roomMembership(roomID) else { return false }
        return membership != .joined
    }

    private func rosterLeaveConfirmed(_ roomID: String) {
        confirmedRosterExits.insert(roomID)
        rosterPreviews.removeRoom(roomID)
        roomListener?.refreshRoom(roomID)
        rooms.removeAll { $0.roomID == roomID }
        roomPublication &+= 1
        notifyRoomUpdateWaiters()
        onRoomsChanged?(rooms)
    }

    static func companySearchEligibility(targets: [String: [CompanySearchTarget]],
                                         membership: (String) -> Membership?,
                                         encryption: (String) -> EncryptionState?) -> CompanySearchEligibility {
        CompanySearchEligibility(targets: targets, isJoined: { membership($0) == .joined }, encryption: { id in
            switch encryption(id) {
            case .notEncrypted: false
            case .encrypted: true
            default: nil
            }
        })
    }

    func companySearchEligibility(targets: [String: [CompanySearchTarget]]) -> CompanySearchEligibility {
        guard (try? runtime.requireCurrent()) != nil else { return CompanySearchEligibility() }
        let ids = Set(targets.values.joined().map(\.roomID))
        var byID = [String: Room]()
        for id in ids { byID[id] = try? runtime.client.getRoom(roomId: id) }
        return Self.companySearchEligibility(targets: targets, membership: { byID[$0]?.membership() },
                                             encryption: { byID[$0]?.encryptionState() })
    }

    func observeCompanySearchMembership(_ roomIDs: Set<String>,
                                        onChange: @escaping @MainActor @Sendable () -> Void)
        -> CompanySearchMembershipObservation? {
        guard !roomIDs.isEmpty else { return nil }
        var lostMembership = false
        let handles = roomIDs.compactMap { roomID -> TaskHandle? in
            guard let room = try? room(id: roomID) else { lostMembership = true; return nil }
            let handle = room.subscribeToRoomInfoUpdates(listener: RoomMembershipLossListener(onChange: onChange))
            if room.membership() != .joined { lostMembership = true }
            return handle
        }
        if lostMembership { Task { @MainActor in onChange() } }
        return CompanySearchMembershipObservation { handles.forEach { $0.cancel() } }
    }

    func beginPersonalChatClaimChecks(intentID: UUID) { personalChatClaimChecks.begin(intentID: intentID) }
    func personalChatCompanyClaim(_ roomID: String) -> PersonalChatCompanyClaim? { personalChatClaimChecks.claim(roomID) }
    var isCheckingPersonalChatCompanyClaim: Bool { personalChatClaimChecks.isChecking }

    func checkPersonalChatCompanyClaim(_ roomID: String, stillCurrent: @escaping @MainActor () -> Bool) {
        let scopeID = personalChatClaimChecks.start(roomID)
        let epoch = sessionEpoch
        Task { @MainActor [weak self] in
            guard let self, self.sessionEpoch == epoch else { return }
            let claim = await self.readPersonalChatCompanyClaim(roomID)
            guard self.sessionEpoch == epoch,
                  self.personalChatClaimChecks.finish(roomID, claim: claim, scopeID: scopeID,
                                                      stillCurrent: stillCurrent()) else { return }
            self.personalChatClaimRevision &+= 1
        }
    }

    func clearPersonalChatClaimChecks() { personalChatClaimChecks = PersonalChatClaimChecks() }
    var presentationBotDMClaimScopeKey: String { "\(ObjectIdentifier(self))|\(sessionEpoch)" }

    func cachedPresentationBotDMClaim(_ roomID: String) -> PersonalChatCompanyClaim? {
        if presentationBotDMClaimEpoch == sessionEpoch, let cached = presentationBotDMClaims[roomID] { return cached }
        let restore = personalChatClaimChecks.claim(roomID)
        return restore == .claimed || restore == .absent ? restore : nil
    }

    func checkPresentationBotDMClaim(_ roomID: String) async {
        if presentationBotDMClaimEpoch != sessionEpoch {
            presentationBotDMClaims.removeAll()
            presentationBotDMClaimEpoch = sessionEpoch
        }
        if let cached = cachedPresentationBotDMClaim(roomID), cached == .claimed || cached == .absent {
            if presentationBotDMClaims[roomID] != cached {
                presentationBotDMClaims[roomID] = cached
                presentationBotDMClaimRevision &+= 1
            }
            return
        }
        let epoch = sessionEpoch
        let claim = await readPersonalChatCompanyClaim(roomID)
        guard sessionEpoch == epoch, claim == .claimed || claim == .absent else { return }
        if presentationBotDMClaimEpoch != epoch {
            presentationBotDMClaims.removeAll()
            presentationBotDMClaimEpoch = epoch
        }
        presentationBotDMClaims[roomID] = claim
        presentationBotDMClaimRevision &+= 1
    }

    private func readPersonalChatCompanyClaim(_ roomID: String) async -> PersonalChatCompanyClaim {
        guard let room = Self.pathSegment(roomID) else { return .unavailable }
        do {
            let response = try await homeserverRequest(
                path: "/_matrix/client/v3/rooms/\(room)/state/" + PersonalChatCompanyClaim.eventType,
                timeout: 5
            )
            return PersonalChatCompanyClaim.read(status: response.status, body: response.body)
        } catch { return .unavailable }
    }

    // MARK: Group names, topics & panel details

    func setGroupName(roomID: String, name: String) async -> Bool {
        let name = ChatPrivateTitle.normalized(name)
        guard !name.isEmpty, name.count <= ChatPrivateTitle.maximumLength else { return false }
        do {
            try await room(id: roomID).setName(name: name)
            try runtime.requireCurrent()
        } catch { return false }
        if rooms.first(where: { $0.roomID == roomID })?.privateTitle != nil {
            _ = await setPrivateTitle(roomID: roomID, title: "")
        }
        return true
    }

    func groupDetailsPowers(roomID: String) async -> (name: Bool, topic: Bool) {
        guard let room = try? room(id: roomID), let levels = try? await room.getPowerLevels() else {
            return (false, false)
        }
        let own = room.ownUserId()
        return ((try? levels.canUserSendState(userId: own, stateEvent: .roomName)) ?? false,
                (try? levels.canUserSendState(userId: own, stateEvent: .roomTopic)) ?? false)
    }

    nonisolated static func pathSegment(_ value: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    func panelDetails(roomID: String) async -> LiveMatrixPanelDetails? {
        do {
            let room = try room(id: roomID)
            let client = runtime.client
            let details = await Task.detached(priority: .userInitiated) {
                await Self.panelDetails(room: room, client: client)
            }.value
            try runtime.requireCurrent()
            return details
        } catch { return nil }
    }

    nonisolated private static func panelDetails(room: Room, client: Client) async -> LiveMatrixPanelDetails {
        async let create = try? await room.stateEvents(eventType: .roomCreate)
        async let levels = try? await room.getPowerLevels()
        async let ignored = try? await client.ignoredUsers()
        var members = [LiveMatrixPanelDetails.Member]()
        if let iterator = try? await room.membersNoSync() {
            let maximum = min(Int(iterator.len()), 2_000)
            while members.count < maximum,
                  let chunk = iterator.nextChunk(chunkSize: UInt32(min(100, maximum - members.count))),
                  !chunk.isEmpty {
                for member in chunk {
                    let membership: ChatMemberModeration.Membership
                    switch member.membership {
                    case .join: membership = .joined
                    case .invite: membership = .invited
                    case .ban: membership = .banned
                    default: continue
                    }
                    let power: Int64 = switch member.powerLevel {
                    case .infinite: .max
                    case let .value(value): value
                    }
                    members.append(.init(
                        userID: member.userId,
                        displayName: PeopleNameWords.person(member.displayName, userID: member.userId),
                        avatarURL: member.avatarUrl, power: power, membership: membership))
                }
            }
        }
        let ownUserID = room.ownUserId()
        let values = await levels?.values()
        return LiveMatrixPanelDetails(
            createdAt: await create?.first(where: { $0.stateKey.isEmpty })?.timestamp,
            ownPower: members.first(where: { $0.userID == ownUserID })?.power,
            kickLevel: values?.kick, banLevel: values?.ban,
            members: members, ignoredUserIDs: Set(await ignored ?? [])
        )
    }

    func moderate(roomID: String, userID: String, action: ChatMemberAction) async -> Bool {
        do {
            let room = try room(id: roomID)
            switch action {
            case .remove: try await room.kickUser(userId: userID, reason: nil)
            case .ban: try await room.banUser(userId: userID, reason: nil)
            case .unban: try await room.unbanUser(userId: userID, reason: nil)
            case .block, .unblock, .report: return false
            }
            try runtime.requireCurrent()
            return true
        } catch { return false }
    }

    func isJoined(userID: String, inAnyOf roomIDs: [String]) async -> Bool {
        for roomID in roomIDs {
            guard rooms.contains(where: { $0.roomID == roomID }),
                  let room = try? room(id: roomID),
                  let member = try? await room.member(userId: userID) else { continue }
            if member.membership == .join { return true }
        }
        return false
    }

    func members(roomID: String, enrichRoster: Bool = false) async -> [LiveMatrixMemberRow]? {
        do {
            let epoch = sessionEpoch
            let room = try room(id: roomID)
            let previous = rooms.first { $0.roomID == roomID }
            guard !Task.isCancelled, room.membership() == .joined else { return nil }
            let members = try await Self.cachedMembers(from: room, synchronize: true)
            try runtime.requireCurrent()
            guard !Task.isCancelled, sessionEpoch == epoch, room.membership() == .joined else { return nil }
            if let previous, let current = rooms.first(where: { $0.roomID == roomID }) {
                guard current.memberCount == previous.memberCount,
                      !current.membersConfirmed || !previous.membersConfirmed
                        || current.memberUserIDs == previous.memberUserIDs else { return nil }
            }
            if enrichRoster { roomListener?.refreshRoom(roomID) }
            return members
        } catch { return nil }
    }

    nonisolated static func cachedMembers(from room: Room, synchronize: Bool = false,
                                          includeInvited: Bool = false) async throws -> [LiveMatrixMemberRow] {
        let iterator = try await (synchronize ? room.members() : room.membersNoSync())
        var members = [LiveMatrixMemberRow]()
        let maximum = min(Int(iterator.len()), 10_000)
        members.reserveCapacity(maximum)
        while members.count < maximum,
              let chunk = iterator.nextChunk(chunkSize: UInt32(min(100, maximum - members.count))),
              !chunk.isEmpty {
            try Task.checkCancellation()
            for member in chunk where member.membership == .join || (includeInvited && member.membership == .invite) {
                members.append(.init(
                    userID: member.userId,
                    displayName: PeopleNameWords.person(member.displayName, userID: member.userId),
                    avatarURL: member.avatarUrl))
                if members.count == maximum { break }
            }
        }
        return members
    }

    // MARK: Media

    func avatarThumbnail(uri: String, pixelSide: Int) async -> Data? {
        guard (try? runtime.requireCurrent()) != nil else { return nil }
        return await MatrixAvatarThumbnailCache.shared.thumbnail(
            uri: uri, pixelSide: pixelSide, scope: avatarThumbnailScope
        ) {
            do {
                let source = try MediaSource.fromUrl(url: uri)
                let data = try await runtime.client.getMediaThumbnail(
                    mediaSource: source, width: UInt64(pixelSide), height: UInt64(pixelSide))
                try runtime.requireCurrent()
                return data
            } catch { return nil }
        }
    }

    func mediaThumbnail(sourceHandle: String, pixelWidth: Int, pixelHeight: Int) async -> Data? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        do {
            try runtime.requireCurrent()
            let data = try await runtime.client.getMediaThumbnail(
                mediaSource: try MediaSource.fromJson(json: sourceHandle),
                width: UInt64(pixelWidth), height: UInt64(pixelHeight))
            try runtime.requireCurrent()
            return data
        } catch { return nil }
    }

    func mediaContent(sourceHandle: String) async -> Data? {
        do {
            try runtime.requireCurrent()
            let data = try await runtime.client.getMediaContent(
                mediaSource: try MediaSource.fromJson(json: sourceHandle), progressWatcher: nil)
            try runtime.requireCurrent()
            return data
        } catch { return nil }
    }

    func mediaFile(sourceHandle: String, filename: String?, mimetype: String) async -> LiveMediaFile? {
        do {
            try runtime.requireCurrent()
            let handle = try await runtime.client.getMediaFile(
                mediaSource: try MediaSource.fromJson(json: sourceHandle),
                filename: filename, mimeType: mimetype, useCache: true, tempDir: nil, progressWatcher: nil)
            try runtime.requireCurrent()
            return try LiveMediaFile(handle: handle)
        } catch { return nil }
    }

    func maximumMediaUploadSize() async -> UInt64? {
        if let maximumMediaUploadSizeTask { return await maximumMediaUploadSizeTask.value }
        let task = Task { @MainActor [weak self] () -> UInt64? in
            guard let self else { return nil }
            do {
                try Task.checkCancellation()
                try self.runtime.requireCurrent()
                let value = try await self.runtime.client.getMaxMediaUploadSize()
                try Task.checkCancellation()
                try self.runtime.requireCurrent()
                return value
            } catch { return nil }
        }
        maximumMediaUploadSizeTask = task
        return await task.value
    }

    // MARK: Session lifecycle

    func stop() async {
        let replies = appleBridge?.beginGracefulStop()
        let epoch = fenceCallbacksForTeardown()
        await replies?.value
        guard sessionEpoch == epoch else { return }
        runtime.stopObservingRosterAuthentication(for: self)
        clearRosterDisplay()
        await discardLiveResources()
        guard sessionEpoch == epoch else { return }
        maximumMediaUploadSizeTask?.cancel()
        maximumMediaUploadSizeTask = nil
        error = nil
        isLoadingRooms = false
    }

    func clearRosterDisplay() {
        cancelPushRoomObservation()
        finishRoomUpdateWaiters()
        rosterDisplaySuspended = true
        rooms = []
        invites = []
        rosterPreviews.deactivate()
        cachedRosterRoomIDs.removeAll()
        cachedRosterOrder.removeAll()
        confirmedRosterExits.removeAll()
        roomListener?.clearPreviewEvidence()
        pendingOpenRosterTimeline = nil
        topRosterRoomIDs = []
        openRosterRoomID = nil
        latestRoomPublication = 0
    }

    func resumeRosterDisplay() {
        guard !rosterAuthorizationWithdrawn else { return }
        rosterDisplaySuspended = false
        roomListener?.resumeDisplay()
    }

    private func beginSessionEpoch() -> UInt64 {
        sessionEpoch &+= 1
        latestRoomPublication = 0
        publishedRoomIDs = nil
        roomListMaximum = nil
        roomListIsSyncing = false
        lastReportedSyncHealthy = false
        roomRosterProvenance = .awaitingCache
        isLoadingRooms = true
        hasCompletedInitialSync = false
        error = nil
        return sessionEpoch
    }

    @discardableResult
    private func fenceCallbacksForTeardown() -> UInt64 {
        sessionEpoch &+= 1
        latestRoomPublication = 0
        publishedRoomIDs = nil
        roomListMaximum = nil
        roomListIsSyncing = false
        lastReportedSyncHealthy = false
        roomRosterProvenance = .awaitingCache
        hasCompletedInitialSync = false
        rosterIgnoredUsers = nil
        if let rosterPhaseToken { LiveScenePhaseRelay.shared.remove(rosterPhaseToken) }
        rosterPhaseToken = nil
        pendingOpenRosterTimeline = nil
        if let retained = roomListener?.deactivate() { rosterPreviews = retained }
        rosterSubscriptionTask?.cancel()
        cancelPushRoomObservation()
        appliedRoomSubscriptions.removeAll()
        appleBridgeEpoch = nil
        appleBridge?.stop()
        appleBridge = nil
        return sessionEpoch
    }

    private func establishSession(sessionEpoch expectedEpoch: UInt64) async {
        do {
            try runtime.requireCurrent()
            try runtime.observeRosterAuthentication(for: self)
            runtime.client.enableSendQueueUploadProgress(enable: true)
            let service = try await SessionLifecycle.makeSyncService(client: runtime.client)
            guard sessionEpoch == expectedEpoch, !rosterAuthorizationWithdrawn else {
                await service.stop()
                return
            }
            syncService = service
            try runtime.requireCurrent()

            let listService = service.roomListService()
            let stateObserver = LiveRoomListStateObserver(session: self, sessionEpoch: expectedEpoch)
            roomListStateObserver = stateObserver
            roomListStateStream = listService.state(listener: stateObserver)
            let list = try await listService.allRooms()
            guard sessionEpoch == expectedEpoch, !rosterAuthorizationWithdrawn else {
                await service.stop()
                return
            }
            let ignored = (try? await runtime.client.ignoredUsers()).map { Set($0) }
            guard sessionEpoch == expectedEpoch else { return }
            if rosterAuthorizationWithdrawn { await service.stop(); return }

            let listener = LiveMatrixRoomListListener(
                session: self, sessionEpoch: expectedEpoch, ignored: ignored, previews: rosterPreviews,
                displaySuspended: rosterDisplaySuspended,
                preferredWatchRoomIDs: topRosterRoomIDs.isEmpty ? cachedRosterOrder : topRosterRoomIDs,
                openRoomID: openRosterRoomID
            )
            rosterPhaseToken = LiveScenePhaseRelay.shared.observe { [weak listener] phase in
                listener?.setBackground(phase == .background)
            }
            let rememberedIDs = Set(rooms.map(\.roomID)).union(cachedRosterRoomIDs)
            listener.observeCachedRooms(rememberedIDs.compactMap { try? runtime.client.getRoom(roomId: $0) })
            rosterIgnoredUsers = TypingIgnoredUsers(client: runtime.client) { [weak listener] ids in
                listener?.updateIgnored(ids)
            }
            let entries = list.entriesWithDynamicAdapters(pageSize: 100, listener: listener)
            let controller = entries.controller()
            guard controller.setFilter(kind: .all(filters: [.nonSpace, .any(filters: [.joined, .invite])])) else {
                throw LiveMatrixAdapterFailure.unavailable
            }

            roomList = list
            roomEntries = entries
            roomEntriesController = controller
            roomEntriesStream = entries.entriesStream()
            roomListener = listener
            scheduleRosterSubscriptions()
            if let pendingOpenRosterTimeline {
                listener.observeOpenTimeline(roomID: pendingOpenRosterTimeline.roomID,
                                             timeline: pendingOpenRosterTimeline.timeline)
                self.pendingOpenRosterTimeline = nil
            }
            let loadingListener = LiveMatrixRoomLoadingListener(session: self, sessionEpoch: expectedEpoch)
            let loading = try list.loadingState(listener: loadingListener)
            guard sessionEpoch == expectedEpoch else { await service.stop(); return }
            roomLoadingListener = loadingListener
            roomLoadingStream = loading.stateStream
            publishRoomLoadingState(loading.state, sessionEpoch: expectedEpoch)

            let sessionRuntime = runtime
            let lifecycle = SessionLifecycle(
                client: sessionRuntime.client, syncService: service,
                sessionIsCurrent: {
                    !sessionRuntime.isPaused && (try? sessionRuntime.requireCurrent()) != nil
                },
                retryAt: { sessionRuntime.refreshAuthority?.retryAt ?? .distantPast },
                refreshDomainReads: { [weak self] in self?.onForegroundReturn?() },
                transportChanged: { [weak self] state in
                    self?.publishSyncState(state, sessionEpoch: expectedEpoch)
                },
                sendQueueWakeScope: { [weak self] readsServer in
                    await self?.sendQueueWakeScope?(readsServer) ?? .rooms([])
                }
            )
            appleBridgeEpoch = expectedEpoch
            await startAppleBridge(sessionEpoch: expectedEpoch)
            try runtime.requireCurrent()
            guard sessionEpoch == expectedEpoch, syncService != nil, !rosterAuthorizationWithdrawn else {
                await service.stop()
                return
            }
            self.lifecycle = lifecycle
            lifecycle.start()
            try runtime.requireCurrent()
            guard sessionEpoch == expectedEpoch, syncService != nil else {
                await lifecycle.stop()
                if self.lifecycle === lifecycle { self.lifecycle = nil }
                await service.stop()
                return
            }
            onSessionReady?()
        } catch {
            await failSessionStart(after: error, expectedSessionEpoch: expectedEpoch)
        }
    }

    private func startAppleBridge(sessionEpoch expectedEpoch: UInt64) async {
        guard sessionEpoch == expectedEpoch, !rosterAuthorizationWithdrawn,
              let engine = appleSources, engine.isFeatureEnabled, appleBridge == nil else { return }
        let sessionRuntime = runtime
        let bridge = AppleDeviceBridge(
            transport: MatrixSDKAppleToDeviceTransport(client: sessionRuntime.client), engine: engine,
            sessionIsCurrent: { [weak self] in
                self?.sessionEpoch == expectedEpoch && self?.rosterAuthorizationWithdrawn == false
                    && (try? sessionRuntime.requireCurrent()) != nil
            },
            roomProof: { [weak self] roomID, assistantID in
                guard let self, self.sessionEpoch == expectedEpoch, let room = try? self.room(id: roomID) else { return false }
                return (try? await self.requireVoiceNoteAssistantRoom(room, assistantID: assistantID)) == true
            })
        appleBridge = bridge
        VoiceNoteMatrixSend.onRawSendCompleted = { [weak bridge] in bridge?.recordOwnVoiceOrRawSend(roomID: $0, eventID: $1) }
        await bridge.start()
        guard sessionEpoch == expectedEpoch, appleBridge === bridge, engine.isFeatureEnabled else {
            bridge.stop()
            if appleBridge === bridge { appleBridge = nil }
            return
        }
    }

    func syncAppleBridgeAvailability() async {
        guard appleBridgeEpoch == sessionEpoch, syncService != nil, !rosterAuthorizationWithdrawn,
              (try? runtime.requireCurrent()) != nil else { return }
        await startAppleBridge(sessionEpoch: sessionEpoch)
    }

    private func failSessionStart(after error: any Error, expectedSessionEpoch: UInt64? = nil) async {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch { return }
        let teardownEpoch = fenceCallbacksForTeardown()
        await discardLiveResources()
        guard sessionEpoch == teardownEpoch else { return }
        isLoadingRooms = false
        self.error = rosterAuthorizationWithdrawn
            ? .currentSessionInvalid
            : .startupFailed
        if !rosterAuthorizationWithdrawn, (try? runtime.requireCurrent()) == nil { custodyUnavailable() }
    }

    private func discardLiveResources() async {
        roomLookObservation.stop()
        lookRoomID = nil
        let subscriptions = rosterSubscriptionTask
        rosterSubscriptionTask = nil
        clearPersonalChatClaimChecks()
        sharedCollectionsRegistry.closeAll()
        roomEntriesStream?.cancel()
        roomLoadingStream?.cancel()
        roomListStateStream?.cancel()
        appleBridge?.stop()
        appleBridge = nil
        roomEntriesStream = nil
        roomLoadingStream = nil
        roomListStateStream = nil
        roomListStateObserver = nil
        hasCompletedInitialSync = false
        let lifecycle = lifecycle
        self.lifecycle = nil
        await subscriptions?.value
        await lifecycle?.stop()
        roomEntriesController = nil
        roomEntries = nil
        roomListener = nil
        roomLoadingListener = nil
        roomList = nil
        requestedRoomPages = 1
        let service = syncService
        syncService = nil
        if let service { await service.stop() }
    }

    /// Native cold-start cache read: uses `room.roomInfo()` + `room.latestEvent()`
    /// directly with zero background `Timeline` fan-out.
    private func publishRestoredRooms(sessionEpoch epoch: UInt64) async {
        guard !rosterDisplaySuspended, rooms.isEmpty else { return }
        let localRooms = runtime.client.rooms().filter { !$0.isSpace() && $0.membership() == .joined }
        guard !localRooms.isEmpty else { return }
        let ignored = (try? await runtime.client.ignoredUsers()).map { Set($0) }
        let restored = await LiveMatrixRoomListListener.startupRows(
            from: localRooms, ignored: ignored, previews: rosterPreviews
        )
        guard !Task.isCancelled, !rosterDisplaySuspended, sessionEpoch == epoch, latestRoomPublication == 0,
              !restored.isEmpty, (try? runtime.requireCurrent()) != nil else { return }
        let joined = restored.filter { (try? runtime.client.getRoom(roomId: $0.row.roomID))?.membership() == .joined }
        guard !joined.isEmpty else { return }
        let entries = joined.reduce(into: [String: RosterPreview.Entry]()) { $0[$1.row.roomID] = $1.preview }
        if let roomListener {
            guard roomListener.restoreStartupPreviews(entries) else { return }
        } else {
            for (roomID, entry) in entries { rosterPreviews.restoreStartupEntry(entry, for: roomID) }
        }
        rooms = joined.map(\.row)
        roomRosterProvenance = .sdkCache
        roomPublication &+= 1
        notifyRoomUpdateWaiters()
        onRoomsChanged?(rooms)
    }

    fileprivate func publishRooms(_ rows: [LiveMatrixRoomRow],
                                  invites newInvites: [LiveMatrixInvite],
                                  windowRoomIDs: Set<String>,
                                  removedRoomIDs: Set<String>,
                                  acknowledgedRoomIDs: Set<String>,
                                  publication: UInt64,
                                  sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch, syncService != nil,
              !rosterDisplaySuspended, !rosterAuthorizationWithdrawn, publication >= latestRoomPublication else { return }
        do {
            try runtime.requireCurrent()
            let firstPublication = latestRoomPublication == 0
            let shouldPublishInvites = firstPublication || invites != newInvites
            confirmedRosterExits.formUnion(removedRoomIDs)
            for row in rows where confirmedRosterExits.contains(row.roomID) && roomMembership(row.roomID) == .joined {
                confirmedRosterExits.remove(row.roomID)
            }
            let previous = Dictionary(rooms.map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
            let merged = JoinedRoomRoster.merging(current: rows.map { value in
                var row = value
                row.retainRoomMetadata(from: previous[row.roomID])
                return row
            }, previous: rooms, id: \.roomID, removed: {
                if confirmedRosterExits.contains($0) { return true }
                return ((try? runtime.client.getRoom(roomId: $0))?.membership()).map { $0 != .joined } ?? false
            })
            let changed = rooms != merged
            let provenance = roomRosterProvenance
            latestRoomPublication = publication
            if changed { rooms = merged }
            scheduleRosterSubscriptions()
            publishedRoomIDs = windowRoomIDs
            refreshRoomRosterProvenance()
            if changed || firstPublication || provenance != roomRosterProvenance {
                roomPublication &+= 1
                notifyRoomUpdateWaiters()
                onRoomsChanged?(merged)
            }
            if isLoadingRooms { isLoadingRooms = false }
            if shouldPublishInvites {
                invites = newInvites
                notifyRoomUpdateWaiters()
                onInvitesChanged?(newInvites)
            }
            for id in acknowledgedRoomIDs { onRoomMutationAcknowledged?(id) }
        } catch { custodyUnavailable() }
    }

    func refreshRoomAfterMutation(_ roomID: String) {
        roomListener?.refreshRoom(roomID, acknowledgesMutation: true)
    }

    fileprivate func publishCallbackFailure(sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch else { return }
        do {
            try runtime.requireCurrent()
            publishedRoomIDs = nil
            if roomRosterProvenance == .synced { roomRosterProvenance = .sdkCache }
            error = .callbackFailed
        } catch { custodyUnavailable() }
    }

    fileprivate func publishRoomLoadingState(_ state: RoomListLoadingState, sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch, syncService != nil else { return }
        do {
            try runtime.requireCurrent()
            switch state {
            case .notLoaded:
                roomListMaximum = nil
                isLoadingRooms = true
            case let .loaded(maximum):
                roomListMaximum = maximum
                requestRoomPages(maximum)
                isLoadingRooms = false
            }
            refreshRoomRosterProvenance(notifyIfNewlySynced: true)
        } catch {
            isLoadingRooms = false
            custodyUnavailable()
        }
    }

    fileprivate func publishRoomListState(_ state: RoomListServiceState, sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch, syncService != nil else { return }
        switch state {
        case .settingUp, .running:
            roomListIsSyncing = true
            let firstSync = !hasCompletedInitialSync
            hasCompletedInitialSync = true
            refreshRoomRosterProvenance(notifyIfNewlySynced: true)
            if firstSync { onInitialSyncCompleted?() }
        case .initial, .recovering, .error, .terminated:
            roomListIsSyncing = false
            if roomRosterProvenance == .synced { roomRosterProvenance = .sdkCache }
        }
        notifySyncHealthIfChanged()
    }

    private func notifySyncHealthIfChanged() {
        let healthy = isSyncHealthy
        guard healthy != lastReportedSyncHealthy else { return }
        lastReportedSyncHealthy = healthy
        onSyncHealthChanged?(healthy)
    }

    private func refreshRoomRosterProvenance(notifyIfNewlySynced: Bool = false) {
        guard let publishedRoomIDs else { return }
        guard roomListIsSyncing, let roomListMaximum else { roomRosterProvenance = .sdkCache; return }
        let joinedOrInvited = runtime.client.rooms().filter {
            let m = $0.membership(); return m == .joined || m == .invited
        }
        let ids = Set(joinedOrInvited.filter { !$0.isSpace() }.map { $0.id() })
        let wasSynced = roomRosterProvenance == .synced
        roomRosterProvenance = LiveRoomRosterCoverage.isComplete(
            maximum: roomListMaximum, activeCount: joinedOrInvited.count,
            activeNonSpaceIDs: ids, publishedIDs: publishedRoomIDs) ? .synced : .sdkCache
        if notifyIfNewlySynced, !wasSynced, roomRosterProvenance == .synced {
            roomPublication &+= 1
            notifyRoomUpdateWaiters()
            onRoomsChanged?(rooms)
        }
    }

    private func publishSyncState(_ state: SessionLifecyclePolicy.SyncState, sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch, syncService != nil, !rosterAuthorizationWithdrawn else { return }
        do {
            try runtime.requireCurrent()
            roomListener?.setSyncRunning(state == .running)
            switch state {
            case .running:
                scheduleRosterSubscriptions()
                if error == .offline || error == .startupFailed {
                    error = nil
                    onSyncRecovered?()
                }
            case .offline:
                error = .offline
                isLoadingRooms = false
            case .terminated where LiveScenePhaseRelay.shared.phase != .active:
                isLoadingRooms = false
            case .error, .terminated:
                error = .startupFailed
                isLoadingRooms = false
            case .idle: break
            }
            notifySyncHealthIfChanged()
        } catch {
            isLoadingRooms = false
            custodyUnavailable()
        }
    }

    private func requestRoomPages(_ maximum: UInt32?) {
        guard let maximum, maximum > 100, let roomEntriesController else { return }
        let pageCount = (min(Int(maximum), 10_000) + 99) / 100
        while requestedRoomPages < pageCount {
            roomEntriesController.addOnePage()
            requestedRoomPages += 1
        }
    }
}

enum LiveMatrixAdapterFailure: Error { case unavailable }

final class RosterAuthenticationListener: ClientDelegate {
    let revoke: @Sendable () -> Void
    init(revoke: @escaping @Sendable () -> Void) { self.revoke = revoke }
    func didReceiveAuthError(isSoftLogout: Bool) { if !isSoftLogout { revoke() } }
    func onBackgroundTaskErrorReport(taskName: String, error: BackgroundTaskFailureReason) {}
}

private final class LiveMatrixRoomLoadingListener: RoomListLoadingStateListener, @unchecked Sendable {
    private weak var session: LiveMatrixSession?
    private let sessionEpoch: UInt64
    init(session: LiveMatrixSession, sessionEpoch: UInt64) { self.session = session; self.sessionEpoch = sessionEpoch }
    func onUpdate(state: RoomListLoadingState) {
        Task { @MainActor [weak self] in self?.session?.publishRoomLoadingState(state, sessionEpoch: self?.sessionEpoch ?? 0) }
    }
}

private final class LiveRoomListStateObserver: RoomListServiceStateListener, @unchecked Sendable {
    private weak var session: LiveMatrixSession?
    private let sessionEpoch: UInt64
    init(session: LiveMatrixSession, sessionEpoch: UInt64) { self.session = session; self.sessionEpoch = sessionEpoch }
    func onUpdate(state: RoomListServiceState) {
        Task { @MainActor [weak self] in self?.session?.publishRoomListState(state, sessionEpoch: self?.sessionEpoch ?? 0) }
    }
}

private final class PushRoomInfoListener: RoomInfoListener {
    private let signal: AsyncStream<Void>.Continuation
    init(_ signal: AsyncStream<Void>.Continuation) { self.signal = signal }
    func call(roomInfo: RoomInfo) { signal.yield() }
}

final class RoomMembershipLossListener: RoomInfoListener {
    private let onChange: @MainActor @Sendable () -> Void
    init(onChange: @escaping @MainActor @Sendable () -> Void) { self.onChange = onChange }
    func call(roomInfo: RoomInfo) {
        guard roomInfo.membership != .joined else { return }
        Task { @MainActor in onChange() }
    }
}

/// Native room-list diffs drive all reads. Only visible rooms missing verified
/// preview evidence can borrow a timeline for a single reset.
private final class LiveMatrixRoomListListener: RoomListEntriesListener, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private weak var session: LiveMatrixSession?
    private let sessionEpoch: UInt64

    private enum Entry: Sendable {
        case joined(LiveMatrixRoomRow, RosterPreview.NativeSummary)
        case invited(LiveMatrixInvite)
        case excluded
    }

    /// Per-room immutable metadata cached across `RoomList` ticks.
    /// `confirmedEncrypted` is a one-way ratchet (`false -> true` is always observed;
    /// `false` is never cached over a later `true`).
    private struct RoomMetadataCache: Sendable {
        var hasCreateState = false
        var roomType: String?
        var confirmedEncrypted = false
        var isCaptureRoom = false

        mutating func merge(from row: LiveMatrixRoomRow) {
            if row.hasCreateState {
                hasCreateState = true
                roomType = row.roomType
            }
            if row.isEncrypted == true { confirmedEncrypted = true }
            if row.isCaptureRoom { isCaptureRoom = true }
        }
    }

    private struct ReadRequest: Sendable {
        let id: String
        let room: Room
        let membership: Membership
        let token: UInt64
        let previous: LiveMatrixRoomRow?
        let metadata: RoomMetadataCache?
        let forceMemberRefresh: Bool
    }

    private struct ReadResult: Sendable {
        let id: String
        let token: UInt64
        let entry: Entry?
    }

    private var roomIDs = [String]()
    private var rooms = [String: Room]()
    private var memberships = [String: Membership]()
    private var metadataCache = [String: RoomMetadataCache]()
    private var preferredWatchRoomIDs = [String]()
    private var pendingPushes = [String]()
    private var awaitingPushRead = Set<String>()
    private var pendingFallbacks = Set<String>()
    private var fallbackTasks = [String: Task<Void, Never>]()
    private var eligibleFallbacks = Set<String>()
    private var inBackground = false
    private var syncRunning = false
    private var memberRefreshes = Set<String>()
    private var fence = RoomListReadFence<Entry>()
    private var publication: UInt64 = 0
    private var active = true
    private var displaySuspended: Bool
    private var readTasks = [UUID: Task<Void, Never>]()
    private var awaitingMutation = Set<String>()
    private var readyToAcknowledge = Set<String>()
    private var delivery: Task<Void, Never>?
    private var lastRows = [LiveMatrixRoomRow]()
    private var lastInvites = [LiveMatrixInvite]()
    private var lastWindowRoomIDs = Set<String>()
    private var removedRoomIDs = Set<String>()
    private var pushedRoomIDs = Set<String>()
    private var previews = RosterPreview()
    private var openRoomID: String?
    private var openTimeline: Timeline?
    private var resolutions: [String: RosterPreview.Resolution] = [:]

    init(session: LiveMatrixSession, sessionEpoch: UInt64, ignored: Set<String>?, previews: RosterPreview,
         displaySuspended: Bool, preferredWatchRoomIDs: [String] = [], openRoomID: String? = nil) {
        self.session = session
        self.sessionEpoch = sessionEpoch
        self.previews = previews
        self.displaySuspended = displaySuspended
        self.preferredWatchRoomIDs = preferredWatchRoomIDs
        self.openRoomID = openRoomID
        if let ignored { self.previews.updateIgnored(ignored) }
    }

    func previewSnapshot() -> RosterPreview { lock.withLock { previews } }

    func updatePreferredWatchRooms(_ top: [String]) {
        lock.withLock {
            guard active, preferredWatchRoomIDs != top else { return }
            preferredWatchRoomIDs = top
            reconcileFallbacks()
        }
    }

    func observePushedRoom(_ room: Room) {
        lock.withLock {
            guard active, !displaySuspended, !room.isSpace() else { return }
            let membership = room.membership()
            let id = room.id()
            guard membership == .joined || membership == .invited || pushedRoomIDs.contains(id) else { return }
            rooms[id] = room
            if membership == .joined {
                pendingPushes.removeAll { $0 == id }
                pendingPushes.insert(id, at: 0)
                awaitingPushRead.insert(id)
            }
            if !roomIDs.contains(id) { pushedRoomIDs.insert(id) }
            readAndPublish([id], priority: .userInitiated)
        }
    }

    func observeCachedRooms(_ cached: [Room]) {
        lock.withLock {
            guard active else { return }
            let joined = cached.filter { $0.membership() == .joined && !$0.isSpace() }
            guard !joined.isEmpty else { return }
            for room in joined { rooms[room.id()] = room }
            readAndPublish(joined.map { $0.id() })
        }
    }

    func clearPreviewEvidence() {
        lock.withLock {
            displaySuspended = true
            previews.clearDisplayEvidence()
            for task in readTasks.values { task.cancel() }
            readTasks.removeAll()
            delivery?.cancel()
            cancelAllFallbacks()
            lastRows.removeAll()
            lastInvites.removeAll()
            lastWindowRoomIDs.removeAll()
            memberships.removeAll()
            metadataCache.removeAll()
            preferredWatchRoomIDs.removeAll()
            pendingPushes.removeAll()
            awaitingPushRead.removeAll()
            memberRefreshes.removeAll()
            resolutions.removeAll()
            awaitingMutation.removeAll()
            readyToAcknowledge.removeAll()
            removedRoomIDs.removeAll()
            pushedRoomIDs.removeAll()
            openTimeline = nil
            openRoomID = nil
            rooms = rooms.filter { roomIDs.contains($0.key) }
            fence.retain([])
        }
    }

    func resumeDisplay() {
        lock.withLock {
            guard active, displaySuspended else { return }
            displaySuspended = false
            readAndPublish(roomIDs)
        }
    }

    func deactivate() -> RosterPreview {
        lock.withLock {
            let retained = previews
            stopReads()
            return retained
        }
    }

    private func stopReads() {
        active = false
        previews.deactivate()
        for task in readTasks.values { task.cancel() }
        readTasks.removeAll()
        delivery?.cancel()
        delivery = nil
        cancelAllFallbacks()
        openTimeline = nil
        openRoomID = nil
        memberships.removeAll()
        metadataCache.removeAll()
        pendingPushes.removeAll()
        awaitingPushRead.removeAll()
        memberRefreshes.removeAll()
        awaitingMutation.removeAll()
        readyToAcknowledge.removeAll()
        lastInvites.removeAll()
        lastWindowRoomIDs.removeAll()
        roomIDs.removeAll()
        removedRoomIDs.removeAll()
        preferredWatchRoomIDs.removeAll()
        resolutions.removeAll()
        lastRows.removeAll()
        rooms.removeAll()
        pushedRoomIDs.removeAll()
        fence.retain([])
    }

    func onUpdate(roomEntriesUpdate: [RoomListEntriesUpdate]) {
        let failed: Bool = lock.withLock {
            guard active else { return false }
            do {
                let diffs = roomEntriesUpdate.map(roomListDiff)
                let touched = try RoomListDiff.apply(diffs, to: &roomIDs)
                let live = Set(roomIDs)
                pushedRoomIDs.subtract(live)
                let retained = displaySuspended ? live : live.union(rooms.compactMap { id, room in
                    let membership = room.membership()
                    if membership == .joined && !room.isSpace() { return id }
                    if pushedRoomIDs.contains(id) && membership == .invited && !room.isSpace() { return id }
                    return nil
                })
                for id in memberships.keys where !retained.contains(id) && memberships[id] == .joined {
                    removedRoomIDs.insert(id)
                    removePreview(for: id)
                }
                rooms = rooms.filter { retained.contains($0.key) }
                memberships = memberships.filter { retained.contains($0.key) }
                metadataCache = metadataCache.filter { retained.contains($0.key) }
                fence.retain(retained)
                awaitingMutation.formIntersection(retained)
                readyToAcknowledge.formIntersection(retained)
                if touched.count > 16 {
                    let changed = Set(touched)
                    readAndPublish(roomIDs.filter { changed.contains($0) }
                        + touched.filter { !live.contains($0) })
                } else {
                    readAndPublish(touched)
                }
                return false
            } catch {
                stopReads()
                return true
            }
        }
        if failed {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.session?.publishCallbackFailure(sessionEpoch: self.sessionEpoch)
            }
        }
    }

    func refreshRoom(_ roomID: String, acknowledgesMutation: Bool = false) {
        lock.withLock {
            guard active, rooms[roomID] != nil else { return }
            if acknowledgesMutation {
                awaitingMutation.insert(roomID)
                readyToAcknowledge.remove(roomID)
            }
            readAndPublish([roomID], forceMemberRefresh: true)
        }
    }

    private func readAndPublish(_ touched: [String], forceMemberRefresh: Bool = false,
                                priority: TaskPriority? = nil) {
        guard !displaySuspended else { return }
        let requests = touched.compactMap { id -> ReadRequest? in
            guard let room = rooms[id] else { return nil }
            let membership = room.membership()
            let membershipChanged = memberships[id] != membership
            // Fence a reset from the preceding room revision before starting
            // a read that may change its membership, encryption or latest event.
            if let task = fallbackTasks[id] {
                task.cancel()
                pendingFallbacks.insert(id)
            }
            let token = fence.begin(id, invalidateValue: membershipChanged)
            if memberships[id] == .joined && membership != .joined { removedRoomIDs.insert(id) }
            memberships[id] = membership
            if membership == .joined && !room.isSpace() {
                removedRoomIDs.remove(id)
                if forceMemberRefresh { memberRefreshes.insert(id) }
            } else {
                removePreview(for: id)
            }
            let previous: LiveMatrixRoomRow? = if case let .joined(row, _)? = fence.values[id] { row } else { nil }
            return ReadRequest(
                id: id, room: room, membership: membership, token: token,
                previous: previous, metadata: metadataCache[id],
                forceMemberRefresh: memberRefreshes.contains(id) || membershipChanged
            )
        }
        reconcileFallbacks()
        publish()
        guard !requests.isEmpty else { return }
        let batch = UUID()
        let chunks: [ArraySlice<ReadRequest>]
        if requests.count <= 16 {
            chunks = [requests[...]]
        } else {
            var slices: [ArraySlice<ReadRequest>] = [requests[..<16]]
            var start = 16
            while start < requests.count {
                let end = min(start + 24, requests.count)
                slices.append(requests[start..<end])
                start = end
            }
            chunks = slices
        }
        readTasks[batch] = Task.detached(priority: priority) { [weak self] in
            guard let self else { return }
            for (index, chunk) in chunks.enumerated() {
                guard !Task.isCancelled else { return }
                let isLast = index == chunks.count - 1
                let reads = await BoundedConcurrency.map(
                    Array(chunk), limit: RosterPreview.startupReadConcurrency
                ) { request -> ReadResult in
                    guard !Task.isCancelled,
                          self.lock.withLock({ self.fence.isCurrent(request.id, token: request.token) })
                    else { return ReadResult(id: request.id, token: request.token, entry: nil) }
                    let entry = await Self.read(
                        request.room, membership: request.membership, previous: request.previous,
                        metadata: request.metadata, forceMemberRefresh: request.forceMemberRefresh
                    )
                    return ReadResult(id: request.id, token: request.token, entry: entry)
                }
                guard !Task.isCancelled else { return }
                self.lock.withLock {
                    guard self.active else { return }
                    if isLast { self.readTasks[batch] = nil }
                    for read in reads {
                        guard self.fence.finish(read.id, token: read.token, value: read.entry) else { continue }
                        if case let .joined(row, _)? = read.entry {
                            self.awaitingPushRead.remove(read.id)
                            self.metadataCache[read.id, default: .init()].merge(from: row)
                            if row.membersCurrent { self.memberRefreshes.remove(read.id) }
                            if self.awaitingMutation.contains(read.id) { self.readyToAcknowledge.insert(read.id) }
                            self.resolvePreview(for: read.id)
                        } else if case .excluded? = read.entry {
                            if self.rooms[read.id]?.membership() != .joined { self.removedRoomIDs.insert(read.id) }
                            self.pushedRoomIDs.remove(read.id)
                            self.removePreview(for: read.id)
                        }
                    }
                    self.reconcileFallbacks()
                    self.publish()
                }
            }
        }
    }

    func updateIgnored(_ ids: Set<String>) {
        lock.withLock {
            guard active, previews.updateIgnored(ids), !displaySuspended else { return }
            for id in Array(fence.values.keys) { resolvePreview(for: id) }
            reconcileFallbacks()
            publish()
        }
    }

    func setBackground(_ value: Bool) {
        lock.withLock {
            guard active else { return }
            inBackground = value
            reconcileFallbacks()
        }
    }

    func setSyncRunning(_ value: Bool) {
        lock.withLock {
            guard active else { return }
            syncRunning = value
            reconcileFallbacks()
        }
    }

    func restoreStartupPreviews(_ entries: [String: RosterPreview.Entry]) -> Bool {
        lock.withLock {
            guard active, publication == 0 else { return false }
            for (id, entry) in entries {
                previews.restoreStartupEntry(entry, for: id)
                resolvePreview(for: id)
            }
            if !entries.isEmpty, !roomIDs.isEmpty {
                reconcileFallbacks()
                publish()
            }
            return true
        }
    }

    func observeOpenTimeline(roomID: String?, timeline: Timeline?) {
        lock.withLock {
            guard active, !displaySuspended else { return }
            if let old = openRoomID {
                fallbackTasks[old]?.cancel()
                pendingFallbacks.insert(old)
            }
            if let roomID { fallbackTasks[roomID]?.cancel() }
            openRoomID = roomID
            openTimeline = timeline
            if let roomID, timeline != nil, resolutions[roomID]?.needsFallback == true {
                pendingFallbacks.insert(roomID)
            }
            reconcileFallbacks()
        }
    }

    /// UniFFI may finish after cancellation. A cancelled read owns its slot
    /// until it returns, including when its room leaves and re-enters the list.
    private func reconcileFallbacks() {
        guard active, !displaySuspended, !inBackground, syncRunning else {
            cancelAllFallbacks()
            return
        }
        pendingPushes.removeAll { id in
            !awaitingPushRead.contains(id) && resolutions[id]?.needsFallback != true
        }
        let ordered = preferredWatchRoomIDs + roomIDs
        let priority = RosterPreview.fallbackRoomIDs(
            ordered: ordered, openRoomID: openRoomID, pushedRoomIDs: pendingPushes
        )
        let allowed = Set(priority)
        pendingFallbacks.formUnion(allowed.subtracting(eligibleFallbacks))
        eligibleFallbacks = allowed
        for (id, task) in fallbackTasks where !allowed.contains(id) || resolutions[id]?.needsFallback != true {
            task.cancel()
        }
        pendingFallbacks = pendingFallbacks.filter {
            allowed.contains($0) && resolutions[$0]?.needsFallback == true && rooms[$0] != nil
        }
        for id in priority where pendingFallbacks.contains(id) && fallbackTasks[id] == nil {
            guard fallbackTasks.count < RosterPreview.startupReadConcurrency else { break }
            // An open chat owns timeline construction, even while attaching.
            if fence.isReading(id) || (id == openRoomID && openTimeline == nil) { continue }
            pendingFallbacks.remove(id)
            guard let room = rooms[id], room.membership() == .joined,
                  case let .joined(row, _)? = fence.values[id] else { continue }
            let reusedTimeline = id == openRoomID ? openTimeline : nil
            fallbackTasks[id] = Task.detached(priority: .utility) { [weak self] in
                let window = await Self.snapshotWindow(room, openTimeline: reusedTimeline,
                                                       encrypted: row.isEncrypted)
                guard let self else { return }
                self.lock.withLock {
                    let cancelled = self.fallbackTasks.removeValue(forKey: id)?.isCancelled != false
                    defer { self.reconcileFallbacks() }
                    guard self.active, !cancelled, !self.pendingFallbacks.contains(id),
                          let window, self.rooms[id]?.membership() == .joined else { return }
                    self.resolvePreview(for: id, snapshot: window)
                    self.publish()
                }
            }
        }
    }

    private func cancelAllFallbacks() {
        pendingFallbacks.removeAll()
        eligibleFallbacks.removeAll()
        for task in fallbackTasks.values { task.cancel() }
    }

    private static func snapshotWindow(_ room: Room, openTimeline: Timeline?,
                                       encrypted: Bool?) async -> RosterPreview.Window? {
        guard !Task.isCancelled, room.membership() == .joined else { return nil }
        let timeline: Timeline?
        if let openTimeline {
            timeline = openTimeline
        } else {
            timeline = try? await room.timelineWithConfiguration(configuration: rosterTimelineConfiguration)
        }
        guard !Task.isCancelled, let timeline,
              let items = await RosterTimelineSnapshot.read(timeline), !Task.isCancelled else { return nil }
        return rosterPreview(from: items, encrypted: encrypted == false ? Self.encrypted(room.encryptionState()) : encrypted)
    }

    private func resolvePreview(for id: String, snapshot: RosterPreview.Window? = nil) {
        guard let room = rooms[id], case let .joined(value, native)? = fence.values[id] else { return }
        guard room.membership() == .joined else { removePreview(for: id); return }
        var result = previews.resolve(roomID: id, joined: true, window: snapshot ?? .init(),
                                      native: native, requiresShield: value.isEncrypted != false)
        if let snapshot { result.suppressedUnread = snapshot.suppressedUnread(value.unreadCount) }
        resolutions[id] = result
        if snapshot == nil, result.needsFallback {
            pendingFallbacks.insert(id)
        } else if !result.needsFallback {
            pendingFallbacks.remove(id)
            fallbackTasks[id]?.cancel()
        }
    }

    private func removePreview(for id: String) {
        previews.removeRoom(id)
        metadataCache[id] = nil
        readyToAcknowledge.remove(id)
        pendingPushes.removeAll { $0 == id }
        awaitingPushRead.remove(id)
        pendingFallbacks.remove(id)
        fallbackTasks[id]?.cancel()
        memberRefreshes.remove(id)
        resolutions[id] = nil
        if openRoomID == id {
            openRoomID = nil
            openTimeline = nil
        }
    }

    private func publish() {
        guard !displaySuspended else { return }
        if publication == 0, fence.hasPendingReads, fence.values.isEmpty { return }
        var rows = [LiveMatrixRoomRow]()
        var invites = [LiveMatrixInvite]()
        var acknowledgments = Set<String>()
        let activeIDs = Set(roomIDs)
        var windowIDs = Set<String>()
        let orderedIDs = JoinedRoomRoster.merging(
            current: roomIDs, previous: lastRows.map(\.roomID) + fence.values.keys.sorted(),
            id: { $0 }, removed: { _ in false })
        for id in orderedIDs {
            switch fence.values[id] {
            case let .joined(value, _):
                if activeIDs.contains(id) { windowIDs.insert(id) }
                var row = value
                if let result = resolutions[id] { row.applyRosterPreview(result) }
                rows.append(row)
                if readyToAcknowledge.remove(id) != nil {
                    awaitingMutation.remove(id)
                    acknowledgments.insert(id)
                }
            case let .invited(invite) where activeIDs.contains(id) || pushedRoomIDs.contains(id):
                if activeIDs.contains(id) { windowIDs.insert(id) }
                invites.append(invite)
            case .invited, .excluded, nil: break
            }
        }
        guard publication == 0 || rows != lastRows || invites != lastInvites || windowIDs != lastWindowRoomIDs
                || !removedRoomIDs.isEmpty || !acknowledgments.isEmpty else { return }
        lastRows = rows
        lastInvites = invites
        lastWindowRoomIDs = windowIDs
        let removed = removedRoomIDs
        removedRoomIDs.removeAll()
        publication &+= 1
        let pub = publication
        let acks = acknowledgments
        let previous = delivery
        delivery = Task { @MainActor [weak session, sessionEpoch, rows, invites, windowIDs] in
            await previous?.value
            guard !Task.isCancelled else { return }
            session?.publishRooms(rows, invites: invites, windowRoomIDs: windowIDs, removedRoomIDs: removed,
                                  acknowledgedRoomIDs: acks, publication: pub, sessionEpoch: sessionEpoch)
        }
    }

    private func roomListDiff(_ update: RoomListEntriesUpdate) -> RoomListDiff {
        func remember(_ room: Room) -> String { let id = room.id(); rooms[id] = room; return id }
        switch update {
        case let .append(values): return .append(values.map(remember))
        case .clear: return .clear
        case let .pushFront(value): return .pushFront(remember(value))
        case let .pushBack(value): return .pushBack(remember(value))
        case .popFront: return .popFront
        case .popBack: return .popBack
        case let .insert(index, value): return .insert(index: Int(index), roomID: remember(value))
        case let .set(index, value): return .set(index: Int(index), roomID: remember(value))
        case let .remove(index): return .remove(index: Int(index))
        case let .truncate(length): return .truncate(length: Int(length))
        case let .reset(values): return .reset(values.map(remember))
        }
    }

    private static func read(_ room: Room, membership: Membership, previous: LiveMatrixRoomRow?,
                             metadata: RoomMetadataCache?, forceMemberRefresh: Bool) async -> Entry? {
        guard membership == .joined || membership == .invited else { return .excluded }
        guard !Task.isCancelled else { return nil }
        async let latest: RosterPreview.NativeSummary = membership == .joined
            ? Self.nativeSummary(await room.latestEvent()) : .awaitingEvent
        let result = try? await room.roomInfo()
        guard room.membership() == membership else { return .excluded }
        guard let info = result, info.membership == membership else { return nil }
        guard !info.isSpace else { return .excluded }
        let entry: Entry
        if membership == .joined {
            let row = await Self.row(from: room, info: info, previous: previous,
                                     metadata: metadata, forceMemberRefresh: forceMemberRefresh)
            entry = .joined(row, await latest)
        } else {
            entry = .invited(await invite(from: room, info: info))
        }
        guard !Task.isCancelled else { return nil }
        return room.membership() == membership ? entry : .excluded
    }

    fileprivate typealias StartupRow = (row: LiveMatrixRoomRow, preview: RosterPreview.Entry?)

    /// Zero cold-start `Timeline` fan-out: reads only `roomInfo()` + native `latestEvent()`.
    nonisolated fileprivate static func startupRows(
        from rooms: [Room], ignored: Set<String>?, previews: RosterPreview
    ) async -> [StartupRow] {
        var basePolicy = previews
        if let ignored { basePolicy.updateIgnored(ignored) }
        let sharedPolicy = basePolicy
        let results: [StartupRow?] = await BoundedConcurrency.map(
            rooms, limit: RosterPreview.startupReadConcurrency
        ) { room in
            guard !Task.isCancelled else { return nil }
            async let latest = room.latestEvent()
            guard let info = try? await room.roomInfo(), info.membership == .joined, !info.isSpace else { return nil }
            let native = nativeSummary(await latest)
            var row = await Self.row(from: room, info: info)
            var policy = sharedPolicy
            let initial = policy.resolve(roomID: info.id, joined: true, native: native,
                                         requiresShield: row.isEncrypted != false)
            row.applyRosterPreview(initial)
            guard room.membership() == .joined, !Task.isCancelled else { return nil }
            return (row, initial.entry)
        }
        return Task.isCancelled ? [] : results.compactMap { $0 }
    }

    nonisolated private static func invite(from room: Room, info: RoomInfo) async -> LiveMatrixInvite {
        async let latest = room.latestEvent()
        let type = await LiveMatrixRoomListListener.roomType(from: room)
        let preview: (timestamp: UInt64?, inviter: String?, name: String?) = switch await latest {
        case let .remoteInvite(inviter, profile):
            (nil, inviter, senderName(from: profile, userID: inviter ?? ""))
        default: (nil, nil, nil)
        }
        return LiveMatrixInvite(
            roomID: info.id,
            inviterID: info.inviter?.userId ?? preview.inviter,
            displayName: [info.displayName, info.rawName, preview.name]
                .lazy.compactMap(MatrixPersonName.readableRoomName).first,
            inviterDisplayName: info.inviter.flatMap { MatrixPersonName.name($0.displayName, userID: $0.userId) }
                ?? preview.name,
            latestTimestamp: preview.timestamp,
            isEncrypted: encrypted(info.encryptionState),
            roomType: type,
            avatarURL: info.avatarUrl ?? (info.isDirect ? info.inviter?.avatarUrl : nil),
            isDirect: info.isDirect,
            inviterAvatarURL: info.inviter?.avatarUrl
        )
    }

    nonisolated private static func row(
        from room: Room, info: RoomInfo, previous: LiveMatrixRoomRow? = nil,
        metadata: RoomMetadataCache? = nil, forceMemberRefresh: Bool = false
    ) async -> LiveMatrixRoomRow {
        let hasCachedCreate = metadata?.hasCreateState == true || previous?.hasCreateState == true
        let hasCachedCapture = metadata?.isCaptureRoom == true || previous?.isCaptureRoom == true
        async let createState: RoomStateEvent? = hasCachedCreate ? nil : roomCreate(from: room)
        async let captureMarker = hasCachedCapture
            ? true
            : (info.activeMembersCount <= 1 ? LiveMatrixSession.hasCaptureRoomMarker(from: room) : false)
        async let botData: (hiddenAt: UInt64?, move: MobileLegacyAppBotMove?) =
            info.activeMembersCount <= 2 ? appBotAccountData(from: room) : (nil, nil)
        async let privateTitleData = try? await room.accountDataRaw(eventType: ChatPrivateTitle.eventType)
        async let tagData = info.isFavourite ? (try? await room.accountDataRaw(eventType: "m.tag")) : nil

        let bot = await botData
        let create = await createState
        let cachedType = metadata?.hasCreateState == true ? metadata?.roomType : previous?.roomType
        let type = hasCachedCreate ? cachedType : MobileRoomTypePolicy.roomType(createContentJSON: create?.contentJson)
        let name = [info.displayName, info.rawName].lazy.compactMap(MatrixPersonName.readableRoomName).first
            ?? PeopleNameWords.room(nil, isDirect: info.isDirect)
        let ownUserID = room.ownUserId()
        let reuseMembers = previous?.displayName == name && previous?.avatarURL == info.avatarUrl
            && canReuseConfirmedMembers(previous: previous, info: info, ownUserID: ownUserID,
                                        forceMemberRefresh: forceMemberRefresh)
        let read: [LiveMatrixMemberRow]?
        let members: [LiveMatrixMemberRow]?
        if reuseMembers, let previous {
            read = previous.memberProfiles
            members = previous.memberProfiles
        } else {
            let freshRead = try? await LiveMatrixSession.cachedMembers(from: room, includeInvited: true)
            read = freshRead
            members = LiveMatrixRoomRow.completeMembers(freshRead, ownUserID: ownUserID,
                                                        memberCount: info.activeMembersCount)
        }
        let profiles = members ?? []
        // An encryption state event may have arrived during the member read.
        let latestEncryption = room.encryptionState()
        let effectiveEncrypted: Bool?
        if metadata?.confirmedEncrypted == true || info.encryptionState == .encrypted || latestEncryption == .encrypted {
            effectiveEncrypted = true
        } else {
            effectiveEncrypted = info.encryptionState == .notEncrypted && latestEncryption == .notEncrypted ? false : nil
        }
        var row = LiveMatrixRoomRow(
            roomID: info.id, displayName: name, avatarURL: info.avatarUrl,
            heroAvatarURL: heroAvatarURL(from: info, ownUserID: ownUserID, members: profiles),
            latestText: nil, latestPreviewContent: .none, latestSenderID: nil, latestSenderName: nil,
            latestIsOwn: false, latestIsNotice: false, latestSendState: .sent, latestTimestamp: nil,
            unreadCount: info.numUnreadMessages, notificationCount: info.numUnreadNotifications,
            highlightCount: info.numUnreadMentions, isMarkedUnread: info.isMarkedUnread,
            isFavourite: info.isFavourite, isMuted: info.cachedUserDefinedNotificationMode == .mute,
            isDirect: info.isDirect || info.isDm,
            memberUserIDs: profiles.map(\.userID).filter { $0 != ownUserID },
            sampledMemberUserIDs: members == nil
                ? LiveMatrixRoomRow.sampledMembers(read: read, heroes: info.heroes.map(\.userId), ownUserID: ownUserID)
                : [],
            memberCount: info.activeMembersCount, roomType: type,
            hasCreateState: hasCachedCreate || create != nil, isEncrypted: effectiveEncrypted,
            appBotHiddenAt: bot.hiddenAt, legacyAppBotMove: bot.move, memberProfiles: profiles,
            isLowPriority: info.isLowPriority,
            favouriteOrder: PersonalChatRestorePolicy.favouriteOrder(eventJSON: await tagData),
            topic: info.topic, privateTitle: ChatPrivateTitle.title(eventJSON: await privateTitleData),
            membersConfirmed: members != nil, membersCurrent: members != nil,
            isCaptureRoom: await captureMarker
        )
        row.retainRoomMetadata(from: previous)
        return row
    }

    nonisolated private static func canReuseConfirmedMembers(
        previous: LiveMatrixRoomRow?, info: RoomInfo, ownUserID: String, forceMemberRefresh: Bool
    ) -> Bool {
        guard !forceMemberRefresh, let previous, previous.roomID == info.id,
              previous.membersConfirmed, previous.membersCurrent,
              previous.memberCount == info.activeMembersCount else { return false }
        let peers = previous.memberProfiles.filter { $0.userID != ownUserID }
        guard !peers.isEmpty, peers.count == info.heroes.count else { return false }
        return peers.allSatisfy { peer in
            guard let hero = info.heroes.first(where: { $0.userId == peer.userID }) else { return false }
            return peer.avatarURL == hero.avatarUrl
                && peer.displayName == PeopleNameWords.person(hero.displayName, userID: hero.userId)
        }
    }

    nonisolated private static func heroAvatarURL(from info: RoomInfo, ownUserID: String,
                                                  members: [LiveMatrixMemberRow]) -> String? {
        guard info.activeMembersCount <= 2 else { return nil }
        if let other = members.first(where: { $0.userID != ownUserID }) { return other.avatarURL }
        return info.heroes.first { $0.userId != ownUserID }?.avatarUrl
    }

    nonisolated private static func appBotAccountData(
        from room: Room
    ) async -> (hiddenAt: UInt64?, move: MobileLegacyAppBotMove?) {
        async let hidden = try? await room.accountDataRaw(eventType: MobileAppBotRoomAccountData.hiddenType)
        async let moved = try? await room.accountDataRaw(eventType: MobileAppBotRoomAccountData.legacyMovedType)
        return (MobileAppBotRoomAccountData.hiddenAt(eventJSON: await hidden),
                MobileAppBotRoomAccountData.legacyMove(eventJSON: await moved))
    }

    nonisolated fileprivate static func roomType(from room: Room) async -> String? {
        MobileRoomTypePolicy.roomType(createContentJSON: await roomCreate(from: room)?.contentJson)
    }

    nonisolated private static func roomCreate(from room: Room) async -> RoomStateEvent? {
        (try? await room.stateEvents(eventType: .roomCreate))?.first { $0.stateKey.isEmpty }
    }

    nonisolated private static func encrypted(_ state: EncryptionState) -> Bool? {
        switch state {
        case .encrypted: true
        case .notEncrypted: false
        case .unknown: nil
        }
    }

    private static let rosterTimelineConfiguration = TimelineConfiguration(
        focus: .live(hideThreadedEvents: false), filter: .all, internalIdPrefix: nil,
        dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false
    )

    nonisolated private static func nativeSummary(_ latest: LatestEventValue) -> RosterPreview.NativeSummary {
        func summary(timestamp: Timestamp, sender: String, own: Bool, profile: ProfileDetails,
                     content: TimelineItemContent, state: RowPreview.SendState, local: Bool)
            -> RosterPreview.NativeSummary {
            let preview = RowPreview.LatestEvent(
                text: text(from: content), content: previewContent(from: content),
                senderID: sender, senderName: senderName(from: profile, userID: sender),
                isOwn: own, isNotice: isNotice(content), isTextMessage: isTextMessage(content),
                sendState: state, timestamp: UInt64(timestamp))
            return .init(native: preview, local: local)
        }
        switch latest {
        case let .remote(timestamp, sender, own, profile, content):
            return summary(timestamp: timestamp, sender: sender, own: own, profile: profile,
                           content: content, state: .sent, local: false)
        case let .local(timestamp, sender, profile, content, state):
            let sendState: RowPreview.SendState = switch state {
            case .isSending: .sending
            case .cannotBeSent: .cannotBeSent
            case .hasBeenSent: .sent
            }
            return summary(timestamp: timestamp, sender: sender, own: true, profile: profile,
                           content: content, state: sendState, local: true)
        case .none, .remoteInvite:
            return .awaitingEvent
        }
    }

    nonisolated fileprivate static func rosterPreview(from items: [TimelineItem], encrypted: Bool?,
                                                      hitStart: Bool = false) -> RosterPreview.Window {
        var reachesStart = hitStart
        var redactedIDs = Set<String>()
        var events = [EventTimelineItem]()
        for item in items {
            guard let event = item.asEvent() else { continue }
            if case .state(stateKey: "", content: .roomCreate) = event.content { reachesStart = true }
            if event.eventTypeRaw == "m.room.redaction",
               let target = RosterPreview.redactionTarget(json: event.lazyProvider.debugInfo().originalJson) {
                redactedIDs.insert(target)
            }
            guard case let .msgLike(message) = event.content else { continue }
            if encrypted != false, case .red(code: .sentInClear) = event.lazyProvider.getShields(strict: false),
               !MobilePlaintextEventPolicy.shows(roomEncrypted: encrypted, sentInClear: true) {
                // Invalidate an earlier unshielded version as well as skipping the body.
                if let id = rosterEventID(event) { redactedIDs.insert(id) }
            } else if case .redacted = message.kind {
                redactedIDs.formUnion(RosterPreview.backingEventIDs(originalID: rosterEventID(event), latestEditJSON: nil))
            } else {
                events.append(event)
            }
        }
        return RosterPreview.Window(events: events, redactedIDs: redactedIDs, reachesStart: reachesStart,
                                    isLocalEcho: { !$0.isRemote }) { event in
            let content = previewContent(from: event.content)
            guard content != .none else { return nil }
            let edited = ItemMapper.content(event.content).isEdited
            let debug = event.lazyProvider.debugInfo()
            let sendState: RowPreview.SendState = switch event.localSendState {
            case .notSentYet: .sending
            case .sendingFailed: .cannotBeSent
            case .sent, nil: .sent
            }
            return RosterPreview.timelineCandidate(
                preview: .init(text: text(from: event.content), content: content,
                               senderID: event.sender, senderName: senderName(from: event.senderProfile, userID: event.sender),
                               isOwn: event.isOwn, isNotice: isNotice(event.content),
                               isTextMessage: isTextMessage(event.content),
                               sendState: sendState, timestamp: UInt64(event.timestamp)),
                original: debug.originalJson, latest: event.lazyProvider.latestJson(),
                backingEventIDs: RosterPreview.backingEventIDs(originalID: rosterEventID(event),
                                                               latestEditJSON: edited ? debug.latestEditJson : nil),
                local: !event.isRemote, shieldChecked: encrypted != false
            )
        }
    }

    nonisolated private static func rosterEventID(_ event: EventTimelineItem) -> String? {
        if case let .eventId(id) = event.eventOrTransactionId { return id }
        if case let .sent(id)? = event.localSendState { return id }
        return nil
    }

    nonisolated private static func senderName(from profile: ProfileDetails, userID: String) -> String? {
        guard case let .ready(displayName, _, _, _, _) = profile else { return nil }
        return MatrixPersonName.name(displayName, userID: userID)
    }

    nonisolated private static func isNotice(_ content: TimelineItemContent) -> Bool {
        guard case let .msgLike(msg) = content, case let .message(m) = msg.kind, case .notice = m.msgType else {
            return false
        }
        return true
    }

    nonisolated private static func isTextMessage(_ content: TimelineItemContent) -> Bool {
        guard case let .msgLike(msg) = content, case let .message(m) = msg.kind, case .text = m.msgType else {
            return false
        }
        return true
    }

    nonisolated private static func previewContent(from content: TimelineItemContent) -> RowPreview.Content {
        guard case let .msgLike(messageLike) = content else { return .none }
        switch messageLike.kind {
        case let .message(message):
            switch message.msgType {
            case let .text(v): return .text(v.body)
            case let .emote(v): return .text(v.body)
            case let .notice(v): return .text(v.body)
            case .image: return .image
            case let .file(v): return .file(name: v.filename)
            case .video: return .video
            case .audio: return .audio
            case let .location(v): return .text(v.description ?? v.body)
            case let .gallery(v): return .text(v.body)
            case let .other(type, body): return type == "io.atum.work_learning" ? .none : .text(body)
            }
        case .sticker: return .sticker
        case let .poll(question, _, _, _, _, _, _): return .text(question)
        case .redacted: return .redacted
        case .unableToDecrypt: return .undecryptable
        case .other, .liveLocation: return .none
        }
    }
}

private final class RosterTimelineSnapshot: TimelineListener {
    let continuation: AsyncStream<[TimelineItem]>.Continuation
    init(continuation: AsyncStream<[TimelineItem]>.Continuation) { self.continuation = continuation }

    static func read(_ timeline: Timeline) async -> [TimelineItem]? {
        let (stream, continuation) = AsyncStream<[TimelineItem]>.makeStream()
        let handle = await timeline.addListener(listener: RosterTimelineSnapshot(continuation: continuation))
        // The initial reset can arrive just after addListener returns.
        let timeout = Task {
            try? await Task.sleep(for: .seconds(2))
            continuation.finish()
        }
        defer { timeout.cancel(); continuation.finish(); handle.cancel() }
        return await stream.first(where: { _ in true })
    }

    func onUpdate(diff: [TimelineDiff]) {
        guard case let .reset(values)? = diff.first else { return }
        continuation.yield(values)
        continuation.finish()
    }
}

private func text(from content: TimelineItemContent) -> String? {
    guard case let .msgLike(msg) = content, case let .message(message) = msg.kind else { return nil }
    switch message.msgType {
    case .text, .notice: return message.body
    default: return nil
    }
}

// MARK: - Bot-room exit evidence

extension LiveMatrixSession: MobileRoomExitSession {}

extension LiveMatrixSession {
    func appBotMarkerState(roomID: String) async -> MobileBotRoomExitPolicy.MarkerState {
        await MobileBotRoomExitPolicy.MarkerState.probe(cached: {
            await self.hasCachedAppBotMarker(roomID: roomID)
        }, request: {
            let path = try self.captureRoomPath(roomID) + "/state/" + MobileAppBotRoomPolicy.markerEventType
            return try await self.homeserverRequest(path: path, timeout: 5).status
        })
    }

    func hasCachedAppBotMarker(roomID: String) async -> Bool {
        guard let room = try? room(id: roomID),
              let events = try? await room.stateEvents(
                  eventType: stateEventTypeFromString(s: MobileAppBotRoomPolicy.markerEventType)) else { return false }
        return events.contains { $0.stateKey.isEmpty }
    }

    func exitMembershipIsCurrent(roomID: String, count: UInt64) -> Bool {
        guard let room = try? room(id: roomID) else { return false }
        return room.membership() == .joined && room.activeMembersCount() == count
    }

    func loadedOtherMembers(roomID: String) async -> [String]? {
        do {
            try runtime.requireCurrent()
            let room = try room(id: roomID)
            let own = room.ownUserId()
            let members = try await Self.cachedMembers(from: room, synchronize: true, includeInvited: true)
            try runtime.requireCurrent()
            guard room.membership() == .joined,
                  let complete = LiveMatrixRoomRow.completeMembers(
                      members, ownUserID: own, memberCount: room.activeMembersCount()) else { return nil }
            return complete.map(\.userID).filter { $0 != own }
        } catch { return nil }
    }
}
