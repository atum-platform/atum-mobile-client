import CryptoKit
import Foundation
import AtumNativeAPI

/// Lifecycle state of one staged Drive upload in the account-scoped queue.
public enum DriveUploadState: Codable, Equatable, Sendable {
    case queued
    case uploading
    case failed(DriveWriteFailure)
    case completed

    public var isActive: Bool {
        switch self {
        case .queued, .uploading: true
        case .failed, .completed: false
        }
    }

    public var failure: DriveWriteFailure? {
        if case let .failed(reason) = self { return reason }
        return nil
    }
}

/// One account-scoped staged upload task persisted across relaunches until
/// completed, cancelled, or wiped on `withdraw()`.
public struct DriveUploadTaskItem: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var operationKey: String
    public var fileName: String
    public var contentType: String
    public var stagedURL: URL
    public var parentDriveID: String
    public var parentID: String
    public var parentPath: [String]
    public var totalBytes: Int64
    public var bytesSent: Int64
    public var resumeLocation: URL?
    public var provisionalFileID: String?
    public var deduplicateOnCollision: Bool
    public var hasSentBytes: Bool
    /// A POST may have reached the server, even if no response arrived.
    public var hasServerOperation: Bool
    /// After Cancel, every retry (including a relaunch) is status-only.
    public var isPendingCancellation: Bool
    public var isSealedUnknown: Bool
    public var retryNotBefore: Date?
    public var state: DriveUploadState
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        operationKey: String? = nil,
        fileName: String,
        contentType: String,
        stagedURL: URL,
        parentDriveID: String,
        parentID: String,
        parentPath: [String],
        totalBytes: Int64,
        bytesSent: Int64 = 0,
        resumeLocation: URL? = nil,
        provisionalFileID: String? = nil,
        deduplicateOnCollision: Bool = false,
        hasSentBytes: Bool = false,
        hasServerOperation: Bool = false,
        isPendingCancellation: Bool = false,
        isSealedUnknown: Bool = false,
        retryNotBefore: Date? = nil,
        state: DriveUploadState = .queued,
        createdAt: Date = Date()
    ) {
        self.id = id
        let candidateKey = operationKey ?? id.uuidString.lowercased()
        self.operationKey = DriveWriteContract.isUUID(candidateKey) ? candidateKey : id.uuidString.lowercased()
        self.fileName = fileName
        self.contentType = contentType
        self.stagedURL = stagedURL
        self.parentDriveID = parentDriveID
        self.parentID = parentID
        self.parentPath = parentPath
        self.totalBytes = totalBytes
        self.bytesSent = bytesSent
        self.resumeLocation = resumeLocation
        self.provisionalFileID = provisionalFileID
        self.deduplicateOnCollision = deduplicateOnCollision
        self.hasSentBytes = hasSentBytes || bytesSent > 0
        self.hasServerOperation = hasServerOperation || resumeLocation != nil
        self.isPendingCancellation = isPendingCancellation
        self.isSealedUnknown = isSealedUnknown
        self.retryNotBefore = retryNotBefore
        self.state = state
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, operationKey, fileName, contentType, stagedURL, parentDriveID, parentID, parentPath
        case totalBytes, bytesSent, resumeLocation, provisionalFileID, deduplicateOnCollision, hasSentBytes
        case hasServerOperation, isPendingCancellation, isSealedUnknown, retryNotBefore
        case state, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let bytesSent = try c.decode(Int64.self, forKey: .bytesSent)
        let resumeLocation = try c.decodeIfPresent(URL.self, forKey: .resumeLocation)
        let decodedKey = try c.decodeIfPresent(String.self, forKey: .operationKey)
        let hasServerOperation = try c.decodeIfPresent(Bool.self, forKey: .hasServerOperation) ?? (resumeLocation != nil)
        self.init(
            id: id,
            operationKey: decodedKey,
            fileName: try c.decode(String.self, forKey: .fileName),
            contentType: try c.decode(String.self, forKey: .contentType),
            stagedURL: try c.decode(URL.self, forKey: .stagedURL),
            parentDriveID: try c.decode(String.self, forKey: .parentDriveID),
            parentID: try c.decode(String.self, forKey: .parentID),
            parentPath: try c.decode([String].self, forKey: .parentPath),
            totalBytes: try c.decode(Int64.self, forKey: .totalBytes),
            bytesSent: bytesSent,
            resumeLocation: resumeLocation,
            provisionalFileID: try c.decodeIfPresent(String.self, forKey: .provisionalFileID),
            deduplicateOnCollision: try c.decodeIfPresent(Bool.self, forKey: .deduplicateOnCollision) ?? false,
            hasSentBytes: try c.decodeIfPresent(Bool.self, forKey: .hasSentBytes) ?? (bytesSent > 0),
            hasServerOperation: hasServerOperation,
            isPendingCancellation: try c.decodeIfPresent(Bool.self, forKey: .isPendingCancellation) ?? false,
            isSealedUnknown: try c.decodeIfPresent(Bool.self, forKey: .isSealedUnknown) ?? false,
            retryNotBefore: try c.decodeIfPresent(Date.self, forKey: .retryNotBefore),
            state: try c.decode(DriveUploadState.self, forKey: .state),
            createdAt: try c.decode(Date.self, forKey: .createdAt)
        )
    }

    public var fractionCompleted: Double {
        guard totalBytes > 0 else { return state == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(bytesSent) / Double(totalBytes)))
    }
}

