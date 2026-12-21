import Foundation
import AtumChat
import AtumNativeAPI
import MatrixRustSDK
import Observation

/// SDK-neutral room data for the live roster.
struct LiveMatrixRoomRow: Equatable, Identifiable, Sendable {
    let roomID: String
    let displayName: String
    let avatarURL: String?
    /// The other member's Matrix profile photo, when the room itself has no
    /// avatar. A one-to-one room carries no room avatar, so this is what makes
    /// a person's face appear instead of a letter.
    var heroAvatarURL: String? = nil
    var latestText: String?
    /// The newest event is a delivery-outcome notice, deliberately kept out
    /// of the preview. Home keeps the last real message line instead.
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
    /// Server time of the latest event, used only to bring back a hidden room
    /// when a newer message arrives.
    var latestTimestamp: UInt64?
    var unreadCount: UInt64
    var notificationCount: UInt64
    var highlightCount: UInt64
    let isMarkedUnread: Bool
    let isFavourite: Bool
    let isMuted: Bool
    let isDirect: Bool
    /// Other joined/invited members from SDK state; excludes this account to
    /// preserve existing agent/app identity classification contracts.
    var memberUserIDs: [String]
    /// Other joined/invited members seen while the member list is still
    /// incomplete (a partial cache read plus the room's heroes); empty once
    /// `membersConfirmed`. Only creation recovery reads it, as a sample that
    /// must contain no one outside the expected participants.
    var sampledMemberUserIDs: [String] = []
    /// Joined plus invited count from SDK room info, including named rooms.
    let memberCount: UInt64
    /// The custom room type from cached `m.room.create` state, when present.
    /// The SDK room-list service already requests that state event.
    var roomType: String?
    /// Distinguishes a room with an untyped create event from missing create state.
    var hasCreateState = true
    /// From the SDK's room info: true with encryption, false without, nil
    /// while the SDK does not know yet. 0.20 agent and bot rooms are false.
    var isEncrypted: Bool?
    /// When the person deleted this official bot chat on the desktop
    /// (`io.atum.app_bot.hidden`, read through the SDK's cached raw room
    /// account data). Read-only: the phone's own Delete chat stays local.
    var appBotHiddenAt: UInt64? = nil
    /// The desktop's "moved" note on a retired official bot chat
    /// (`io.atum.app_bot.legacy_moved`); such a room is never that bot's chat.
    var legacyAppBotMove: MobileLegacyAppBotMove? = nil
    /// SDK profile records for people lists; room titles never rename members.
    var memberProfiles: [LiveMatrixMemberRow] = []
    /// The standard `m.lowpriority` tag, from the SDK's room info.
    var isLowPriority: Bool = false
    /// Matrix's explicit pin order, shared with the desktop.
    var favouriteOrder: Double? = nil
    /// The room's `m.room.topic`, from the SDK's room info.
    var topic: String? = nil
    /// HC-7: your own name for this chat (`io.atum.title`, desktop's private
    /// Rename). It goes before the room's own name, as on desktop.
    var privateTitle: String? = nil
    /// True only when the complete local member list has been read for
    /// this membership count. An empty/incomplete cache is still unknown.
    var membersConfirmed = false
    var membersCurrent = false
    /// True when the room carries the retired `io.atum.capture_room` state event.
    var isCaptureRoom = false

    var id: String { roomID }

    mutating func applyRosterPreview(_ result: RosterPreview.Resolution) {
        setRosterPreview(result.preview)
        previewState = result.state
        previewIdentity = result.entry?.identity
        localPreviewFallbackState = result.entry?.isLocalEcho == true ? result.stateWithoutLocalEcho : nil
        latestWasDeliveryNotice = result.latestWasDeliveryNotice
        if result.suppressedUnread > 0 {
            unreadCount -= min(unreadCount, result.suppressedUnread)
            // Ordinary m.notice is non-notifying. Preserve real notifications
            // while bounding badges by the remaining visible unread events.
            notificationCount = min(notificationCount, unreadCount)
            highlightCount = min(highlightCount, unreadCount)
        }
    }

    private mutating func setRosterPreview(_ preview: RowPreview.LatestEvent) {
        latestText = preview.text
        latestPreviewContent = preview.content
        latestSenderID = preview.senderID
        latestSenderName = preview.senderName
        latestIsOwn = preview.isOwn
        latestIsNotice = preview.isNotice
        latestSendState = preview.sendState
        latestTimestamp = preview.timestamp
    }

    func conversationCandidates(ownUserID: String) -> [String] {
        MobileAgentRoomPolicy.candidateUserIDs(
            memberCount: memberCount, heroes: memberUserIDs, latestSenderID: provisionalPeer(ownUserID: ownUserID))
    }

    func provisionalPeer(ownUserID: String) -> String? {
        membersConfirmed || latestIsOwn || latestSenderID == ownUserID ? nil : latestSenderID
    }

    /// Other members known from an incomplete member read and the heroes,
    /// sorted and without this account.
    static func sampledMembers(read: [LiveMatrixMemberRow]?, heroes: [String],
                               ownUserID: String) -> [String] {
        Set((read ?? []).map(\.userID) + heroes).subtracting([ownUserID]).sorted()
    }

    static func completeMembers(_ read: [LiveMatrixMemberRow]?, ownUserID: String,
                                memberCount: UInt64) -> [LiveMatrixMemberRow]? {
        if let read, UInt64(read.count) == memberCount, read.contains(where: { $0.userID == ownUserID }) {
            return read.sorted { $0.userID < $1.userID }
        }
        return nil
    }

    mutating func retainConfirmedMembers(from previous: Self?) {
        guard !membersConfirmed, let previous, previous.membersConfirmed,
              previous.roomID == roomID, previous.memberCount == memberCount else { return }
        memberUserIDs = previous.memberUserIDs
        // The fresh partial sample stays: it may show a member the retained
        // roster no longer reflects.
        memberProfiles = previous.memberProfiles
        heroAvatarURL = previous.heroAvatarURL
        membersConfirmed = true
    }

    mutating func retainRoomMetadata(from previous: Self?) {
        retainConfirmedMembers(from: previous)
        if !hasCreateState, let previous, previous.hasCreateState {
            roomType = previous.roomType
            hasCreateState = true
        }
        if isEncrypted == nil { isEncrypted = previous?.isEncrypted }
        if previous?.isCaptureRoom == true { isCaptureRoom = true }
    }
}

/// What the chat's side panel reads when it opens (M2), SDK-neutral.
/// Every field comes from the SDK's local store; none starts a sync.
struct LiveMatrixPanelDetails: Equatable, Sendable {
    struct Member: Equatable, Sendable {
        let userID: String
        let displayName: String
        let avatarURL: String?
        /// A creator's unlimited power (room version 12) reads as `Int64.max`.
        let power: Int64
        let membership: ChatMemberModeration.Membership
    }

    /// The `m.room.create` event's server time, in milliseconds.
    let createdAt: UInt64?
    let ownPower: Int64?
    let kickLevel: Int64?
    let banLevel: Int64?
    let members: [Member]
    let ignoredUserIDs: Set<String>
}

/// A room this account is invited to. The inviter is carried so the app can
/// accept invites from its own agents and bots and nothing else, and the
/// encryption state so a bot's invitation to a plain room can be chosen as
/// its chat (`MobileAppBotRoomPolicy.chooseChat`).
struct LiveMatrixInvite: Equatable, Sendable {
    let roomID: String
    let inviterID: String?
    let displayName: String?
    let inviterDisplayName: String?
    let latestTimestamp: UInt64?
    /// From the SDK's room info: nil while it does not know.
    var isEncrypted: Bool? = nil
    /// The custom room type from stripped `m.room.create` state, when present.
    var roomType: String? = nil
    var avatarURL: String? = nil
    var isDirect: Bool = false
    /// The inviter's own avatar from SDK member state, for the invite preview.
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

/// Display-safe joined member data for S2's chat info sheet. SDK member
/// objects never cross the session adapter boundary.
struct LiveMatrixMemberRow: Equatable, Identifiable, Sendable {
    let userID: String
    let displayName: String
    let avatarURL: String?

    var id: String { userID }
}

/// Classified outcome of a Matrix direct-room or group creation attempt.
/// Separates confirmed creation, definite refusal/pre-dispatch failure (safe to
/// retry immediately), and post-dispatch ambiguous transport outcomes (which
/// need bounded sync observation before retrying so a duplicate room is not
/// forked).
enum RoomCreationOutcome: Equatable, Sendable {
    case created(String)
    case definiteFailure
    case ambiguousFailure

    var roomID: String? {
        if case let .created(roomID) = self { return roomID }
        return nil
    }
}

/// Pure classifier separating pre-dispatch or homeserver-refused creation
/// errors from ambiguous post-dispatch transport failures.
enum RoomCreationFailureClassifier {
    /// Returns `true` whenever `createRoom` was never dispatched (pre-dispatch
    /// guard/sync/read failure or cancellation) OR when a dispatched `createRoom`
    /// returned a definite homeserver/adapter/security refusal. Returns `false`
    /// only for post-dispatch ambiguous transport errors (`ClientError.Generic`
    /// or unknown timeout/error).
    static func isDefinite(_ error: Error, dispatchedCreateRoom: Bool) -> Bool {
        if !dispatchedCreateRoom { return true }
        if case .MatrixApi = error as? ClientError { return true }
        if error is MatrixSecurityFailure || error is LiveMatrixAdapterFailure { return true }
        return false
    }

    static func outcome(for error: Error, dispatchedCreateRoom: Bool) -> RoomCreationOutcome {
        isDefinite(error, dispatchedCreateRoom: dispatchedCreateRoom) ? .definiteFailure : .ambiguousFailure
    }
}

/// How a single-flight attempt ended: with an outcome every waiter shares, or
/// stopped by its own (cancelled or stale) caller before `createRoom` was
/// dispatched, which says nothing about the waiters.
enum RoomCreationFlightResolution: Equatable, Sendable {
    case settled(RoomCreationOutcome)
    case stoppedBeforeDispatch
}

/// Single-flight deduplicator for in-flight room creation attempts. Overlapping
/// callers share one attempt while it runs, and the entry is cleared as soon as
/// it settles so failed attempts are never permanently cached.
///
/// The first caller runs the operation inline, in its own task, so its
/// cancellation reaches the operation's pre-dispatch checks; later callers
/// wait for that caller's outcome. A caller that is already cancelled (or not
/// current) neither starts nor joins an attempt. When a leader stops before
/// dispatch, a waiter that is still live becomes the next leader and runs its
/// own operation, so one caller's cancellation never fails another's create.
@MainActor
final class RoomCreationSingleFlight<Key: Hashable & Sendable> {
    @MainActor
    private final class Attempt {
        var waiters: [CheckedContinuation<RoomCreationFlightResolution, Never>] = []
    }

    private var inFlight: [Key: Attempt] = [:]
    /// Called on the main actor as soon as a caller joins another caller's
    /// attempt (tests use it as a deterministic handshake).
    private let onWaiterEnqueued: (@MainActor (Key) -> Void)?

    init(onWaiterEnqueued: (@MainActor (Key) -> Void)? = nil) {
        self.onWaiterEnqueued = onWaiterEnqueued
    }

    var activeCount: Int { inFlight.count }

    /// An operation that always settles (it cannot stop before dispatch).
    func run(
        key: Key,
        operation: @MainActor () async -> RoomCreationOutcome
    ) async -> RoomCreationOutcome {
        await run(key: key, isCurrent: { true }) { .settled(await operation()) }
    }

