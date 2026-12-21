import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// No credentials in the handoff. A new login/store generation cannot inherit old shares.
public struct ShareAccount: Codable, Equatable, Sendable {
    public let userID: String
    public let generation: UUID
    public init(userID: String, generation: UUID) { self.userID = userID; self.generation = generation }
}

public struct ShareChat: Codable, Equatable, Identifiable, Sendable {
    /// How the picker draws the face, mirroring the Home roster row's kind (apps are
    /// squircles, Atum is the crescent, everyone else a circle). Presentation only.
    public enum Face: String, Codable, Sendable { case atum, assistant, app, person, group }
    public let id: String
    public let name: String
    public let isGroup: Bool
    public let recipients: [String]
    public let avatarURI: String?
    /// Optional so a snapshot written before these fields still decodes.
    public let face: Face?
    public init(id: String, name: String, isGroup: Bool, recipients: [String], avatarURI: String? = nil,
                face: Face? = nil) {
        self.id = id; self.name = name; self.isGroup = isGroup
        self.recipients = recipients; self.avatarURI = avatarURI
        self.face = face
    }
}

public struct ShareDirectory: Codable, Equatable, Sendable {
    public let account: ShareAccount
    /// Already sorted by recency and filtered by the app's visibility/archival policies.
    public let chats: [ShareChat]
    public init(account: ShareAccount, chats: [ShareChat]) { self.account = account; self.chats = chats }

    /// REL-B2: until the person allows third-party AI processing, the Share
    /// sheet offers no assistant chats (Atum's own or another assistant),
    /// and no group or team room an assistant reads (`gatedRoomIDs`, from
    /// `AIProviderConsentPolicy.gatesRoom`). People, people-only groups and
    /// apps (which run their own disclosure) stay.
    public func admittingAssistants(_ allowed: Bool, gatedRoomIDs: Set<String> = []) -> ShareDirectory {
        guard !allowed else { return self }
        return ShareDirectory(account: account, chats: chats.filter {
            $0.face != .atum && $0.face != .assistant && !gatedRoomIDs.contains($0.id)
        })
    }
}

public struct ShareItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case image, video, file, url, text }
    public let kind: Kind
    /// A UUID file name inside this job, never a provider path or user-supplied path.
    public let file: String?
    public let filename: String?
    public let typeIdentifier: String?
    public let text: String?
    public init(kind: Kind, file: String? = nil, filename: String? = nil,
                typeIdentifier: String? = nil, text: String? = nil) {
        self.kind = kind; self.file = file; self.filename = filename
        self.typeIdentifier = typeIdentifier; self.text = text
    }
}

public struct ShareJob: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable { case pending, handingOff, accepted }
    public struct Delivery: Codable, Equatable, Sendable {
        public let roomID: String
        public let itemIndex: Int
        public var state: State = .pending
    }
    public let id: UUID
    public let account: ShareAccount
    public let createdAt: Date
    public let items: [ShareItem]
    public let caption: String
    public var deliveries: [Delivery]
    public init(id: UUID, account: ShareAccount, items: [ShareItem], caption: String, rooms: [String]) {
        self.id = id; self.account = account; self.items = items; self.caption = caption; createdAt = Date()
        deliveries = rooms.flatMap { room in items.indices.map { Delivery(roomID: room, itemIndex: $0) } }
    }
}

public enum ShareQueueFailure: Error { case unavailable, invalid, tooLarge, full, accountChanged }

/// Atomic manifests, disk-to-disk provider copies, and one short cross-process metadata lock.
/// The extension never starts a Matrix client or touches the crypto store/refresh token.
public struct ShareQueue: Sendable {
    private static let io = DispatchQueue(label: "com.atum.mobile.share-queue", qos: .userInitiated)
    public static let maximumItems = 10
    public static let maximumRecipients = 20
    public static let maximumItemBytes = 20 * 1_024 * 1_024
    public static let maximumTextBytes = 64 * 1_024
    public static let maximumDiskBytes = 400 * 1_024 * 1_024
    public let root: URL
    private var fm: FileManager { FileManager.default }
    public init(root: URL) { self.root = root }
    public init() throws {
        #if os(iOS)
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.atum.mobile.shared")
        else { throw ShareQueueFailure.unavailable }
        root = group.appendingPathComponent("AtumShare", isDirectory: true)
        #else
        throw ShareQueueFailure.unavailable
        #endif
    }
    public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private var directoryURL: URL { root.appendingPathComponent("directory.json") }

