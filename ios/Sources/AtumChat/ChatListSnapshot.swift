import CryptoKit
import Foundation

/// The display fields and evidence shared by live Home rows and saved rows.
public protocol ChatListPreviewRow {
    var id: String { get }
    var roomID: String { get }
    var latestWasDeliveryNotice: Bool { get }
    var previewRoomID: String? { get }
    var previewState: RosterPreview.State? { get set }
    var previewIdentity: RosterPreview.Identity? { get set }
    var preview: RowPreview.Display { get set }
    var latestEventAt: Date? { get set }
}

public extension ChatListPreviewRow {
    var previewRoomKey: String? {
        // Legacy catalog shortcuts did not record their Matrix room.
        previewRoomID ?? (roomID.hasPrefix("app:") ? nil : roomID)
    }
}

/// The last complete chat list the phone painted, kept on disk so a cold
/// launch shows the person's real rows before the Matrix room list, `/agents`
/// and `/apps` answer. It is presentation only: every field is what the row
/// already displayed, never authority for a room action.
///
/// Rows are stored in Home's order. A snapshot is account-scoped and is
/// ignored when another account signs in.
public struct ChatListSnapshot: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public enum Kind: String, Codable, Equatable, Sendable {
        case atum
        case assistant
        case app
        case person
        case group
        case invitation
    }

    public enum Verification: String, Codable, Equatable, Sendable {
        case official
        case verified
    }

    public struct AvatarCandidate: Codable, Equatable, Hashable, Sendable {
        public var url: String
        public var sha256: String?

        public init(url: String, sha256: String?) {
            self.url = url
            self.sha256 = sha256
        }
    }

    /// A named assistant's shape mark, by its `/agents` raw values. An
    /// unknown value from a newer platform simply draws the initial.
    public struct Mark: Codable, Equatable, Hashable, Sendable {
        public var shape: String
        public var color: String

        public init(shape: String, color: String) {
            self.shape = shape
            self.color = color
        }
    }

    public struct Room: ChatListPreviewRow, Codable, Equatable, Sendable {
        public var id: String
        public var roomID: String
        public var kind: Kind
        public var name: String
        public var verification: Verification?
        public var avatarURL: String?
        public var matrixAvatarURL: String?
        public var avatarSHA256: String?
        public var avatarCandidates: [AvatarCandidate]
        /// Absent in snapshots written before the mark was kept.
        public var mark: Mark?
        public var preview: RowPreview.Display
        public var latestEventAt: Date?
        public var latestWasDeliveryNotice: Bool
        /// Optional fields keep legacy snapshot.v1 rows decodable.
        public var previewRoomID: String?
        public var previewState: RosterPreview.State?
        public var previewIdentity: RosterPreview.Identity?
        public var unreadCount: Int
        public var notificationCount: Int
        public var highlightCount: Int
        public var isMarkedUnread: Bool
        public var isPinned: Bool
        public var isMuted: Bool
        public var canOpen: Bool
        public var isWaitingForRoom: Bool
        public var awaitsStart: Bool
        public var isFounder: Bool
        /// Display identity from /agents, for matching a positive platform binding
        /// while that catalog is unavailable. Never authority for opening a room.
        public var assistantID: String?
        public var assistantPrincipal: String?
        public var assistantMatrixUserID: String?

        public var isAssistantConversation: Bool {
            (kind == .assistant || kind == .atum) && roomID.hasPrefix("!")
        }

        public init(id: String, roomID: String, kind: Kind, name: String,
                    verification: Verification? = nil,
                    avatarURL: String? = nil, matrixAvatarURL: String? = nil,
                    avatarSHA256: String? = nil,
                    avatarCandidates: [AvatarCandidate] = [],
                    mark: Mark? = nil,
                    preview: RowPreview.Display = .init(prefix: .none, value: .empty, sendState: .sent),
                    latestEventAt: Date? = nil,
                    latestWasDeliveryNotice: Bool = false,
                    previewRoomID: String? = nil, previewState: RosterPreview.State? = nil,
                    previewIdentity: RosterPreview.Identity? = nil,
                    unreadCount: Int = 0, notificationCount: Int = 0,
                    highlightCount: Int = 0, isMarkedUnread: Bool = false,
                    isPinned: Bool = false, isMuted: Bool = false,
                    canOpen: Bool = true, isWaitingForRoom: Bool = false,
                    awaitsStart: Bool = false,
                    isFounder: Bool = false, assistantPrincipal: String? = nil,
                    assistantMatrixUserID: String? = nil) {
            self.id = id
            self.roomID = roomID
            self.kind = kind
            self.name = name
            self.verification = verification
            self.avatarURL = avatarURL
            self.matrixAvatarURL = matrixAvatarURL
            self.avatarSHA256 = avatarSHA256
            self.avatarCandidates = avatarCandidates
            self.mark = mark
            self.preview = preview
            self.latestEventAt = latestEventAt
            self.latestWasDeliveryNotice = latestWasDeliveryNotice
            self.previewRoomID = previewRoomID
            self.previewState = previewState
            self.previewIdentity = previewIdentity
            self.unreadCount = max(0, unreadCount)
            self.notificationCount = max(0, notificationCount)
            self.highlightCount = max(0, highlightCount)
            self.isMarkedUnread = isMarkedUnread
            self.isPinned = isPinned
            self.isMuted = isMuted
            self.canOpen = canOpen
            self.isWaitingForRoom = isWaitingForRoom
            self.awaitsStart = awaitsStart
            self.isFounder = isFounder
            self.assistantPrincipal = assistantPrincipal
            self.assistantMatrixUserID = assistantMatrixUserID
        }

        /// True when the row already has a photo/logo to draw. A row with one
        /// is never left on letters just because the bytes are still arriving.
        public var hasAvatarSource: Bool {
            isFounder || avatarURL != nil || matrixAvatarURL != nil
                || !avatarCandidates.isEmpty
        }

        public mutating func discardPreview() {
            preview = .init(prefix: .none, value: .empty, sendState: .sent)
            latestEventAt = nil
            previewIdentity = nil
        }

        public func hasOwnFirstRunGreetingSeedPreview(accountID: String? = nil) -> Bool {
            guard case let .text(body) = preview.value,
                  WorkProtocolFilter.isFirstRunGreetingSeed(body) else { return false }
            if preview.prefix == .currentUser { return true }
            if let accountID, !accountID.isEmpty, previewIdentity?.senderID == accountID { return true }
            return false
        }

        public mutating func scrubHiddenPreviews(accountID: String? = nil) {
            guard hasOwnFirstRunGreetingSeedPreview(accountID: accountID) else { return }
            discardPreview()
            if previewState == .resolved { previewState = .unresolved }
        }

        public var hasSemanticPreview: Bool {
            if case .empty = preview.value { return false }
            return true
        }
    }

    public let schemaVersion: Int
    public var accountID: String
    public var installationID: UUID?
    public var savedAt: Date
    public var rooms: [Room]

    public init(accountID: String, installationID: UUID? = nil, savedAt: Date = Date(), rooms: [Room]) {
        schemaVersion = Self.schemaVersion
        self.accountID = accountID
        self.installationID = installationID
        self.savedAt = savedAt
        self.rooms = rooms
    }
}