    func run(
        key: Key,
        isCurrent: @MainActor () -> Bool,
        resolving operation: @MainActor () async -> RoomCreationFlightResolution
    ) async -> RoomCreationOutcome {
        while true {
            guard !Task.isCancelled, isCurrent() else { return .definiteFailure }
            if let pending = inFlight[key] {
                let resolution = await withCheckedContinuation { continuation in
                    pending.waiters.append(continuation)
                    onWaiterEnqueued?(key)
                }
                if case let .settled(outcome) = resolution { return outcome }
                continue  // the leader stopped before dispatch: lead if still live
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

    func reset() {
        inFlight.removeAll()
    }
}

/// Bridges a caller's cancellation into a shared, unstructured creation task.
/// The private DM and group paths keep their task in a map so a retry joins
/// the same attempt instead of creating twice; the caller that started the
/// attempt cancels it when that caller is cancelled, so the task's own
/// `Task.checkCancellation()` right before `createRoom` stops the create and
/// its invites. A joining caller never cancels another caller's attempt.
enum RoomCreationCancellation {
    static func value<Value: Sendable>(
        of task: Task<Value, Error>, cancelsWithCaller: Bool
    ) async throws -> Value {
        guard cancelsWithCaller else { return try await task.value }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

enum LiveMatrixSessionError: Equatable, Sendable {
    case currentSessionInvalid
    case startupFailed
    case offline
    case roomUnavailable
    case timelineUnavailable
    case sendUnavailable
    case callbackFailed
}

/// Read-only roster rows and preview evidence for a same-account replacement.
/// An open chat lives in its own
/// `LiveConversationStore`, which keeps its rows and reattaches to the
/// replacement session's room (`onSessionReady`).
struct LiveMatrixSessionDisplaySnapshot: Equatable, Sendable {
    let rooms: [LiveMatrixRoomRow]
    let previews: RosterPreview
}

enum LiveMatrixRosterProvenance {
    case awaitingCache, sdkCache, synced
}

/// Main-actor bridge between the one custody-checked Matrix client and SwiftUI:
/// the room list and invites, with sync, send-queue wake-ups and the app's
/// lifecycle in this session's `SessionLifecycle` (WS3, plan §2.8). Open chats
/// own their timelines (`ios/App/Chat`); the SDK owns encrypted stores, local
/// echo and its send queue.
@MainActor
@Observable
final class LiveMatrixSession {
    private(set) var rooms = [LiveMatrixRoomRow]()
    private(set) var invites = [LiveMatrixInvite]()
    /// Called on the main actor whenever the invite list changes.
    var onInvitesChanged: (([LiveMatrixInvite]) -> Void)?
    /// Called after a local or synced joined-room publication. Destructive
    /// reconciliation must also check `roomRosterProvenance`.
    var onRoomsChanged: (([LiveMatrixRoomRow]) -> Void)?
    var onRoomMutationAcknowledged: ((String) -> Void)?
    /// Called on the main actor when an SDK update finds the custody ticket
    /// no longer current (normally: the 300 s access token expired). The
    /// update is still dropped; the owner of the runtime decides whether to
    /// renew it.
    var onSessionInvalid: (() -> Void)?
    var onRosterAuthorizationWithdrawn: (() -> Void)?
    private(set) var rosterAuthorizationWithdrawn = false
    /// Called on the main actor each time the session is established (start,
    /// restart after a failed sync): the room list is ready, so an open chat
    /// can attach to its room.
    var onSessionReady: (() -> Void)?
    /// Called on the main actor when sync comes back after being offline or
    /// failed (offline mode, §2.8). `SessionLifecycle` already wakes every
    /// send queue then; the app uses it to resume an open chat's paging.
    var onSyncRecovered: (() -> Void)?
    /// Called on the main actor whenever `isSyncHealthy` transitions between
    /// healthy online sync and offline/degraded/recovering state.
    var onSyncHealthChanged: ((Bool) -> Void)?
    /// Called on the main actor on each return from the background (B30:
    /// agents, apps, Store and wallet refresh then).
    var onForegroundReturn: (() -> Void)?
    /// R19 consent round 2 (F2): the app's answer to which send queues a
    /// session start, foreground or sync recovery may wake.
    var sendQueueWakeScope: (@MainActor (_ readsServer: Bool) async -> SendQueueWakeScope)?
    /// Called once this session's room-list state machine reports that the
    /// first rooms have synced (`RoomListServiceState.settingUp`). The first
    /// run and the app-shortcut projection use it because global account data
    /// before this point may only be an empty local store, not an
    /// authoritative missing record.
    var onInitialSyncCompleted: (() -> Void)?
    /// True after the first rooms have synced in this session epoch. Latches
    /// for the epoch; a replacement session starts false again.
    private(set) var hasCompletedInitialSync = false
    /// During replacement, the display snapshot can still hold old rooms.
    var hasPublishedRooms: Bool { roomRosterProvenance != .awaitingCache }
    /// The latest room publication this epoch; it advances with each one.
    private(set) var roomPublication: UInt64 = 0
    private(set) var roomRosterProvenance = LiveMatrixRosterProvenance.awaitingCache
    /// Sync, send queues and the scene phase for this session (B9, B30): the
    /// quiet connection glyph reads it. Nil until the session is established
    /// and after it is torn down.
    private(set) var lifecycle: SessionLifecycle?
    private(set) var isLoadingRooms = false
    private(set) var error: LiveMatrixSessionError?

    let sharedCollectionsRegistry = SharedCollectionsRegistry()
    /// Session-scoped homeserver capability caches (dropped on account switch / renewal).
    var cachedMSC4133ProfilePrefix: String?
    var cachedMaxMediaUploadSize: UInt64?
    /// Internal for the company notes-to-self glue (`CompanyWorkspaceModel.swift`).
    let runtime: MatrixLiveRuntime
    let avatarThumbnailScope: MatrixAvatarThumbnailCache.Scope
    private var syncService: SyncService?
    private var roomList: RoomList?
    @ObservationIgnored private let roomLookObservation = RoomLookObservation()
    private var roomEntries: RoomListEntriesWithDynamicAdaptersResult?
    private var roomEntriesController: RoomListDynamicEntriesController?
    private var roomEntriesStream: TaskHandle?
    /// REQ-APPLE-INTEGRATIONS-01: the account's Apple engine (nil while the
    /// feature gate is off) and this epoch's to-device bridge.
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
    /// M1 (plan §3.1): presentation-only cache of the `io.atum.company_private_cos`
    /// marker for open rooms whose platform binding is absent or unavailable.
    @ObservationIgnored private var presentationBotDMClaims = [String: PersonalChatCompanyClaim]()
    @ObservationIgnored private var presentationBotDMClaimEpoch: UInt64 = 0
    private(set) var presentationBotDMClaimRevision: UInt64 = 0

    init(runtime: MatrixLiveRuntime,
         avatarThumbnailScope: MatrixAvatarThumbnailCache.Scope,
         displaySnapshot: LiveMatrixSessionDisplaySnapshot? = nil,
         cachedRoster: [ChatListSnapshot.Room] = []) {
        self.runtime = runtime
        self.avatarThumbnailScope = avatarThumbnailScope
        if let displaySnapshot {
            rooms = displaySnapshot.rooms
            rosterPreviews = displaySnapshot.previews
        }
        for row in cachedRoster {
            guard row.kind != .invitation, let roomID = row.previewRoomKey, roomID.hasPrefix("!") else { continue }
            if cachedRosterRoomIDs.insert(roomID).inserted {
                cachedRosterOrder.append(roomID)
            }
            guard !row.hasOwnFirstRunGreetingSeedPreview(accountID: runtime.ticket.session.userID) else { continue }
            if let identity = row.previewIdentity {
                rosterPreviews.restoreCachedIdentity(identity, for: roomID)
            } else if row.hasSemanticPreview, row.latestEventAt != nil {
                // Legacy display snapshots can prove a preview existed, but
                // cannot prove it is unrelated to a later room redaction.
                rosterPreviews.restoreCachedIdentity(.init(senderID: nil, backingEventIDs: []), for: roomID)
            }
        }
    }

    /// A display-only snapshot for a replacement session. In particular, this
    /// excludes SDK objects, listeners, and send authority.
    var displaySnapshot: LiveMatrixSessionDisplaySnapshot {
        LiveMatrixSessionDisplaySnapshot(rooms: rooms, previews: rosterPreviewEvidence)
    }

    var rosterPreviewEvidence: RosterPreview { roomListener?.previewSnapshot() ?? rosterPreviews }

    /// True once the session is established: an open chat can attach to its
    /// room. Offline still counts: the timeline shows the SDK's cache and
    /// sends wait in its queue (B9).
    var isReady: Bool { syncService != nil && roomList != nil }

    /// True only while sync is actively running without a transport or session
    /// error and the room list is synced (not offline, degraded, or recovering).
    var isSyncHealthy: Bool {
        isReady && error == nil && lifecycle?.syncState == .running && roomListIsSyncing
    }

    func cancelPushRoomObservation() {
        pushRemoteEchoTask?.cancel()
        pushRemoteEchoTask = nil
    }

    /// The pinned `awaitRoomRemoteEcho` loops until the room syncs, and its
    /// UniFFI future ignores Swift cancellation. Use the SDK's cancellable
    /// per-room signal instead, including the invite -> joined transition.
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
            let timeout = Task {
                try? await Task.sleep(for: .seconds(10))
                signal.finish()
            }
            defer { timeout.cancel(); handle.cancel() }
            signal.yield() // close the getRoom/subscription race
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

    /// A joined room of this session, for a chat to open its own timeline.
    func room(id roomID: String) throws -> Room {
        try runtime.requireCurrent()
        if let roomList, let room = try? roomList.room(roomId: roomID) { return room }
        guard let room = try runtime.client.getRoom(roomId: roomID) else { throw LiveMatrixAdapterFailure.unavailable }
        return room
    }

    /// Local admission for a presentation already classified as personal.
    /// The SDK's current joined membership is required even on a cache hit.
    func cachedJoinedRoomRow(_ roomID: String) -> LiveMatrixRoomRow? {
        guard roomMembership(roomID) == .joined else { return nil }
        return rooms.first { $0.roomID == roomID }
    }

    /// Await the current joined room's first SDK projection, without waiting
    /// for SyncService or the network. The epoch fences callbacks on teardown.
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
        await conversation.attach(room: room) { [weak self] in
            guard let self, self.sessionEpoch == epoch, self.error != .currentSessionInvalid, isCurrent()
            else { return false }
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

    /// Native directory transport. HomePeopleSearch bounds free text before
    /// this call and can also pass a resolved Matrix ID for profile enrichment.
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

    /// Creates one ordinary, unencrypted direct conversation with shared
    /// history, matching desktop 0.20. The SDK performs the authoritative
    /// Matrix create/invite; Home still waits for the room-list echo before it
    /// opens anything. `m.direct` is presentation metadata only, written best
    /// effort after creation and never used as membership authority.
    ///
    /// Deduplicates overlapping callers while in flight and clears the entry
    /// once settled so a failed attempt is never permanently cached.
    ///
    /// `reuseExisting: false` skips the reuse lookup and always creates a new
    /// room: the platform-arbitrated bot start asks for a room this device
    /// makes, never an older DM that arbitration might later leave.
    ///
    /// `isCurrent` fences the caller that starts the attempt: once it reports
    /// false (or the task is cancelled), nothing further is dispatched.
    ///
    /// `onDispatchCreateRoom` runs right before `createRoom` is sent, and
    /// `onRoomCreated` right after it returns (before `m.direct` is written),
    /// so the caller learns of the room at the earliest moment it can exist.
    func createDirectRoom(inviting target: NativeMatrixUser,
                          reuseExisting: Bool = true,
                          isCurrent: @escaping @MainActor () -> Bool = { true },
                          onDispatchCreateRoom: (@MainActor () -> Void)? = nil,
                          onRoomCreated: (@MainActor (String) -> Void)? = nil) async -> RoomCreationOutcome {
        let key = reuseExisting ? target.rawValue : target.rawValue + "\nfresh"
        return await directCreations.run(key: key, isCurrent: isCurrent) {
            await self.runDirectRoomCreation(inviting: target, reuseExisting: reuseExisting, isCurrent: isCurrent,
                                             onDispatchCreateRoom: onDispatchCreateRoom,
                                             onRoomCreated: onRoomCreated)
        }
    }

    /// Every room ID this session knows: the published room list plus all
    /// rooms in the SDK store, whether or not the list has paged them in or
    /// their membership has loaded. Creation recovery uses it as the
    /// baseline of rooms that existed before an attempt.
    func knownRoomIDs() -> Set<String> {
        let listed = Set(rooms.map(\.roomID))
        guard (try? runtime.requireCurrent()) != nil else { return listed }
        return listed.union(runtime.client.rooms().map { $0.id() })
    }

    /// A cancelled or stale caller that stops before `createRoom` is reported
    /// as `.stoppedBeforeDispatch`, so a live waiter can take over.
    private func runDirectRoomCreation(inviting target: NativeMatrixUser,
                                       reuseExisting: Bool,
                                       isCurrent: @escaping @MainActor () -> Bool = { true },
                                       onDispatchCreateRoom: (@MainActor () -> Void)? = nil,
                                       onRoomCreated: (@MainActor (String) -> Void)? = nil)
        async -> RoomCreationFlightResolution {
        var dispatchedCreateRoom = false
        do {
            let roomID = try await reuseOrCreateDirectRoom(
                inviting: target,
                reuseExisting: reuseExisting,
                isCurrent: isCurrent,
                onDispatchCreateRoom: {
                    dispatchedCreateRoom = true
                    onDispatchCreateRoom?()
                },
                onRoomCreated: onRoomCreated
            )
            return .settled(.created(roomID))
        } catch {
            if error is CancellationError && !dispatchedCreateRoom { return .stoppedBeforeDispatch }
            return .settled(RoomCreationFailureClassifier.outcome(
                for: error,
                dispatchedCreateRoom: dispatchedCreateRoom
            ))
        }
    }

    private struct PrivateDirectCreation {
        let id: UUID
        let task: Task<String, Error>
    }

    /// An explicit Private selection can reuse a private DM with this person.
    /// An existing plain DM remains a separate conversation.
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
                var dispatchedCreateRoom = false
                do {
                    return try await self.reuseOrCreateDirectRoom(
                        inviting: target,
                        encrypted: true,
                        onDispatchCreateRoom: { dispatchedCreateRoom = true }
                    )
                } catch {
                    // Clear pre-dispatch and definite homeserver refusals so
                    // retries are not permanently latched; retain only
                    // ambiguous post-dispatch outcomes to prevent duplicating
                    // an encrypted room.
                    if RoomCreationFailureClassifier.isDefinite(
                        error, dispatchedCreateRoom: dispatchedCreateRoom
                    ), self.privateDirectCreations[target]?.id == attemptID {
                        self.privateDirectCreations[target] = nil
                    }
                    throw error
                }
            }
            privateDirectCreations[target] = PrivateDirectCreation(id: attemptID, task: task)
        }
        let roomID: String
        do {
            roomID = try await RoomCreationCancellation.value(of: task, cancelsWithCaller: ownsAttempt)
        } catch let error as MatrixSecurityFailure {
            throw error
        } catch {
            throw MatrixSecurityFailure.roomUnavailable
        }
        try await requirePrivateCreation()
        return roomID
    }

    private func reuseOrCreateDirectRoom(inviting target: NativeMatrixUser,
                                         encrypted: Bool = false,
                                         reuseExisting: Bool = true,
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
        let request = PrivatePeopleChat.parameters(
            name: nil, isDirect: true, targets: [target], encrypted: encrypted
        )
        // An already-cancelled or stale caller never sends the create (or its invites).
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        onDispatchCreateRoom?()
        let roomID = try await runtime.client.createRoom(request: request)
        try runtime.requireCurrent()
        // Report the room before `m.direct` is written (that write suspends).
        onRoomCreated?(roomID)
        if !Task.isCancelled && isCurrent() {
            try? await rememberDirectRoom(roomID, for: target.rawValue, isCurrent: isCurrent)
        }
        // A runtime retired while `m.direct` was written never hands back a
        // room as if it were still current.
        try runtime.requireCurrent()
        return roomID
    }

    /// Authoritative homeserver read of global account data via the pinned SDK's
    /// `Room.fetchGlobalAccountDataRaw` bridge (or authenticated homeserver GET
    /// when no joined room exists yet). Never falls back to stale local cache.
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
        // m.direct is a candidate index, never membership authority.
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
                // A newly created DM can precede the local room sync.
                throw LiveMatrixAdapterFailure.unavailable
            }
            let info = try await room.roomInfo()
            guard info.membership == .joined, !info.isSpace,
                  info.activeMembersCount <= 2 else { continue }
            if encrypted {
                // Unknown can't authorize reuse or a duplicate creation.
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

    /// A chat with a catalog app bot in the desktop's recipe (`openAppBotDm`): an
    /// ordinary plain direct room that invites the bot, then the bot-chat room
    /// marker and the per-app account pointer, written (with bounded retries)
    /// before this returns, so before anything can be sent into the room. They
    /// are how another device recognises the room; a record that still fails is
    /// logged and does not block the chat. This narrows the window for a second
    /// room on another device but does not close it: only the platform's
    /// canonical-room arbitration will. Callers create at most once per bot and
    /// session.
    ///
    /// `isCurrent` fences the caller: once it reports false (or the task is
    /// cancelled) nothing further is dispatched and nil is returned.
    ///
    /// Returns the create's classified outcome so the caller can tell a room
    /// that may exist (`.ambiguousFailure`) from no room at all.
    ///
    /// `onCreated` runs on the main actor as soon as the room exists, before
    /// the records are written (which can take a while with retries), so a
    /// retry in that window finds the room instead of creating a second one.
    /// `onRecordsWritten` runs only when both records were written. A retired
    /// Matrix runtime never reports a room through `onCreated`; a superseded
    /// caller on the same runtime still does, so the room is never forgotten.
    func createAppBotChat(appID: String, bot: NativeMatrixUser,
                          isCurrent: @escaping @MainActor () -> Bool = { true },
                          onCreated: (@MainActor (String) -> Void)? = nil,
                          onRecordsWritten: (@MainActor (String) -> Void)? = nil,
                          onDispatchCreateRoom: (@MainActor () -> Void)? = nil) async -> RoomCreationOutcome {
        guard !Task.isCancelled, isCurrent() else { return .definiteFailure }
        // Always a fresh plain direct room, as `createPlainChat` does: the
        // existing-chat step already checked the eligible local and pointer
        // rooms, and generic DM reuse (`reusableDirectRoom`: `m.direct` and
        // `HomeAddFriendPolicy.existingRoomID`) does not reject encrypted or
        // retired bot rooms. `onCreated` also runs as `onRoomCreated` the
        // moment `createRoom` returns, and again below (idempotent).
        let outcome = await createDirectRoom(inviting: bot, reuseExisting: false, isCurrent: isCurrent,
                                             onDispatchCreateRoom: onDispatchCreateRoom,
                                             onRoomCreated: onCreated)
        guard case let .created(roomID) = outcome else { return outcome }
        guard (try? runtime.requireCurrent()) != nil else { return outcome }
        onCreated?(roomID)
        guard !Task.isCancelled, isCurrent() else { return .created(roomID) }
        if await writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot, isCurrent: isCurrent) {
            onRecordsWritten?(roomID)
        }
        return .created(roomID)
    }

    /// The marker and pointer of a bot chat, with bounded retries. A record that
    /// still fails is logged (a closed code) and does not block the chat.
    /// Once `isCurrent` reports false (or the task is cancelled), each writer
    /// call throws `CancellationError`, which ends `AppBotChatRecipe.finalize`
    /// at once: no retry and no pointer write. True only when both records
    /// were written and the caller and session are still current.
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

    /// Leaves a joined room this device made and lost to the platform's choice.
    func leave(roomID: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            try await room.leave()
            try runtime.requireCurrent()
            rosterLeaveConfirmed(roomID)
            return true
        } catch {
            return false
        }
    }

    /// "Delete chat" (leave, then forget) or "Leave group" (leave) from a
    /// person's chat or a group (`ChatExitPolicy`). Others keep their copy.
    func exit(roomID: String, forget: Bool) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            try await room.leave()
            try runtime.requireCurrent()
            rosterLeaveConfirmed(roomID)
            if forget {
                try await room.forget()
                try runtime.requireCurrent()
            }
            return true
        } catch {
            return false
        }
    }

