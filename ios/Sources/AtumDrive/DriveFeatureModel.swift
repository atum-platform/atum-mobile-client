import Foundation
import Observation
import AtumNativeAPI

public enum LiveDriveAccessState {
    case disconnected
    case provisioning
    case denied
    case reauthenticationRequired
    case offline
    case serviceUnavailable
    case timedOut
    case secureConnectionFailed
    case rateLimited
    case storageUnavailable
    case active(any DriveReading)
}

public struct LiveDriveAccess: @unchecked Sendable {
    public let cache: DriveCache?
    public let state: LiveDriveAccessState

    public init(cache: DriveCache?, state: LiveDriveAccessState) {
        self.cache = cache
        self.state = state
    }
}

public enum DriveConnectionState: Equatable {
    case idle
    case connecting
    case disconnected
    case ready
    case provisioning
    case denied
    case reauthenticationRequired
    case offline
    case serviceUnavailable
    case timedOut
    case secureConnectionFailed
    case rateLimited
    case storageUnavailable
    case failed
}

public enum DriveDirectoryCondition: Equatable {
    case loading
    case fresh
    case stale
    case offline
    case needsConnection
    case denied
    case failed
}

public struct DriveDirectoryPresentation: Equatable {
    public var items = [DriveItem]()
    public var condition = DriveDirectoryCondition.loading
    public var isTruncated = false
    /// When this listing last came from the server in this session; a cached
    /// page shown before the network answers keeps the previous time.
    public var refreshedAt: Date?

    public init(items: [DriveItem] = [],
                condition: DriveDirectoryCondition = .loading,
                isTruncated: Bool = false,
                refreshedAt: Date? = nil) {
        self.items = items
        self.condition = condition
        self.isTruncated = isTruncated
        self.refreshedAt = refreshedAt
    }
}

public enum DriveNotice: String, Identifiable {
    case needsConnection
    case downloadFailed
    case lowDisk
    case serverQuota
    case denied
    case changed
    case storageUnavailable

    public var id: String { rawValue }
}

public enum DriveLocalPresentation: Sendable {
    case quickLook
    case export
}

public struct DrivePreview: Identifiable {
    public let id = UUID()
    public let url: URL
    public let name: String
    public let isStale: Bool
    public let presentation: DriveLocalPresentation

    public init(url: URL, name: String, isStale: Bool,
                presentation: DriveLocalPresentation) {
        self.url = url
        self.name = name
        self.isStale = isStale
        self.presentation = presentation
    }
}

/// The swipeable preview over a folder's pictures and PDFs, opened at one of them.
public struct DriveGallery: Identifiable, Equatable {
    public let id = UUID()
    public let items: [DriveItem]
    public let startID: String

    public init(items: [DriveItem], startID: String) {
        self.items = items
        self.startID = startID
    }
}

/// One gallery page's file: on this iPhone (possibly an older kept copy while
/// offline), or not, with what to say about it.
public enum DriveGalleryFile: Equatable {
    case ready(URL, isStale: Bool)
    case failed(DriveNotice?)
}

/// The write session a `+` action or the Uploads sheet was opened in: this
/// model, its account generation, and the folder captured at that moment. A
/// picker, scan or queue control that comes back after the account changed
/// (sign-out, another account, withdrawal) no longer matches and does nothing.
public struct DriveWriteSession: Hashable, Sendable {
    public let modelID: ObjectIdentifier
    public let generation: UInt64
    public let parentID: String

    public init(modelID: ObjectIdentifier, generation: UInt64, parentID: String) {
        self.modelID = modelID
        self.generation = generation
        self.parentID = parentID
    }
}

@MainActor
@Observable
@available(macOS 14.0, *)
public final class DriveFeatureModel {
    public typealias Access = @MainActor () async throws -> LiveDriveAccess

    public private(set) var connection = DriveConnectionState.idle
    public private(set) var directories = [String: DriveDirectoryPresentation]()
    public private(set) var rootDriveID: String?
    public private(set) var keptItemIDs = Set<String>()
    public private(set) var busyItemIDs = Set<String>()
    public private(set) var transferProgress = [String: Double]()
    public private(set) var lastExitReason: DriveExitReason?
    public private(set) var currentParentID: String = DrivePage.rootParentID
    public private(set) var currentParentPath: [String] = []
    public private(set) var isCreatingItem: Bool = false
    public private(set) var uploads: [DriveUploadTaskItem] = []
    /// Bumped whenever the account behind this model changes or is withdrawn.
    /// Writes and queue changes that carry an older value are refused.
    public private(set) var writeSessionGeneration: UInt64 = 0
    /// The server's `atum.drive-write/1` grants for the active session;
    /// `.disabled` until read, on any account change and on any refusal.
    public private(set) var writeCapability = DriveWriteCapability.disabled
    public var preview: DrivePreview?
    public var gallery: DriveGallery?
    public var notice: DriveNotice?
    /// The clock a fresh listing is stamped with (tests pin it).
    @ObservationIgnored public var now: () -> Date = Date.init

    /// Whether write operations (`+` creation & upload) can run right now:
    /// a ready Drive with a writer, and at least one server grant.
    public var canWrite: Bool {
        connection == .ready && activeWriter != nil && rootDriveID != nil
            && writeCapability.canWrite
    }

    /// Whether `grant`'s row (New folder, New document, New spreadsheet,
    /// uploads and scans) may be offered and submitted right now.
    public func canPerform(_ grant: DriveWriteGrant) -> Bool {
        canWrite && writeCapability.allows(grant)
    }

    /// The write session for an action aimed at `parentID`, captured now.
    public func writeSession(parentID: String) -> DriveWriteSession {
        DriveWriteSession(modelID: ObjectIdentifier(self), generation: generation, parentID: parentID)
    }

    /// Whether `session` still belongs to this model's current account.
    public func isCurrent(_ session: DriveWriteSession) -> Bool {
        session.modelID == ObjectIdentifier(self) && session.generation == generation
    }

    @ObservationIgnored private var accountID: String?
    @ObservationIgnored private var installationGeneration: UInt64?
    @ObservationIgnored private var capabilityRequestSerial: UInt64 = 0
    @ObservationIgnored private var resumeAccess: Access?
    @ObservationIgnored private var connectAccess: Access?
    @ObservationIgnored private var cache: DriveCache?
    @ObservationIgnored private var client: (any DriveReading)?
    @ObservationIgnored private let injectedWriter: (any DriveWriting)?
    @ObservationIgnored private var configuredWriter: (any DriveWriting)?
    @ObservationIgnored private let uploadStagingRoot: URL?
    @ObservationIgnored private var uploadStore: DriveUploadStagingStore?
    @ObservationIgnored private var uploadTasks = [UUID: Task<Void, Never>]()
    @ObservationIgnored private var verifiedTransferHandles = [UUID: URL]()
    @ObservationIgnored var testHookAfterRefreshKept: (@MainActor () async -> Void)?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var provisioningTask: Task<Void, Never>?
    @ObservationIgnored private var retryTasks = [String: Task<Void, Never>]()
    @ObservationIgnored private var retryCounts = [String: Int]()
    @ObservationIgnored private var provisioningAttempts = 0
    @ObservationIgnored private var transferTasks = [String: Task<Void, Never>]()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var generation: UInt64 = 0

    private var activeWriter: (any DriveWriting)? {
        configuredWriter ?? injectedWriter ?? (client as? any DriveWriting)
    }

    public init(writer: (any DriveWriting)? = nil, uploadStagingRoot: URL? = nil) {
        injectedWriter = writer
        self.uploadStagingRoot = uploadStagingRoot
    }

    public func configure(accountID: String,
                          installationGeneration: UInt64? = nil,
                          resume: @escaping Access,
                          connect: @escaping Access,
                          writer: (any DriveWriting)? = nil) {
        if self.accountID == accountID {
            if self.installationGeneration == installationGeneration {
                resumeAccess = resume
                connectAccess = connect
                if let writer { configuredWriter = writer }
                return
            }
            // Sol R2 P1 #1: same account under a new installation generation
            // (`LiveAppModel` retired the installation's Drive session). Fence
            // active presentations/writes by bumping generation and tearing
            // down the retired client, while preserving the same-account queue.
            bumpGeneration()
            startTask?.cancel()
            provisioningTask?.cancel()
            retryTasks.values.forEach { $0.cancel() }
            transferTasks.values.forEach { $0.cancel() }
            uploadTasks.values.forEach { $0.cancel() }
            startTask = nil
            provisioningTask = nil
            retryTasks = [:]
            retryCounts = [:]
            provisioningAttempts = 0
            transferTasks = [:]
            uploadTasks = [:]
            verifiedTransferHandles = [:]
            started = false
            lastExitReason = nil
            self.installationGeneration = installationGeneration
            resumeAccess = resume
            connectAccess = connect
            if let writer { configuredWriter = writer }
            cache = nil
            client = nil
            connection = .idle
            rootDriveID = nil
            isCreatingItem = false
            var requeuedInFlight = false
            for idx in uploads.indices where uploads[idx].state == .uploading {
                uploads[idx].state = .queued
                requeuedInFlight = true
            }
            if requeuedInFlight {
                try? uploadStore?.save(uploads)
            }
            return
        }
        bumpGeneration()
        startTask?.cancel()
        provisioningTask?.cancel()
        retryTasks.values.forEach { $0.cancel() }
        uploadTasks.values.forEach { $0.cancel() }
        startTask = nil
        provisioningTask = nil
        retryTasks = [:]
        retryCounts = [:]
        provisioningAttempts = 0
        transferTasks.values.forEach { $0.cancel() }
        transferTasks = [:]
        uploadTasks = [:]
        verifiedTransferHandles = [:]
        started = false
        lastExitReason = nil
        self.accountID = accountID
        self.installationGeneration = installationGeneration
        resumeAccess = resume
        connectAccess = connect
        configuredWriter = writer
        cache = nil
        client = nil
        connection = .idle
        directories = [:]
        rootDriveID = nil
        currentParentID = DrivePage.rootParentID
        currentParentPath = []
        isCreatingItem = false
        keptItemIDs = []
        busyItemIDs = []
        transferProgress = [:]
        preview = nil
        gallery = nil
        notice = nil
        let store = DriveUploadStagingStore(
            root: uploadStagingRoot ?? DriveUploadStagingStore.defaultRoot(),
            accountID: accountID
        )
        uploadStore = store
        let origin = activeWriter?.writeServerOrigin
        uploads = store.load(allowedOrigin: origin)
        for item in uploads {
            if let loc = item.resumeLocation,
               DrivePathValidation.isVerifiedTUSTransferURL(loc, matchingOrigin: origin) {
                verifiedTransferHandles[item.id] = loc
            }
        }
    }