public extension ChatListSnapshot {
    /// Cached identity and previews hold the list steady while the live
    /// sources are still partial. Live counts, flags and time keep moving.
    ///
    /// An authoritative list owns membership and order even while individual
    /// room previews are unresolved.
    static func scrubbingHiddenPreviews(in rooms: [Room], accountID: String? = nil) -> [Room] {
        rooms.map { room in
            var copy = room
            copy.scrubHiddenPreviews(accountID: accountID)
            return copy
        }
    }

    static func merged(cached: [Room], live: [Room],
                       liveIsAuthoritative: Bool) -> [Room] {
        let cached = scrubbingHiddenPreviews(in: cached)
        guard !liveIsAuthoritative else { return authoritative(cached: cached, live: live) }
        guard !cached.isEmpty else { return live }

        let liveWithPreviews = restoringPreviews(in: preferringKnownConversations(cached: cached, live: live),
                                                 cachedRows: { cached })
        let previewsByID = Dictionary(liveWithPreviews.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let readyByAssistant = Dictionary(liveWithPreviews.filter(\.isAssistantConversation).compactMap { row in
            row.assistantID.map { ($0, row.roomID) }
        }, uniquingKeysWith: { first, _ in first })
        var merged = cached.compactMap { cachedRow -> Room? in
            if let id = cachedRow.assistantID, let roomID = readyByAssistant[id], roomID != cachedRow.roomID {
                return nil
            }
            guard let liveRow = previewsByID[cachedRow.id] else { return cachedRow }
            guard let key = cachedRow.previewRoomKey, key == liveRow.previewRoomKey else { return liveRow }
            var row = cachedRow
            // A live photo/logo replaces the cached one as soon as it exists;
            // a missing one must not erase what the person already saw.
            if let value = liveRow.avatarURL { row.avatarURL = value }
            if let value = liveRow.matrixAvatarURL { row.matrixAvatarURL = value }
            if let value = liveRow.avatarSHA256 { row.avatarSHA256 = value }
            if !liveRow.avatarCandidates.isEmpty { row.avatarCandidates = liveRow.avatarCandidates }
            if let value = liveRow.mark { row.mark = value }
            if let value = liveRow.verification { row.verification = value }
            row.assistantID = liveRow.assistantID ?? row.assistantID
            row.assistantPrincipal = liveRow.assistantPrincipal ?? row.assistantPrincipal
            row.assistantMatrixUserID = liveRow.assistantMatrixUserID ?? row.assistantMatrixUserID
            row.latestWasDeliveryNotice = liveRow.latestWasDeliveryNotice
            if liveRow.previewState != nil || liveRow.hasSemanticPreview {
                row.preview = liveRow.preview
                row.latestEventAt = liveRow.latestEventAt
                row.previewState = liveRow.previewState
                row.previewIdentity = liveRow.previewIdentity
            }
            row.unreadCount = liveRow.unreadCount
            row.notificationCount = liveRow.notificationCount
            row.highlightCount = liveRow.highlightCount
            row.isMarkedUnread = liveRow.isMarkedUnread
            row.isPinned = liveRow.isPinned
            row.isMuted = liveRow.isMuted
            row.canOpen = liveRow.canOpen
            row.isWaitingForRoom = liveRow.isWaitingForRoom
            row.awaitsStart = liveRow.awaitsStart
            row.isFounder = row.isFounder || liveRow.isFounder
            return row
        }

        let cachedIDs = Set(cached.map(\.id))
        merged.append(contentsOf: liveWithPreviews.filter { !cachedIDs.contains($0.id) })
        return merged
    }

    static func authoritative(cached: [Room], live: [Room]) -> [Room] {
        let cached = scrubbingHiddenPreviews(in: cached)
        return restoringPreviews(in: preferringKnownConversations(cached: cached, live: live), cachedRows: { cached })
    }

    /// Matrix coverage does not prove that the platform's agent response was
    /// complete. Callers filter positive removals before passing cached rows.
    private static func preferringKnownConversations(cached: [Room], live: [Room]) -> [Room] {
        let conversations = cached.filter(\.isAssistantConversation)
        guard !conversations.isEmpty else { return live }
        let liveByRoom = Dictionary(live.map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
        let readyAssistantIDs = Set(live.filter(\.isAssistantConversation).compactMap(\.assistantID))
        let retained = conversations.compactMap { old -> Room? in
            guard old.assistantID.map(readyAssistantIDs.contains) != true,
                  liveByRoom[old.roomID]?.isAssistantConversation != true else { return nil }
            guard let current = liveByRoom[old.roomID] else { return old }
            // The same Matrix room still owns counts and message updates
            // when a fresh classification temporarily loses its assistant.
            var row = current
            row.kind = old.kind
            row.name = old.name
            row.avatarURL = old.avatarURL
            row.mark = old.mark
            row.assistantID = old.assistantID
            row.assistantPrincipal = old.assistantPrincipal
            row.assistantMatrixUserID = old.assistantMatrixUserID
            return row
        }
        let retainedRooms = Set(retained.map(\.roomID))
        let retainedAssistants = Set(retained.compactMap(\.assistantID))
        return retained + live.filter { row in
            !retainedRooms.contains(row.roomID)
                && (row.isAssistantConversation || row.assistantID.map(retainedAssistants.contains) != true)
        }
    }

    /// Use only verified history from the same Matrix room. Copy the preview,
    /// time and event identity together for display and subsequent saves.
    static func restoringPreviews<Row: ChatListPreviewRow>(in live: [Row], cachedRows: () -> [Room]) -> [Row] {
        func needsPreview(_ row: Row) -> Bool {
            row.previewRoomKey != nil && row.preview.sendState == .sent
                && row.previewState?.clearsCachedPreview != true
                && (row.previewState == .unresolved || row.preview.value == .empty)
        }
        guard let first = live.firstIndex(where: needsPreview) else { return live }
        let cached = cachedRows()
        guard !cached.isEmpty else { return live }
        let cachedByID = Dictionary(cached.compactMap { row in row.previewRoomKey.map { ($0, row) } },
                                    uniquingKeysWith: { first, _ in first })
        var rows = live
        for index in first..<live.endIndex where needsPreview(live[index]) {
            if let key = live[index].previewRoomKey, let previous = cachedByID[key],
               previous.hasSemanticPreview, !previous.hasOwnFirstRunGreetingSeedPreview(),
               previous.previewState?.clearsCachedPreview != true,
               previous.previewState != .unresolved {
                rows[index].preview = previous.preview
                rows[index].latestEventAt = previous.latestEventAt
                rows[index].previewIdentity = previous.previewIdentity
                if live[index].previewState == .unresolved { rows[index].previewState = .resolved }
            }
        }
        return rows
    }
}

/// One account-scoped JSON file in the caches directory. A corrupt, foreign
/// or stale file is simply absent; it never blocks Home.
public struct ChatListSnapshotStore: Sendable {
    public static let defaultMaximumAge: TimeInterval = 30 * 24 * 60 * 60
    private static let maximumBytes = 4 * 1_024 * 1_024

    public let fileURL: URL

    public init(directory: URL? = nil) {
        let base = directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        fileURL = base.appendingPathComponent("atum-chat-list", isDirectory: true)
            .appendingPathComponent("snapshot.v1.json", isDirectory: false)
    }

    public func load(accountID: String, installationID: UUID? = nil, now: Date = Date(),
                     maximumAge: TimeInterval = defaultMaximumAge) -> ChatListSnapshot? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard !accountID.isEmpty, let attributes else { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumBytes else {
            clear()
            return nil
        }
        // Protected data may be temporarily locked. Retry on a later read.
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard data.count <= Self.maximumBytes,
              let snapshot = try? decoder.decode(ChatListSnapshot.self, from: data),
              snapshot.schemaVersion == ChatListSnapshot.schemaVersion,
              snapshot.accountID == accountID,
              snapshot.installationID == installationID,
              snapshot.rooms.count <= 500,
              !snapshot.rooms.contains(where: { $0.id.isEmpty || $0.roomID.isEmpty })
        else {
            clear()
            return nil
        }
        let age = now.timeIntervalSince(snapshot.savedAt)
        guard age >= -60, age <= maximumAge else {
            clear()
            return nil
        }
        var scrubbed = snapshot
        scrubbed.rooms = ChatListSnapshot.scrubbingHiddenPreviews(in: snapshot.rooms, accountID: accountID)
        return scrubbed
    }

    public func save(accountID: String, rooms: [ChatListSnapshot.Room],
                     installationID: UUID? = nil, savedAt: Date = Date()) throws {
        guard !accountID.isEmpty, rooms.count <= 500 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let scrubbed = ChatListSnapshot.scrubbingHiddenPreviews(in: rooms, accountID: accountID)
        let snapshot = ChatListSnapshot(accountID: accountID, installationID: installationID,
                                        savedAt: savedAt, rooms: scrubbed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var protectedDirectory = directory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try protectedDirectory.setResourceValues(resources)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Bound by the account coordinator after installation reconciliation. Scope
/// changes, loads and `save` are synchronous on the main actor. `schedule`
/// keeps the newest rows in memory and hands the JSON encode and the file
/// write to one serial background lane, at most once per `writeDelay`; `flush`
/// writes them now (the app is leaving the foreground). An empty snapshot is a
/// valid saved result.
///
/// The fence: every write carries its `Scope`, whose private generation is new
/// on each `begin`. `ChatListSnapshotDisk` compares it with the live scope
/// under the same lock that covers the file change, and `retire` and an
/// account switch replace the live scope under that lock. A write queued
/// before a sign-out or an account switch therefore never reaches the disk,
/// and one already in flight finishes before the file is removed.
@MainActor
public final class ChatListSnapshotSession {
    public struct Scope: Equatable, Sendable {
        public let accountID: String
        public let installationID: UUID
        private let generation = UUID()

        fileprivate init(accountID: String, installationID: UUID) {
            self.accountID = accountID
            self.installationID = installationID
        }
    }

    public private(set) var scope: Scope?
    private let disk: ChatListSnapshotDisk
    private let writeDelay: TimeInterval
    /// The newest unwritten rows. Later rows replace earlier ones.
    private var pending: ChatListSnapshotDisk.Write?
    /// The newest write handed to the background lane, kept until replaced,
    /// flushed, or retired so `flush()` / `retire(clear: false)` / `load(_:)`
    /// commit it synchronously if the background queue has not run it yet.
    private var enqueued: ChatListSnapshotDisk.Write?
    private var writeTimer: Task<Void, Never>?
    private var writeSequence: UInt64 = 0

    public convenience init(store: ChatListSnapshotStore = ChatListSnapshotStore(), writeDelay: TimeInterval = 1) {
        self.init(store: store, writeDelay: writeDelay,
                  queue: DispatchQueue(label: "com.atum.mobile.chat-list-snapshot", qos: .userInitiated))
    }

    /// Tests pass their own queue to hold a queued write back.
    init(store: ChatListSnapshotStore, writeDelay: TimeInterval, queue: DispatchQueue) {
        disk = ChatListSnapshotDisk(store: store, queue: queue)
        self.writeDelay = writeDelay
    }

    @discardableResult
    public func begin(accountID: String, installationID: UUID) -> Scope {
        if let scope, scope.accountID == accountID, scope.installationID == installationID { return scope }
        discardPending()
        let next = Scope(accountID: accountID, installationID: installationID)
        disk.bind(next, clearing: scope != nil)
        scope = next
        return next
    }

    public func load(_ scope: Scope) -> ChatListSnapshot? {
        guard self.scope == scope else { return nil }
        flush()
        return disk.load(scope)
    }

    /// Writes now, on the caller. Replaces any rows still waiting.
    public func save(_ rooms: [ChatListSnapshot.Room], for scope: Scope) throws {
        guard self.scope == scope else { throw CancellationError() }
        discardPending()
        try disk.write(nextWrite(rooms, for: scope))
    }

    /// Queues `rooms` for the background lane. A burst becomes one write of
    /// the newest rows, no later than `writeDelay` after the first of them.
    public func schedule(_ rooms: [ChatListSnapshot.Room], for scope: Scope) throws {
        guard self.scope == scope else { throw CancellationError() }
        pending = nextWrite(rooms, for: scope)
        guard writeTimer == nil else { return }
        let delay = UInt64(max(0, writeDelay) * 1_000_000_000)
        writeTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.writeTimerFired()
        }
    }

    /// Writes waiting rows now, on the caller, so they are on disk before the
    /// app is suspended or the session scope is retired.
    public func flush() {
        let write = takePending() ?? enqueued
        enqueued = nil
        guard let write else { return }
        try? disk.write(write)
    }

    /// `clear` (sign-out, withdrawn access) drops waiting rows and removes the
    /// file. Without it (a session replacement for the same account) waiting
    /// rows are written first, so the kept file is the newest list.
    public func retire(clear: Bool = true) {
        if clear { discardPending() } else { flush() }
        scope = nil
        disk.bind(nil, clearing: clear)
    }

    func writeTimerFired() {
        guard let write = takePending() else { return }
        enqueued = write
        disk.enqueue(write)
    }

    /// Queued writes that reached the disk or were refused by the fence.
    func waitForQueuedWrites() { disk.drain() }

    var diskWriteCount: Int { disk.writeCount }

    private func nextWrite(_ rooms: [ChatListSnapshot.Room], for scope: Scope) -> ChatListSnapshotDisk.Write {
        writeSequence &+= 1
        return ChatListSnapshotDisk.Write(rooms: rooms, scope: scope, sequence: writeSequence)
    }

    private func takePending() -> ChatListSnapshotDisk.Write? {
        writeTimer?.cancel()
        writeTimer = nil
        defer { pending = nil }
        return pending
    }

    private func discardPending() {
        _ = takePending()
        enqueued = nil
    }
}

/// The session's disk lane: one lock covers the scope check and the file
/// change. `sequence` keeps a queued write from replacing newer rows that a
/// `flush` or `save` wrote while it waited.
final class ChatListSnapshotDisk: @unchecked Sendable {
    struct Write: Sendable {
        let rooms: [ChatListSnapshot.Room]
        let scope: ChatListSnapshotSession.Scope
        let sequence: UInt64
    }

    private let store: ChatListSnapshotStore
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var scope: ChatListSnapshotSession.Scope?
    private var written: UInt64 = 0
    private var writes = 0

    init(store: ChatListSnapshotStore, queue: DispatchQueue) {
        self.store = store
        self.queue = queue
    }

    var writeCount: Int { lock.withLock { writes } }

    func bind(_ next: ChatListSnapshotSession.Scope?, clearing: Bool) {
        lock.withLock {
            scope = next
            if clearing { store.clear() }
        }
    }

    func load(_ scope: ChatListSnapshotSession.Scope) -> ChatListSnapshot? {
        lock.withLock {
            guard self.scope == scope else { return nil }
            return store.load(accountID: scope.accountID, installationID: scope.installationID)
        }
    }

    func enqueue(_ write: Write) {
        queue.async { [self] in try? self.write(write) }
    }

    func write(_ write: Write) throws {
        try lock.withLock {
            guard scope == write.scope, write.sequence > written else { return }
            written = write.sequence
            try store.save(accountID: write.scope.accountID, rooms: write.rooms,
                           installationID: write.scope.installationID)
            writes += 1
        }
    }

    func drain() { queue.sync {} }
}

/// A bounded file cache for avatar bytes, keyed by the source identity the
/// caller controls (an `mxc` URI at a pixel size, or a public URL plus its
/// digest). Memory layers stay in the callers; this is the part that survives
/// a cold launch, so a photo does not turn back into a letter tile.
public actor AvatarDiskCache {
    public struct Limits: Sendable {
        public var maximumBytes: Int
        public var maximumEntryBytes: Int
        public var maximumEntries: Int

        public init(maximumBytes: Int = 24 * 1_024 * 1_024,
                    maximumEntryBytes: Int = 4 * 1_024 * 1_024,
                    maximumEntries: Int = 256) {
            self.maximumBytes = max(1, maximumBytes)
            self.maximumEntryBytes = max(1, maximumEntryBytes)
            self.maximumEntries = max(1, maximumEntries)
        }
    }

    public let directory: URL
    private let limits: Limits
    private let fileManager: FileManager

    public init(directory: URL? = nil, limits: Limits = Limits(),
                fileManager: FileManager = .default) {
        let base = directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = base.appendingPathComponent("atum-avatar-bytes", isDirectory: true)
        self.limits = limits
        self.fileManager = fileManager
    }

    public func data(for key: String) -> Data? {
        guard !key.isEmpty else { return nil }
        let file = fileURL(for: key)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              data.count <= limits.maximumEntryBytes else { return nil }
        // Touch for a coarse least-recently-used order.
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    @discardableResult
    public func store(_ data: Data, for key: String) -> Bool {
        guard !key.isEmpty, !data.isEmpty, data.count <= limits.maximumEntryBytes else {
            return false
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: key), options: .atomic)
            try pruneIfNeeded()
            return true
        } catch {
            return false
        }
    }

    public func removeAll() {
        try? fileManager.removeItem(at: directory)
    }

    /// Total bytes currently on disk, for diagnostics and tests.
    public func storedBytes() -> Int {
        entries().reduce(0) { $0 + $1.bytes }
    }

    private func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: key), isDirectory: false)
    }

    static func fileName(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".bin"
    }

    private struct Entry {
        let url: URL
        let bytes: Int
        let modified: Date
    }

    private func entries() -> [Entry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { url in
            guard url.pathExtension == "bin",
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize else { return nil }
            return Entry(url: url, bytes: size,
                         modified: values.contentModificationDate ?? .distantPast)
        }
    }

    private func pruneIfNeeded() throws {
        var entries = entries()
        var total = entries.reduce(0) { $0 + $1.bytes }
        guard entries.count > limits.maximumEntries || total > limits.maximumBytes else { return }
        entries.sort { $0.modified < $1.modified }
        for entry in entries {
            guard entries.count > limits.maximumEntries || total > limits.maximumBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.bytes
            entries.removeFirst()
        }
    }
}