    /// App Review 1.2 (W4 M3b): report a whole room, an outside visitor's chat,
    /// to the homeserver's moderators. The reason is a fixed category token.
    func reportRoom(roomID: String, reason: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID), room.membership() == .joined else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            try await room.reportRoom(reason: reason)
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    /// Matrix ignore (`m.ignored_user_list`): their messages and invites stop
    /// reaching this account, and they are not told.
    func setIgnored(userID: String, ignored: Bool) async -> Bool {
        do {
            try runtime.requireCurrent()
            if ignored {
                try await runtime.client.ignoreUser(userId: userID)
            } else {
                try await runtime.client.unignoreUser(userId: userID)
            }
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    /// Ignored people with their profile names (a failed profile read keeps
    /// the person, unnamed).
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
        } catch {
            return nil
        }
    }

    /// A Founder room created by this phone lost the authoritative marker
    /// race and has no message from this account. Match desktop: leave, then
    /// forget. Any ambiguity returns false so the caller hides instead.
    func leaveAndForgetFounderRoom(roomID: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            try await room.leave()
            try runtime.requireCurrent()
            try await room.forget()
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    @MainActor private struct AppBotChatRecords: AppBotChatWriter {
        let session: LiveMatrixSession
        let appID: String
        let isCurrent: @MainActor () -> Bool

        /// Throws `CancellationError` (never retried by the recipe) when the
        /// caller is no longer current or the task was cancelled.
        private func requireCaller() throws {
            guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        }

        /// An SDK error that arrives after the caller went stale is reported
        /// as `CancellationError` too, so the recipe neither backs off nor
        /// retries nor moves on to the pointer.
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
            } catch {
                try requireCaller()
                throw error
            }
            try requireCaller()
            try session.runtime.requireCurrent()
        }