    /// A new account session: every captured write session goes stale and
    /// the grants are re-read before anything may be written again.
    private func bumpGeneration() {
        generation &+= 1
        capabilityRequestSerial &+= 1
        writeSessionGeneration = generation
        writeCapability = .disabled
    }

    /// Re-reads the server's write grants (when the New sheet opens, after
    /// connecting, and after any refusal). Fails closed.
    public func refreshWriteCapability() async {
        await refreshWriteCapability(token: generation)
    }

    private func refreshWriteCapability(token: UInt64) async {
        guard token == generation else { return }
        capabilityRequestSerial &+= 1
        let serial = capabilityRequestSerial
        // The grants belong to the active session's server: read them from
        // the session's client when it writes, else from the injected writer.
        guard client != nil,
              let source = (client as? any DriveWriting) ?? activeWriter else {
            writeCapability = .disabled
            return
        }
        let read = await source.readWriteCapability()
        guard token == generation, serial == capabilityRequestSerial else { return }
        writeCapability = read
    }

    /// A refusal (`403`, including `rollout_withdrawn`): nothing more is
    /// offered until the server says so again. Supersedes any in-flight
    /// capability read from before the refusal (Sol R2 P1 #2).
    private func failClosedAfterRefusal(token: UInt64) async {
        guard token == generation else { return }
        capabilityRequestSerial &+= 1
        writeCapability = .disabled
        await refreshWriteCapability(token: token)
    }

    /// Sol R3 P1 #3: the account/domain grant behind Drive suffered a terminal
    /// rejection (`domainRecoveryState == .reauthenticationRequired`). Drop the
    /// retired client, fail writes closed, and keep Drive in
    /// `.reauthenticationRequired` so **Sign in again** stays available even
    /// when a listing's own error maps to `.serviceUnavailable`.
    public func requireReauthentication() {
        guard accountID != nil else { return }
        retryTasks.values.forEach { $0.cancel() }
        retryTasks = [:]
        client = nil
        capabilityRequestSerial &+= 1
        writeCapability = .disabled
        connection = .reauthenticationRequired
        setRootCondition(.needsConnection)
    }

    /// "Sign in again" for Drive: `renew` repairs the account grant (the
    /// app's domain re-authentication) and returns `true` only when renewal
    /// actually succeeded for this same account/installation. Only then does
    /// Drive reconnect and requeue uploads that stopped for sign-in, keeping
    /// their staged files and resume handles (Sol R2 P1 #3).
    public func reauthenticate(renewing renew: @MainActor () async -> Bool) async {
        guard accountID != nil else { return }
        let token = generation
        let renewed = await renew()
        guard renewed, token == generation else { return }
        await connect()
        guard token == generation, connection == .ready else { return }
        if !writeCapability.allows(.upload) {
            await refreshWriteCapability(token: token)
            guard token == generation, connection == .ready else { return }
        }
        if requeueFailedUploads(where: { $0 == .unauthenticated })
            || uploads.contains(where: { $0.state == .queued }) {
            pumpUploads()
        }
    }

    /// The network came back (sync recovered, or the app returned to the
    /// foreground). Uploads paused offline resume once Drive confirms the
    /// connection and upload grant for this same account (Sol R2 P1 #4).
    public func networkRecovered() async {
        guard accountID != nil else { return }
        let token = generation
        if connection == .ready {
            await resumeOfflineUploads(token: token)
            return
        }
        let hasPending = uploads.contains { $0.state == .failed(.offline) || $0.state == .queued }
        guard connection == .offline || hasPending else { return }
        await connect()
        guard token == generation, connection == .ready else { return }
        await resumeOfflineUploads(token: token)
    }

