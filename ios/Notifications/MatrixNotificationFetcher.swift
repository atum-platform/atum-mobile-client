// Lifecycle adapted from Element X iOS's Apache-2.0 NSEUserSession pattern.
// Copyright 2023 New Vector Ltd. Modifications Copyright 2026 Anka Ventures Vietnam Company Limited.
// Licensed under the Apache License, Version 2.0; see Vendor/Notices/ElementX-NSE.md.
import Foundation
import AtumExtensionCore
import MatrixRustSDK

/// One SDK client at a time inside the extension's small memory budget.
/// Overlapping pushes queue in arrival order (at most four waiting) instead of
/// falling back to the generic alert; back-to-back queued pushes for the same
/// custody `(generation, accessToken)` reuse the single warm client and drop it
/// cleanly as soon as the queue drains or the OS signals expiry.
actor MatrixNotificationFetcher {
    static let shared = MatrixNotificationFetcher()
    private let gate = NotificationFetchGate(maxWaiters: 4)
    private var warmClient: WarmClient?
    private var activeFetch: UUID?
    private var pausing: Task<Void, Never>?
    private weak var previousClient: Client?

    private struct WarmClient {
        let generation: UUID
        let accessToken: String
        let client: Client
        let delegate: ReadOnlyNotificationSession
    }

    func fetch(roomID: String, eventID: String, copy: RichPushPresentation.Copy) async throws
        -> (notification: FetchedNotification, captureID: UUID?) {
        do {
            return try await gate.run(onDrain: { await self.dropWarmClient() }) {
                try await self.fetchOnce(roomID: roomID, eventID: eventID, copy: copy)
            }
        } catch is NotificationFetchGate.Full {
            throw NotificationFallbackReason.fetchBusy
        }
    }

    private func dropWarmClient(for fetch: UUID? = nil) async {
        if let fetch, activeFetch != fetch { return }
        if let pausing { await pausing.value; return }
        guard let warm = warmClient else { return }
        warmClient = nil
        previousClient = warm.client
        // Pause outside the cancelled delivery task. Keep the gate occupied
        // until this completes, including when expiry interrupts an SDK call.
        let pause = Task { _ = try? await warm.client.pause() }
        pausing = pause
        await pause.value
        pausing = nil
    }

    /// One retry and ten-second requests: a waking radio or a slow homeserver
    /// gets a real chance at the rich alert. `NotificationService`'s 20-second
    /// deadline and `serviceExtensionTimeWillExpire()` still bound the fetch.
    static let requestConfig = RequestConfig(retryLimit: 1, timeout: 10_000,
                                             maxConcurrentRequests: 2, maxRetryTime: 10_000)
    /// Seconds for the notification client's sync and decryption waits.
    static let notificationTimeouts = NotificationClientTimeouts(
        syncPollTimeout: 2, syncNetworkTimeout: 8, decryptionDeadline: 8,
        encryptionSyncPollTimeout: 2, encryptionSyncNetworkTimeout: 6)

    private func fetchOnce(roomID: String, eventID: String, copy: RichPushPresentation.Copy) async throws
        -> (notification: FetchedNotification, captureID: UUID?) {
        let id = UUID()
        activeFetch = id
        defer { activeFetch = nil }
        return try await withTaskCancellationHandler {
            try await resolve(roomID: roomID, eventID: eventID, copy: copy)
        } onCancel: {
            Task { await self.dropWarmClient(for: id) }
        }
    }

    private func resolve(roomID: String, eventID: String, copy: RichPushPresentation.Copy) async throws
        -> (notification: FetchedNotification, captureID: UUID?) {
        try Task.checkCancellation()
        let reader = try MatrixSessionReader.notificationReader()
        let ticket = try await MatrixNotificationSession.current()
        let (client, delegate) = try await acquireClient(for: ticket, reader: reader, roomID: roomID)
        do {
            try delegate.requireCurrent()
            try Task.checkCancellation()
            let notifications = try await client.notificationClientWithTimeouts(
                processSetup: .multipleProcesses,
                timeouts: Self.notificationTimeouts)
            let status = try await notifications.getNotification(roomId: roomID, eventId: eventID)
            try Task.checkCancellation()
            let roomType = await Self.roomType(client: client, notifications: notifications, roomID: roomID)
            // Shell revocation runs ahead of the Matrix ban: a Team Space room's name and
            // text need current authority the app wrote, else the alert stays generic
            // (and an already-decoded cold invite stays passive/silent generic).
            let sharedStore = try? NotificationSharedStore()
            let directory = sharedStore?.readDirectory()
            let allowsRichContent = TeamSpacePushAuthority.allowsRichContent(
                roomID: roomID, claimsTeamSpaceType: TeamNotificationPolicy.applies(toRoomType: roomType),
                directory: directory, ownUserID: ticket.session.userID, now: .now
            )
            let result: RichPushPresentation.Result
            if allowsRichContent, await Self.suppressesTeamNotification(
                status, client: client, notifications: notifications, roomType: roomType,
                roomID: roomID, eventID: eventID, ownUserID: ticket.session.userID
            ) {
                result = .suppress
            } else {
                // A cold invitation from someone this account blocked is dropped
                // here too. `accountData` reads the SDK's local store (the same
                // encrypted store and cross-process lock the fetch already
                // holds), so no extra request and no second shared file.
                let ignored = Self.isInvite(status)
                    ? RichPushPresentation.ignoredUserIDs(
                        accountDataJSON: try? await client.accountData(eventType: Self.ignoredUserListType))
                    : []
                result = try Self.presentation(status, eventID: eventID, ownUserID: ticket.session.userID, copy: copy,
                                               ignoredUserIDs: ignored, allowsRichContent: allowsRichContent,
                                               expectedCatalogBotUserID: directory?.catalogBotUserID(
                                                   roomID: roomID, ownUserID: ticket.session.userID))
            }
            // The big image is best effort: any failure here keeps the rich text.
            // A cold invitation never downloads the inviter's (untrusted) avatar:
            // pass nil so no remote fetch or deadline sleep task is spawned.
            let thumbnail: (@Sendable (String, Int) async throws -> Data)?
            if Self.allowsRemoteFaceImage(status) {
                thumbnail = { uri, side in
                    let source = try MediaSource.fromUrl(url: uri)
                    return try await client.getMediaThumbnail(
                        mediaSource: source, width: UInt64(side), height: UInt64(side)
                    )
                }
            } else {
                thumbnail = nil
            }
            let face = await Self.face(
                status, result: result, roomID: roomID, ownUserID: ticket.session.userID,
                store: sharedStore, directory: directory, thumbnail: thumbnail
            )
            try delegate.requireCurrent()
            try Task.checkCancellation()
            return (FetchedNotification(result: result, face: face),
                    Self.queuedCaptureID(status, result: result, eventID: eventID))
        } catch {
            await dropWarmClient()
            throw error
        }
    }

    private func acquireClient(for ticket: MatrixCustodyTicket, reader: MatrixSessionReader, roomID: String) async throws
        -> (Client, ReadOnlyNotificationSession) {
        if let warm = warmClient {
            if warm.generation == ticket.generation,
               warm.accessToken == ticket.session.accessToken,
               (try? warm.delegate.requireCurrent()) != nil {
                return (warm.client, warm.delegate)
            }
            // Always drop and pause any previous client before building a new one (1 client max).
            await dropWarmClient()
        }
        try Task.checkCancellation()
        // A timed-out SDK thumbnail may still own the previous client.
        guard previousClient == nil else { throw NotificationFallbackReason.fetchBusy }
        let paths: MatrixStorePaths
        do { paths = try MatrixStoreDirectory().requireExisting(generation: ticket.generation) }
        catch let error as MatrixStoreFailure { throw error }
        catch { throw NotificationFallbackReason.storeUnavailable }
        let oauth = try JSONSerialization.data(withJSONObject: ["client_id": ticket.session.clientID])
        guard let oauthData = String(data: oauth, encoding: .utf8) else { throw FetchFailure.unavailable }
        // Custody already refreshed under the shared lock. The SDK must never spend a token.
        let session = Session(accessToken: ticket.session.accessToken, refreshToken: nil,
                              userId: ticket.session.userID, deviceId: ticket.session.deviceID,
                              homeserverUrl: ticket.session.homeserver, oauthData: oauthData,
                              slidingSyncVersion: .unstable)
        let delegate = ReadOnlyNotificationSession(reader: reader, ticket: ticket, session: session)
        let client: Client
        do {
            client = try await ClientBuilder()
                .homeserverUrl(url: ticket.session.homeserver)
                .disableWellKnownLookup(disableWellKnownLookup: true)
                .sqliteStore(config: SqliteStoreBuilder(dataPath: paths.data.path, cachePath: paths.cache.path)
                    .passphrase(passphrase: ticket.passphrase))
                .systemIsMemoryConstrained()
                .disableAutomaticTokenRefresh()
                .autoEnableCrossSigning(autoEnableCrossSigning: false)
                .autoEnableBackups(autoEnableBackups: false)
                .slidingSyncVersionBuilder(versionBuilder: .unstable)
                .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "atum-nse-" + UUID().uuidString))
                .setSessionDelegate(sessionDelegate: delegate)
                .requestConfig(config: Self.requestConfig)
                .build()
        } catch { throw NotificationFallbackReason.sdkBuildFailed }
        do {
            try Task.checkCancellation()
            try delegate.requireCurrent()
            // No SyncService, room list, verification, backup or encryption setup.
            await client.enableAllSendQueues(enable: false)
            do { try await client.restoreSessionWith(session: session, roomLoadSettings: .one(roomId: roomID)) }
            catch { throw NotificationFallbackReason.sdkRestoreFailed }
            guard try client.userId() == session.userId, try client.deviceId() == session.deviceId,
                  let curve = await client.encryption().curve25519Key(),
                  let ed = await client.encryption().ed25519Key() else { throw FetchFailure.unavailable }
            try ticket.verifyDeviceKeys(curve25519: curve, ed25519: ed)
            try Task.checkCancellation()
            warmClient = WarmClient(generation: ticket.generation,
                                    accessToken: ticket.session.accessToken,
                                    client: client,
                                    delegate: delegate)
            return (client, delegate)
        } catch {
            try? await client.pause()
            throw error
        }
    }

    static func queuedCaptureID(_ status: NotificationStatus, result: RichPushPresentation.Result, eventID: String) -> UUID? {
        guard case .content = result, case let .event(item) = status,
              case let .timeline(event) = item.event, event.eventId() == eventID,
              case .messageLike(.roomMessage(.text, _))? = try? event.content() else { return nil }
        return CaptureQueuedCategory.captureID(trustedEventJSON: item.rawEvent, eventID: eventID)
    }

    /// Apply presentation preferences only to events the SDK notification
    /// client admitted. All account data and event facts come from Matrix.
    /// The room's `m.room.create` type, from the notification client's room or the cached one.
    private static func roomType(client: Client, notifications: NotificationClient, roomID: String) async -> String? {
        let cachedRoom = try? client.getRoom(roomId: roomID)
        guard let room = (try? notifications.getRoom(roomId: roomID)) ?? cachedRoom else { return nil }
        var create = (try? await room.stateEvents(eventType: .roomCreate))?.first { $0.stateKey.isEmpty }
        if create == nil, let cachedRoom {
            create = (try? await cachedRoom.stateEvents(eventType: .roomCreate))?.first { $0.stateKey.isEmpty }
        }
        return MobileRoomTypePolicy.roomType(createContentJSON: create?.contentJson)
    }

    private static func suppressesTeamNotification(_ status: NotificationStatus, client: Client,
                                                   notifications: NotificationClient, roomType: String?,
                                                   roomID: String, eventID: String, ownUserID: String) async -> Bool {
        guard case let .event(item) = status, case let .timeline(event) = item.event,
              event.eventId() == eventID else { return false }
        let cachedRoom = try? client.getRoom(roomId: roomID)
        guard let room = (try? notifications.getRoom(roomId: roomID)) ?? cachedRoom else { return false }
        guard TeamNotificationPolicy.applies(toRoomType: roomType) else { return false }

        let raw: String?
        do { raw = try await client.accountData(eventType: TeamNotificationPolicy.legacyType) }
        catch { return false }
        let legacy = raw.flatMap(TeamNotificationPolicy.Legacy.parse)
        guard raw == nil || legacy != nil else { return false }

        let rootID = event.threadRootEventId() ?? item.threadId
        async let account = notificationRecord(.account, client: client)
        async let hours = notificationRecord(.quietHours, client: client)
        async let channel = notificationRecord(.channel(roomID), client: client)
        async let thread = notificationRecord(rootID.map { .thread(roomID: roomID, rootID: $0) }, client: client)
        let policy = await TeamNotificationPolicy(roomID: roomID, rootID: rootID, legacy: legacy,
                                                  account: account, quietHours: hours, channel: channel, thread: thread)
        var inherited = false
        if policy.legacyChannel == .mentions || policy.legacyChannel == .nothing {
            let settings = await client.getNotificationSettings()
            do { inherited = try await settings.getUserDefinedRoomNotificationMode(roomId: roomID) == nil }
            catch { /* A failed read carries no evidence of inheritance. */ }
        }
        let now = Date.now
        if policy.suppressesAdmittedNotification(roomIsInherited: inherited, hasAttention: true, now: now) {
            return true
        }
        guard policy.suppressesAdmittedNotification(roomIsInherited: inherited, hasAttention: false, now: now)
        else { return false }

        let mentions = TeamNotificationPolicy.intentionalMentions(eventJSON: item.rawEvent, ownUserID: ownUserID)
        if mentions.direct { return false }
        if mentions.room, let levels = try? await room.getPowerLevels(),
           (try? levels.canUserTriggerRoomNotification(userId: event.senderId())) == true { return false }
        // The extension can use the SDK's cached thread summary. It does not
        // fetch thread history while the notification delivery deadline runs.
        if let rootID,
           let thread = cachedRoom?.threadListService().items().first(where: { $0.rootEvent.eventId == rootID }),
           thread.rootEvent.sender == ownUserID || thread.latestEvent?.sender == ownUserID { return false }
        return true
    }

    private static func notificationRecord(_ target: TeamNotificationPolicy.Target?, client: Client) async
        -> TeamNotificationPolicy.Record? {
        guard let target, let raw = try? await client.accountData(eventType: target.eventType) else { return nil }
        return TeamNotificationPolicy.Record.parse(raw, for: target)
    }

    static let ignoredUserListType = "m.ignored_user_list"

    /// The SDK notification item is a cold invitation (stripped invite state).
    static func isInvite(_ status: NotificationStatus) -> Bool {
        guard case let .event(item) = status, case .invite = item.event else { return false }
        return true
    }

    /// A cold invitation's sender is not yet trusted: its face never fetches
    /// a remote avatar (only an app-drawn face or a cached thumbnail).
    static func allowsRemoteFaceImage(_ status: NotificationStatus) -> Bool { !isInvite(status) }

    /// `expectedCatalogBotUserID` is the room's catalog bot as the app
    /// recorded it (`NotificationRoomDirectory.catalogBotUserID`): only that
    /// sender's Bot API push controls, read from the SDK's raw event in a
    /// room the SDK reports unencrypted, can quiet the alert or set its text.
    static func presentation(_ status: NotificationStatus, eventID: String, ownUserID: String,
                             copy: RichPushPresentation.Copy,
                             ignoredUserIDs: Set<String> = [],
                             allowsRichContent: Bool = true,
                             expectedCatalogBotUserID: String? = nil) throws -> RichPushPresentation.Result {
        if !allowsRichContent {
            if case let .event(item) = status, case let .invite(sender) = item.event {
                return RichPushPresentation.map(
                    RichPushItem(senderID: sender, senderName: item.senderInfo.displayName,
                                 roomName: item.roomInfo.displayName, isDirect: item.roomInfo.isDirect,
                                 kind: .invite),
                    ownUserID: ownUserID, copy: copy, ignoredUserIDs: ignoredUserIDs,
                    allowsRichContent: false
                )
            }
            throw NotificationFallbackReason.teamSpaceUnverified
        }
        switch status {
        case .eventFilteredOut, .eventRedacted: return .suppress
        case .eventNotFound: throw NotificationFallbackReason.eventNotFound
        case let .event(item):
            let sender: String
            let kind: RichPushItem.Kind
            var botControls: BotAPIPushControls?
            switch item.event {
            case let .invite(userID): sender = userID; kind = .invite
            case let .timeline(event):
                guard event.eventId() == eventID else { throw NotificationFallbackReason.eventMismatch }
                sender = event.senderId()
                switch try event.content() {
                case let .messageLike(content):
                    switch content {
                    case .roomEncrypted: kind = .undecryptable
                    case .sticker: kind = .sticker
                    case let .roomMessage(type, _):
                        switch type {
                        case let .text(content): kind = .text(content.body)
                        case let .notice(content): kind = .notice(content.body)
                        case let .emote(content): kind = .emote(content.body)
                        case .image: kind = .image
                        case .video: kind = .video
                        case .audio: kind = .audio
                        case .file: kind = .file
                        case .location: kind = .location
                        default: kind = .unsupported
                        }
                    default: kind = .unsupported
                    }
                case .state: kind = .unsupported
                }
                switch kind {
                case .text, .notice, .image:
                    botControls = BotAPIPushControls.verified(
                        eventJSON: item.rawEvent, sender: sender,
                        expectedCatalogBotUserID: expectedCatalogBotUserID,
                        roomIsEncrypted: item.roomInfo.isEncrypted)
                default:
                    break
                }
            }
            let result = RichPushPresentation.map(RichPushItem(senderID: sender,
                senderName: item.senderInfo.displayName, roomName: item.roomInfo.displayName,
                isDirect: item.roomInfo.isDirect, kind: kind), ownUserID: ownUserID, copy: copy,
                ignoredUserIDs: ignoredUserIDs, botControls: botControls)
            if case .generic = result { throw NotificationFallbackReason.presentationUnavailable }
            return result
        }
    }

    /// The communication plan for a fetched event and its image: the app's
    /// drawn face from the shared store, else a cached or freshly fetched SDK
    /// thumbnail (one URI at a time, each with a short deadline), else nil for
    /// the monogram. Image sources come from the SDK item and the app's
    /// directory, never from the push.
    static func face(_ status: NotificationStatus, result: RichPushPresentation.Result, roomID: String,
                     ownUserID: String, store: NotificationSharedStore?,
                     thumbnail: (@Sendable (String, Int) async throws -> Data)? = nil) async -> CommunicationFace? {
        await face(status, result: result, roomID: roomID, ownUserID: ownUserID,
                   store: store, directory: store?.readDirectory(), thumbnail: thumbnail)
    }

    static func face(_ status: NotificationStatus, result: RichPushPresentation.Result, roomID: String,
                     ownUserID: String, store: NotificationSharedStore?,
                     directory: NotificationRoomDirectory?,
                     thumbnail: (@Sendable (String, Int) async throws -> Data)? = nil) async -> CommunicationFace? {
        guard case let .content(content) = result, case let .event(item) = status else { return nil }
        let senderID: String
        switch item.event {
        case let .invite(userID): senderID = userID
        case let .timeline(event): senderID = event.senderId()
        }
        let input = CommunicationNotificationPolicy.Input(
            roomID: roomID, senderName: content.senderName, senderAvatarURI: item.senderInfo.avatarUrl,
            roomName: content.roomName, roomAvatarURI: item.roomInfo.avatarUrl, isDirect: item.roomInfo.isDirect)
        let entry = CommunicationNotificationPolicy.entry(roomID: roomID, ownUserID: ownUserID,
                                                          directory: directory)
        guard let plan = CommunicationNotificationPolicy.plan(input, entry: entry) else { return nil }
        let image = await CommunicationNotification.image(for: plan, store: store, thumbnail: thumbnail)
        return CommunicationFace(plan: plan, roomID: roomID, senderID: senderID, senderName: content.senderName,
                                 ownUserID: ownUserID, image: image)
    }

    private enum FetchFailure: Error { case unavailable }
}


