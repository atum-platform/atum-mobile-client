import Foundation
import XCTest
@testable import AtumDrive
@testable import AtumNativeAPI

@MainActor
class StubDriveReader: DriveReading {
    var rootResults: [Result<DrivePage, any Error>]
    var repeatLastRoot = false
    var rootCalls = 0
    var childrenResult: Result<DrivePage, any Error>?
    var childPages = [String: [DrivePage]]()
    var childCalls = [String: Int]()
    var lastChildDriveID: String?
    var download: (DriveItem, URL, @escaping @Sendable (Int64, Int64) -> Void) async throws -> Void = {
        item, url, progress in
        progress(item.size, item.size)
        try Data(repeating: 1, count: Int(item.size)).write(to: url)
    }

    init(rootResults: [Result<DrivePage, any Error>], repeatLastRoot: Bool = false) {
        self.rootResults = rootResults
        self.repeatLastRoot = repeatLastRoot
    }

    func rootPage() async throws -> DrivePage {
        rootCalls += 1
        guard !rootResults.isEmpty else { throw DriveFailure.invalidResponse }
        if repeatLastRoot && rootResults.count == 1 { return try rootResults[0].get() }
        return try rootResults.removeFirst().get()
    }

    func children(driveID: String, parentID: String) async throws -> DrivePage {
        lastChildDriveID = driveID
        childCalls[parentID, default: 0] += 1
        if let childrenResult { return try childrenResult.get() }
        if var pages = childPages[parentID], !pages.isEmpty {
            let page = pages.count > 1 ? pages.removeFirst() : pages[0]
            childPages[parentID] = pages
            return page
        }
        if repeatLastRoot { return try DrivePage(driveID: driveID, parentID: parentID, items: []) }
        throw DriveFailure.invalidResponse
    }

    func download(_ item: DriveItem, to destination: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        try await download(item, destination, progress)
    }
}

@MainActor
final class StubDriveReadWriteClient: StubDriveReader, DriveWriting {
    var createdFolders = [DriveCreatedItem]()
    var createdDocs = [DriveCreatedItem]()
    var cancelledOperationKeys = [String]()
    var cancelHandler: ((_ operationKey: String) async throws -> DriveWriteOperationDocument?)?
    var writeServerOrigin: URL? = URL(string: "https://drive.atum.test")
    var capability = DriveWriteCapability(isSupported: true, grants: Set(DriveWriteGrant.allCases))
    var capabilityReads = 0
    var createFolderFailure: DriveWriteFailure?
    var failOnWriteCall = false

    var uploadHandler: (
        _ driveID: String,
        _ parentID: String,
        _ parentPath: [String],
        _ fileURL: URL,
        _ fileName: String,
        _ contentType: String,
        _ operationKey: String,
        _ resumeExistingOperation: Bool,
        _ onOperationAccepted: @escaping @MainActor (String, URL) throws -> Void,
        _ progress: @escaping @Sendable (Int64, Int64) -> Void,
        _ isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt = { driveID, parentID, parentPath, _, fileName, contentType, opKey, _, _, _, _ in
        DriveUploadReceipt(
            operationKey: opKey,
            driveID: driveID,
            parentIDAtCreation: parentID,
            parentPath: parentPath,
            fileName: fileName,
            contentType: contentType,
            bytesUploaded: 1,
            uploadLocation: URL(string: "https://drive.atum.test/atum/drive-write/v1/operations/\(opKey)/transfer")!
        )
    }

    init(rootPages: [DrivePage]) {
        super.init(rootResults: rootPages.map { .success($0) }, repeatLastRoot: true)
        self.download = { _, destination, progress in
            try Data().write(to: destination)
            progress(0, 0)
        }
    }

    static func grantless(page: DrivePage) -> StubDriveReadWriteClient {
        let client = StubDriveReadWriteClient(rootPages: [page])
        client.writeServerOrigin = nil
        client.capability = .disabled
        client.failOnWriteCall = true
        client.download = { _, _, _ in throw DriveFailure.invalidRequest }
        return client
    }

    func readWriteCapability() async -> DriveWriteCapability {
        capabilityReads += 1
        return capability
    }

    func createFolder(driveID: String, parentID: String, parentPath: [String], name: String,
                      operationKey: String, isCurrent: @escaping NativeDispatchGate) async throws -> DriveCreatedItem {
        if failOnWriteCall { XCTFail("a grantless writer must never be asked to create"); throw DriveWriteFailure.invalidRequest }
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        if let createFolderFailure { throw createFolderFailure }
        let item = DriveCreatedItem(id: "\(driveID)!folder-\(operationKey)", operationKey: operationKey,
                                    driveID: driveID, parentIDAtCreation: parentID, parentPath: parentPath,
                                    name: name, kind: .folder)
        createdFolders.append(item)
        return item
    }

    func createDocument(driveID: String, parentID: String, parentPath: [String], name: String,
                        kind: DriveNewFileKind, operationKey: String,
                        isCurrent: @escaping NativeDispatchGate) async throws -> DriveCreatedItem {
        if failOnWriteCall { XCTFail("a grantless writer must never be asked to create"); throw DriveWriteFailure.invalidRequest }
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        let normalized = kind.normalizedFileName(from: name)
        let template = DriveWriteContract.template(for: kind)
        let item = DriveCreatedItem(id: "\(driveID)!doc-\(operationKey)", operationKey: operationKey,
                                    driveID: driveID, parentIDAtCreation: parentID, parentPath: parentPath,
                                    name: normalized, kind: .file, contentType: template.mediaType,
                                    size: template.byteLength, checksum: template.checksum)
        createdDocs.append(item)
        return item
    }

    func uploadFile(driveID: String, parentID: String, parentPath: [String], fileURL: URL,
                    fileName: String, contentType: String, operationKey: String,
                    resumeExistingOperation: Bool,
                    onOperationAccepted: @escaping @MainActor (String, URL) throws -> Void,
                    progress: @escaping @Sendable (Int64, Int64) -> Void,
                    isCurrent: @escaping NativeDispatchGate) async throws -> DriveUploadReceipt {
        if failOnWriteCall { XCTFail("a grantless writer must never be asked to upload"); throw DriveWriteFailure.invalidRequest }
        return try await uploadHandler(driveID, parentID, parentPath, fileURL, fileName, contentType,
                                       operationKey, resumeExistingOperation, onOperationAccepted, progress, isCurrent)
    }

    func cancelOperation(operationKey: String,
                         isCurrent: @escaping NativeDispatchGate) async throws -> DriveWriteOperationDocument? {
        guard isCurrent() else { return nil }
        cancelledOperationKeys.append(operationKey)
        return try await cancelHandler?(operationKey)
    }
}