        func writePointer(content: String) async throws {
            try requireCaller()
            try session.runtime.requireCurrent()
            do {
                try await session.runtime.client.setAccountData(
                    eventType: MobileAppBotRoomPolicy.pointerEventType(appID: appID), content: content)
            } catch {
                try requireCaller()
                throw error
            }
            try requireCaller()
            try session.runtime.requireCurrent()
        }
    }

    /// Joins a room this phone knows by ID: a no-op when already joined, the
    /// invitation when it is invited, else a join by room ID (a room another
    /// device made, named by the account pointer, that has not synced here yet).
    /// False when the person cannot join it, for example a room they left.
    /// `isCurrent` fences the caller: false (or a cancelled task) stops the
    /// join before it is dispatched and reports failure.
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
        } catch {
            return false
        }
    }

    /// Creates an ordinary people group. Assistant membership stays outside
    /// this path until a non-Mac join authority is available; callers expose
    /// only candidates they can complete. Like desktop 0.20, the room is
    /// private, plain and shares earlier history with people added later.
    ///
    /// Deduplicates overlapping callers by group fingerprint while in flight
    /// and clears the entry once settled so failed tasks are never cached.
    func createGroup(name: String, inviting targets: [NativeMatrixUser]) async -> RoomCreationOutcome {
        guard !name.isEmpty, name.unicodeScalars.count <= 200,
              targets.count <= HomeGroupPolicy.maximumInvites,
              Set(targets.map(\.rawValue)).count == targets.count else { return .definiteFailure }
        let key = name + "\n" + targets.map(\.rawValue).sorted().joined(separator: "\n")
        return await groupCreations.run(key: key) {
            await self.runGroupCreation(name: name, inviting: targets)
        }
    }

    private func runGroupCreation(name: String, inviting targets: [NativeMatrixUser]) async -> RoomCreationOutcome {
        var dispatchedCreateRoom = false
        do {
            try runtime.requireCurrent()
            let request = PrivatePeopleChat.parameters(
                name: name, isDirect: false, targets: targets
            )
            // An already-cancelled caller never sends the create (or its invites).
            try Task.checkCancellation()
            dispatchedCreateRoom = true
            let roomID = try await runtime.client.createRoom(request: request)
            try runtime.requireCurrent()
            return .created(roomID)
        } catch {
            return RoomCreationFailureClassifier.outcome(
                for: error,
                dispatchedCreateRoom: dispatchedCreateRoom
            )
        }
    }

    private struct PrivateGroupCreation {
        let id: UUID
        let name: String
        let targets: Set<NativeMatrixUser>
        let task: Task<String, Error>
    }

    /// Keep the same request ID when retrying a particular creation. Each
    /// lookup must correspond to the selected participant's exact MXID.
    /// A roster label or an unclassified invitee carries no creation authority.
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
                var dispatchedCreateRoom = false
                do {
                    try await self.requirePrivateCreation()
                    let request = PrivatePeopleChat.parameters(
                        name: name, isDirect: false, targets: targets, encrypted: true
                    )
                    // A cancelled caller (bridged by RoomCreationCancellation)
                    // never sends the create or its invites.
                    try Task.checkCancellation()
                    dispatchedCreateRoom = true
                    return try await runtime.client.createRoom(request: request)
                } catch {
                    if RoomCreationFailureClassifier.isDefinite(
                        error, dispatchedCreateRoom: dispatchedCreateRoom
                    ), self.privateGroupCreations[requestID]?.id == attemptID {
                        self.privateGroupCreations[requestID] = nil
                    }
                    throw error
                }
            }
            privateGroupCreations[requestID] = PrivateGroupCreation(
                id: attemptID, name: name, targets: Set(targets), task: task
            )
        }
        let roomID: String
        do {
            roomID = try await RoomCreationCancellation.value(of: task, cancelsWithCaller: ownsAttempt)
        } catch let error as MatrixSecurityFailure {
            throw error
        } catch {
            throw MatrixSecurityFailure.roomUnavailable
        }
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
        guard raw.utf8.count <= 262_144,
              let data = raw.data(using: .utf8),
              var direct = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { throw LiveMatrixAdapterFailure.unavailable }
        direct[userID] = Array(Set((direct[userID] ?? []) + [roomID])).sorted()
        let encoded = try JSONEncoder().encode(direct)
        guard encoded.count <= 262_144, let content = String(data: encoded, encoding: .utf8)
        else { throw LiveMatrixAdapterFailure.unavailable }
        try runtime.requireCurrent()
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        try await runtime.client.setAccountData(eventType: "m.direct", content: content)
        try runtime.requireCurrent()
    }

    /// Best-effort `m.direct` presentation hint for the canonical Founder
    /// chat. The account marker, not `m.direct`, remains the no-recreate
    /// authority, so a failed hint never blocks the chat.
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

    /// Reconnect an explicitly failed sync session. Unlike `start`, this is
    /// intentionally allowed to replace its resources, but only after a known
    /// failed state so a healthy session cannot be accidentally torn down.
    func restartAfterFailedSync() async {
        guard !rosterAuthorizationWithdrawn else { return }
        guard error == .offline || error == .startupFailed || error == .callbackFailed
                || error == .roomUnavailable || error == .timelineUnavailable
                || error == .sendUnavailable else {
            return
        }

        let epoch = fenceCallbacksForTeardown()
        isLoadingRooms = true
        error = nil
        await discardLiveResources()
        guard sessionEpoch == epoch, !rosterAuthorizationWithdrawn else { return }
        await establishSession(sessionEpoch: epoch)
    }

    /// Stop the SDK-facing portion of this session before its runtime is
    /// replaced (for example, after an explicit credential rotation). The
    /// returned snapshot is safe to pass to a newly constructed session, but
    /// this suspended instance deliberately has no active send path.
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

    private func markSessionInvalid() {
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

    /// Join a room this account was invited to. The caller decides which
    /// invites to accept; this only performs the join.
    ///
    /// This is the only place the phone joins a room, so it holds the one guard: a room whose create
    /// event claims the company conversation type is joined only by the directory-confirmed
    /// conversation convergence (`directoryConfirmedConversation`), never by a bot or agent
    /// invitation, the lifecycle join, the app-bot join or any other path. An unreadable type
    /// fails the same way for a room already known to claim it.
    func acceptInvite(roomID: String, directoryConfirmedConversation: Bool = false) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                throw LiveMatrixAdapterFailure.unavailable
            }
            // The room's type is the one every invitation and room already carries (read for all of
            // them). A room this session does not list cannot be vouched for: only the
            // directory-confirmed convergence joins it.
            let listed: String?? = invites.first(where: { $0.roomID == roomID }).map(\.roomType)
                ?? rooms.first(where: { $0.roomID == roomID }).map(\.roomType)
            if let listed {
                guard ConversationTypeGuard.mayJoin(roomType: listed,
                                                    directoryConfirmed: directoryConfirmedConversation)
                else { return false }
            } else if !directoryConfirmedConversation {
                return false
            }
            try await room.join()
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    /// Declines a human invitation by leaving its invited room. Agent and app
    /// invites are handled by the automatic acceptance policy and never call
    /// this path. An invitation already left or removed from the local store
    /// succeeds idempotently on retry, while a joined room is never left here.
    func declineInvite(roomID: String) async -> Bool {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                return true
            }
            let info = try await room.roomInfo()
            try runtime.requireCurrent()
            switch info.membership {
            case .invited:
                try await room.leave()
                try runtime.requireCurrent()
                return true
            case .left:
                return true
            default:
                return false
            }
        } catch {
            return false
        }
    }

    /// Authoritative SDK invite state for decline / Decline & Block, read
    /// directly from the SDK room rather than Home's projected roster.
    enum InviteDeclineState: Equatable, Sendable {
        case invited(inviterID: String?)
        case leftOrAbsent
        case joined
        case unavailable
    }

    /// Maps authoritative SDK room membership and `RoomInfo.inviter?.userId`
    /// into `InviteDeclineState`. Deliberately ignores the published `invites`
    /// roster when `sdkInviterID` is nil so fresh Decline & Block fails closed
    /// without trusting a stale inviter from an earlier invite.
    nonisolated static func inviteDeclineState(
        membership: Membership,
        sdkInviterID: String?
    ) -> InviteDeclineState {
        switch membership {
        case .invited:
            .invited(inviterID: sdkInviterID)
        case .left:
            .leftOrAbsent
        case .joined:
            .joined
        default:
            .unavailable
        }
    }

    /// Reads the room's current SDK membership and (when still `.invited`) its
    /// authoritative SDK inviter ID, for defense-in-depth verification before
    /// blocking or leaving. Never falls back to the published `invites` roster
    /// when `RoomInfo.inviter` is nil.
    func inviteDeclineState(roomID: String) async -> InviteDeclineState {
        do {
            try runtime.requireCurrent()
            guard let room = try runtime.client.getRoom(roomId: roomID) else {
                return .leftOrAbsent
            }
            let info = try await room.roomInfo()
            try runtime.requireCurrent()
            return Self.inviteDeclineState(membership: info.membership, sdkInviterID: info.inviter?.userId)
        } catch {
            return .unavailable
        }
    }

    /// The invite preview's read (Element X's invite screen): who invited
    /// this account to which room, from the SDK's local room info and
    /// stripped invite state. Never joins. A room the session cannot read
    /// fails as `.unavailable` (shown with Retry, never as an empty preview);
    /// one that is no longer an invitation fails as `.noLongerInvited`.
    /// Attribution is the app model's (it knows the account's assistants).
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
        } catch {
            return .failure(.unavailable)
        }
    }

    /// Home's read toggle. Marking read advances this account's receipt on
    /// the latest event (public when the owner shares activity, private
    /// otherwise) and clears the explicit unread flag; marking unread changes
    /// only that flag, preserving server counts until the user actually reads.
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
        } catch {
            return false
        }
    }
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
    /// account data desktop reads and writes. Missing or unreadable means the
    /// default, on (`ShareActivityPreference`).
    func readShareActivity() async -> Bool {
        do {
            try runtime.requireCurrent()
            let content = try await runtime.client.accountData(
                eventType: ShareActivityPreference.eventType
            )
            try runtime.requireCurrent()
            return ShareActivityPreference.value(fromAccountData: content)
        } catch {
            return true
        }
    }

    /// Writes the owner's choice so the Mac and phone agree on the next sync.
    func setShareActivity(_ sharing: Bool) async -> Bool {
        do {
            try runtime.requireCurrent()
            try await runtime.client.setAccountData(
                eventType: ShareActivityPreference.eventType,
                content: ShareActivityPreference.accountDataJSON(sharing: sharing)
            )
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    /// Desktop-compatible `m.favourite`: new pins have no explicit tag order.
    func setPinned(roomID: String, isPinned: Bool) async -> Bool {
        do {
            let room = try room(id: roomID)
            try await room.setIsFavourite(isFavourite: isPinned, tagOrder: nil)
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    @ObservationIgnored var changingRoomNotificationModes = Set<String>()

    /// The existing binary mute controls share the room notification command.
    func setMuted(roomID: String, isMuted: Bool) async -> Bool {
        do {
            try await setRoomNotificationChoice(roomID: roomID, choice: isMuted ? .set(.off) : .restoreDefault)
            return true
        } catch {
            return false
        }
    }

    /// Desktop-compatible `m.lowpriority`, with no explicit tag order.
    func setLowPriority(roomID: String, isLowPriority: Bool) async -> Bool {
        do {
            let room = try room(id: roomID)
            try await room.setIsLowPriority(isLowPriority: isLowPriority, tagOrder: nil)
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    // MARK: HC-7: names and topics

    /// Your own name for a chat (desktop's private Rename): the room account
    /// data event `io.atum.title`, `{}` to clear it. The pinned SDK has no
    /// room account data write, so this one request goes to the session's own
    /// homeserver with the session's bearer (HTTPS only, no cookies, no
    /// redirects), as Team Space's notification read does. The row shows the
    /// new name at once; sync brings the event back into the SDK's cache.
    func setPrivateTitle(roomID: String, title: String) async -> Bool {
        let content = ChatPrivateTitle.content(title)
        do {
            let body = try JSONSerialization.data(withJSONObject: content)
            try await putRoomAccountData(roomID: roomID, eventType: ChatPrivateTitle.eventType, body: body)
            patchPrivateTitle(roomID: roomID, title: content["title"])
            return true
        } catch {
            return false
        }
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
            // The subscribed room can still be absent until the next sync.
            let room = try self.room(id: roomID)
            guard room.membership() == .joined else { return nil }
            let data = try await room.accountDataRaw(eventType: RoomLookSelection.eventType)
            try self.runtime.requireCurrent()
            guard self.sessionEpoch == epoch else { throw CancellationError() }
            return data
        } onChange: { value in
            onChange(value)
        }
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
                        // The SDK replaces the subscription set and computes the delta internally.
                        try await service.setRoomSubscriptions(roomIds: desired.sorted())
                    }
                    guard self.sessionEpoch == epoch, !Task.isCancelled else { return }
                    self.appliedRoomSubscriptions = desired
                } catch { return } // The next room publication or sync recovery can retry.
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

    /// The room's look as the homeserver holds it now: one bounded read
    /// after a save (review r1). It sees a conflicting desktop write that
    /// landed after ours, which the local sync cache may not report before
    /// the next poll, or ever, when the write put back the value the cache
    /// already holds. No record yet is Default (desktop's reading).
    func readRoomLookFromServer(roomID: String, timeout: TimeInterval = 5) async throws -> RoomLookSelection {
        guard isReady, try room(id: roomID).membership() == .joined else {
            throw LiveMatrixAdapterFailure.unavailable
        }
        let (data, status) = try await roomAccountData(roomID: roomID, eventType: RoomLookSelection.eventType,
                                                       method: "GET", body: nil, timeout: timeout)
        switch status {
        case 200: return RoomLookSelection.read(eventJSON: String(data: data, encoding: .utf8))
        case 404: return .default
        default: throw LiveMatrixAdapterFailure.unavailable
        }
    }

    private func putRoomAccountData(roomID: String, eventType: String, body: Data) async throws {
        let (_, status) = try await roomAccountData(roomID: roomID, eventType: eventType, method: "PUT",
                                                    body: body, timeout: 30)
        guard status == 200 else { throw LiveMatrixAdapterFailure.unavailable }
    }

    /// One room account-data request to the session's own homeserver with
    /// the session's bearer (HTTPS only, no cookies, no redirects, no cache).
    private func roomAccountData(roomID: String, eventType: String, method: String, body: Data?,
                                 timeout: TimeInterval) async throws -> (Data, Int) {
        try runtime.requireCurrent()
        let userID = try runtime.client.userId()
        guard let user = Self.pathSegment(userID), let room = Self.pathSegment(roomID),
              let type = Self.pathSegment(eventType) else { throw LiveMatrixAdapterFailure.unavailable }
        return try await authenticatedHomeserverRequest(
            path: "/_matrix/client/v3/user/\(user)/rooms/\(room)/account_data/\(type)",
            method: method, body: body, timeout: timeout
        )
    }

    /// Only the session's own HTTPS homeserver, without redirects or cookies.
    /// Callers supply fixed Matrix paths with individually encoded segments.
    func authenticatedHomeserverRequest(path: String, method: String = "GET", body: Data? = nil,
                                        timeout: TimeInterval = 10) async throws -> (Data, Int) {
        try Task.checkCancellation()
        try runtime.requireCurrent()
        let session = try runtime.client.session()
        guard var components = URLComponents(string: session.homeserverUrl), components.scheme == "https",
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              path.hasPrefix("/_matrix/client/") else { throw LiveMatrixAdapterFailure.unavailable }
        let base = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = base + path
        guard let url = components.url else { throw LiveMatrixAdapterFailure.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = timeout
        let transport = URLSession(configuration: configuration, delegate: LiveMatrixNoRedirect(),
                                   delegateQueue: nil)
        defer { transport.finishTasksAndInvalidate() }
        let (data, response) = try await transport.data(for: request)
        try runtime.requireCurrent()
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: Private assistant screen

    /// The roster is a discovery hint. Confirm private room state and the
    /// exact pair on the current SDK device before creating a viewer or
    /// posting its continuation.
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

    /// The current SDK has no caller-supplied transaction ID on its sends.
    /// Use the same custody-checked session for this Matrix PUT. Unknown or
    /// encrypted rooms require an SDK send that can maintain E2EE.
    func sendAgentScreenContinuation(scope: AgentScreenScope, agentUserID: String, body: String,
                                     transactionID: String, canSend: @MainActor () -> Bool) async throws {
        guard canSend() else { throw AgentScreenFailure.forbidden }
        let room = try await requireAgentScreenRoom(scope, agentUserID: agentUserID, requireJoinedAgent: true)
        guard try await room.latestEncryptionState() == .notEncrypted,
              room.membership() == .joined, room.activeMembersCount() == 2, canSend()
        else { throw AgentScreenFailure.forbidden }

        try Task.checkCancellation()
        try runtime.requireCurrent()
        let session = try runtime.client.session()
        guard session.userId == scope.ownerUserID, session.deviceId == scope.deviceID else {
            throw AgentScreenFailure.forbidden
        }
        let request = try AgentScreenMatrixContinuation.request(
            homeserver: session.homeserverUrl, accessToken: session.accessToken, roomID: scope.roomID,
            body: body, transactionID: transactionID)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 27
        let transport = URLSession(configuration: configuration, delegate: LiveMatrixNoRedirect(), delegateQueue: nil)
        defer { transport.finishTasksAndInvalidate() }
        let (bytes, response) = try await transport.data(for: request)
        try AgentScreenMatrixContinuation.confirm(status: (response as? HTTPURLResponse)?.statusCode, body: bytes)
    }

    // MARK: Personal chat restore

    func roomMembership(_ roomID: String) -> Membership? {
        guard (try? runtime.requireCurrent()) != nil else { return nil }
        return (try? runtime.client.getRoom(roomId: roomID))?.membership()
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
        onRoomsChanged?(rooms)
    }

    static func companySearchEligibility(targets: [String: [CompanySearchTarget]],
                                         membership: (String) -> Membership?,
                                         encryption: (String) -> EncryptionState?) -> CompanySearchEligibility {
        CompanySearchEligibility(targets: targets, isJoined: { membership($0) == .joined },
                                 encryption: { id in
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
        var rooms = [String: Room]()
        for id in ids { rooms[id] = try? runtime.client.getRoom(roomId: id) }
        return Self.companySearchEligibility(targets: targets, membership: { rooms[$0]?.membership() },
                                             encryption: { rooms[$0]?.encryptionState() })
    }

    /// SDK room info changes before the asynchronously built roster does.
    /// Observe only the joined rooms named by the settled search results.
    func observeCompanySearchMembership(_ roomIDs: Set<String>,
                                        onChange: @escaping @MainActor @Sendable () -> Void)
        -> CompanySearchMembershipObservation? {
        guard !roomIDs.isEmpty else { return nil }
        var lostMembership = false
        let handles = roomIDs.compactMap { roomID -> TaskHandle? in
            guard let room = try? room(id: roomID) else {
                lostMembership = true
                return nil
            }
            let handle = room.subscribeToRoomInfoUpdates(listener: RoomMembershipLossListener(onChange: onChange))
            // Close the gap between projecting the page and subscribing.
            if room.membership() != .joined { lostMembership = true }
            return handle
        }
        if lostMembership { Task { @MainActor in onChange() } }
        return CompanySearchMembershipObservation { handles.forEach { $0.cancel() } }
    }

    func beginPersonalChatClaimChecks(intentID: UUID) {
        personalChatClaimChecks.begin(intentID: intentID)
    }

    func personalChatCompanyClaim(_ roomID: String) -> PersonalChatCompanyClaim? {
        personalChatClaimChecks.claim(roomID)
    }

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

    func clearPersonalChatClaimChecks() {
        personalChatClaimChecks = PersonalChatClaimChecks()
    }

    var presentationBotDMClaimScopeKey: String {
        "\(ObjectIdentifier(self))|\(sessionEpoch)"
    }

    func cachedPresentationBotDMClaim(_ roomID: String) -> PersonalChatCompanyClaim? {
        if presentationBotDMClaimEpoch == sessionEpoch, let cached = presentationBotDMClaims[roomID] {
            return cached
        }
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

    /// The room-list subscription may omit custom state. Confirm the empty-key
    /// CoS marker on the homeserver for restore candidates only.
    private func readPersonalChatCompanyClaim(_ roomID: String) async -> PersonalChatCompanyClaim {
        do {
            try runtime.requireCurrent()
            let session = try runtime.client.session()
            guard var components = URLComponents(string: session.homeserverUrl), components.scheme == "https",
                  components.host?.isEmpty == false, let room = Self.pathSegment(roomID)
            else { return .unavailable }
            let base = components.percentEncodedPath.hasSuffix("/")
                ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
            components.percentEncodedPath = base + "/_matrix/client/v3/rooms/\(room)/state/"
                + PersonalChatCompanyClaim.eventType
            guard let url = components.url else { return .unavailable }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            request.httpShouldHandleCookies = false
            request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.timeoutIntervalForResource = 5
            let transport = URLSession(configuration: configuration, delegate: LiveMatrixNoRedirect(),
                                       delegateQueue: nil)
            defer { transport.finishTasksAndInvalidate() }
            let (body, response) = try await transport.data(for: request)
            try runtime.requireCurrent()
            return PersonalChatCompanyClaim.read(status: (response as? HTTPURLResponse)?.statusCode, body: body)
        } catch {
            return .unavailable
        }
    }

    // MARK: Group names and topics

    /// A group's name for everyone in it (`m.room.name`, never empty). Your
    /// own private name would hide the new one from you, so it goes too
    /// (desktop `groupName`).
    func setGroupName(roomID: String, name: String) async -> Bool {
        let name = ChatPrivateTitle.normalized(name)
        guard !name.isEmpty, name.count <= ChatPrivateTitle.maximumLength else { return false }
        do {
            let room = try room(id: roomID)
            try await room.setName(name: name)
            try runtime.requireCurrent()
        } catch {
            return false
        }
        if rooms.first(where: { $0.roomID == roomID })?.privateTitle != nil {
            _ = await setPrivateTitle(roomID: roomID, title: "")
        }
        return true
    }

    /// A group's topic for everyone in it (`m.room.topic`).
    func setGroupTopic(roomID: String, topic: String) async -> Bool {
        do {
            let room = try room(id: roomID)
            try await room.setTopic(topic: ChatGroupTopic.normalized(topic))
            try runtime.requireCurrent()
            return true
        } catch {
            return false
        }
    }

    /// Whether this account may name the group and set its topic (desktop
    /// `room.canName` / `room.canTopic`, from the power levels).
    func groupDetailsPowers(roomID: String) async -> (name: Bool, topic: Bool) {
        guard let room = try? room(id: roomID), let levels = try? await room.getPowerLevels() else {
            return (false, false)
        }
        let own = room.ownUserId()
        return ((try? levels.canUserSendState(userId: own, stateEvent: .roomName)) ?? false,
                (try? levels.canUserSendState(userId: own, stateEvent: .roomTopic)) ?? false)
    }

    private func patchPrivateTitle(roomID: String, title: String?) {
        guard let index = rooms.firstIndex(where: { $0.roomID == roomID }) else { return }
        rooms[index].privateTitle = title
    }

    nonisolated static func pathSegment(_ value: String) -> String? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    /// The side panel's facts, from the local store: when the room began, its
    /// power levels as they apply to you, its people with their power (joined,
    /// invited and banned) and the account's ignore list. A part the store
    /// can't answer is left unknown.
    func panelDetails(roomID: String) async -> LiveMatrixPanelDetails? {
        do {
            let room = try room(id: roomID)
            let client = runtime.client
            let details = await Task.detached(priority: .userInitiated) {
                await Self.panelDetails(room: room, client: client)
            }.value
            try runtime.requireCurrent()
            return details
        } catch {
            return nil
        }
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
                    members.append(.init(userID: member.userId,
                                         displayName: PeopleNameWords.person(member.displayName, userID: member.userId),
                                         avatarURL: member.avatarUrl,
                                         power: Self.power(member.powerLevel),
                                         membership: membership))
                }
            }
        }
        let ownUserID = room.ownUserId()
        let values = await levels?.values()
        let createdAt = await create?.first(where: { $0.stateKey.isEmpty })?.timestamp
        return LiveMatrixPanelDetails(
            createdAt: createdAt,
            ownPower: members.first(where: { $0.userID == ownUserID })?.power,
            kickLevel: values?.kick,
            banLevel: values?.ban,
            members: members,
            ignoredUserIDs: Set(await ignored ?? [])
        )
    }

    nonisolated private static func power(_ level: PowerLevel) -> Int64 {
        switch level {
        case .infinite: .max
        case let .value(value): value
        }
    }

    /// Matrix kick, ban and unban, as the desktop's members sheet sends them
    /// (no reason).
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
        } catch {
            return false
        }
    }

    /// Whether someone is joined to any of these rooms that you are joined
    /// to, from the local store (the Team Spaces you share, desktop
    /// `matrixSharedCompanies`).
    func isJoined(userID: String, inAnyOf roomIDs: [String]) async -> Bool {
        for roomID in roomIDs {
            guard rooms.contains(where: { $0.roomID == roomID }),
                  let room = try? room(id: roomID),
                  let member = try? await room.member(userId: userID) else { continue }
            if member.membership == .join { return true }
        }
        return false
    }

    /// SDK-synchronized joined members. Lazy-loaded room heroes are never a
    /// membership roster; the SDK fetches missing state and owns its cache.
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
        } catch {
            return nil
        }
    }

    nonisolated static func cachedMembers(from room: Room, synchronize: Bool = false, includeInvited: Bool = false) async throws -> [LiveMatrixMemberRow] {
        let iterator = try await (synchronize ? room.members() : room.membersNoSync())
        var members = [LiveMatrixMemberRow]()
        let maximumMembers = min(Int(iterator.len()), 10_000)
        members.reserveCapacity(maximumMembers)
        while members.count < maximumMembers,
              let chunk = iterator.nextChunk(chunkSize: UInt32(min(100, maximumMembers - members.count))),
              !chunk.isEmpty {
            try Task.checkCancellation()
            for member in chunk where member.membership == .join || (includeInvited && member.membership == .invite) {
                members.append(LiveMatrixMemberRow(
                    userID: member.userId,
                    displayName: PeopleNameWords.person(member.displayName, userID: member.userId),
                    avatarURL: member.avatarUrl
                ))
                if members.count == maximumMembers { break }
            }
        }
        return members
    }

    /// Matrix room/member avatars use the SDK media repository and its cache;
    /// no raw `mxc` URL is handed to URLSession.
    func avatarThumbnail(uri: String, pixelSide: Int) async -> Data? {
        guard (try? runtime.requireCurrent()) != nil else { return nil }
        return await MatrixAvatarThumbnailCache.shared.thumbnail(
            uri: uri, pixelSide: pixelSide, scope: avatarThumbnailScope
        ) {
            do {
                let source = try MediaSource.fromUrl(url: uri)
                let data = try await runtime.client.getMediaThumbnail(
                    mediaSource: source, width: UInt64(pixelSide), height: UInt64(pixelSide)
                )
                try runtime.requireCurrent()
                return data
            } catch {
                return nil
            }
        }
    }

    /// S4 media handles are the SDK's own JSON representation. They remain
    /// opaque outside this adapter and are reconstructed only after the
    /// current-session custody check succeeds.
    func mediaThumbnail(sourceHandle: String, pixelWidth: Int, pixelHeight: Int) async -> Data? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        do {
            try runtime.requireCurrent()
            let source = try MediaSource.fromJson(json: sourceHandle)
            let data = try await runtime.client.getMediaThumbnail(
                mediaSource: source,
                width: UInt64(pixelWidth),
                height: UInt64(pixelHeight)
            )
            try runtime.requireCurrent()
            return data
        } catch {
            return nil
        }
    }

    func mediaContent(sourceHandle: String) async -> Data? {
        do {
            try runtime.requireCurrent()
            let source = try MediaSource.fromJson(json: sourceHandle)
            let data = try await runtime.client.getMediaContent(mediaSource: source)
            try runtime.requireCurrent()
            return data
        } catch {
            return nil
        }
    }

    func mediaFile(sourceHandle: String, filename: String?, mimetype: String) async -> LiveMediaFile? {
        do {
            try runtime.requireCurrent()
            let source = try MediaSource.fromJson(json: sourceHandle)
            let handle = try await runtime.client.getMediaFile(
                mediaSource: source,
                filename: filename,
                mimeType: mimetype,
                useCache: true,
                tempDir: nil
            )
            try runtime.requireCurrent()
            return try LiveMediaFile(handle: handle)
        } catch {
            return nil
        }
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
            } catch {
                return nil
            }
        }
        maximumMediaUploadSizeTask = task
        return await task.value
    }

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
        rosterDisplaySuspended = true
        rooms = []
        invites = []
        rosterPreviews.deactivate()
        cachedRosterRoomIDs.removeAll()
        cachedRosterOrder.removeAll()
        confirmedRosterExits.removeAll()
        roomListener?.clearPreviewEvidence()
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

    /// Invalidate every callback before beginning resource teardown. The
    /// roster rows remain visible.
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
            // Offline mode (B30, §2.8): after a network error the service
            // reports `.offline` and recovers on its own instead of stopping.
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
            if rosterAuthorizationWithdrawn {
                await service.stop()
                return
            }
            let listener = LiveMatrixRoomListListener(session: self, sessionEpoch: expectedEpoch,
                                                      ignored: ignored, previews: rosterPreviews,
                                                      displaySuspended: rosterDisplaySuspended,
                                                      preferredWatchRoomIDs: topRosterRoomIDs.isEmpty
                                                          ? cachedRosterOrder : topRosterRoomIDs,
                                                      openRoomID: openRosterRoomID)
            // Observe previously displayed joined rooms even before they
            // re-enter the SDK window, including their redactions and kicks.
            let rememberedIDs = Set(rooms.map(\.roomID)).union(cachedRosterRoomIDs)
            listener.observeCachedRooms(rememberedIDs.compactMap { try? runtime.client.getRoom(roomId: $0) })
            rosterIgnoredUsers = TypingIgnoredUsers(client: runtime.client) { [weak listener] ids in
                listener?.updateIgnored(ids)
            }
            let entries = list.entriesWithDynamicAdapters(pageSize: 100, listener: listener)
            let controller = entries.controller()
            // Joined rooms are the roster; invites are listed so the app can
            // accept those from its own agents and bots (0.20 plain rooms
            // arrive as invites).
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
            let loadingListener = LiveMatrixRoomLoadingListener(session: self,
                                                                sessionEpoch: expectedEpoch)
            let loading = try list.loadingState(listener: loadingListener)
            guard sessionEpoch == expectedEpoch else {
                await service.stop()
                return
            }
            roomLoadingListener = loadingListener
            roomLoadingStream = loading.stateStream
            publishRoomLoadingState(loading.state, sessionEpoch: expectedEpoch)
            // `SessionLifecycle` starts sync and wakes every send queue at once
            // when the app is active and the session current (a new client
            // starts with every queue enabled, but requests left from an
            // earlier run only resume when woken: the hotfix's
            // `session_started` wake), stops sync in the background after a
            // short grace, wakes the queues again when sync recovers, and logs
            // each room whose queue the SDK disables.
            let sessionRuntime = runtime
            let lifecycle = SessionLifecycle(
                client: sessionRuntime.client, syncService: service,
                sessionIsCurrent: {
                    (try? sessionRuntime.requireCurrent()) != nil
                        && !MobileMatrixSessionKeepAlivePolicy.needsRefresh(
                            expiresAt: sessionRuntime.ticket.session.expiresAt, now: Date())
                },
                refreshDomainReads: { [weak self] in self?.onForegroundReturn?() },
                transportChanged: { [weak self] state in
                    self?.publishSyncState(state, sessionEpoch: expectedEpoch)
                },
                // R19 consent round 2 (F2): a wake resumes only the rooms the
                // app's consent fence admits; unset, nothing wakes on its own
                // (each send still wakes its room after the fence).
                sendQueueWakeScope: { [weak self] readsServer in
                    await self?.sendQueueWakeScope?(readsServer) ?? .rooms([])
                }
            )
            // REQ-APPLE-INTEGRATIONS-01 (P0 #1): attach to-device and send-queue
            // listeners before sync and send queue wake. Only the asynchronous
            // sent-event listener may finish late if the SDK exceeds its budget.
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

    /// REQ-APPLE-INTEGRATIONS-01: one bridge per session epoch, default off.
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

    /// Starts or tears down the Apple to-device bridge when the dynamic
    /// account-scoped feature gate flips after session startup.
    func syncAppleBridgeAvailability() async {
        // Accept re-enablement during listener attachment, never during teardown.
        guard appleBridgeEpoch == sessionEpoch, syncService != nil, !rosterAuthorizationWithdrawn,
              (try? runtime.requireCurrent()) != nil else { return }
        await startAppleBridge(sessionEpoch: sessionEpoch)
    }

    private func failSessionStart(after error: any Error,
                                  expectedSessionEpoch: UInt64? = nil) async {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch { return }
        let teardownEpoch = fenceCallbacksForTeardown()
        await discardLiveResources()
        guard sessionEpoch == teardownEpoch else { return }
        isLoadingRooms = false
        self.error = rosterAuthorizationWithdrawn ? .currentSessionInvalid : errorState(after: error, otherwise: .startupFailed)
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

    private func publishRestoredRooms(sessionEpoch epoch: UInt64) async {
        guard !rosterDisplaySuspended, rooms.isEmpty else { return }
        let localRooms = runtime.client.rooms().filter { !$0.isSpace() && $0.membership() == .joined }
        guard !localRooms.isEmpty else { return }
        let ignored = (try? await runtime.client.ignoredUsers()).map { Set($0) }
        let restored = await LiveMatrixRoomListListener.startupRows(
            from: localRooms, ignored: ignored, previews: rosterPreviews,
            prioritizedRoomIDs: cachedRosterOrder, openRoomID: openRosterRoomID
        )
        guard !Task.isCancelled, !rosterDisplaySuspended, sessionEpoch == epoch, latestRoomPublication == 0,
              !restored.isEmpty, (try? runtime.requireCurrent()) != nil else { return }
        let joined = restored.filter {
            (try? runtime.client.getRoom(roomId: $0.row.roomID))?.membership() == .joined
        }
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
            let rows = JoinedRoomRoster.merging(current: rows.map { value in
                var row = value
                row.retainRoomMetadata(from: previous[row.roomID])
                return row
            }, previous: rooms, id: \.roomID, removed: {
                if confirmedRosterExits.contains($0) { return true }
                let membership = (try? runtime.client.getRoom(roomId: $0))?.membership()
                return membership.map { $0 != .joined } ?? false
            })
            let changed = rooms != rows
            let provenance = roomRosterProvenance
            latestRoomPublication = publication
            if changed { rooms = rows }
            scheduleRosterSubscriptions()
            publishedRoomIDs = windowRoomIDs
            refreshRoomRosterProvenance()
            if changed || firstPublication || provenance != roomRosterProvenance {
                roomPublication &+= 1
                onRoomsChanged?(rows)
            }
            if isLoadingRooms { isLoadingRooms = false }
            if shouldPublishInvites {
                invites = newInvites
                onInvitesChanged?(newInvites)
            }
            for id in acknowledgedRoomIDs { onRoomMutationAcknowledged?(id) }
        } catch {
            markSessionInvalid()
        }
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
        } catch {
            markSessionInvalid()
        }
    }

    fileprivate func publishRoomLoadingState(_ state: RoomListLoadingState,
                                             sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch, syncService != nil else { return }
        do {
            try runtime.requireCurrent()
            switch state {
            case .notLoaded:
                roomListMaximum = nil
                isLoadingRooms = true
            case let .loaded(maximumNumberOfRooms):
                roomListMaximum = maximumNumberOfRooms
                requestRoomPages(maximumNumberOfRooms)
                isLoadingRooms = false
            }
            refreshRoomRosterProvenance(notifyIfNewlySynced: true)
        } catch {
            isLoadingRooms = false
            markSessionInvalid()
        }
    }

    fileprivate func publishRoomListState(_ state: RoomListServiceState,
                                          sessionEpoch: UInt64) {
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
        // The cached list count may precede any entries, and a fetched room
        // whose local mapping failed must not silently become a deletion.
        guard roomListIsSyncing, let roomListMaximum else {
            roomRosterProvenance = .sdkCache
            return
        }
        let joinedOrInvited = runtime.client.rooms().filter { room in
            let membership = room.membership()
            return membership == .joined || membership == .invited
        }
        let ids = Set(joinedOrInvited.filter { !$0.isSpace() }.map { $0.id() })
        let wasSynced = roomRosterProvenance == .synced
        roomRosterProvenance = LiveRoomRosterCoverage.isComplete(
            maximum: roomListMaximum, activeCount: joinedOrInvited.count,
            activeNonSpaceIDs: ids, publishedIDs: publishedRoomIDs) ? .synced : .sdkCache
        if notifyIfNewlySynced, !wasSynced, roomRosterProvenance == .synced {
            roomPublication &+= 1
            onRoomsChanged?(rooms)
        }
    }

    private func publishSyncState(_ state: SessionLifecyclePolicy.SyncState,
                                      sessionEpoch: UInt64) {
        guard self.sessionEpoch == sessionEpoch, syncService != nil, !rosterAuthorizationWithdrawn else { return }
        do {
            try runtime.requireCurrent()
            switch state {
            case .running:
                roomListener?.syncResumed()
                scheduleRosterSubscriptions()
                if error == .offline || error == .startupFailed {
                    error = nil
                    // Network is back: `SessionLifecycle` wakes the send
                    // queues; an open chat stops backing off its paging.
                    onSyncRecovered?()
                }
            case .offline:
                error = .offline
                isLoadingRooms = false
            case .terminated where LiveScenePhaseRelay.shared.phase != .active:
                // `SessionLifecycle` stopped sync after the background grace:
                // not a failure. The next foreground starts it again.
                isLoadingRooms = false
            case .error, .terminated:
                error = .startupFailed
                isLoadingRooms = false
            case .idle:
                break
            }
            notifySyncHealthIfChanged()
        } catch {
            isLoadingRooms = false
            markSessionInvalid()
        }
    }

    private func requestRoomPages(_ maximum: UInt32?) {
        guard let maximum, maximum > 100, let roomEntriesController else { return }
        // Keep the native list paged while making ordinary large accounts fully
        // discoverable without inventing a second cache or room-list transport.
        let boundedMaximum = min(Int(maximum), 10_000)
        let pageCount = (boundedMaximum + 99) / 100
        while requestedRoomPages < pageCount {
            roomEntriesController.addOnePage()
            requestedRoomPages += 1
        }
    }

    private func errorState(after _: any Error,
                            otherwise fallback: LiveMatrixSessionError) -> LiveMatrixSessionError {
        (try? runtime.requireCurrent()) == nil ? .currentSessionInvalid : fallback
    }
}