    public func start() async {
        guard !started, startTask == nil, let resumeAccess else { return }
        started = true
        let token = generation
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let access = try await resumeAccess()
                guard token == generation else { return }
                await receive(access, refreshRoot: true, token: token)
            } catch {
                guard token == generation else { return }
                connection = Self.connection(for: error)
                var root = directories[DrivePage.rootParentID] ?? .init()
                root.condition = root.items.isEmpty ? .failed : .stale
                directories[DrivePage.rootParentID] = root
            }
            if token == generation { startTask = nil }
        }
        startTask = task
        await task.value
    }

    public func connect() async {
        guard connection != .connecting, let connectAccess else { return }
        connection = .connecting
        let token = generation
        do {
            let access = try await connectAccess()
            guard token == generation else { return }
            await receive(access, refreshRoot: true, token: token)
        } catch {
            guard token == generation else { return }
            connection = Self.connection(for: error)
        }
    }

    public func directory(parentID: String) -> DriveDirectoryPresentation {
        directories[parentID] ?? .init()
    }

    public func load(parentID: String, driveID: String?) async {
        let token = generation
        let targetCache = cache
        let activeClient = client
        if let targetCache {
            do {
                if let page = try await targetCache.page(parentID: parentID) {
                    guard token == generation else { return }
                    publish(page, condition: activeClient == nil ? .stale : .loading)
                    await refreshKept(page.items, cache: targetCache, token: token)
                    guard token == generation else { return }
                }
            } catch {
                guard token == generation else { return }
                notice = .storageUnavailable
            }
        }

        guard token == generation else { return }
        guard let activeClient else {
            var value = directories[parentID] ?? .init()
            value.condition = value.items.isEmpty ? .needsConnection : .stale
            directories[parentID] = value
            return
        }
        var loading = directories[parentID] ?? .init()
        if loading.items.isEmpty { loading.condition = .loading }
        directories[parentID] = loading
        let listingDriveID = driveID ?? rootDriveID
        do {
            let page: DrivePage
            if parentID == DrivePage.rootParentID {
                page = try await activeClient.rootPage()
            } else {
                guard let listingDriveID else { throw DriveFailure.invalidRequest }
                page = try await activeClient.children(driveID: listingDriveID, parentID: parentID)
            }
            guard token == generation else { return }
            publish(page, condition: .fresh)
            if let targetCache {
                await refreshKept(page.items, cache: targetCache, token: token)
            }
            if let hook = testHookAfterRefreshKept {
                await hook()
            }
            guard token == generation else { return }
            if let targetCache {
                do {
                    try await targetCache.store(page: page)
                    guard token == generation else { return }
                } catch {
                    guard token == generation else { return }
                    notice = .storageUnavailable
                }
            }
            guard token == generation else { return }
            retryTasks[parentID]?.cancel()
            retryTasks[parentID] = nil
            retryCounts[parentID] = nil
            connection = .ready
            // A listing answered for this account: the connection is
            // confirmed, so refresh capability if needed and resume uploads
            // paused offline or waiting in the queue (Sol R2 P1 #4).
            await resumeOfflineUploads(token: token)
        } catch {
            guard token == generation else { return }
            publishFailure(error, parentID: parentID, driveID: listingDriveID)
        }
    }

    public func open(_ item: DriveItem) async {
        await transfer(item, sharing: false)
    }

    /// Downloads the file if it is not on this iPhone yet, then offers the
    /// share sheet for it.
    public func share(_ item: DriveItem) async {
        await transfer(item, sharing: true)
    }

    private func transfer(_ item: DriveItem, sharing: Bool) async {
        guard item.kind == .file, transferTasks[item.id] == nil else { return }
        let token = generation
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performOpen(item, sharing: sharing)
        }
        transferTasks[item.id] = task
        await task.value
        if token == generation {
            transferTasks[item.id] = nil
        }
    }

    /// Opens the swipeable preview at `item`, over `items` (the folder's
    /// pictures and PDFs in the order it shows them).
    public func openGallery(_ items: [DriveItem], startingAt item: DriveItem) {
        let pages = DriveGalleryPolicy.items(items)
        guard pages.contains(where: { $0.id == item.id }) else { return }
        gallery = DriveGallery(items: pages, startID: item.id)
    }

    /// One gallery page's file, downloaded if needed. A failure is said on the
    /// page itself, so it never raises the screen's alert behind the sheet.
    public func galleryFile(for item: DriveItem) async -> DriveGalleryFile {
        await galleryFile(for: item, forceDownload: false)
    }

    private func galleryFile(for item: DriveItem, forceDownload: Bool) async -> DriveGalleryFile {
        guard item.kind == .file else { return .failed(nil) }
        let token = generation
        busyItemIDs.insert(item.id)
        defer {
            if token == generation {
                busyItemIDs.remove(item.id)
                transferProgress[item.id] = nil
            }
        }
        do {
            let local = try await localFile(for: item, keepOffline: false, token: token,
                                            forceDownload: forceDownload)
            try requireCurrent(token)
            return .ready(local.url, isStale: local.isStale || connection != .ready)
        } catch {
            if error is CancellationError || error as? DriveFailure == .cancelled {
                return .failed(nil)
            }
            guard token == generation else { return .failed(nil) }
            return .failed(transferNotice(for: error))
        }
    }

    /// The gallery's current page: its file is kept from budget eviction while
    /// shown (a prefetch of the next page can't delete it).
    public func holdGalleryPage(_ item: DriveItem) async {
        let targetCache = cache
        try? await targetCache?.holdPreview(item)
    }

    /// Retry for a page whose file would not render: download it again even
    /// though this iPhone has a copy of the right size, replacing that copy.
    /// A file kept offline stays kept (the cache carries the setting over on
    /// commit), and if the download fails the old copy is left as it was.
    public func retryGalleryPage(_ item: DriveItem) async -> DriveGalleryFile {
        await galleryFile(for: item, forceDownload: true)
    }

    public func dismissGallery() {
        gallery = nil
        guard let cache else { return }
        Task { try? await cache.releasePreview() }
    }

    private func performOpen(_ item: DriveItem, sharing: Bool) async {
        let token = generation
        busyItemIDs.insert(item.id)
        defer {
            if token == generation {
                busyItemIDs.remove(item.id)
                transferProgress[item.id] = nil
            }
        }
        do {
            let local = try await localFile(for: item, keepOffline: false, token: token)
            guard !Task.isCancelled, token == generation else { return }
            preview = DrivePreview(
                url: local.url,
                name: item.name,
                isStale: local.isStale || connection != .ready,
                presentation: !sharing && DrivePreviewPolicy.allowsQuickLook(item)
                    ? .quickLook : .export
            )
        } catch {
            if error is CancellationError || error as? DriveFailure == .cancelled { return }
            guard !Task.isCancelled, token == generation else { return }
            if error as? DriveFailure == .notFound {
                await load(parentID: item.parentID ?? DrivePage.rootParentID,
                           driveID: rootDriveID ?? item.parentDriveID)
                guard !Task.isCancelled, token == generation else { return }
            }
            publishTransferFailure(error)
        }
    }

    public func toggleKeepOffline(_ item: DriveItem) async {
        guard item.kind == .file, transferTasks[item.id] == nil, let cache else { return }
        let token = generation
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performToggleKeepOffline(item, cache: cache)
        }
        transferTasks[item.id] = task
        await task.value
        if token == generation {
            transferTasks[item.id] = nil
        }
    }

    private func performToggleKeepOffline(_ item: DriveItem, cache: DriveCache) async {
        let token = generation
        busyItemIDs.insert(item.id)
        defer {
            if token == generation {
                busyItemIDs.remove(item.id)
                transferProgress[item.id] = nil
            }
        }
        do {
            if keptItemIDs.contains(item.id) {
                try await cache.setKept(false, for: item)
                guard !Task.isCancelled, token == generation else { return }
                keptItemIDs.remove(item.id)
            } else {
                _ = try await localFile(for: item, keepOffline: true, token: token)
                guard !Task.isCancelled, token == generation else { return }
                keptItemIDs.insert(item.id)
            }
        } catch {
            if error is CancellationError || error as? DriveFailure == .cancelled { return }
            guard !Task.isCancelled, token == generation else { return }
            publishTransferFailure(error)
        }
    }

    public func dismissPreview() {
        preview = nil
        guard let cache else { return }
        Task { try? await cache.releasePreview() }
    }

    public func cancelTransfer(itemID: String) {
        transferTasks[itemID]?.cancel()
    }

    // MARK: - RD-9 Folder Context, Creation & Staged Upload Queue

    /// Tracks the currently viewed folder so `+` actions default to the open destination.
    public func setCurrentFolder(parentID: String, parentPath: [String], driveID: String? = nil) {
        currentParentID = parentID
        currentParentPath = parentPath
        if rootDriveID == nil, let driveID {
            rootDriveID = driveID
        }
    }

    /// Computes a collision-free folder name (`Untitled folder`, `Untitled folder 2`, …)
    /// against the items currently listed in `parentID`.
    public func suggestedUniqueFolderName(base: String, parentID: String? = nil) -> String {
        let targetParentID = parentID ?? currentParentID
        return DrivePathValidation.uniqueFolderName(
            base: base,
            existingNames: existingNames(in: targetParentID)
        )
    }

    /// Computes a collision-free document/spreadsheet name (`Untitled document.md`,
    /// `Untitled document 2.md`, …) against the items currently listed in `parentID`.
    public func suggestedUniqueDocumentName(
        base: String,
        kind: DriveNewFileKind,
        parentID: String? = nil
    ) -> String {
        let targetParentID = parentID ?? currentParentID
        return DrivePathValidation.uniqueFileName(
            base: base,
            fileExtension: kind.fileExtension,
            existingNames: existingNames(in: targetParentID)
        )
    }

    /// Computes a collision-free upload file name against both listed items and pending uploads.
    public func suggestedUniqueUploadName(fileName: String, parentID: String? = nil) -> String {
        let targetParentID = parentID ?? currentParentID
        let existing = existingNames(in: targetParentID).union(pendingUploadNames(in: targetParentID))
        return DrivePathValidation.uniqueFileName(base: fileName, existingNames: existing)
    }

    /// Creates a new folder (`MKCOL`) in the currently viewed (or specified) folder
    /// and refreshes that folder's listing upon success.
    @discardableResult
    public func createFolder(
        named rawName: String,
        in parentID: String? = nil,
        parentPath: [String]? = nil,
        driveID: String? = nil,
        deduplicateOnCollision: Bool = false,
        expectedGeneration: UInt64? = nil
    ) async throws -> DriveCreatedItem {
        try requireWrite(.folder, expectedGeneration: expectedGeneration)
        let validatedName = try DrivePathValidation.validateSegment(rawName)
        let targetParentID = parentID ?? currentParentID
        let targetParentPath = try DrivePathValidation.validatePath(parentPath ?? currentParentPath)
        guard let writer = activeWriter,
              let activeClient = client,
              let targetDriveID = driveID ?? rootDriveID else {
            throw unavailableWriteFailure()
        }

        let token = generation
        isCreatingItem = true
        defer {
            if token == generation { isCreatingItem = false }
        }
        do {
            let livePage = try await verifyParentAndFetchLivePage(
                driveID: targetDriveID,
                parentID: targetParentID,
                parentPath: targetParentPath,
                client: activeClient,
                token: token
            )
            let serverNames = Set(livePage.items.map(\.name))
            let finalName: String
            if deduplicateOnCollision {
                finalName = DrivePathValidation.uniqueFolderName(
                    base: validatedName,
                    existingNames: serverNames
                )
            } else {
                let occupied = Self.canonicalNameSet(serverNames)
                if occupied.contains(Self.canonicalName(validatedName)) {
                    throw DriveWriteFailure.alreadyExists
                }
                finalName = validatedName
            }
            guard !Task.isCancelled, token == generation, writeCapability.allows(.folder) else {
                throw token == generation && !Task.isCancelled ? DriveWriteFailure.denied(.notAllowed) : DriveWriteFailure.cancelled
            }
            let created = try await writer.createFolder(
                driveID: targetDriveID,
                parentPath: targetParentPath,
                name: finalName,
                isCurrent: { [weak self] in self?.generation == token && self?.writeCapability.allows(.folder) == true }
            )
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            await load(parentID: targetParentID, driveID: targetDriveID)
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            return created
        } catch {
            let writeFailure = Self.mapWriteError(error)
            if token == generation { applyWriteConnectionImpact(writeFailure) }
            if case .denied = writeFailure { await failClosedAfterRefusal(token: token) }
            throw writeFailure
        }
    }

    /// Creates a new document (`.md`) or spreadsheet (`.csv`) (`PUT` with `If-None-Match: *`)
    /// in the currently viewed (or specified) folder and refreshes that folder on success.
    @discardableResult
    public func createDocument(
        named rawName: String,
        kind: DriveNewFileKind,
        in parentID: String? = nil,
        parentPath: [String]? = nil,
        driveID: String? = nil,
        deduplicateOnCollision: Bool = false,
        expectedGeneration: UInt64? = nil
    ) async throws -> DriveCreatedItem {
        try requireWrite(kind == .spreadsheet ? .spreadsheet : .document,
                         expectedGeneration: expectedGeneration)
        let validatedBase = try DrivePathValidation.validateSegment(rawName)
        let targetParentID = parentID ?? currentParentID
        let targetParentPath = try DrivePathValidation.validatePath(parentPath ?? currentParentPath)
        guard let writer = activeWriter,
              let activeClient = client,
              let targetDriveID = driveID ?? rootDriveID else {
            throw unavailableWriteFailure()
        }

        let token = generation
        isCreatingItem = true
        defer {
            if token == generation { isCreatingItem = false }
        }
        do {
            let livePage = try await verifyParentAndFetchLivePage(
                driveID: targetDriveID,
                parentID: targetParentID,
                parentPath: targetParentPath,
                client: activeClient,
                token: token
            )
            let serverNames = Set(livePage.items.map(\.name))
            let docGrant: DriveWriteGrant = kind == .spreadsheet ? .spreadsheet : .document
            let finalName = try await resolveCreateOnlyName(
                base: validatedBase,
                nonDeduplicatedName: kind.normalizedFileName(from: validatedBase),
                fileExtension: kind.fileExtension,
                existingNames: serverNames,
                pageIsTruncated: livePage.isTruncated,
                deduplicateOnCollision: deduplicateOnCollision,
                driveID: targetDriveID,
                parentPath: targetParentPath,
                writer: writer,
                grant: docGrant,
                token: token
            )
            guard !Task.isCancelled, token == generation, writeCapability.allows(docGrant) else {
                throw token == generation && !Task.isCancelled ? DriveWriteFailure.denied(.notAllowed) : DriveWriteFailure.cancelled
            }
            let created = try await writer.createDocument(
                driveID: targetDriveID,
                parentPath: targetParentPath,
                name: finalName,
                kind: kind,
                isCurrent: { [weak self] in self?.generation == token && self?.writeCapability.allows(docGrant) == true }
            )
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            await load(parentID: targetParentID, driveID: targetDriveID)
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            return created
        } catch {
            let writeFailure = Self.mapWriteError(error)
            if token == generation { applyWriteConnectionImpact(writeFailure) }
            if case .denied = writeFailure { await failClosedAfterRefusal(token: token) }
            throw writeFailure
        }
    }

    /// Stages a local file into the account-scoped upload directory and enqueues
    /// it for resumable nested TUS 1.0.0 upload.
    @discardableResult
    public func enqueueUpload(
        fileURL: URL,
        fileName: String,
        contentType: String,
        parentID: String? = nil,
        parentPath: [String]? = nil,
        driveID: String? = nil,
        deduplicateOnCollision: Bool = false,
        expectedGeneration: UInt64? = nil
    ) throws -> DriveUploadTaskItem {
        // Before any byte is copied: a stale session never stages into
        // another account's store, and an ungranted upload stages nothing.
        try requireWrite(.upload, expectedGeneration: expectedGeneration)
        let validatedName = try DrivePathValidation.validateSegment(fileName)
        let targetParentID = parentID ?? currentParentID
        let targetParentPath = try DrivePathValidation.validatePath(parentPath ?? currentParentPath)
        guard let targetDriveID = driveID ?? rootDriveID else {
            throw unavailableWriteFailure()
        }
        guard let store = uploadStore else {
            throw DriveWriteFailure.unauthenticated
        }
        let finalName = deduplicateOnCollision
            ? suggestedUniqueUploadName(fileName: validatedName, parentID: targetParentID)
            : validatedName
        let id = UUID()
        let staged = try store.stageFile(from: fileURL, id: id, fileName: finalName)
        let item = DriveUploadTaskItem(
            id: id,
            fileName: finalName,
            contentType: contentType,
            stagedURL: staged.url,
            parentDriveID: targetDriveID,
            parentID: targetParentID,
            parentPath: targetParentPath,
            totalBytes: staged.totalBytes,
            bytesSent: 0,
            resumeLocation: nil,
            deduplicateOnCollision: deduplicateOnCollision,
            hasSentBytes: false,
            state: .queued,
            createdAt: now()
        )
        let previousUploads = uploads
        uploads.append(item)
        do {
            try store.save(uploads)
        } catch {
            uploads = previousUploads
            store.removeStagedFile(at: staged.url)
            try? FileManager.default.removeItem(at: staged.url)
            throw error
        }
        pumpUploads()
        return item
    }

    /// Stages in-memory bytes (such as a scanned PDF or exported photo) into the
    /// account-scoped upload directory and enqueues it for TUS 1.0.0 upload.
    @discardableResult
    public func enqueueUpload(
        data: Data,
        fileName: String,
        contentType: String,
        parentID: String? = nil,
        parentPath: [String]? = nil,
        driveID: String? = nil,
        deduplicateOnCollision: Bool = false,
        expectedGeneration: UInt64? = nil
    ) throws -> DriveUploadTaskItem {
        // Before any byte is copied: a stale session never stages into
        // another account's store, and an ungranted upload stages nothing.
        try requireWrite(.upload, expectedGeneration: expectedGeneration)
        let validatedName = try DrivePathValidation.validateSegment(fileName)
        let targetParentID = parentID ?? currentParentID
        let targetParentPath = try DrivePathValidation.validatePath(parentPath ?? currentParentPath)
        guard let targetDriveID = driveID ?? rootDriveID else {
            throw unavailableWriteFailure()
        }
        guard let store = uploadStore else {
            throw DriveWriteFailure.unauthenticated
        }
        let finalName = deduplicateOnCollision
            ? suggestedUniqueUploadName(fileName: validatedName, parentID: targetParentID)
            : validatedName
        let id = UUID()
        let staged = try store.stageData(data, id: id, fileName: finalName)
        let item = DriveUploadTaskItem(
            id: id,
            fileName: finalName,
            contentType: contentType,
            stagedURL: staged.url,
            parentDriveID: targetDriveID,
            parentID: targetParentID,
            parentPath: targetParentPath,
            totalBytes: staged.totalBytes,
            bytesSent: 0,
            resumeLocation: nil,
            deduplicateOnCollision: deduplicateOnCollision,
            hasSentBytes: false,
            state: .queued,
            createdAt: now()
        )
        let previousUploads = uploads
        uploads.append(item)
        do {
            try store.save(uploads)
        } catch {
            uploads = previousUploads
            store.removeStagedFile(at: staged.url)
            try? FileManager.default.removeItem(at: staged.url)
            throw error
        }
        pumpUploads()
        return item
    }

    /// Re-queues a failed upload so it resumes from its persisted TUS `resumeLocation`
    /// (or starts a fresh TUS session if the server handle expired).
    public func retryUpload(id: UUID, expectedGeneration: UInt64? = nil) {
        guard isCurrentGeneration(expectedGeneration),
              writeCapability.allows(.upload),
              let index = uploads.firstIndex(where: { $0.id == id }),
              case .failed = uploads[index].state else { return }
        if !FileManager.default.fileExists(atPath: uploads[index].stagedURL.path) {
            uploads[index].state = .failed(.fileUnreadable)
            try? uploadStore?.save(uploads)
            return
        }
        uploads[index].state = .queued
        try? uploadStore?.save(uploads)
        pumpUploads()
    }

    /// Re-queues every failed upload whose staged file is still present on disk.
    public func retryAllFailedUploads(expectedGeneration: UInt64? = nil) {
        guard isCurrentGeneration(expectedGeneration),
              writeCapability.allows(.upload) else { return }
        var changed = false
        for index in uploads.indices {
            guard case .failed = uploads[index].state else { continue }
            if FileManager.default.fileExists(atPath: uploads[index].stagedURL.path) {
                uploads[index].state = .queued
            } else {
                uploads[index].state = .failed(.fileUnreadable)
            }
            changed = true
        }
        if changed {
            try? uploadStore?.save(uploads)
            pumpUploads()
        }
    }

    /// Cancels an upload, removes its staged file from disk, and issues a
    /// best-effort TUS `DELETE` on its verified server-issued `/data/` transfer handle.
    public func cancelUpload(id: UUID, expectedGeneration: UInt64? = nil) async {
        guard isCurrentGeneration(expectedGeneration) else { return }
        let token = generation
        let targetStore = uploadStore
        let writer = activeWriter
        uploadTasks.removeValue(forKey: id)?.cancel()
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        let removed = uploads.remove(at: index)
        let verifiedLocation = verifiedTransferHandles.removeValue(forKey: id)
        try? targetStore?.save(uploads)
        targetStore?.removeStagedFile(at: removed.stagedURL)
        try? FileManager.default.removeItem(at: removed.stagedURL)
        if let location = verifiedLocation,
           location == removed.resumeLocation,
           DrivePathValidation.isVerifiedTUSTransferURL(location),
           let writer {
            await writer.cancelUpload(
                location: location,
                isCurrent: { [weak self] in self?.generation == token }
            )
        }
        guard token == generation else { return }
        pumpUploads()
    }

    /// Cancels all queued, uploading, and failed uploads and deletes their staged files.
    public func cancelAllUploads(expectedGeneration: UInt64? = nil) async {
        guard isCurrentGeneration(expectedGeneration) else { return }
        let token = generation
        let targetStore = uploadStore
        let writer = activeWriter
        let targets = uploads.filter { $0.state != .completed }
        var verifiedLocations = [URL]()
        for item in targets {
            uploadTasks.removeValue(forKey: item.id)?.cancel()
            targetStore?.removeStagedFile(at: item.stagedURL)
            try? FileManager.default.removeItem(at: item.stagedURL)
            if let location = verifiedTransferHandles.removeValue(forKey: item.id),
               location == item.resumeLocation,
               DrivePathValidation.isVerifiedTUSTransferURL(location) {
                verifiedLocations.append(location)
            }
        }
        uploads.removeAll { $0.state != .completed }
        try? targetStore?.save(uploads)
        if let writer {
            for location in verifiedLocations {
                guard token == generation else { return }
                await writer.cancelUpload(
                    location: location,
                    isCurrent: { [weak self] in self?.generation == token }
                )
            }
        }
    }

    /// Clears completed upload rows from the visible queue list.
    public func clearCompletedUploads(expectedGeneration: UInt64? = nil) {
        guard isCurrentGeneration(expectedGeneration) else { return }
        uploads.removeAll { $0.state == .completed }
        try? uploadStore?.save(uploads)
    }

    private func isCurrentGeneration(_ expected: UInt64?) -> Bool {
        expected.map { $0 == generation } ?? true
    }

    /// The write gate every create and enqueue passes first: the caller's
    /// session is still this account's, and the server grants `grant`.
    private func requireWrite(_ grant: DriveWriteGrant, expectedGeneration: UInt64?) throws {
        guard isCurrentGeneration(expectedGeneration) else { throw DriveWriteFailure.cancelled }
        guard writeCapability.allows(grant) else { throw DriveWriteFailure.denied(.notAllowed) }
    }

    /// Moves failed rows matching `reason` back to `.queued`, keeping their
    /// staged file, sent bytes and verified resume handle. A row whose
    /// staged file is gone becomes unreadable instead. Returns whether any
    /// row changed.
    @discardableResult
    private func requeueFailedUploads(where reason: (DriveWriteFailure) -> Bool) -> Bool {
        var changed = false
        for index in uploads.indices {
            guard case let .failed(failure) = uploads[index].state, reason(failure) else { continue }
            if FileManager.default.fileExists(atPath: uploads[index].stagedURL.path) {
                uploads[index].state = .queued
            } else {
                uploads[index].state = .failed(.fileUnreadable)
            }
            changed = true
        }
        if changed { try? uploadStore?.save(uploads) }
        return changed
    }

    /// Confirmed reconnection for this account: uploads paused offline go
    /// back in the queue, capability is refreshed if it had been cleared while
    /// offline, and the queue runs once `.upload` is granted (Sol R2 P1 #4).
    private func resumeOfflineUploads(token: UInt64) async {
        guard token == generation, connection == .ready else { return }
        let requeued = requeueFailedUploads(where: { $0 == .offline })
        let hasQueued = requeued || uploads.contains(where: { $0.state == .queued })
        guard hasQueued else { return }
        if !writeCapability.allows(.upload) {
            await refreshWriteCapability(token: token)
            guard token == generation, connection == .ready else { return }
        }
        pumpUploads()
    }

    /// Awaits all currently running upload tasks until the upload pump becomes idle.
    public func waitForUploads() async {
        while let nextTask = uploadTasks.values.first {
            await nextTask.value
        }
    }

    /// Removes all staged upload directories across every account scope.
    public static func wipeAllUploadStaging(root: URL? = nil) {
        DriveUploadStagingStore.wipeAll(root: root)
    }

    public func withdraw(reason: DriveExitReason = .signOut) async {
        bumpGeneration()
        startTask?.cancel()
        provisioningTask?.cancel()
        retryTasks.values.forEach { $0.cancel() }
        transferTasks.values.forEach { $0.cancel() }
        uploadTasks.values.forEach { $0.cancel() }
        startTask = nil
        provisioningTask = nil
        retryTasks = [:]
        retryCounts = [:]
        provisioningAttempts = 0
        transferTasks = [:]
        uploadTasks = [:]
        verifiedTransferHandles = [:]
        started = false
        let outgoing = cache
        let outgoingUploadStore = uploadStore
        let outgoingStagedFiles = uploads.map(\.stagedURL)
        cache = nil
        client = nil
        configuredWriter = nil
        uploadStore = nil
        accountID = nil
        connection = .idle
        directories = [:]
        rootDriveID = nil
        currentParentID = DrivePage.rootParentID
        currentParentPath = []
        isCreatingItem = false
        uploads = []
        keptItemIDs = []
        busyItemIDs = []
        transferProgress = [:]
        preview = nil
        gallery = nil
        notice = nil
        lastExitReason = reason
        for url in outgoingStagedFiles {
            try? FileManager.default.removeItem(at: url)
        }
        outgoingUploadStore?.wipeAccount()
        try? await outgoing?.withdraw()
    }

    private func receive(_ access: LiveDriveAccess, refreshRoot: Bool,
                         token: UInt64) async {
        guard token == generation else { return }
        if case .active = access.state {} else { writeCapability = .disabled }
        guard let accessCache = access.cache else {
            cache = nil
            client = nil
            connection = .storageUnavailable
            setRootCondition(.failed)
            return
        }
        cache = accessCache
        let cachedPage = try? await accessCache.page(parentID: DrivePage.rootParentID)
        guard token == generation else { return }
        if let page = cachedPage {
            publish(page, condition: .stale)
            await refreshKept(page.items, cache: accessCache, token: token)
            guard token == generation else { return }
        }
        switch access.state {
        case .disconnected:
            client = nil
            connection = .disconnected
            var root = directories[DrivePage.rootParentID] ?? .init()
            root.condition = root.items.isEmpty ? .needsConnection : .stale
            directories[DrivePage.rootParentID] = root
        case .provisioning:
            client = nil
            connection = .provisioning
            scheduleProvisioningRetry()
        case .denied:
            client = nil
            connection = .denied
            var root = directories[DrivePage.rootParentID] ?? .init()
            root.condition = root.items.isEmpty ? .denied : .stale
            directories[DrivePage.rootParentID] = root
        case .reauthenticationRequired:
            client = nil
            connection = .reauthenticationRequired
            setRootCondition(.needsConnection)
        case .offline:
            client = nil
            connection = .offline
            setRootCondition(.offline)
        case .serviceUnavailable:
            client = nil
            if connection == .reauthenticationRequired {
                setRootCondition(.needsConnection)
            } else {
                connection = .serviceUnavailable
                setRootCondition(.failed)
            }
        case .timedOut:
            client = nil
            connection = .timedOut
            setRootCondition(.failed)
        case .secureConnectionFailed:
            client = nil
            connection = .secureConnectionFailed
            setRootCondition(.failed)
        case .rateLimited:
            client = nil
            connection = .rateLimited
            setRootCondition(.failed)
        case .storageUnavailable:
            client = nil
            connection = .storageUnavailable
            setRootCondition(.failed)
        case let .active(client):
            provisioningTask?.cancel()
            provisioningTask = nil
            provisioningAttempts = 0
            self.client = client
            if let origin = activeWriter?.writeServerOrigin {
                var changed = false
                for idx in uploads.indices {
                    if let loc = uploads[idx].resumeLocation,
                       !DrivePathValidation.isVerifiedTUSTransferURL(loc, matchingOrigin: origin) {
                        uploads[idx].resumeLocation = nil
                        verifiedTransferHandles.removeValue(forKey: uploads[idx].id)
                        changed = true
                    }
                }
                if changed {
                    try? uploadStore?.save(uploads)
                }
            }
            await refreshWriteCapability(token: token)
            guard token == generation else { return }
            connection = .ready
            if refreshRoot {
                await load(parentID: DrivePage.rootParentID, driveID: rootDriveID)
                guard token == generation else { return }
            }
            await resumeOfflineUploads(token: token)
            guard token == generation else { return }
            pumpUploads()
        }
    }

    private func publish(_ page: DrivePage, condition: DriveDirectoryCondition) {
        if page.parentID == DrivePage.rootParentID { rootDriveID = page.driveID }
        directories[page.parentID] = DriveDirectoryPresentation(
            items: page.items.sorted {
                if $0.kind != $1.kind { return $0.kind == .folder }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            },
            condition: condition,
            isTruncated: page.isTruncated,
            refreshedAt: condition == .fresh ? now() : directories[page.parentID]?.refreshedAt
        )
    }

    private func setRootCondition(_ empty: DriveDirectoryCondition) {
        var root = directories[DrivePage.rootParentID] ?? .init()
        root.condition = root.items.isEmpty ? empty : .stale
        directories[DrivePage.rootParentID] = root
    }

    private func refreshKept(_ items: [DriveItem], cache targetCache: DriveCache, token: UInt64) async {
        var kept = Set<String>()
        var notKept = Set<String>()
        for item in items where item.kind == .file {
            guard token == generation else { return }
            if (try? await targetCache.isKept(item)) == true { kept.insert(item.id) }
            else { notKept.insert(item.id) }
        }
        guard token == generation else { return }
        keptItemIDs.formUnion(kept)
        keptItemIDs.subtract(notKept)
    }

    private func localFile(for item: DriveItem, keepOffline: Bool, token: UInt64,
                           forceDownload: Bool = false) async throws
        -> (url: URL, isStale: Bool) {
        guard let cache else { throw DriveFailure.storageUnavailable }
        if !forceDownload, let url = try await cache.cachedURL(for: item) {
            try requireCurrent(token)
            if keepOffline {
                try await cache.setKept(true, for: item)
                try requireCurrent(token)
            }
            return (url, false)
        }
        let retained = try await cache.retainedURL(for: item)
        try requireCurrent(token)
        guard let client else {
            if let retained { return (retained, true) }
            throw DriveFailure.offline
        }
        var staging: URL?
        do {
            let prepared = try await cache.prepareDownload(expectedBytes: item.size)
            try requireCurrent(token)
            staging = prepared
            try await client.download(item, to: prepared) { [weak self] completed, total in
                Task { @MainActor [weak self] in
                    guard let self, total > 0, token == self.generation,
                          self.busyItemIDs.contains(item.id) else { return }
                    self.transferProgress[item.id] = min(1, Double(completed) / Double(total))
                }
            }
            try requireCurrent(token)
            let committed = try await cache.commit(prepared, item: item,
                                                   keepOffline: keepOffline)
            try requireCurrent(token)
            return (committed, false)
        } catch {
            if let staging { try? FileManager.default.removeItem(at: staging) }
            if let retained, let failure = error as? DriveFailure,
               failure == .offline || failure == .providerUnavailable || failure == .lowDisk
                || failure == .timedOut || failure == .secureConnectionFailed
                || failure.isTemporarilyUnavailable {
                return (retained, true)
            }
            throw error
        }
    }

    private func requireCurrent(_ token: UInt64) throws {
        guard !Task.isCancelled, token == generation else { throw DriveFailure.cancelled }
    }

    private func publishFailure(_ error: any Error, parentID: String, driveID: String?) {
        // Sol R3 P1 #3: if the account-grant rejection observer already moved
        // Drive to `.reauthenticationRequired` and cleared `client`, do not
        // downgrade back to `.serviceUnavailable` when the listing unwinds.
        if connection == .reauthenticationRequired, client == nil {
            var value = directories[parentID] ?? .init()
            value.condition = value.items.isEmpty ? .needsConnection : .stale
            directories[parentID] = value
            return
        }
        var value = directories[parentID] ?? .init()
        switch error as? DriveFailure {
        case .reauthenticationRequired:
            connection = .reauthenticationRequired
            value.condition = value.items.isEmpty ? .needsConnection : .stale
        case .denied:
            connection = .denied
            value.condition = value.items.isEmpty ? .denied : .stale
        case let .provisioning(retryAfter):
            connection = .provisioning
            value.condition = value.items.isEmpty ? .offline : .stale
            scheduleDirectoryRetry(parentID: parentID, driveID: driveID,
                                   after: retryAfter ?? 10)
        case let .serviceUnavailable(retryAfter):
            connection = .serviceUnavailable
            value.condition = value.items.isEmpty ? .failed : .stale
            scheduleDirectoryRetry(parentID: parentID, driveID: driveID,
                                   after: retryAfter ?? 5)
        case let .rateLimited(retryAfter):
            connection = .rateLimited
            value.condition = value.items.isEmpty ? .failed : .stale
            scheduleDirectoryRetry(parentID: parentID, driveID: driveID,
                                   after: retryAfter ?? 15)
        case .timedOut:
            connection = .timedOut
            value.condition = value.items.isEmpty ? .failed : .stale
        case .secureConnectionFailed:
            connection = .secureConnectionFailed
            value.condition = value.items.isEmpty ? .failed : .stale
        case .storageUnavailable:
            connection = .storageUnavailable
            value.condition = value.items.isEmpty ? .failed : .stale
        case .providerUnavailable:
            connection = .serviceUnavailable
            value.condition = value.items.isEmpty ? .failed : .stale
        case .offline:
            connection = .offline
            value.condition = value.items.isEmpty ? .offline : .stale
        default:
            value.condition = value.items.isEmpty ? .failed : .stale
        }
        directories[parentID] = value
    }

    private func scheduleProvisioningRetry() {
        guard provisioningTask == nil, provisioningAttempts < 6,
              let resumeAccess else { return }
        provisioningAttempts += 1
        let token = generation
        provisioningTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(10)) }
            catch { return }
            guard let self, token == generation else { return }
            self.provisioningTask = nil
            do {
                let access = try await resumeAccess()
                guard token == generation else { return }
                await self.receive(access, refreshRoot: true, token: token)
                guard token == self.generation else { return }
            } catch {
                guard token == generation else { return }
                self.connection = Self.connection(for: error)
            }
        }
    }

    private func scheduleDirectoryRetry(parentID: String, driveID: String?,
                                        after seconds: Int) {
        guard retryTasks[parentID] == nil,
              retryCounts[parentID, default: 0] < 3 else { return }
        retryCounts[parentID, default: 0] += 1
        let token = generation
        retryTasks[parentID] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            guard let self, token == generation else { return }
            self.retryTasks[parentID] = nil
            await self.load(parentID: parentID, driveID: driveID)
        }
    }

    private func publishTransferFailure(_ error: any Error) {
        if error as? DriveFailure == .cancelled { return }
        notice = transferNotice(for: error)
    }

    /// What a failed download says, and the connection it reveals.
    private func transferNotice(for error: any Error) -> DriveNotice? {
        let preservingReauth = connection == .reauthenticationRequired && client == nil
        switch error as? DriveFailure {
        case .lowDisk: return .lowDisk
        case .serverQuota: return .serverQuota
        case .denied: return .denied
        case .changed, .notFound: return .changed
        case .reauthenticationRequired:
            connection = .reauthenticationRequired
            return nil
        case .offline:
            if !preservingReauth { connection = .offline }
            return .needsConnection
        case .timedOut:
            if !preservingReauth { connection = .timedOut }
            return .downloadFailed
        case .secureConnectionFailed:
            if !preservingReauth { connection = .secureConnectionFailed }
            return .downloadFailed
        case .serviceUnavailable, .rateLimited, .providerUnavailable:
            if !preservingReauth { connection = .serviceUnavailable }
            return .downloadFailed
        case .storageUnavailable: return .storageUnavailable
        case .cancelled: return nil
        default: return .downloadFailed
        }
    }

    private static func connection(for error: any Error) -> DriveConnectionState {
        switch error as? DriveFailure {
        case .reauthenticationRequired: .reauthenticationRequired
        case .denied: .denied
        case .provisioning: .provisioning
        case .offline: .offline
        case .serviceUnavailable, .providerUnavailable: .serviceUnavailable
        case .timedOut: .timedOut
        case .secureConnectionFailed: .secureConnectionFailed
        case .rateLimited: .rateLimited
        case .storageUnavailable: .storageUnavailable
        default: .failed
        }
    }

    private func pumpUploads() {
        guard let writer = activeWriter,
              accountID != nil,
              writeCapability.allows(.upload),
              uploadTasks.isEmpty,
              !uploads.contains(where: { $0.state == .uploading }),
              let nextIndex = uploads.firstIndex(where: { $0.state == .queued }) else {
            return
        }
        let itemID = uploads[nextIndex].id
        uploads[nextIndex].state = .uploading
        try? uploadStore?.save(uploads)
        let token = generation
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.runUpload(id: itemID, writer: writer, token: token)
        }
        uploadTasks[itemID] = task
    }

    private func runUpload(id: UUID, writer: any DriveWriting, token: UInt64) async {
        let targetStore = uploadStore
        let targetCache = cache
        let activeClient = client
        defer {
            if token == generation {
                uploadTasks[id] = nil
            }
        }
        guard token == generation,
              let startIndex = uploads.firstIndex(where: { $0.id == id }) else {
            return
        }
        let snapshot = uploads[startIndex]
        guard FileManager.default.fileExists(atPath: snapshot.stagedURL.path) else {
            uploads[startIndex].state = .failed(.fileUnreadable)
            try? targetStore?.save(uploads)
            uploadTasks[id] = nil
            pumpUploads()
            return
        }

        let hadPriorBytes = snapshot.bytesSent > 0 || snapshot.hasSentBytes
        var activeFileName = snapshot.fileName
        var activeResumeLocation: URL?
        let allowedOrigin = writer.writeServerOrigin
        if let loc = snapshot.resumeLocation,
           DrivePathValidation.isVerifiedTUSTransferURL(loc, matchingOrigin: allowedOrigin) {
            activeResumeLocation = loc
        }

        do {
            guard let activeClient else {
                throw unavailableWriteFailure()
            }

            // Fresh server-side parent & name pre-flight before any brand-new TUS POST.
            // Once a transfer handle (`activeResumeLocation`) exists, never silently
            // replace it with a fresh POST — resume or fail closed on 404/410.
            if activeResumeLocation == nil {
                let preflightPage = try await verifyParentAndFetchLivePage(
                    driveID: snapshot.parentDriveID,
                    parentID: snapshot.parentID,
                    parentPath: snapshot.parentPath,
                    client: activeClient,
                    token: token
                )
                let serverNames = Set(preflightPage.items.map(\.name))
                let combined = serverNames.union(pendingUploadNames(in: snapshot.parentID, excluding: id))
                let resolved = try await resolveCreateOnlyName(
                    base: activeFileName,
                    nonDeduplicatedName: activeFileName,
                    fileExtension: nil,
                    existingNames: combined,
                    pageIsTruncated: preflightPage.isTruncated,
                    deduplicateOnCollision: snapshot.deduplicateOnCollision,
                    driveID: snapshot.parentDriveID,
                    parentPath: snapshot.parentPath,
                    writer: writer,
                    grant: .upload,
                    token: token
                )
                if resolved != activeFileName {
                    activeFileName = resolved
                    if let idx = uploads.firstIndex(where: { $0.id == id }) {
                        uploads[idx].fileName = resolved
                        try? targetStore?.save(uploads)
                    }
                }
            }

            guard token == generation else { return }
            if Task.isCancelled { throw DriveWriteFailure.cancelled }
            guard writeCapability.allows(.upload) else { throw DriveWriteFailure.denied(.notAllowed) }

            let receipt = try await writer.uploadFile(
                driveID: snapshot.parentDriveID,
                parentPath: snapshot.parentPath,
                fileURL: snapshot.stagedURL,
                fileName: activeFileName,
                contentType: snapshot.contentType,
                resumeLocation: activeResumeLocation,
                previousBytesSent: hadPriorBytes ? max(snapshot.bytesSent, 1) : 0,
                onCreatedLocation: { [weak self] location in
                    guard let self, token == self.generation,
                          DrivePathValidation.isVerifiedTUSTransferURL(location, matchingOrigin: allowedOrigin),
                          let idx = self.uploads.firstIndex(where: { $0.id == id }) else {
                        throw DriveWriteFailure.cancelled
                    }
                    let priorLocation = self.uploads[idx].resumeLocation
                    let priorHandle = self.verifiedTransferHandles[id]
                    self.verifiedTransferHandles[id] = location
                    self.uploads[idx].resumeLocation = location
                    do {
                        try targetStore?.save(self.uploads)
                    } catch {
                        self.uploads[idx].resumeLocation = priorLocation
                        if let priorHandle {
                            self.verifiedTransferHandles[id] = priorHandle
                        } else {
                            self.verifiedTransferHandles.removeValue(forKey: id)
                        }
                        throw error
                    }
                },
                onProvisionalFileID: { [weak self] fileID in
                    guard let self, token == self.generation, !fileID.isEmpty,
                          let idx = self.uploads.firstIndex(where: { $0.id == id }) else { return }
                    if self.uploads[idx].provisionalFileID == nil {
                        self.uploads[idx].provisionalFileID = fileID
                        try? targetStore?.save(self.uploads)
                    }
                },
                progress: { [weak self] sent, _ in
                    Task { @MainActor [weak self] in
                        guard let self, token == self.generation,
                              let idx = self.uploads.firstIndex(where: { $0.id == id }),
                              self.uploads[idx].state == .uploading else { return }
                        let clamped = min(self.uploads[idx].totalBytes, max(0, sent))
                        let transitionedToSent = clamped > 0 && !self.uploads[idx].hasSentBytes
                        self.uploads[idx].bytesSent = clamped
                        if clamped > 0 {
                            self.uploads[idx].hasSentBytes = true
                        }
                        if transitionedToSent {
                            try? self.uploadStore?.save(self.uploads)
                        }
                    }
                },
                isCurrent: { [weak self] in self?.generation == token && self?.writeCapability.allows(.upload) == true }
            )
            guard token == generation else { return }
            if Task.isCancelled { throw DriveWriteFailure.cancelled }

            // Verify live publication in the destination folder BEFORE deleting
            // the staged copy or marking the upload `.completed`.
            let verifiedPage: DrivePage
            do {
                verifiedPage = try await fetchLiveFolderPage(
                    driveID: snapshot.parentDriveID,
                    parentID: snapshot.parentID,
                    client: activeClient,
                    token: token
                )
            } catch {
                guard token == generation else { return }
                let reloadFailure = Self.mapWriteError(error)
                if reloadFailure == .cancelled || Task.isCancelled {
                    throw DriveWriteFailure.cancelled
                }
                applyWriteConnectionImpact(reloadFailure)
                throw DriveWriteFailure.publicationUnconfirmed
            }

            guard token == generation else { return }
            if Task.isCancelled { throw DriveWriteFailure.cancelled }
            publish(verifiedPage, condition: .fresh)
            if let targetCache {
                await refreshKept(verifiedPage.items, cache: targetCache, token: token)
            }
            if let hook = testHookAfterRefreshKept {
                await hook()
            }
            guard token == generation else { return }
            if let targetCache {
                do {
                    try await targetCache.store(page: verifiedPage)
                    guard token == generation else { return }
                } catch {
                    guard token == generation else { return }
                    notice = .storageUnavailable
                }
            }
            guard token == generation else { return }
            retryTasks[snapshot.parentID]?.cancel()
            retryTasks[snapshot.parentID] = nil
            retryCounts[snapshot.parentID] = nil
            connection = .ready

            let persistedProvisionalID = uploads.first(where: { $0.id == id })?.provisionalFileID ?? snapshot.provisionalFileID
            if let known = persistedProvisionalID, let observed = receipt.provisionalFileID, known != observed {
                throw DriveWriteFailure.publicationUnconfirmed
            }
            let effectiveProvisionalID = receipt.provisionalFileID ?? persistedProvisionalID
            if let effectiveProvisionalID,
               let idx = uploads.firstIndex(where: { $0.id == id }),
               uploads[idx].provisionalFileID == nil {
                uploads[idx].provisionalFileID = effectiveProvisionalID
                try? targetStore?.save(uploads)
            }

            guard Self.confirmUploadPublication(
                fileName: activeFileName,
                totalBytes: snapshot.totalBytes,
                provisionalFileID: effectiveProvisionalID,
                in: verifiedPage
            ) else {
                throw DriveWriteFailure.publicationUnconfirmed
            }

            if let idx = uploads.firstIndex(where: { $0.id == id }) {
                let finished = uploads[idx]
                verifiedTransferHandles.removeValue(forKey: id)
                targetStore?.removeStagedFile(at: finished.stagedURL)
                try? FileManager.default.removeItem(at: finished.stagedURL)
                uploads[idx].bytesSent = finished.totalBytes
                uploads[idx].hasSentBytes = true
                uploads[idx].resumeLocation = nil
                uploads[idx].state = .completed
                try? targetStore?.save(uploads)
            }
            uploadTasks[id] = nil
            pumpUploads()
        } catch {
            guard token == generation else { return }
            let rawFailure = Self.mapWriteError(error)
            let isCancelled = rawFailure == .cancelled || Task.isCancelled
            let effectiveFailure: DriveWriteFailure
            if isCancelled {
                effectiveFailure = .cancelled
            } else if rawFailure == .uploadNotFound && hadPriorBytes {
                effectiveFailure = .publicationUnconfirmed
            } else {
                effectiveFailure = rawFailure
            }
            if let idx = uploads.firstIndex(where: { $0.id == id }) {
                if snapshot.totalBytes > 0,
                   uploads[idx].resumeLocation != nil,
                   Self.mayHaveLostTransferAck(effectiveFailure) {
                    uploads[idx].hasSentBytes = true
                }
                uploads[idx].state = .failed(effectiveFailure)
                try? targetStore?.save(uploads)
            }
            applyWriteConnectionImpact(effectiveFailure)
            uploadTasks[id] = nil
            if case .denied = effectiveFailure {
                await failClosedAfterRefusal(token: token)
                guard token == generation else { return }
            }
            if effectiveFailure != .offline
                && effectiveFailure != .unauthenticated
                && connection != .offline
                && connection != .reauthenticationRequired {
                pumpUploads()
            }
        }
    }

    private func fetchLiveFolderPage(
        driveID: String,
        parentID: String,
        client activeClient: any DriveReading,
        token: UInt64
    ) async throws -> DrivePage {
        guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
        let page: DrivePage
        if parentID == DrivePage.rootParentID {
            page = try await activeClient.rootPage()
        } else {
            page = try await activeClient.children(driveID: driveID, parentID: parentID)
        }
        guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
        return page
    }

    private func verifyParentAndFetchLivePage(
        driveID: String,
        parentID: String,
        parentPath: [String],
        client activeClient: any DriveReading,
        token: UInt64
    ) async throws -> DrivePage {
        guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }

        if parentID == DrivePage.rootParentID {
            guard parentPath.isEmpty else {
                throw DriveWriteFailure.parentNotFound
            }
            let rootPage = try await activeClient.rootPage()
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            guard rootPage.driveID == driveID else {
                throw DriveWriteFailure.parentNotFound
            }
            try Self.verifyChildrenConsistentWithTarget(
                items: rootPage.items,
                driveID: driveID,
                parentID: parentID,
                parentPath: []
            )
            return rootPage
        }

        guard !parentPath.isEmpty else {
            throw DriveWriteFailure.parentNotFound
        }

        // Walk the live ancestor chain from root so a renamed, moved, deleted,
        // or same-name replacement folder is detected even when the folder is empty.
        var currentPage = try await activeClient.rootPage()
        guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
        guard currentPage.driveID == driveID else {
            throw DriveWriteFailure.parentNotFound
        }

        var resolvedFolderID: String?
        for (index, segment) in parentPath.enumerated() {
            let canonicalSegment = segment.precomposedStringWithCanonicalMapping
            guard let matchedFolder = currentPage.items.first(where: {
                $0.kind == .folder
                    && $0.name.precomposedStringWithCanonicalMapping == canonicalSegment
            }) else {
                throw DriveWriteFailure.parentNotFound
            }
            if index == parentPath.count - 1 {
                resolvedFolderID = matchedFolder.id
            } else {
                currentPage = try await activeClient.children(driveID: driveID, parentID: matchedFolder.id)
                guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
                guard currentPage.driveID == driveID else {
                    throw DriveWriteFailure.parentNotFound
                }
            }
        }

        guard resolvedFolderID == parentID else {
            throw DriveWriteFailure.parentNotFound
        }

        let targetPage = try await activeClient.children(driveID: driveID, parentID: parentID)
        guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
        guard targetPage.driveID == driveID, targetPage.parentID == parentID else {
            throw DriveWriteFailure.parentNotFound
        }
        try Self.verifyChildrenConsistentWithTarget(
            items: targetPage.items,
            driveID: driveID,
            parentID: parentID,
            parentPath: parentPath
        )
        return targetPage
    }

    private static func verifyChildrenConsistentWithTarget(
        items: [DriveItem],
        driveID: String,
        parentID: String,
        parentPath: [String]
    ) throws {
        let expectedCanonicalSegments = ([driveID] + parentPath)
            .map { $0.precomposedStringWithCanonicalMapping }
        for item in items {
            if let itemDriveID = item.parentDriveID, itemDriveID != driveID {
                throw DriveWriteFailure.parentNotFound
            }
            if parentID != DrivePage.rootParentID,
               let itemParentID = item.parentID,
               itemParentID != parentID {
                throw DriveWriteFailure.parentNotFound
            }
            if let webDavURL = item.webDavURL,
               let encodedPath = URLComponents(url: webDavURL, resolvingAgainstBaseURL: false)?.percentEncodedPath,
               encodedPath.hasPrefix("/dav/spaces/") {
                let relative = String(encodedPath.dropFirst("/dav/spaces/".count))
                let rawSegments = relative.split(separator: "/", omittingEmptySubsequences: true)
                let decodedSegments = rawSegments.compactMap { String($0).removingPercentEncoding }
                guard decodedSegments.count == rawSegments.count, decodedSegments.count >= 2 else {
                    throw DriveWriteFailure.parentNotFound
                }
                let parentSegments = Array(decodedSegments.dropLast())
                    .map { $0.precomposedStringWithCanonicalMapping }
                if parentSegments != expectedCanonicalSegments {
                    throw DriveWriteFailure.parentNotFound
                }
            }
        }
    }

    private static func confirmUploadPublication(
        fileName: String,
        totalBytes: Int64,
        provisionalFileID: String?,
        in page: DrivePage
    ) -> Bool {
        let canonicalTarget = fileName.precomposedStringWithCanonicalMapping
        return page.items.contains { item in
            guard item.kind == .file else { return false }
            guard item.name.precomposedStringWithCanonicalMapping == canonicalTarget else {
                return false
            }
            guard item.size == totalBytes else { return false }
            if let provisionalFileID, !provisionalFileID.isEmpty {
                if provisionalFileID.contains("!") {
                    guard item.id == provisionalFileID else { return false }
                } else {
                    let matchesFull = item.id == provisionalFileID
                    let matchesNode = item.id.hasSuffix("!" + provisionalFileID)
                    guard matchesFull || matchesNode else { return false }
                }
            }
            return true
        }
    }

    private static func mayHaveLostTransferAck(_ failure: DriveWriteFailure) -> Bool {
        switch failure {
        case .offline, .timedOut, .serviceUnavailable, .invalidResponse:
            return true
        default:
            return false
        }
    }

    private static func canonicalName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func canonicalNameSet(_ names: Set<String>) -> Set<String> {
        Set(names.map { canonicalName($0) })
    }

    private func existingNames(in parentID: String) -> Set<String> {
        Set(directory(parentID: parentID).items.map(\.name))
    }

    private func pendingUploadNames(in parentID: String, excluding excludedID: UUID? = nil) -> Set<String> {
        Set(uploads.filter {
            $0.id != excludedID && $0.parentID == parentID && $0.state != .completed
        }.map(\.fileName))
    }

    private func unavailableWriteFailure() -> DriveWriteFailure {
        switch connection {
        case .offline: .offline
        case .reauthenticationRequired: .unauthenticated
        case .denied: .denied(.notAllowed)
        default: .serviceUnavailable(retryAfter: nil)
        }
    }

    private func resolveCreateOnlyName(
        base: String,
        nonDeduplicatedName: String,
        fileExtension: String?,
        existingNames: Set<String>,
        pageIsTruncated: Bool,
        deduplicateOnCollision: Bool,
        driveID: String,
        parentPath: [String],
        writer: any DriveWriting,
        grant: DriveWriteGrant,
        token: UInt64
    ) async throws -> String {
        var occupiedNames = existingNames
        var candidate: String
        if deduplicateOnCollision {
            candidate = try DrivePathValidation.validateSegment(
                DrivePathValidation.uniqueFileName(
                    base: base,
                    fileExtension: fileExtension,
                    existingNames: occupiedNames
                )
            )
        } else {
            candidate = try DrivePathValidation.validateSegment(nonDeduplicatedName)
            if Self.canonicalNameSet(occupiedNames).contains(Self.canonicalName(candidate)) {
                throw DriveWriteFailure.alreadyExists
            }
        }

        // `DrivePage` caps listings at 500 items (`isTruncated`) and omits
        // dot-prefixed entries. Probe the exact WebDAV path via `PROPFIND Depth: 0`
        // whenever the listing may not contain `candidate` so we never dispatch
        // a PUT/POST overwrite against an unseen incumbent.
        let maxProbeAttempts = 32
        var probeAttempt = 0
        while pageIsTruncated || candidate.hasPrefix(".") {
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            guard writeCapability.allows(grant) else { throw DriveWriteFailure.denied(.notAllowed) }
            let exists = try await writer.itemExists(
                driveID: driveID,
                parentPath: parentPath,
                name: candidate,
                isCurrent: { [weak self] in self?.generation == token && self?.writeCapability.allows(grant) == true }
            )
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            if !exists {
                break
            }
            guard deduplicateOnCollision else {
                throw DriveWriteFailure.alreadyExists
            }
            probeAttempt += 1
            guard probeAttempt < maxProbeAttempts else {
                throw DriveWriteFailure.alreadyExists
            }
            occupiedNames.insert(candidate)
            candidate = try DrivePathValidation.validateSegment(
                DrivePathValidation.uniqueFileName(
                    base: base,
                    fileExtension: fileExtension,
                    existingNames: occupiedNames
                )
            )
        }
        return candidate
    }

    private func applyWriteConnectionImpact(_ failure: DriveWriteFailure) {
        switch failure {
        case .unauthenticated:
            connection = .reauthenticationRequired
        case .offline:
            connection = .offline
        default:
            break
        }
    }

    private static func mapWriteError(_ error: any Error) -> DriveWriteFailure {
        if let write = error as? DriveWriteFailure { return write }
        if error is CancellationError { return .cancelled }
        if let failure = error as? DriveFailure {
            switch failure {
            case .cancelled: return .cancelled
            case .offline: return .offline
            case .timedOut: return .timedOut
            case .secureConnectionFailed: return .secureConnectionFailed
            case .redirectRefused: return .redirectRefused
            case let .serviceUnavailable(retryAfter): return .serviceUnavailable(retryAfter: retryAfter)
            case let .rateLimited(retryAfter): return .rateLimited(retryAfter: retryAfter)
            case .reauthenticationRequired: return .unauthenticated
            case let .denied(reason): return .denied(reason)
            case .serverQuota: return .storageFull
            case .lowDisk: return .lowDisk
            case .notFound: return .parentNotFound
            case .changed: return .alreadyExists
            case .invalidAccount, .invalidRequest: return .invalidRequest
            case .invalidResponse, .responseTooLarge: return .invalidResponse
            case let .provisioning(retryAfter): return .serviceUnavailable(retryAfter: retryAfter)
            case .providerUnavailable: return .serviceUnavailable(retryAfter: nil)
            case .storageUnavailable: return .fileUnreadable
            }
        }
        return .serviceUnavailable(retryAfter: nil)
    }
}

