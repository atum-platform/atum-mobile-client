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
    public var preview: DrivePreview?
    public var gallery: DriveGallery?
    public var notice: DriveNotice?
    /// The clock a fresh listing is stamped with (tests pin it).
    @ObservationIgnored public var now: () -> Date = Date.init

    /// Whether write operations (`+` creation & upload) can run right now.
    public var canWrite: Bool {
        connection == .ready && activeWriter != nil && rootDriveID != nil
    }

    @ObservationIgnored private var accountID: String?
    @ObservationIgnored private var resumeAccess: Access?
    @ObservationIgnored private var connectAccess: Access?
    @ObservationIgnored private var cache: DriveCache?
    @ObservationIgnored private var client: (any DriveReading)?
    @ObservationIgnored private let injectedWriter: (any DriveWriting)?
    @ObservationIgnored private var configuredWriter: (any DriveWriting)?
    @ObservationIgnored private let uploadStagingRoot: URL?
    @ObservationIgnored private var uploadStore: DriveUploadStagingStore?
    @ObservationIgnored private var uploadTasks = [UUID: Task<Void, Never>]()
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

    public func configure(accountID: String, resume: @escaping Access,
                          connect: @escaping Access,
                          writer: (any DriveWriting)? = nil) {
        guard self.accountID != accountID else {
            resumeAccess = resume
            connectAccess = connect
            if let writer { configuredWriter = writer }
            return
        }
        generation &+= 1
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
        started = false
        lastExitReason = nil
        self.accountID = accountID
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
        uploads = store.load()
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
        if let cache {
            do {
                if let page = try await cache.page(parentID: parentID) {
                    guard token == generation else { return }
                    publish(page, condition: client == nil ? .stale : .loading)
                    await refreshKept(page.items, token: token)
                }
            } catch {
                guard token == generation else { return }
                notice = .storageUnavailable
            }
        }

        guard token == generation else { return }
        guard let client else {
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
                page = try await client.rootPage()
            } else {
                guard let listingDriveID else { throw DriveFailure.invalidRequest }
                page = try await client.children(driveID: listingDriveID, parentID: parentID)
            }
            guard token == generation else { return }
            publish(page, condition: .fresh)
            await refreshKept(page.items, token: token)
            do { try await cache?.store(page: page) }
            catch { notice = .storageUnavailable }
            retryTasks[parentID]?.cancel()
            retryTasks[parentID] = nil
            retryCounts[parentID] = nil
            connection = .ready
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
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performOpen(item, sharing: sharing)
        }
        transferTasks[item.id] = task
        await task.value
        transferTasks[item.id] = nil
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
        try? await cache?.holdPreview(item)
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
            busyItemIDs.remove(item.id)
            transferProgress[item.id] = nil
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
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.performToggleKeepOffline(item, cache: cache)
        }
        transferTasks[item.id] = task
        await task.value
        transferTasks[item.id] = nil
    }

    private func performToggleKeepOffline(_ item: DriveItem, cache: DriveCache) async {
        let token = generation
        busyItemIDs.insert(item.id)
        defer {
            busyItemIDs.remove(item.id)
            transferProgress[item.id] = nil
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
        deduplicateOnCollision: Bool = false
    ) async throws -> DriveCreatedItem {
        let validatedName = try DrivePathValidation.validateSegment(rawName)
        let targetParentID = parentID ?? currentParentID
        let targetParentPath = try DrivePathValidation.validatePath(parentPath ?? currentParentPath)
        guard let writer = activeWriter, let targetDriveID = driveID ?? rootDriveID else {
            throw unavailableWriteFailure()
        }
        let finalName = deduplicateOnCollision
            ? DrivePathValidation.uniqueFolderName(
                base: validatedName,
                existingNames: existingNames(in: targetParentID)
            )
            : validatedName

        let token = generation
        isCreatingItem = true
        defer {
            if token == generation { isCreatingItem = false }
        }
        do {
            let created = try await writer.createFolder(
                driveID: targetDriveID,
                parentPath: targetParentPath,
                name: finalName
            )
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            await load(parentID: targetParentID, driveID: targetDriveID)
            return created
        } catch {
            let writeFailure = Self.mapWriteError(error)
            if token == generation { applyWriteConnectionImpact(writeFailure) }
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
        deduplicateOnCollision: Bool = false
    ) async throws -> DriveCreatedItem {
        let validatedBase = try DrivePathValidation.validateSegment(rawName)
        let targetParentID = parentID ?? currentParentID
        let targetParentPath = try DrivePathValidation.validatePath(parentPath ?? currentParentPath)
        guard let writer = activeWriter, let targetDriveID = driveID ?? rootDriveID else {
            throw unavailableWriteFailure()
        }
        let candidateName: String
        if deduplicateOnCollision {
            candidateName = DrivePathValidation.uniqueFileName(
                base: validatedBase,
                fileExtension: kind.fileExtension,
                existingNames: existingNames(in: targetParentID)
            )
        } else {
            candidateName = kind.normalizedFileName(from: validatedBase)
        }
        let finalName = try DrivePathValidation.validateSegment(candidateName)

        let token = generation
        isCreatingItem = true
        defer {
            if token == generation { isCreatingItem = false }
        }
        do {
            let created = try await writer.createDocument(
                driveID: targetDriveID,
                parentPath: targetParentPath,
                name: finalName,
                kind: kind
            )
            guard !Task.isCancelled, token == generation else { throw DriveWriteFailure.cancelled }
            await load(parentID: targetParentID, driveID: targetDriveID)
            return created
        } catch {
            let writeFailure = Self.mapWriteError(error)
            if token == generation { applyWriteConnectionImpact(writeFailure) }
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
        deduplicateOnCollision: Bool = false
    ) throws -> DriveUploadTaskItem {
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
            state: .queued,
            createdAt: now()
        )
        uploads.append(item)
        store.save(uploads)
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
        deduplicateOnCollision: Bool = false
    ) throws -> DriveUploadTaskItem {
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
            state: .queued,
            createdAt: now()
        )
        uploads.append(item)
        store.save(uploads)
        pumpUploads()
        return item
    }

    /// Re-queues a failed upload so it resumes from its persisted TUS `resumeLocation`
    /// (or starts a fresh TUS session if the server handle expired).
    public func retryUpload(id: UUID) {
        guard let index = uploads.firstIndex(where: { $0.id == id }),
              case .failed = uploads[index].state else { return }
        if !FileManager.default.fileExists(atPath: uploads[index].stagedURL.path) {
            uploads[index].state = .failed(.fileUnreadable)
            uploadStore?.save(uploads)
            return
        }
        uploads[index].state = .queued
        uploadStore?.save(uploads)
        pumpUploads()
    }

    /// Re-queues every failed upload whose staged file is still present on disk.
    public func retryAllFailedUploads() {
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
            uploadStore?.save(uploads)
            pumpUploads()
        }
    }

    /// Cancels an upload, removes its staged file from disk, and issues a
    /// best-effort TUS `DELETE` on its remote upload location if created.
    public func cancelUpload(id: UUID) async {
        uploadTasks.removeValue(forKey: id)?.cancel()
        guard let index = uploads.firstIndex(where: { $0.id == id }) else { return }
        let removed = uploads.remove(at: index)
        uploadStore?.save(uploads)
        uploadStore?.removeStagedFile(at: removed.stagedURL)
        try? FileManager.default.removeItem(at: removed.stagedURL)
        if let location = removed.resumeLocation, let writer = activeWriter {
            await writer.cancelUpload(location: location)
        }
        pumpUploads()
    }

    /// Cancels all queued, uploading, and failed uploads and deletes their staged files.
    public func cancelAllUploads() async {
        let targets = uploads.filter { $0.state != .completed }
        for item in targets {
            uploadTasks.removeValue(forKey: item.id)?.cancel()
            uploadStore?.removeStagedFile(at: item.stagedURL)
            try? FileManager.default.removeItem(at: item.stagedURL)
        }
        uploads.removeAll { $0.state != .completed }
        uploadStore?.save(uploads)
        if let writer = activeWriter {
            for item in targets {
                if let location = item.resumeLocation {
                    await writer.cancelUpload(location: location)
                }
            }
        }
    }

    /// Clears completed upload rows from the visible queue list.
    public func clearCompletedUploads() {
        uploads.removeAll { $0.state == .completed }
        uploadStore?.save(uploads)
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
        generation &+= 1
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
            await refreshKept(page.items, token: token)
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
            connection = .serviceUnavailable
            setRootCondition(.failed)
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
            connection = .ready
            if refreshRoot {
                await load(parentID: DrivePage.rootParentID, driveID: rootDriveID)
                guard token == generation else { return }
            }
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

    private func refreshKept(_ items: [DriveItem], token: UInt64) async {
        guard let cache else { return }
        var ids = keptItemIDs
        for item in items where item.kind == .file {
            if (try? await cache.isKept(item)) == true { ids.insert(item.id) }
            else { ids.remove(item.id) }
        }
        guard token == generation else { return }
        keptItemIDs = ids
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
        switch error as? DriveFailure {
        case .lowDisk: return .lowDisk
        case .serverQuota: return .serverQuota
        case .denied: return .denied
        case .changed, .notFound: return .changed
        case .reauthenticationRequired:
            connection = .reauthenticationRequired
            return nil
        case .offline:
            connection = .offline
            return .needsConnection
        case .timedOut:
            connection = .timedOut
            return .downloadFailed
        case .secureConnectionFailed:
            connection = .secureConnectionFailed
            return .downloadFailed
        case .serviceUnavailable, .rateLimited, .providerUnavailable:
            connection = .serviceUnavailable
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
              uploadTasks.isEmpty,
              !uploads.contains(where: { $0.state == .uploading }),
              let nextIndex = uploads.firstIndex(where: { $0.state == .queued }) else {
            return
        }
        let itemID = uploads[nextIndex].id
        uploads[nextIndex].state = .uploading
        uploadStore?.save(uploads)
        let token = generation
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.runUpload(id: itemID, writer: writer, token: token)
        }
        uploadTasks[itemID] = task
    }

    private func runUpload(id: UUID, writer: any DriveWriting, token: UInt64) async {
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
            uploadStore?.save(uploads)
            uploadTasks[id] = nil
            pumpUploads()
            return
        }

        do {
            _ = try await writer.uploadFile(
                driveID: snapshot.parentDriveID,
                parentPath: snapshot.parentPath,
                fileURL: snapshot.stagedURL,
                fileName: snapshot.fileName,
                contentType: snapshot.contentType,
                resumeLocation: snapshot.resumeLocation,
                onCreatedLocation: { [weak self] location in
                    guard let self, token == self.generation,
                          let idx = self.uploads.firstIndex(where: { $0.id == id }) else { return }
                    self.uploads[idx].resumeLocation = location
                    self.uploadStore?.save(self.uploads)
                },
                progress: { [weak self] sent, _ in
                    Task { @MainActor [weak self] in
                        guard let self, token == self.generation,
                              let idx = self.uploads.firstIndex(where: { $0.id == id }),
                              self.uploads[idx].state == .uploading else { return }
                        self.uploads[idx].bytesSent = min(self.uploads[idx].totalBytes, max(0, sent))
                    }
                }
            )
            guard !Task.isCancelled, token == generation else { return }
            if let idx = uploads.firstIndex(where: { $0.id == id }) {
                let finished = uploads[idx]
                uploadStore?.removeStagedFile(at: finished.stagedURL)
                try? FileManager.default.removeItem(at: finished.stagedURL)
                uploads[idx].bytesSent = finished.totalBytes
                uploads[idx].resumeLocation = nil
                uploads[idx].state = .completed
                uploadStore?.save(uploads)
            }
            await load(parentID: snapshot.parentID, driveID: snapshot.parentDriveID)
            guard token == generation else { return }
            uploadTasks[id] = nil
            pumpUploads()
        } catch {
            guard token == generation else { return }
            let failure = Self.mapWriteError(error)
            if failure == .cancelled || Task.isCancelled {
                return
            }
            if let idx = uploads.firstIndex(where: { $0.id == id }) {
                uploads[idx].state = .failed(failure)
                uploadStore?.save(uploads)
            }
            applyWriteConnectionImpact(failure)
            uploadTasks[id] = nil
            if failure != .offline && failure != .unauthenticated {
                pumpUploads()
            }
        }
    }

    private func existingNames(in parentID: String) -> Set<String> {
        Set(directory(parentID: parentID).items.map(\.name))
    }

    private func pendingUploadNames(in parentID: String) -> Set<String> {
        Set(uploads.filter { $0.parentID == parentID && $0.state != .completed }.map(\.fileName))
    }

    private func unavailableWriteFailure() -> DriveWriteFailure {
        switch connection {
        case .offline: .offline
        case .reauthenticationRequired: .unauthenticated
        case .denied: .denied(.notAllowed)
        default: .serviceUnavailable(retryAfter: nil)
        }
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