enum LiveMatrixAdapterFailure: Error {
    case unavailable
}

final class RosterAuthenticationListener: ClientDelegate {
    let revoke: @Sendable () -> Void

    init(revoke: @escaping @Sendable () -> Void) { self.revoke = revoke }

    func didReceiveAuthError(isSoftLogout: Bool) {
        if !isSoftLogout { revoke() }
    }

    func onBackgroundTaskErrorReport(taskName: String, error: BackgroundTaskFailureReason) {}
}

private final class LiveMatrixRoomLoadingListener: RoomListLoadingStateListener, @unchecked Sendable {
    private weak var session: LiveMatrixSession?
    private let sessionEpoch: UInt64

    init(session: LiveMatrixSession, sessionEpoch: UInt64) {
        self.session = session
        self.sessionEpoch = sessionEpoch
    }

    func onUpdate(state: RoomListLoadingState) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            session?.publishRoomLoadingState(state, sessionEpoch: sessionEpoch)
        }
    }
}

private final class LiveRoomListStateObserver: RoomListServiceStateListener, @unchecked Sendable {
    private weak var session: LiveMatrixSession?
    private let sessionEpoch: UInt64

    init(session: LiveMatrixSession, sessionEpoch: UInt64) {
        self.session = session
        self.sessionEpoch = sessionEpoch
    }

    func onUpdate(state: RoomListServiceState) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            session?.publishRoomListState(state, sessionEpoch: sessionEpoch)
        }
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