public enum DrivePreviewPolicy {
    private static let activeExtensions: Set<String> = [
        "html", "htm", "xhtml", "svg", "webarchive", "xml",
    ]
    private static let inertExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp",
        "pdf", "txt", "md", "markdown", "csv", "rtf",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "mp3", "m4a", "aac", "wav", "aiff", "mp4", "mov", "m4v",
    ]
    private static let inertApplicationTypes: Set<String> = [
        "application/pdf", "application/rtf", "application/msword",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/vnd.ms-excel",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.ms-powerpoint",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "application/vnd.apple.pages", "application/vnd.apple.numbers",
        "application/vnd.apple.keynote",
    ]

    public static func allowsQuickLook(_ item: DriveItem) -> Bool {
        let ext = (item.name as NSString).pathExtension.lowercased()
        let mime = item.mimeType?.lowercased()
        let activeMIME = mime == "image/svg+xml" || mime == "text/html"
            || mime == "application/xhtml+xml" || mime == "application/x-webarchive"
            || mime == "application/xml" || mime == "text/xml"
        guard !activeMIME else { return false }
        if ext.isEmpty {
            guard let mime else { return false }
            return mime.hasPrefix("image/") || mime.hasPrefix("audio/")
                || mime.hasPrefix("video/") || mime == "text/plain"
                || mime == "text/csv" || inertApplicationTypes.contains(mime)
        }
        guard !activeExtensions.contains(ext), inertExtensions.contains(ext) else { return false }
        return true
    }
}