/// Copy-only callback. Session mutation invalidates the result; it never writes
/// a Keychain record and cannot access the app's domain/recovery credential APIs.
private final class ReadOnlyNotificationSession: ClientSessionDelegate, @unchecked Sendable {
    private let reader: MatrixSessionReader
    private let ticket: MatrixCustodyTicket
    private let session: Session
    private let lock = NSLock()
    private var changed = false
    init(reader: MatrixSessionReader, ticket: MatrixCustodyTicket, session: Session) {
        self.reader = reader; self.ticket = ticket; self.session = session
    }
    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard userId == session.userId else { throw MatrixCustodyFailure.invalidIdentity }
        try requireCurrent()
        return session
    }
    func saveSessionInKeychain(session: Session) {
        if session != self.session { lock.withLock { changed = true } }
    }
    func requireCurrent() throws {
        guard !lock.withLock({ changed }) else { throw MatrixCustodyFailure.recoveryRequired }
        try reader.recheck(ticket)
    }
}

/// Closed public reason codes only: never interpolate errors or account/event data.
enum NotificationFallbackReason: String, Error {
    case invalidPayload = "invalid_payload", fetchBusy = "fetch_busy"
    case refreshBusy = "refresh_busy", refreshFailed = "refresh_failed"
    case refreshInterrupted = "refresh_interrupted", refreshTimeout = "refresh_timeout"
    case recordChanged = "record_changed", keychainLocked = "keychain_locked"
    case custodyUnavailable = "custody_unavailable", expired
    case storeLocked = "store_locked", storeUnavailable = "store_unavailable"
    case fetchTimeout = "fetch_timeout", fetchFailed = "fetch_failed"
    case sdkBuildFailed = "sdk_build_failed", sdkRestoreFailed = "sdk_restore_failed"
    case eventNotFound = "event_not_found", eventMismatch = "event_mismatch"
    case presentationUnavailable = "presentation_unavailable"
    case teamSpaceUnverified = "team_space_unverified"
    case systemExpiry = "system_expiry"

    static func classify(_ error: any Error) -> Self {
        if let reason = error as? Self { return reason }
        if let failure = error as? MatrixRefreshFailure {
            switch failure {
            case .busy: return .refreshBusy
            case .unavailable: return .custodyUnavailable
            case .recordChanged: return .recordChanged
            case .timedOut: return .refreshTimeout
            case .keychainLocked: return .keychainLocked
            }
        }
        if let failure = error as? OIDCGrantFailure {
            return failure == .refreshInterrupted ? .refreshInterrupted : .refreshFailed
        }
        if error is MASHTTPFailure { return .refreshFailed }
        if let failure = error as? MatrixStoreFailure {
            return failure == .locked ? .storeLocked : .storeUnavailable
        }
        if let failure = error as? MatrixCustodyFailure {
            return failure == .expired ? .expired : .custodyUnavailable
        }
        return .fetchFailed
    }
}