/// Apply ordered FFI diffs on a serial queue. Each read is fenced to the
/// touched room, and only changed rows are delivered to the main actor.
private final class LiveMatrixRoomListListener: RoomListEntriesListener, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.atum.live.matrix.room-list-diffs")
    private weak var session: LiveMatrixSession?
    private let sessionEpoch: UInt64
    private enum Entry: Sendable {
        case joined(LiveMatrixRoomRow, RosterPreview.NativeSummary)
        case invited(LiveMatrixInvite)
        case excluded
    }
    private struct ReadRequest: Sendable {
        let id: String
        let room: Room
        let membership: Membership
        let token: UInt64
        let previous: LiveMatrixRoomRow?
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
    private var preferredWatchRoomIDs = [String]()
    private var pendingPushes = [String]()
    private var awaitingPushRead = Set<String>()
    private var roomHooks = [String: RoomHooks]()
    private var pendingSnapshots = Set<String>()
    private var snapshots = [String: Task<Void, Never>]()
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
    private var backfill = RosterPreviewBackfill()
    private var backfillRecoveryGeneration: UInt64 = 0
    private var backfillTimer: DispatchWorkItem?
    private var backfillTasks: [RosterPreviewBackfill.Attempt: Task<Void, Never>] = [:]
    private var previewWatches: [String: PreviewWatch] = [:]
    private var openRoomID: String?
    private var openWatch: PreviewWatch?
    private var resolutions: [String: RosterPreview.Resolution] = [:]

    private final class RoomHooks {
        let id = UUID()
        var handles: [TaskHandle] = []
        deinit { handles.forEach { $0.cancel() } }
    }

    private final class PreviewWatch {
        let id = UUID()
        var timeline: Timeline?
        var observer: RosterTimelineObserver?
        var handles: [TaskHandle] = []
        var setup: Task<Void, Never>?
        var window: RosterPreview.Window?
        var generation: UInt64 = 0
        var reachedStartFromOpen = false

        deinit {
            observer?.close()
            setup?.cancel()
            for handle in handles { handle.cancel() }
        }
    }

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

    func previewSnapshot() -> RosterPreview { queue.sync { previews } }

    func updatePreferredWatchRooms(_ top: [String]) {
        queue.async { [weak self] in
            guard let self, self.active else { return }
            guard self.preferredWatchRoomIDs != top else { return }
            self.preferredWatchRoomIDs = top
            self.reconcilePreviewWatches()
            self.scheduleBackfill()
        }
    }

    func observePushedRoom(_ room: Room) {
        queue.async { [weak self] in
            guard let self, self.active, !self.displaySuspended, !room.isSpace() else { return }
            let membership = room.membership()
            let id = room.id()
            // A withdrawn out-of-window invite must invalidate its old read.
            guard membership == .joined || membership == .invited || self.pushedRoomIDs.contains(id) else { return }
            self.rooms[id] = room
            if membership == .joined {
                self.pendingPushes.removeAll { $0 == id }
                self.pendingPushes.insert(id, at: 0)
                self.awaitingPushRead.insert(id)
            }
            if !self.roomIDs.contains(id) {
                self.pushedRoomIDs.insert(id)
            }
            self.readAndPublish([id])
        }
    }

    func observeCachedRooms(_ cached: [Room]) {
        queue.async { [weak self] in
            guard let self, self.active else { return }
            let joined = cached.filter { $0.membership() == .joined && !$0.isSpace() }
            guard !joined.isEmpty else { return }
            for room in joined { self.rooms[room.id()] = room }
            self.readAndPublish(joined.map { $0.id() })
        }
    }

    func clearPreviewEvidence() {
        queue.sync {
            displaySuspended = true
            previews.clearDisplayEvidence()
            // A room-info reread can rebuild from the SDK, but no old
            // app snapshot or pending preview read crosses this boundary.
            for task in readTasks.values { task.cancel() }
            readTasks.removeAll()
            delivery?.cancel()
            lastRows.removeAll()
            lastInvites.removeAll()
            lastWindowRoomIDs.removeAll()
            memberships.removeAll()
            preferredWatchRoomIDs.removeAll()
            resetRoomObservers()
            resolutions.removeAll()
            awaitingMutation.removeAll()
            readyToAcknowledge.removeAll()
            backfillTimer?.cancel()
            backfillTimer = nil
            backfill.deactivate()
            for task in backfillTasks.values { task.cancel() }
            removedRoomIDs.removeAll()
            pushedRoomIDs.removeAll()
            previewWatches.removeAll()
            openWatch = nil
            openRoomID = nil
            rooms = rooms.filter { roomIDs.contains($0.key) }
            fence.retain([])
        }
    }

    func resumeDisplay() {
        queue.async { [weak self] in
            guard let self, self.active, self.displaySuspended else { return }
            self.displaySuspended = false
            self.readAndPublish(self.roomIDs)
        }
    }

    func deactivate() -> RosterPreview {
        queue.sync {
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
        backfillTimer?.cancel()
        backfillTimer = nil
        backfill.deactivate()
        for task in backfillTasks.values { task.cancel() }
        backfillTasks.removeAll()
        previewWatches.removeAll()
        openWatch = nil
        openRoomID = nil
        resetRoomObservers()
        memberships.removeAll()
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
        queue.async { [weak self] in
            guard let self, self.active else { return }
            do {
                let diffs = roomEntriesUpdate.map(self.roomListDiff)
                let touched = try RoomListController<LiveMatrixRoomRow>.apply(diffs, to: &self.roomIDs)
                let live = Set(self.roomIDs)
                self.pushedRoomIDs.subtract(live)
                // Keep joined rooms and their redaction/membership hooks
                // when a reconnect or a page change drops them from the vector.
                let retained = self.displaySuspended ? live : live.union(self.rooms.compactMap { id, room in
                    let membership = room.membership()
                    if membership == .joined && !room.isSpace() { return id }
                    if self.pushedRoomIDs.contains(id) && membership == .invited && !room.isSpace() { return id }
                    return nil
                })
                for id in self.memberships.keys where !retained.contains(id) && self.memberships[id] == .joined {
                    self.removedRoomIDs.insert(id)
                    self.removePreview(for: id)
                }
                self.rooms = self.rooms.filter { retained.contains($0.key) }
                self.memberships = self.memberships.filter { retained.contains($0.key) }
                self.fence.retain(retained)
                self.awaitingMutation.formIntersection(retained)
                self.readyToAcknowledge.formIntersection(retained)
                // Repeated pushFront/insert diffs need not arrive in display
                // order. Stream large waves in final vector order.
                if touched.count > 16 {
                    let changed = Set(touched)
                    self.readAndPublish(self.roomIDs.filter { changed.contains($0) }
                        + touched.filter { !live.contains($0) })
                } else {
                    self.readAndPublish(touched)
                }
                self.scheduleBackfill()
            } catch {
                self.stopReads()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.session?.publishCallbackFailure(sessionEpoch: self.sessionEpoch)
                }
            }
        }
    }

    /// Selected-room enrichment and write acknowledgments touch only that
    /// room, and cannot revive a room removed by an earlier native diff.
    func refreshRoom(_ roomID: String, acknowledgesMutation: Bool = false) {
        queue.async { [weak self] in
            guard let self, self.active, self.rooms[roomID] != nil else { return }
            if acknowledgesMutation {
                self.awaitingMutation.insert(roomID)
                self.readyToAcknowledge.remove(roomID)
            }
            self.readAndPublish([roomID], forceMemberRefresh: true)
        }
    }

    private func readAndPublish(_ touched: [String], forceMemberRefresh: Bool = false) {
        guard !displaySuspended else { return }
        let requests = touched.compactMap { id -> ReadRequest? in
            guard let room = rooms[id] else { return nil }
            let membership = room.membership()
            let membershipChanged = memberships[id] != membership
            let token = fence.begin(id, invalidateValue: membershipChanged)
            if memberships[id] == .joined && membership != .joined { removedRoomIDs.insert(id) }
            memberships[id] = membership
            if membership == .joined && !room.isSpace() {
                removedRoomIDs.remove(id)
                observeRoomEvents(for: room)
                if forceMemberRefresh { memberRefreshes.insert(id) }
            } else {
                removePreview(for: id)
            }
            let previous: LiveMatrixRoomRow? = if case let .joined(row, _)? = fence.values[id] { row } else { nil }
            return ReadRequest(
                id: id, room: room, membership: membership, token: token,
                previous: previous,
                forceMemberRefresh: memberRefreshes.contains(id) || membershipChanged
            )
        }
        reconcilePreviewWatches()
        // In particular, a room that left must disappear without waiting for
        // unrelated FFI work carried by the same native callback.
        publish()
        guard !requests.isEmpty else { return }
        let batch = UUID()
        // Stream large initial/replacement batches front-first so the newest
        // visible rooms (including newly pushed chats) publish after the first
        // wave instead of blocking behind all 100 rooms. `roomRosterProvenance`
        // still waits for `LiveRoomRosterCoverage.isComplete` before flipping
        // to `.synced`.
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
        readTasks[batch] = Task.detached { [weak self] in
            guard let self else { return }
            for (index, chunk) in chunks.enumerated() {
                guard !Task.isCancelled else { return }
                let isLast = index == chunks.count - 1
                // M-C4: cap concurrent SDK room reads on a catch-up batch.
                let reads = await BoundedConcurrency.map(
                    Array(chunk),
                    limit: RosterPreview.startupReadConcurrency
                ) { request -> ReadResult in
                    guard !Task.isCancelled,
                          self.queue.sync(execute: { self.fence.isCurrent(request.id, token: request.token) })
                    else { return ReadResult(id: request.id, token: request.token, entry: nil) }
                    let entry = await Self.read(
                        request.room, membership: request.membership, previous: request.previous,
                        forceMemberRefresh: request.forceMemberRefresh
                    )
                    return ReadResult(id: request.id, token: request.token, entry: entry)
                }
                guard !Task.isCancelled else { return }
                self.queue.async {
                    guard self.active else { return }
                    if isLast { self.readTasks[batch] = nil }
                    for read in reads {
                        let previous = self.fence.values[read.id]
                        guard self.fence.finish(read.id, token: read.token, value: read.entry) else { continue }
                        if case let .joined(row, native)? = read.entry {
                            self.awaitingPushRead.remove(read.id)
                            if row.membersCurrent { self.memberRefreshes.remove(read.id) }
                            if self.awaitingMutation.contains(read.id) { self.readyToAcknowledge.insert(read.id) }
                            self.resolvePreview(for: read.id)
                            if case let .joined(_, old)? = previous {
                                if old.preview != native.preview { self.requestSnapshot(read.id) }
                            } else if native.preview != self.resolutions[read.id]?.entry?.preview {
                                self.requestSnapshot(read.id)
                            }
                        } else if case .excluded? = read.entry {
                            if self.rooms[read.id]?.membership() != .joined { self.removedRoomIDs.insert(read.id) }
                            self.pushedRoomIDs.remove(read.id)
                            self.removePreview(for: read.id)
                        }
                    }
                    self.reconcilePreviewWatches()
                    self.publish()
                    self.scheduleBackfill()
                }
            }
        }
    }

    // These callbacks cross an SDK/runtime boundary. The existing room-list
    // queue owns the watches, retention, and pagination admission together.
    func updateIgnored(_ ids: Set<String>) {
        queue.async { [weak self] in
            guard let self, self.active, self.previews.updateIgnored(ids), !self.displaySuspended else { return }
            for id in Array(self.fence.values.keys) {
                self.resolvePreview(for: id)
                self.requestSnapshot(id)
            }
            self.publish()
            self.scheduleBackfill()
        }
    }

    func syncResumed() {
        queue.async { [weak self] in
            guard let self, self.active else { return }
            // Retry a failed setup only on transport recovery.
            for (id, watch) in self.previewWatches where watch.setup == nil && watch.timeline == nil {
                self.evictPreviewWatch(for: id)
            }
            self.reconcilePreviewWatches()
            self.backfillRecoveryGeneration &+= 1
            self.backfill.retryFailed(now: Self.monotonicMilliseconds)
            self.scheduleBackfill()
        }
    }

    func restoreStartupPreviews(_ entries: [String: RosterPreview.Entry]) -> Bool {
        queue.sync {
            guard active, publication == 0 else { return false }
            for (id, entry) in entries {
                previews.restoreStartupEntry(entry, for: id)
                resolvePreview(for: id)
            }
            if !entries.isEmpty, !roomIDs.isEmpty {
                publish()
                scheduleBackfill()
            }
            return true
        }
    }

    func observeOpenTimeline(roomID: String?, timeline: Timeline?) {
        queue.async { [weak self] in
            guard let self, self.active else { return }
            guard !self.displaySuspended else { return }
            let previous = self.openRoomID
            self.openWatch = nil
            self.openRoomID = roomID
            self.reconcilePreviewWatches()
            if let roomID, let timeline {
                let watch = PreviewWatch()
                self.openWatch = watch
                self.startWatch(watch, roomID: roomID, isOpen: true) { timeline }
                self.resolvePreview(for: roomID)
            }
            if let previous, previous != roomID { self.resolvePreview(for: previous) }
            self.publish()
            self.scheduleBackfill()
        }
    }

    private func reconcilePreviewWatches() {
        guard active, !displaySuspended else { return }
        // Membership hooks outlive the heavy timelines, so admission needs no
        // per-room Rust calls. A push stays pinned through both async reads.
        pendingPushes.removeAll { id in
            !awaitingPushRead.contains(id) && previewWatches[id]?.observer?.snapshot() != nil
                && (resolutions[id]?.state == .resolved || previewWatches[id]?.window?.reachesStart == true)
        }
        let ordered = (preferredWatchRoomIDs + roomIDs + lastRows.map(\.roomID)).filter { roomHooks[$0] != nil }
        let desired = RosterPreview.previewWatchRoomIDs(
            ordered: ordered, openRoomID: openRoomID.flatMap { roomHooks[$0] == nil ? nil : $0 },
            pushedRoomIDs: pendingPushes
        )
        for id in Array(previewWatches.keys) where !desired.contains(id) {
            evictPreviewWatch(for: id)
        }
        var opening = previewWatches.values.filter { $0.setup != nil }.count
        for id in desired where previewWatches[id] == nil {
            guard let room = rooms[id], roomHooks[id] != nil else { continue }
            pendingSnapshots.remove(id)
            snapshots[id]?.cancel()
            guard opening < RosterPreview.startupReadConcurrency else { continue }
            observeRosterTimeline(for: room)
            opening += 1
        }
        drainSnapshots()
    }

    private func evictPreviewWatch(for id: String) {
        previewWatches[id] = nil
        backfill.reset(roomID: id)
        for (attempt, task) in backfillTasks where attempt.roomID == id {
            task.cancel()
        }
    }

    private func resetRoomObservers() {
        roomHooks.removeAll()
        pendingPushes.removeAll()
        awaitingPushRead.removeAll()
        pendingSnapshots.removeAll()
        for task in snapshots.values { task.cancel() }
        snapshots.removeAll()
        memberRefreshes.removeAll()
    }

    private func observeRoomEvents(for room: Room) {
        let id = room.id()
        guard roomHooks[id] == nil else { return }
        let hooks = RoomHooks()
        roomHooks[id] = hooks
        let watchID = hooks.id
        hooks.handles = [
            room.subscribeToRoomInfoUpdates(listener: RoomMembershipLossListener { [weak self] in
                self?.queue.async { [weak self] in
                    guard let self, self.active, self.roomHooks[id]?.id == watchID else { return }
                    self.removePreview(for: id)
                    self.readAndPublish([id], forceMemberRefresh: true)
                    self.scheduleBackfill()
                }
            }),
            room.subscribeToMessageLikeEvents(eventType: messageLikeEventTypeFromString(s: "m.room.redaction"),
                listener: RosterRedactionListener(room: room) { [weak self] target in
                    self?.queue.async { [weak self] in
                        guard let self, self.active, self.roomHooks[id]?.id == watchID else { return }
                        if let target { self.previews.recordRedactions([target], in: id) }
                        else { self.previews.evictRetained(for: id) }
                        self.resolvePreview(for: id)
                        self.requestSnapshot(id)
                        self.publish()
                        self.scheduleBackfill()
                    }
                }),
            room.subscribeToMessageLikeEvents(eventType: messageLikeEventTypeFromString(s: "m.room.message"),
                listener: RosterMessageListener { [weak self] in
                    self?.queue.async { [weak self] in
                        guard let self, self.active, self.roomHooks[id]?.id == watchID,
                              self.previewWatches[id] == nil else { return }
                        self.requestSnapshot(id)
                    }
                })
        ]
    }

    // New off-screen events still need raw visibility evidence. Read a single
    // local reset, coalesce repeats, and release the listener and timeline.
    private func requestSnapshot(_ id: String) {
        guard active, !displaySuspended, roomHooks[id] != nil, previewWatches[id] == nil else { return }
        pendingSnapshots.insert(id)
        drainSnapshots()
    }

    private func drainSnapshots() {
        let opening = previewWatches.values.filter { $0.setup != nil }.count
        while snapshots.count + opening < RosterPreview.startupReadConcurrency,
              let id = pendingSnapshots.first(where: { snapshots[$0] == nil }) {
            pendingSnapshots.remove(id)
            guard let room = rooms[id], let hookID = roomHooks[id]?.id, previewWatches[id] == nil else { continue }
            snapshots[id] = Task.detached(priority: .utility) { [weak self] in
                let window = await Self.snapshotWindow(room)
                guard let self else { return }
                self.queue.async {
                    guard self.active, self.roomHooks[id]?.id == hookID else { return }
                    let cancelled = self.snapshots.removeValue(forKey: id)?.isCancelled != false
                    defer { self.drainSnapshots() }
                    guard !cancelled, let window, self.previewWatches[id] == nil,
                          !self.pendingSnapshots.contains(id) else { return }
                    self.resolvePreview(for: id, snapshot: window)
                    self.publish()
                }
            }
        }
    }

    private static func snapshotWindow(_ room: Room) async -> RosterPreview.Window? {
        guard !Task.isCancelled, room.membership() == .joined,
              let timeline = try? await room.timelineWithConfiguration(configuration: rosterTimelineConfiguration),
              !Task.isCancelled, let items = await RosterTimelineSnapshot.read(timeline),
              !Task.isCancelled else { return nil }
        return rosterPreview(from: items)
    }

    private func observeRosterTimeline(for room: Room) {
        let id = room.id()
        let watch = PreviewWatch()
        previewWatches[id] = watch
        startWatch(watch, roomID: id, isOpen: false) {
            try? await room.timelineWithConfiguration(configuration: Self.rosterTimelineConfiguration)
        }
    }

    private func startWatch(_ watch: PreviewWatch, roomID: String, isOpen: Bool,
                            makeTimeline: @escaping @Sendable () async -> Timeline?) {
        let id = watch.id
        let observer = RosterTimelineObserver { [weak self] in
            self?.queue.async { [weak self] in self?.timelineChanged(roomID, id: id, isOpen: isOpen) }
        }
        watch.observer = observer
        watch.setup = Task.detached { [weak self] in
            guard !Task.isCancelled else { return }
            let timeline = await makeTimeline()
            guard !Task.isCancelled else { return }
            var handles = [TaskHandle]()
            if let timeline {
                handles.append(await timeline.addListener(listener: observer))
                if !Task.isCancelled, let handle = try? await timeline.subscribeToBackPaginationStatus(listener: observer) {
                    handles.append(handle)
                }
            }
            let installedHandles = handles
            guard let self, !Task.isCancelled else {
                installedHandles.forEach { $0.cancel() }
                return
            }
            self.queue.async {
                guard self.active, let watch = self.watch(roomID, isOpen: isOpen), watch.id == id else {
                    installedHandles.forEach { $0.cancel() }
                    return
                }
                watch.setup = nil
                watch.timeline = timeline
                watch.handles = installedHandles
                if watch.window == nil {
                    watch.window = .init(reachesStart: observer.snapshot()?.hitStart == true)
                }
                self.timelineChanged(roomID, id: id, isOpen: isOpen)
                if !isOpen { self.reconcilePreviewWatches() }
            }
        }
    }

    private func watch(_ roomID: String, isOpen: Bool) -> PreviewWatch? {
        if isOpen { return openRoomID == roomID ? openWatch : nil }
        return previewWatches[roomID]
    }

    private func timelineChanged(_ roomID: String, id: UUID, isOpen: Bool) {
        guard active, let watch = watch(roomID, isOpen: isOpen), watch.id == id else { return }
        if let snapshot = watch.observer?.snapshot() {
            if watch.generation != snapshot.generation {
                watch.generation = snapshot.generation
                previewWatches[roomID]?.reachedStartFromOpen = false
                if !isOpen { backfill.reset(roomID: roomID) }
            }
            watch.window = Self.rosterPreview(from: snapshot.items, hitStart: snapshot.hitStart)
            previews.recordRedactions(watch.window?.redactedIDs ?? [], in: roomID)
        }
        resolvePreview(for: roomID)
        if pendingPushes.contains(roomID), watch.setup == nil { reconcilePreviewWatches() }
        publish()
        scheduleBackfill()
    }

    private func resolvePreview(for id: String, snapshot: RosterPreview.Window? = nil) {
        guard let room = rooms[id],
              case let .joined(value, native)? = fence.values[id] else { return }
        guard room.membership() == .joined else {
            removePreview(for: id)
            return
        }
        let watch = previewWatches[id]
        let openWindow = openRoomID == id ? openWatch?.window : nil
        if openWindow?.reachesStart == true { watch?.reachedStartFromOpen = true }
        var window = watch?.window ?? snapshot ?? .init()
        window.reachesStart = window.reachesStart || watch?.reachedStartFromOpen == true
        var result = previews.resolve(roomID: id, joined: true, window: window,
                                      openWindow: openWindow, native: native)
        result.suppressedUnread = (watch?.window ?? openWindow ?? snapshot)?.suppressedUnread(value.unreadCount) ?? 0
        resolutions[id] = result
        backfill.update(roomID: id, needsBackfill: result.needsBackfill && watch?.timeline != nil,
                        now: Self.monotonicMilliseconds)
    }

    private func removePreview(for id: String) {
        previews.removeRoom(id)
        readyToAcknowledge.remove(id)
        pendingPushes.removeAll { $0 == id }
        awaitingPushRead.remove(id)
        pendingSnapshots.remove(id)
        snapshots.removeValue(forKey: id)?.cancel()
        roomHooks[id] = nil
        memberRefreshes.remove(id)
        evictPreviewWatch(for: id)
        resolutions[id] = nil
        if openRoomID == id {
            openRoomID = nil
            openWatch = nil
        }
    }

    private static var monotonicMilliseconds: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    private func scheduleBackfill() {
        for (attempt, task) in backfillTasks where !backfill.isCurrent(attempt) { task.cancel() }
        backfillTimer?.cancel()
        backfillTimer = nil
        guard active, let deadline = backfill.nextDeadline else { return }
        let delay = deadline > Self.monotonicMilliseconds ? deadline - Self.monotonicMilliseconds : 0
        let timer = DispatchWorkItem { [weak self] in self?.startBackfills() }
        backfillTimer = timer
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(delay)), execute: timer)
    }

    private func startBackfills() {
        while active, let attempt = backfill.start(now: Self.monotonicMilliseconds) {
            let id = attempt.roomID
            guard let room = rooms[id], room.membership() == .joined,
                  let watch = previewWatches[id], let timeline = watch.timeline,
                  let observer = watch.observer else {
                backfill.finish(attempt)
                continue
            }
            let generation = watch.generation
            backfillTasks[attempt] = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                var failedAtRecoveryGeneration: UInt64?
                defer {
                    let failure = failedAtRecoveryGeneration
                    self.queue.async {
                        self.backfillTasks[attempt] = nil
                        if let failure {
                            self.backfill.fail(attempt)
                            // The transport may have recovered while the failed call was unwinding.
                            if failure != self.backfillRecoveryGeneration {
                                self.backfill.retryFailed(now: Self.monotonicMilliseconds)
                            }
                        } else {
                            self.backfill.finish(attempt)
                        }
                        self.scheduleBackfill()
                    }
                }
                while !Task.isCancelled {
                    let recoveryGeneration = await withCheckedContinuation { (continuation: CheckedContinuation<UInt64?, Never>) in
                        self.queue.async {
                            guard room.membership() == .joined, observer.snapshot()?.generation == generation,
                                  self.backfill.beginPage(attempt) else {
                                continuation.resume(returning: nil)
                                return
                            }
                            continuation.resume(returning: self.backfillRecoveryGeneration)
                        }
                    }
                    guard let recoveryGeneration, !Task.isCancelled else { return }
                    let hitStart: Bool
                    do {
                        hitStart = try await timeline.paginateBackwards(numEvents: RosterPreviewBackfill.pageSize)
                    } catch {
                        if !Task.isCancelled { failedAtRecoveryGeneration = recoveryGeneration }
                        return
                    }
                    guard !Task.isCancelled else { return }
                    // A fresh initial reset reads the SDK snapshot even when its
                    // ongoing diff stream has yet to deliver the page's items.
                    let items = await RosterTimelineSnapshot.read(timeline)
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        self.queue.async {
                            defer { continuation.resume() }
                            guard self.backfill.isCurrent(attempt), room.membership() == .joined,
                                  let watch = self.previewWatches[id], watch.observer === observer,
                                  let snapshot = observer.snapshot(), snapshot.generation == generation else { return }
                            if hitStart { observer.markStart(generation: generation) }
                            if let items {
                                watch.window = Self.rosterPreview(from: items, hitStart: hitStart || snapshot.hitStart)
                            } else if hitStart {
                                watch.window?.reachesStart = true
                            }
                            self.resolvePreview(for: id)
                            if self.pendingPushes.contains(id) { self.reconcilePreviewWatches() }
                            self.publish()
                        }
                    }
                    if hitStart { return }
                }
            }
        }
        scheduleBackfill()
    }

    private func publish() {
        guard !displaySuspended else { return }
        if publication == 0, fence.hasPendingReads, fence.values.isEmpty {
            return
        }
        var rows = [LiveMatrixRoomRow]()
        var invites = [LiveMatrixInvite]()
        var acknowledgments = Set<String>()
        let activeIDs = Set(roomIDs)
        var windowIDs = Set<String>()
        let orderedIDs = JoinedRoomRoster.merging(current: roomIDs,
            previous: lastRows.map(\.roomID) + fence.values.keys.sorted(), id: { $0 }, removed: { _ in false })
        for id in orderedIDs {
            switch fence.values[id] {
            case let .joined(value, _):
                if activeIDs.contains(id) { windowIDs.insert(id) }
                var row = value
                if let result = resolutions[id] { row.applyRosterPreview(result) }
                rows.append(row)
                // A successful read can precede the room's first timeline snapshot.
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
                || !removedRoomIDs.isEmpty || !acknowledgments.isEmpty
        else { return }
        lastRows = rows
        lastInvites = invites
        lastWindowRoomIDs = windowIDs
        let removed = removedRoomIDs
        removedRoomIDs.removeAll()
        publication &+= 1
        let publication = publication
        let acknowledgedRoomIDs = acknowledgments
        let previous = delivery
        delivery = Task { @MainActor [weak session, sessionEpoch, rows, invites, windowIDs] in
            await previous?.value
            guard !Task.isCancelled else { return }
            session?.publishRooms(rows, invites: invites, windowRoomIDs: windowIDs, removedRoomIDs: removed,
                                  acknowledgedRoomIDs: acknowledgedRoomIDs,
                                  publication: publication, sessionEpoch: sessionEpoch)
        }
    }

    private func roomListDiff(_ update: RoomListEntriesUpdate) -> RoomListDiff {
        func remember(_ room: Room) -> String {
            let id = room.id()
            rooms[id] = room
            return id
        }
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

    private static func read(_ room: Room, membership: Membership,
                             previous: LiveMatrixRoomRow?,
                             forceMemberRefresh: Bool) async -> Entry? {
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
            let row = await Self.row(
                from: room, info: info, previous: previous,
                forceMemberRefresh: forceMemberRefresh
            )
            entry = .joined(row, await latest)
        } else {
            entry = .invited(await invite(from: room, info: info))
        }
        guard !Task.isCancelled else { return nil }
        return room.membership() == membership ? entry : .excluded
    }

    fileprivate typealias StartupRow = (row: LiveMatrixRoomRow, preview: RosterPreview.Entry?)

    nonisolated fileprivate static func startupRows(
        from rooms: [Room], ignored: Set<String>?, previews: RosterPreview,
        prioritizedRoomIDs: [String] = [], openRoomID: String? = nil
    ) async -> [StartupRow] {
        struct Phase1Row: Sendable {
            let room: Room
            var row: LiveMatrixRoomRow
            let native: RosterPreview.NativeSummary
            var preview: RosterPreview.Entry?
            let needsTimelineFallback: Bool
        }
        var basePolicy = previews
        if let ignored { basePolicy.updateIgnored(ignored) }
        let sharedPolicy = basePolicy

        // Phase 1: bounded metadata + native summary read across local rooms.
        let phase1: [Phase1Row?] = await BoundedConcurrency.map(
            rooms, limit: RosterPreview.startupReadConcurrency
        ) { room in
            guard !Task.isCancelled else { return nil }
            async let latest = room.latestEvent()
            guard let info = try? await room.roomInfo(), info.membership == .joined, !info.isSpace
            else { return nil }
            let native = nativeSummary(await latest)
            var row = await Self.row(from: room, info: info)
            var policy = sharedPolicy
            let initial = policy.resolve(roomID: info.id, joined: true, window: .init(), native: native)
            row.applyRosterPreview(initial)
            guard room.membership() == .joined, !Task.isCancelled else { return nil }
            return Phase1Row(
                room: room, row: row, native: native, preview: initial.entry,
                needsTimelineFallback: initial.entry == nil || initial.entry?.preview != native.preview
            )
        }
        guard !Task.isCancelled else { return [] }
        var items = phase1.compactMap { $0 }

        // Phase 2: restrict fallback Timeline opens strictly to the top-15 visible
        // rooms that genuinely lack a valid native summary, bounded to concurrency 4.
        let fallbackIDs = RosterPreview.startupFallbackRoomIDs(
            candidates: items.map { item in
                .init(
                    roomID: item.row.roomID,
                    needsTimelineFallback: item.needsTimelineFallback,
                    isFavourite: item.row.isFavourite,
                    latestTimestamp: item.native.preview?.timestamp ?? item.row.latestTimestamp
                )
            },
            prioritizedRoomIDs: prioritizedRoomIDs,
            openRoomID: openRoomID
        )
        if !fallbackIDs.isEmpty {
            let fallbackInputs = fallbackIDs.compactMap { id -> (Int, Phase1Row)? in
                guard let index = items.firstIndex(where: { $0.row.roomID == id }) else { return nil }
                return (index, items[index])
            }
            let updated: [(Int, LiveMatrixRoomRow, RosterPreview.Entry?)] = await BoundedConcurrency.map(
                fallbackInputs, limit: RosterPreview.startupReadConcurrency
            ) { index, item in
                guard let window = await snapshotWindow(item.room) else { return (index, item.row, item.preview) }
                var policy = sharedPolicy
                var row = item.row
                var result = policy.resolve(roomID: row.roomID, joined: true, window: window, native: item.native)
                result.suppressedUnread = window.suppressedUnread(row.unreadCount)
                row.applyRosterPreview(result)
                return (index, row, policy.retainedEntry(for: row.roomID))
            }
            for (index, row, preview) in updated {
                items[index].row = row
                items[index].preview = preview
            }
        }
        guard !Task.isCancelled else { return [] }
        return items.compactMap { item in
            guard item.room.membership() == .joined else { return nil }
            return (item.row, item.preview)
        }
    }

    nonisolated private static func invite(from room: Room, info: RoomInfo) async -> LiveMatrixInvite {
        async let latest = room.latestEvent()
        // Every invitation's type is read, not only a small one's: a company DM or group DM
        // invitation must never read as a person's invitation, whatever its member count.
        let type = await Self.roomType(from: room)
        let preview: (timestamp: UInt64?, inviter: String?, name: String?) = switch await latest {
        case let .remoteInvite(timestamp, inviter, profile):
            (UInt64(timestamp), inviter, senderName(from: profile, userID: inviter ?? ""))
        default:
            (nil, nil, nil)
        }
        return LiveMatrixInvite(
            roomID: info.id,
            inviterID: info.inviter?.userId ?? preview.inviter,
            // Readable names only; the roster row falls back to the unnamed words.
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
        forceMemberRefresh: Bool = false
    ) async -> LiveMatrixRoomRow {
        let isChatCandidate = info.activeMembersCount <= 2
        // The fenced row already holds immutable create state. A missing
        // capture marker can mean an incomplete sync, so only cache positives.
        async let createState: RoomStateEvent? = previous?.hasCreateState == true ? nil : roomCreate(from: room)
        async let captureMarker = previous?.isCaptureRoom == true
            ? true
            : (info.activeMembersCount <= 1 ? LiveMatrixSession.hasCaptureRoomMarker(from: room) : false)
        async let botData = appBotAccountDataIfChatCandidate(from: room, isChatCandidate: isChatCandidate)
        async let privateTitleData = try? await room.accountDataRaw(eventType: ChatPrivateTitle.eventType)
        async let tagData = info.isFavourite ? (try? await room.accountDataRaw(eventType: "m.tag")) : nil
        let bot = await botData
        let create = await createState
        let type = MobileRoomTypePolicy.roomType(createContentJSON: create?.contentJson)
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
        var row = LiveMatrixRoomRow(roomID: info.id, displayName: name,
                                 avatarURL: info.avatarUrl,
                                 heroAvatarURL: heroAvatarURL(from: info, ownUserID: ownUserID, members: profiles),
                                 latestText: nil,
                                 latestPreviewContent: .none,
                                 latestSenderID: nil,
                                 latestSenderName: nil,
                                 latestIsOwn: false,
                                 latestIsNotice: false,
                                 latestSendState: .sent,
                                 latestTimestamp: nil,
                                 unreadCount: info.numUnreadMessages,
                                 notificationCount: info.numUnreadNotifications,
                                 highlightCount: info.numUnreadMentions,
                                 isMarkedUnread: info.isMarkedUnread,
                                 isFavourite: info.isFavourite,
                                 isMuted: info.cachedUserDefinedNotificationMode == .mute,
                                 isDirect: info.isDirect || info.isDm,
                                 memberUserIDs: profiles.map(\.userID).filter { $0 != ownUserID },
                                 sampledMemberUserIDs: members == nil
                                     ? LiveMatrixRoomRow.sampledMembers(read: read, heroes: info.heroes.map(\.userId),
                                                           ownUserID: ownUserID)
                                     : [],
                                 memberCount: info.activeMembersCount,
                                 roomType: type,
                                 hasCreateState: create != nil,
                                 isEncrypted: Self.encrypted(info.encryptionState),
                                 appBotHiddenAt: bot.hiddenAt,
                                 legacyAppBotMove: bot.move,
                                 memberProfiles: profiles,
                                 isLowPriority: info.isLowPriority,
                                 favouriteOrder: PersonalChatRestorePolicy.favouriteOrder(eventJSON: await tagData),
                                 topic: info.topic,
                                 privateTitle: ChatPrivateTitle.title(eventJSON: await privateTitleData),
                                 membersConfirmed: members != nil,
                                 membersCurrent: members != nil,
                                 isCaptureRoom: await captureMarker)
        row.retainRoomMetadata(from: previous)
        return row
    }

    nonisolated private static func canReuseConfirmedMembers(
        previous: LiveMatrixRoomRow?,
        info: RoomInfo,
        ownUserID: String,
        forceMemberRefresh: Bool
    ) -> Bool {
        guard !forceMemberRefresh,
              let previous,
              previous.roomID == info.id,
              previous.membersConfirmed,
              previous.membersCurrent,
              previous.memberCount == info.activeMembersCount else { return false }
        // A named DM can have no heroes. A partial hero list cannot prove
        // that the same number of people still represents the same people.
        let peers = previous.memberProfiles.filter { $0.userID != ownUserID }
        guard !peers.isEmpty, peers.count == info.heroes.count else { return false }
        return peers.allSatisfy { peer in
            guard let hero = info.heroes.first(where: { $0.userId == peer.userID }) else { return false }
            return peer.avatarURL == hero.avatarUrl
                && peer.displayName == PeopleNameWords.person(hero.displayName, userID: hero.userId)
        }
    }

    /// The other joined member's photo, including named DMs with no heroes.
    nonisolated private static func heroAvatarURL(from info: RoomInfo, ownUserID: String,
                                                  members: [LiveMatrixMemberRow]) -> String? {
        guard info.activeMembersCount <= 2 else { return nil }
        let other = members.first(where: { $0.userID != ownUserID })
        // A current member record with no photo is a real removal.
        if let other { return other.avatarURL }
        return info.heroes.first { $0.userId != ownUserID }?.avatarUrl
    }

    nonisolated private static func appBotAccountDataIfChatCandidate(
        from room: Room, isChatCandidate: Bool
    ) async -> (hiddenAt: UInt64?, move: MobileLegacyAppBotMove?) {
        guard isChatCandidate else { return (nil, nil) }
        return await appBotAccountData(from: room)
    }

    /// The desktop's per-person bot-chat notes from the SDK's cached room
    /// account data. A missing, unreadable or invalid event is simply absent:
    /// the room then stays visible and eligible.
    nonisolated private static func appBotAccountData(
        from room: Room
    ) async -> (hiddenAt: UInt64?, move: MobileLegacyAppBotMove?) {
        async let hidden = try? await room.accountDataRaw(eventType: MobileAppBotRoomAccountData.hiddenType)
        async let moved = try? await room.accountDataRaw(eventType: MobileAppBotRoomAccountData.legacyMovedType)
        return (MobileAppBotRoomAccountData.hiddenAt(eventJSON: await hidden),
                MobileAppBotRoomAccountData.legacyMove(eventJSON: await moved))
    }

    nonisolated private static func roomType(from room: Room) async -> String? {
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
            return .init(unverified: preview, local: local)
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

    nonisolated fileprivate static func rosterPreview(from items: [TimelineItem],
                                                      hitStart: Bool = false) -> RosterPreview.Window {
        var reachesStart = hitStart
        var redactedIDs = Set<String>()
        var events = [EventTimelineItem]()
        // Redaction targets and room start can occur anywhere in the window.
        // Only redactions need raw JSON during this metadata pass.
        for item in items {
            guard let event = item.asEvent() else { continue }
            if case .state(stateKey: "", content: .roomCreate) = event.content {
                reachesStart = true
            }
            if event.eventTypeRaw == "m.room.redaction",
               let target = RosterPreview.redactionTarget(json: event.lazyProvider.debugInfo().originalJson) {
                redactedIDs.insert(target)
            }
            guard case let .msgLike(message) = event.content else { continue }
            if case .redacted = message.kind {
                // The item's own ID invalidates a retained version even if it included an edit.
                redactedIDs.formUnion(RosterPreview.backingEventIDs(
                    originalID: rosterEventID(event), latestEditJSON: nil))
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
            let latestJSON = event.lazyProvider.latestJson()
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
                original: debug.originalJson, latest: latestJSON,
                backingEventIDs: RosterPreview.backingEventIDs(originalID: rosterEventID(event),
                                                               latestEditJSON: edited ? debug.latestEditJson : nil),
                local: !event.isRemote
            )
        }
    }

    nonisolated private static func rosterEventID(_ event: EventTimelineItem) -> String? {
        if case let .eventId(id) = event.eventOrTransactionId { return id }
        if case let .sent(id)? = event.localSendState { return id }
        return nil
    }

    /// The sender's own name, or nil: never their Matrix ID or its opaque localpart.
    nonisolated private static func senderName(from profile: ProfileDetails, userID: String) -> String? {
        guard case let .ready(displayName, _, _, _, _) = profile else { return nil }
        return MatrixPersonName.name(displayName, userID: userID)
    }

    nonisolated private static func isNotice(_ content: TimelineItemContent) -> Bool {
        guard case let .msgLike(messageLike) = content,
              case let .message(message) = messageLike.kind,
              case .notice = message.msgType else { return false }
        return true
    }

    nonisolated private static func isTextMessage(_ content: TimelineItemContent) -> Bool {
        guard case let .msgLike(messageLike) = content,
              case let .message(message) = messageLike.kind,
              case .text = message.msgType else { return false }
        return true
    }

    nonisolated private static func previewContent(from content: TimelineItemContent) -> RowPreview.Content {
        guard case let .msgLike(messageLike) = content else { return .none }
        switch messageLike.kind {
        case let .message(message):
            switch message.msgType {
            case let .text(value): return .text(value.body)
            case let .emote(value): return .text(value.body)
            case let .notice(value): return .text(value.body)
            case .image: return .image
            case let .file(value): return .file(name: value.filename)
            case .video: return .video
            case .audio: return .audio
            case let .location(value): return .text(value.description ?? value.body)
            case let .gallery(value): return .text(value.body)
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

private final class RosterTimelineObserver: TimelineListener, PaginationStatusListener, @unchecked Sendable {
    struct Snapshot {
        var items: [TimelineItem] = []
        var generation: UInt64 = 0
        var hitStart = false
    }

    private let lock = NSLock()
    private var value = Snapshot()
    private var receivedInitial = false
    private var closed = false
    private let changed: @Sendable () -> Void

    init(changed: @escaping @Sendable () -> Void) { self.changed = changed }

    func snapshot() -> Snapshot? { lock.withLock { closed || !receivedInitial ? nil : value } }

    func close() {
        lock.withLock {
            closed = true
            value = Snapshot()
        }
    }

    func markStart(generation: UInt64) {
        lock.withLock { if !closed, value.generation == generation { value.hitStart = true } }
    }

    func onUpdate(diff: [TimelineDiff]) {
        let applied = lock.withLock {
            guard !closed else { return false }
            var snapshot = value
            value = Snapshot()
            for update in diff {
                switch update {
                case let .append(values): snapshot.items.append(contentsOf: values)
                case let .pushFront(item): snapshot.items.insert(item, at: 0)
                case let .pushBack(item): snapshot.items.append(item)
                case .popFront: snapshot.items.removeFirst()
                case .popBack: snapshot.items.removeLast()
                case let .insert(index, item): snapshot.items.insert(item, at: Int(index))
                case let .set(index, item): snapshot.items[Int(index)] = item
                case let .remove(index): snapshot.items.remove(at: Int(index))
                case let .truncate(length): snapshot.items.removeLast(snapshot.items.count - Int(length))
                case .clear, .reset:
                    if receivedInitial {
                        snapshot.generation &+= 1
                        snapshot.hitStart = false
                    }
                    if case let .reset(items) = update { snapshot.items = items }
                    else { snapshot.items.removeAll() }
                }
            }
            value = snapshot
            receivedInitial = true
            return true
        }
        if applied { changed() }
    }

    func onUpdate(status: PaginationStatus) {
        guard case let .idle(hitStart) = status, hitStart else { return }
        let reachedStart = lock.withLock {
            guard !closed, !value.hitStart else { return false }
            value.hitStart = true
            return true
        }
        if reachedStart { changed() }
    }
}

private final class RosterMessageListener: RoomMessageLikeEventsListener {
    let changed: @Sendable () -> Void
    init(_ changed: @escaping @Sendable () -> Void) { self.changed = changed }
    func onEvent(event: RoomMessageLikeEvent) { changed() }
}

private final class RosterRedactionListener: RoomMessageLikeEventsListener {
    private let room: Room
    private let onTarget: @Sendable (String?) -> Void

    init(room: Room, onTarget: @escaping @Sendable (String?) -> Void) {
        self.room = room
        self.onTarget = onTarget
    }

    func onEvent(event: RoomMessageLikeEvent) {
        guard room.membership() == .joined else { return }
        if let target = RosterPreview.redactionTarget(json: event.contentJson, contentOnly: true) {
            onTarget(target)
            return
        }
        // In older room versions the target is outside content. The SDK's
        // typed event loader preserves it even if the timeline lost its target.
        Task { [weak self] in
            guard let self else { return }
            let redaction = try? await room.loadOrFetchEvent(eventId: event.eventId)
            guard room.membership() == .joined else { return }
            if let redaction, case let .messageLike(.roomRedaction(target, _))? = try? redaction.content() {
                onTarget(target)
            } else {
                onTarget(nil)
            }
        }
    }
}

private final class RosterTimelineSnapshot: TimelineListener {
    let continuation: AsyncStream<[TimelineItem]>.Continuation

    init(continuation: AsyncStream<[TimelineItem]>.Continuation) {
        self.continuation = continuation
    }

    static func read(_ timeline: Timeline) async -> [TimelineItem]? {
        let (stream, continuation) = AsyncStream<[TimelineItem]>.makeStream()
        let handle = await timeline.addListener(listener: RosterTimelineSnapshot(continuation: continuation))
        defer { handle.cancel() }
        // Use the initial reset when the SDK delivers one during registration.
        continuation.finish()
        return await stream.first(where: { _ in true })
    }

    func onUpdate(diff: [TimelineDiff]) {
        guard case let .reset(values)? = diff.first else { return }
        continuation.yield(values)
        continuation.finish()
    }
}

/// The roster preview: text and notices. Agents and bots send status and
/// error notices (`m.notice`); dropping them would show silence.
private func text(from content: TimelineItemContent) -> String? {
    guard case let .msgLike(messageLike) = content,
          case let .message(message) = messageLike.kind else { return nil }
    switch message.msgType {
    case .text, .notice: return message.body
    default: return nil
    }
}

/// HC-7: the private Rename's one request never follows a redirect.
private final class LiveMatrixNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async
        -> URLRequest? { nil }
}

// MARK: - Bot-room exit evidence (Plug-and-Play A5 `I-a5`)

/// `exit(roomID:forget:)` is the one leave/forget the Delete chat / Leave
/// group path may call, and only through `MobileRoomExitCoordinator`.
extension LiveMatrixSession: MobileRoomExitSession {}

extension LiveMatrixSession {
    /// The room's own `io.atum.app_bot.dm` marker: the SDK's cached state
    /// first, then one homeserver state read. Only a 404 proves absence; any
    /// marker content, a failed read or another status never does.
    func appBotMarkerState(roomID: String) async -> MobileBotRoomExitPolicy.MarkerState {
        await MobileBotRoomExitPolicy.MarkerState.probe(cached: {
            await self.hasCachedAppBotMarker(roomID: roomID)
        }, request: {
            let path = try self.captureRoomPath(roomID) + "/state/" + MobileAppBotRoomPolicy.markerEventType
            let (_, status) = try await self.authenticatedHomeserverRequest(path: path, timeout: 5)
            return status
        })
    }

    func hasCachedAppBotMarker(roomID: String) async -> Bool {
        guard let room = try? room(id: roomID),
              let events = try? await room.stateEvents(
                  eventType: stateEventTypeFromString(s: MobileAppBotRoomPolicy.markerEventType))
        else { return false }
        return events.contains { $0.stateKey.isEmpty }
    }

    func exitMembershipIsCurrent(roomID: String, count: UInt64) -> Bool {
        guard let room = try? room(id: roomID) else { return false }
        return room.membership() == .joined && room.activeMembersCount() == count
    }

    /// The room's members besides this account, read from the homeserver
    /// (joined and invited). Nil when the read fails.
    func loadedOtherMembers(roomID: String) async -> [String]? {
        do {
            try runtime.requireCurrent()
            let room = try room(id: roomID)
            let own = room.ownUserId()
            let members = try await Self.cachedMembers(from: room, synchronize: true, includeInvited: true)
            try runtime.requireCurrent()
            guard room.membership() == .joined,
                  let complete = LiveMatrixRoomRow.completeMembers(members, ownUserID: own,
                                                                   memberCount: room.activeMembersCount())
            else { return nil }
            return complete.map(\.userID).filter { $0 != own }
        } catch {
            return nil
        }
    }
}