    /// The app and extension await blocking filesystem operations on a serial
    /// queue. The file lock still coordinates across their separate processes.
    public func performIO<T: Sendable>(_ operation: @escaping @Sendable (ShareQueue) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            Self.io.async { continuation.resume(with: Result { try operation(self) }) }
        }
    }

    /// For NSItemProvider's background completion only. The provider's file
    /// must be copied before that completion returns.
    public func copyProviderFile(_ url: URL, jobID: UUID, kind: ShareItem.Kind,
                                 type: String?, name: String?) throws -> ShareItem {
        try Self.io.sync { try copyFile(url, jobID: jobID, kind: kind, type: type, name: name) }
    }

    public func readDirectory() throws -> ShareDirectory? {
        try locked { try decodeOptionalDirectory() }
    }
    public func publish(_ directory: ShareDirectory) throws {
        try locked {
            let previous = try? decodeOptionalDirectory()
            if previous?.account != directory.account {
                try unpublish()
                for folder in try jobFolders() {
                    let owner = try? decode(ShareAccount.self, at: folder.appendingPathComponent("account.json"))
                    if owner != directory.account { try fm.removeItem(at: folder) }
                }
            }
            if previous != directory { try write(directory, to: directoryURL) }
        }
    }
    public func begin(account: ShareAccount, id: UUID = UUID()) throws -> UUID {
        try locked {
            try requireAccount(account)
            let folders = try jobFolders()
            // Orphaned provider copies (cancelled/killed before commit) expire after a day.
            for url in folders where !fm.fileExists(atPath: url.appendingPathComponent("job.json").path) {
                if let date = try url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                   date < Date().addingTimeInterval(-86_400) { try? fm.removeItem(at: url) }
            }
            guard try jobFolders().count < 20, diskBytes() < Self.maximumDiskBytes else { throw ShareQueueFailure.full }
            guard !fm.fileExists(atPath: folder(id).path) else { throw ShareQueueFailure.invalid }
            try prepare(folder(id))
            try write(account, to: folder(id).appendingPathComponent("account.json"))
            return id
        }
    }
    /// Must run while NSItemProvider's temporary URL is alive. No full-size image/video decode.
    public func copyFile(_ url: URL, jobID: UUID, kind: ShareItem.Kind, type: String?, name: String?) throws -> ShareItem {
        try locked {
            let account = try decode(ShareAccount.self, at: folder(jobID).appendingPathComponent("account.json"))
            try requireAccount(account)
            guard !fm.fileExists(atPath: manifest(jobID).path) else { throw ShareQueueFailure.invalid }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let bytes = values.fileSize, bytes > 0
            else { throw ShareQueueFailure.invalid }
            guard bytes <= Self.maximumItemBytes, diskBytes() + bytes <= Self.maximumDiskBytes else { throw ShareQueueFailure.tooLarge }
            let file = UUID().uuidString
            let target = folder(jobID).appendingPathComponent(file)
            try fm.copyItem(at: url, to: target)
            try protect(target)
            guard try target.resourceValues(forKeys: [.fileSizeKey]).fileSize == bytes else {
                try? fm.removeItem(at: target); throw ShareQueueFailure.invalid
            }
            let filename = String((name ?? url.lastPathComponent).replacingOccurrences(of: "/", with: "_").prefix(240))
            return ShareItem(kind: kind, file: file, filename: filename, typeIdentifier: type)
        }
    }
    public func commit(_ job: ShareJob) throws {
        try locked {
            guard let directory = try decodeOptionalDirectory(), directory.account == job.account,
                  try decode(ShareAccount.self, at: folder(job.id).appendingPathComponent("account.json")) == job.account,
                  job.deliveries.allSatisfy({ d in directory.chats.contains { $0.id == d.roomID } })
            else { throw ShareQueueFailure.accountChanged }
            try validate(job, requireFiles: true)
            guard job.deliveries.allSatisfy({ $0.state == .pending }),
                  !fm.fileExists(atPath: manifest(job.id).path) else { throw ShareQueueFailure.invalid }
            try write(job, to: manifest(job.id))
        }
    }
    public func jobs(account: ShareAccount) throws -> [ShareJob] {
        try locked {
            guard try decodeOptionalDirectory()?.account == account else { return [] }
            return try jobFolders().compactMap { url in
                let file = url.appendingPathComponent("job.json")
                guard let job = try? decode(ShareJob.self, at: file), job.account == account,
                      job.id.uuidString == url.lastPathComponent, (try? validate(job)) != nil else { return nil }
                return job
            }.sorted { $0.createdAt < $1.createdAt }
        }
    }
    package func save(_ job: ShareJob) throws {
        try locked {
            try requireAccount(job.account)
            let previous = try decode(ShareJob.self, at: manifest(job.id))
            guard previous.account == job.account else { throw ShareQueueFailure.accountChanged }
            try validate(job)
            try write(job, to: manifest(job.id))
        }
    }
    public func remove(_ id: UUID) throws { try locked { try fm.removeItem(at: folder(id)) } }
    public func clear() throws {
        try locked {
            try unpublish()
            for url in try jobFolders() { try fm.removeItem(at: url) }
        }
    }
    /// Fence extension commits before the app changes its account. A rolled-back
    /// sign-out can republish the same account and recover its staged data.
    public func suspendIntake() throws { try locked { try unpublish() } }

    private func unpublish() throws {
        if fm.fileExists(atPath: directoryURL.path) { try fm.removeItem(at: directoryURL) }
    }

    private func requireAccount(_ account: ShareAccount) throws {
        guard try decodeOptionalDirectory()?.account == account else { throw ShareQueueFailure.accountChanged }
    }

    private func manifest(_ id: UUID) -> URL { folder(id).appendingPathComponent("job.json") }
    public func fileURL(_ item: ShareItem, jobID: UUID) throws -> URL {
        guard let file = item.file, UUID(uuidString: file) != nil else { throw ShareQueueFailure.invalid }
        return folder(jobID).appendingPathComponent(file)
    }
    private func validate(_ job: ShareJob, requireFiles: Bool = false) throws {
        guard !job.items.isEmpty, job.items.count <= Self.maximumItems,
              job.caption.utf8.count <= Self.maximumTextBytes,
              !job.deliveries.isEmpty,
              Set(job.deliveries.map(\.roomID)).count <= Self.maximumRecipients,
              job.deliveries.count <= Self.maximumItems * Self.maximumRecipients,
              job.deliveries.allSatisfy({ job.items.indices.contains($0.itemIndex) && $0.roomID.hasPrefix("!") })
        else { throw ShareQueueFailure.invalid }
        for item in job.items {
            if item.kind == .url || item.kind == .text {
                guard let text = item.text, !text.isEmpty, text.utf8.count <= Self.maximumTextBytes else { throw ShareQueueFailure.invalid }
            } else {
                let url = try fileURL(item, jobID: job.id)
                guard requireFiles else { continue }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size > 0, size <= Self.maximumItemBytes else { throw ShareQueueFailure.invalid }
            }
        }
    }
    private func decodeOptionalDirectory() throws -> ShareDirectory? {
        guard fm.fileExists(atPath: directoryURL.path) else { return nil }
        return try decode(ShareDirectory.self, at: directoryURL)
    }
    private func decode<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 1_024 * 1_024 else { throw ShareQueueFailure.invalid }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= 1_024 * 1_024 else { throw ShareQueueFailure.tooLarge }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
    private func prepare(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try protect(url)
        var resource = url
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try resource.setResourceValues(values)
    }
    private func protect(_ url: URL) throws {
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        #endif
    }
    private func jobFolders() throws -> [URL] {
        try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { UUID(uuidString: $0.lastPathComponent) != nil }
    }
    private func diskBytes() -> Int {
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return Self.maximumDiskBytes }
        return files.reduce(0) { total, item in
            guard let url = item as? URL,
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey]) else { return total }
            return total + (values.fileSize ?? 0)
        }
    }
    private func locked<T>(_ body: () throws -> T) throws -> T {
        try prepare(root)
        let fd = open(root.appendingPathComponent("metadata.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw ShareQueueFailure.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw ShareQueueFailure.unavailable }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