/// Account-scoped on-disk staging & persistence for Drive uploads.
/// Every staged file and the queue journal are excluded from iCloud backups
/// and protected with `FileProtectionType.completeUntilFirstUserAuthentication`
/// on iOS so uploads can continue after unlock and never leak across accounts.
final class DriveUploadStagingStore {
    let accountDirectory: URL
    let stagedDirectory: URL
    let queueURL: URL

    static func defaultRoot() -> URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("AtumDriveUploads", isDirectory: true)
            .appendingPathComponent("v1", isDirectory: true)
    }

    init(root: URL, accountID: String) {
        let scopeKey = Self.scopeKey(for: accountID)
        let base = root.standardizedFileURL
        accountDirectory = base.appendingPathComponent(scopeKey, isDirectory: true)
        stagedDirectory = accountDirectory.appendingPathComponent("staged", isDirectory: true)
        queueURL = accountDirectory.appendingPathComponent("queue.json")
    }

    func stageFile(from sourceURL: URL, id: UUID, fileName: String) throws -> (url: URL, totalBytes: Int64) {
        guard sourceURL.isFileURL else { throw DriveWriteFailure.fileUnreadable }
        let fm = FileManager.default
        let values: URLResourceValues
        do {
            values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            throw DriveWriteFailure.fileUnreadable
        }
        guard values.isRegularFile == true, let fileSize = values.fileSize, fileSize >= 0,
              fm.isReadableFile(atPath: sourceURL.path) else {
            throw DriveWriteFailure.fileUnreadable
        }

        try prepareDirectories()
        let destination = stagedDestination(id: id, fileName: fileName)
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: sourceURL, to: destination)
            try protect(destination)
            return (destination, Int64(fileSize))
        } catch {
            try? fm.removeItem(at: destination)
            throw Self.stagingError(error)
        }
    }

    func stageData(_ data: Data, id: UUID, fileName: String) throws -> (url: URL, totalBytes: Int64) {
        try prepareDirectories()
        let destination = stagedDestination(id: id, fileName: fileName)
        do {
            try data.write(to: destination, options: [.atomic])
            try protect(destination)
            return (destination, Int64(data.count))
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw Self.stagingError(error)
        }
    }

    func save(_ items: [DriveUploadTaskItem]) throws {
        let fm = FileManager.default
        do {
            if items.isEmpty {
                if fm.fileExists(atPath: queueURL.path) {
                    try fm.removeItem(at: queueURL)
                }
                return
            }
            try prepareDirectories()
            let data = try JSONEncoder().encode(items)
            let tempURL = queueURL.appendingPathExtension("tmp.\(UUID().uuidString)")
            do {
                try data.write(to: tempURL, options: [.atomic])
                // Protect the temp file BEFORE replacing `queueURL`, so a
                // protection failure never leaves a partially rolled-back row
                // persisted in `queue.json`.
                try protect(tempURL)
                var isDirectory: ObjCBool = false
                if fm.fileExists(atPath: queueURL.path, isDirectory: &isDirectory) {
                    guard !isDirectory.boolValue else {
                        throw DriveWriteFailure.fileUnreadable
                    }
                    _ = try fm.replaceItemAt(queueURL, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: queueURL)
                }
            } catch {
                try? fm.removeItem(at: tempURL)
                throw error
            }
        } catch let failure as DriveWriteFailure {
            throw failure
        } catch {
            throw Self.stagingError(error)
        }
    }

    func load(allowedOrigin: URL? = nil) -> [DriveUploadTaskItem] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: queueURL.path) else {
            sweepOrphans(keeping: [])
            return []
        }
        let decoded: [DriveUploadTaskItem]
        do {
            let data = try Data(contentsOf: queueURL)
            decoded = try JSONDecoder().decode([DriveUploadTaskItem].self, from: data)
        } catch {
            try? fm.removeItem(at: queueURL)
            sweepOrphans(keeping: [])
            return []
        }

        var restored = [DriveUploadTaskItem]()
        var keptFileNames = Set<String>()
        for var item in decoded {
            guard item.state != .completed else { continue }
            guard isInsideStagedDirectory(item.stagedURL) else { continue }
            if let location = item.resumeLocation,
               !DrivePathValidation.isVerifiedOperationTransferURL(location, matchingOrigin: allowedOrigin) {
                item.resumeLocation = nil
                item.hasServerOperation = false
            }
            if !DriveWriteContract.isUUID(item.operationKey) {
                item.operationKey = item.id.uuidString.lowercased()
                item.hasServerOperation = false
            }
            if item.state == .uploading {
                item.state = .queued
            }
            if fm.fileExists(atPath: item.stagedURL.path) {
                keptFileNames.insert(item.stagedURL.lastPathComponent)
            } else if !item.isPendingCancellation {
                item.state = .failed(.fileUnreadable)
            }
            restored.append(item)
        }
        sweepOrphans(keeping: keptFileNames)
        if restored != decoded {
            try? save(restored)
        }
        return restored
    }

    func removeStagedFile(at url: URL) {
        guard isInsideStagedDirectory(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func wipeAccount() {
        try? FileManager.default.removeItem(at: accountDirectory)
    }

    static func wipeAll(root: URL? = nil) {
        let target = (root ?? defaultRoot()).standardizedFileURL
        try? FileManager.default.removeItem(at: target)
    }

    private func stagedDestination(id: UUID, fileName: String) -> URL {
        let suffix = Self.safeExtension(fileName)
        return stagedDirectory.appendingPathComponent(id.uuidString + suffix)
    }

    private func isInsideStagedDirectory(_ url: URL) -> Bool {
        url.isFileURL
            && url.deletingLastPathComponent().standardizedFileURL == stagedDirectory.standardizedFileURL
    }

    private func sweepOrphans(keeping referenced: Set<String>) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: stagedDirectory,
            includingPropertiesForKeys: nil
        ) else { return }
        for child in children where !referenced.contains(child.lastPathComponent) {
            try? fm.removeItem(at: child)
        }
    }

    private func prepareDirectories() throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: accountDirectory, withIntermediateDirectories: true)
            try protect(accountDirectory)
            try fm.createDirectory(at: stagedDirectory, withIntermediateDirectories: true)
            try protect(stagedDirectory)
        } catch {
            throw Self.stagingError(error)
        }
    }

    private func protect(_ input: URL) throws {
        var url = input
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }

    private static func scopeKey(for accountID: String) -> String {
        let digest = SHA256.hash(data: Data(("atum-drive-upload-v1\u{0}" + accountID).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func safeExtension(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        guard (1...16).contains(ext.count),
              ext.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else {
            return ".upload"
        }
        return "." + ext
    }

    private static func stagingError(_ error: any Error) -> DriveWriteFailure {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return .lowDisk
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
            return .lowDisk
        }
        return .fileUnreadable
    }
}
