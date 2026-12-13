import Foundation
import XCTest
@testable import AtumDrive
@testable import AtumNativeAPI

@MainActor
@available(macOS 14.0, *)
final class DriveCreateAndUploadTests: XCTestCase {
    private let spaceID = "1284d238-aa92-42ce-bdc4-0b0000009157$aaaaaaaa-0000-4000-8000-00000000000a"
    private let modelSpaceID = "storage-fixture$space-fixture"
    private var tempDirs = [URL]()

    override func tearDown() {
        DriveWriteTestProtocol.state.reset()
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs = []
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeClient(
        auth: DriveWriteTestAuth? = nil,
        chunkSize: Int = 3
    ) throws -> DriveClient {
        let auth = auth ?? DriveWriteTestAuth()
        return try DriveClient(
            serverURL: URL(string: "https://drive.atum.test")!,
            testAuthorization: { force in try auth.token(forceRefresh: force) },
            protocolClasses: [DriveWriteTestProtocol.self],
            uploadChunkSize: chunkSize
        )
    }

    private func makeScratchDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("atum-drive-\(prefix)-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeTempFile(name: String, contents: Data) throws -> URL {
        let dir = try makeScratchDir("file")
        let url = dir.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    private func makeCache() throws -> DriveCache {
        let dir = try makeScratchDir("cache")
        return try DriveCache(
            root: dir.appendingPathComponent("v1/scope", isDirectory: true),
            configuration: .init(evictableBudgetBytes: 4_096, minimumFreeBytes: 0),
            availableCapacity: { 10_000_000 }
        )
    }

    private func makeFileItem(
        id: String,
        name: String,
        parentID: String = DrivePage.rootParentID,
        parentPath: [String] = [],
        size: Int64 = 12
    ) throws -> DriveItem {
        let encodedSegments = ([modelSpaceID] + parentPath + [name]).map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0
        }
        return try DriveItem(
            id: "\(modelSpaceID)!\(id)",
            name: name,
            kind: .file,
            etag: "etag-\(id)",
            size: size,
            webDavURL: URL(string: "https://drive.atum.test/dav/spaces/" + encodedSegments.joined(separator: "/"))!,
            mimeType: "text/plain",
            parentDriveID: modelSpaceID,
            parentID: parentID
        )
    }

    private func makeFolderItem(id: String, name: String, parentID: String = DrivePage.rootParentID) throws -> DriveItem {
        try DriveItem(
            id: "\(modelSpaceID)!\(id)",
            name: name,
            kind: .folder,
            etag: "etag-\(id)",
            size: 0,
            webDavURL: nil,
            parentDriveID: modelSpaceID,
            parentID: parentID
        )
    }

    private func assertNoForbiddenHeaders(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) {
        for key in (request.allHTTPHeaderFields ?? [:]).keys {
            let lowered = key.lowercased()
            XCTAssertNotEqual(lowered, "cookie", file: file, line: line)
            XCTAssertNotEqual(lowered, "origin", file: file, line: line)
            XCTAssertFalse(lowered.hasPrefix("x-atum-"), "Forbidden header \(key)", file: file, line: line)
        }
    }

    // MARK: - 1. WebDAV MKCOL & PUT Wire Contract

    func testCreateFolderMKCOLWireContractEncodingAnd401SingleFlightRefresh() async throws {
        let auth = DriveWriteTestAuth()
        let client = try makeClient(auth: auth)
        DriveWriteTestProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" {
                return .init(status: 401, headers: ["X-Atum-Drive-Denial": "expired"])
            }
            return .init(status: 201, headers: ["ETag": #""folder-etag""#])
        }

        let created = try await client.createFolder(
            driveID: spaceID,
            parentPath: ["Project Notes", "Q1 #1?%"],
            name: "Specs & Plans"
        )

        XCTAssertEqual(auth.forces, [false, true])
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 2)
        let finalRequest = try XCTUnwrap(DriveWriteTestProtocol.state.requests.last)
        XCTAssertEqual(finalRequest.httpMethod, "MKCOL")
        XCTAssertEqual(finalRequest.value(forHTTPHeaderField: "Authorization"), "Bearer token-refreshed")
        let encodedPath = try XCTUnwrap(
            finalRequest.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath }
        )
        XCTAssertEqual(
            encodedPath,
            "/dav/spaces/\(spaceID)/Project%20Notes/Q1%20%231%3F%25/Specs%20&%20Plans"
        )
        assertNoForbiddenHeaders(finalRequest)
        XCTAssertEqual(created.kind, .folder)
        XCTAssertEqual(created.name, "Specs & Plans")
        XCTAssertEqual(created.parentPath, ["Project Notes", "Q1 #1?%"])
        XCTAssertEqual(created.etag, #""folder-etag""#)
    }

    func testNativeDomainClientSharesSingleFlight401RefreshForWrites() async throws {
        let auth = DriveWriteTestAuth()
        let domain = NativeDomainClient(
            testAuthorization: { force in try auth.token(forceRefresh: force) },
            protocolClasses: [DriveWriteTestProtocol.self]
        )
        let client = try DriveClient(
            serverURL: URL(string: "https://drive.atum.test")!,
            domainClient: domain,
            protocolClasses: [DriveWriteTestProtocol.self]
        )
        DriveWriteTestProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" {
                return .init(status: 401)
            }
            return .init(status: 201)
        }
        let created = try await client.createFolder(driveID: spaceID, parentPath: [], name: "Shared")
        XCTAssertEqual(created.name, "Shared")
        XCTAssertEqual(auth.forces, [false, true])
        XCTAssertEqual(
            DriveWriteTestProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer token-1", "Bearer token-refreshed"]
        )
    }

    func testCreateFolderErrorMappingRedirectRefusalAndRepeated401() async throws {
        let cases: [(DriveWriteTestProtocol.Reply, DriveWriteFailure)] = [
            (.init(status: 405), .alreadyExists),
            (.init(status: 409), .alreadyExists),
            (.init(status: 412), .alreadyExists),
            (.init(status: 507), .storageFull),
            (.init(status: 403, headers: ["X-Atum-Drive-Denial": "not_owner"]), .denied(.notOwner)),
            (.init(status: 404), .parentNotFound),
            (.init(status: 429, headers: ["Retry-After": "30"]), .rateLimited(retryAfter: 30)),
            (.init(status: 503, headers: ["Retry-After": "10"]), .serviceUnavailable(retryAfter: 10)),
            (.init(redirect: URL(string: "https://evil.example/dav/spaces/x")!), .redirectRefused),
        ]
        for (reply, expected) in cases {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { _ in reply }
            do {
                _ = try await makeClient().createFolder(driveID: spaceID, parentPath: [], name: "Docs")
                XCTFail("Expected failure \(expected)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, expected)
            }
        }

        DriveWriteTestProtocol.state.reset()
        let auth = DriveWriteTestAuth()
        DriveWriteTestProtocol.state.handler = { _ in .init(status: 401) }
        do {
            _ = try await makeClient(auth: auth).createFolder(driveID: spaceID, parentPath: [], name: "Docs")
            XCTFail("Expected unauthenticated")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .unauthenticated)
        }
        XCTAssertEqual(auth.forces, [false, true])
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 2)
    }

    func testCreateFolderAndDocumentRejectPathTraversalAndInvalidSegmentsBeforeWire() async throws {
        DriveWriteTestProtocol.state.handler = { _ in
            XCTFail("Invalid path must never hit the wire")
            return .init(status: 500)
        }
        let client = try makeClient()

        for raw in ["", "   ", "\t", "\n"] {
            do {
                _ = try await client.createFolder(driveID: spaceID, parentPath: [], name: raw)
                XCTFail("Empty name should fail: \(raw.debugDescription)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .emptyName)
            }
        }

        let invalidNames = [
            ".", "..", "a/b", "a\\b", "bad\u{0000}name", "line\nbreak", "bell\u{0007}",
            String(repeating: "a", count: 256),
        ]
        for raw in invalidNames {
            do {
                _ = try await client.createFolder(driveID: spaceID, parentPath: [], name: raw)
                XCTFail("Invalid name should fail: \(raw.debugDescription)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .invalidName)
            }
        }

        for badParent in [[".."], ["ok", "."], ["a/b"], [""], ["bad\\seg"], ["ok", "x\u{0000}y"]] {
            do {
                _ = try await client.createDocument(
                    driveID: spaceID,
                    parentPath: badParent,
                    name: "Notes",
                    kind: .document
                )
                XCTFail("Invalid parent path should fail: \(badParent)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .invalidName)
            }
        }
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)
    }

    func testCreateDocumentPUTNormalizesExtensionsSendsIfNoneMatchAndMaps412() async throws {
        DriveWriteTestProtocol.state.handler = { _ in
            .init(status: 201, headers: ["ETag": #""doc-etag""#])
        }
        let client = try makeClient()

        let doc = try await client.createDocument(
            driveID: spaceID,
            parentPath: ["Notes"],
            name: "Meeting Notes",
            kind: .document
        )
        XCTAssertEqual(doc.name, "Meeting Notes.md")
        XCTAssertEqual(doc.contentType, "text/markdown")
        XCTAssertEqual(doc.kind, .file)
        let docReq = try XCTUnwrap(DriveWriteTestProtocol.state.requests.last)
        XCTAssertEqual(docReq.httpMethod, "PUT")
        XCTAssertEqual(docReq.value(forHTTPHeaderField: "Content-Type"), "text/markdown")
        XCTAssertEqual(docReq.value(forHTTPHeaderField: "If-None-Match"), "*")
        XCTAssertEqual(docReq.url?.path, "/dav/spaces/\(spaceID)/Notes/Meeting Notes.md")
        assertNoForbiddenHeaders(docReq)

        let sheet = try await client.createDocument(
            driveID: spaceID,
            parentPath: [],
            name: "Budget.csv",
            kind: .spreadsheet
        )
        XCTAssertEqual(sheet.name, "Budget.csv")
        XCTAssertEqual(sheet.contentType, "text/csv")
        let sheetReq = try XCTUnwrap(DriveWriteTestProtocol.state.requests.last)
        XCTAssertEqual(sheetReq.httpMethod, "PUT")
        XCTAssertEqual(sheetReq.value(forHTTPHeaderField: "Content-Type"), "text/csv")
        XCTAssertEqual(sheetReq.value(forHTTPHeaderField: "If-None-Match"), "*")

        DriveWriteTestProtocol.state.handler = { _ in .init(status: 412) }
        do {
            _ = try await client.createDocument(driveID: spaceID, parentPath: [], name: "Budget", kind: .spreadsheet)
            XCTFail("Expected 412 collision")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .alreadyExists)
        }
    }

    // MARK: - 2. Nested TUS 1.0.0 Upload Wire Contract

    func testNestedTUSUploadPostPatch409Resync401RefreshAndLiveProgress() async throws {
        let fileURL = try makeTempFile(name: "sample.txt", contents: Data("abcdef".utf8))
        let auth = DriveWriteTestAuth()
        let client = try makeClient(auth: auth, chunkSize: 3)
        let transferPath = "/data/fixture-1?resume=fixture"
        let transferURL = URL(string: "https://drive.atum.test" + transferPath)!

        let lock = NSLock()
        var uploadedBytes = Data()
        var injectedConflictOnce = false
        var injected401OnPatchOnce = false

        DriveWriteTestProtocol.state.handler = { request in
            self.assertNoForbiddenHeaders(request)
            switch request.httpMethod {
            case "POST":
                let postPath = request.url.flatMap {
                    URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath
                }
                XCTAssertEqual(postPath, "/dav/spaces/\(self.spaceID)/fixture/nested/")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Tus-Resumable"), "1.0.0")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Upload-Length"), "6")
                XCTAssertEqual(
                    request.value(forHTTPHeaderField: "Upload-Metadata"),
                    "filename " + Data("sample.txt".utf8).base64EncodedString()
                )
                return .init(
                    status: 201,
                    headers: ["Tus-Resumable": "1.0.0", "Location": transferURL.absoluteString]
                )
            case "HEAD":
                XCTAssertEqual(request.url, transferURL)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Tus-Resumable"), "1.0.0")
                let current = lock.withLock { uploadedBytes.count }
                return .init(
                    status: 200,
                    headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": String(current), "Upload-Length": "6"]
                )
            case "PATCH":
                XCTAssertEqual(request.url, transferURL)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Tus-Resumable"), "1.0.0")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/offset+octet-stream")
                let body = DriveWriteTestProtocol.body(of: request)
                let sentOffset = Int(request.value(forHTTPHeaderField: "Upload-Offset") ?? "-1") ?? -1
                return lock.withLock {
                    if sentOffset == 0 && !injected401OnPatchOnce {
                        injected401OnPatchOnce = true
                        return .init(status: 401, headers: ["X-Atum-Drive-Denial": "expired"])
                    }
                    if sentOffset == 3 && !injectedConflictOnce {
                        injectedConflictOnce = true
                        return .init(status: 409, headers: ["Tus-Resumable": "1.0.0"])
                    }
                    guard sentOffset == uploadedBytes.count else {
                        return .init(status: 409, headers: ["Tus-Resumable": "1.0.0"])
                    }
                    uploadedBytes.append(body)
                    return .init(
                        status: 204,
                        headers: [
                            "Tus-Resumable": "1.0.0",
                            "Upload-Offset": String(uploadedBytes.count),
                            "ETag": uploadedBytes.count == 6 ? #""final-etag""# : "",
                        ]
                    )
                }
            default:
                return .init(status: 405)
            }
        }

        var createdLocation: URL?
        let progressRecorder = ProgressLog()
        let receipt = try await client.uploadFile(
            driveID: spaceID,
            parentPath: ["fixture", "nested"],
            fileURL: fileURL,
            fileName: "sample.txt",
            contentType: "text/plain",
            resumeLocation: nil,
            onCreatedLocation: { createdLocation = $0 },
            progress: { sent, total in progressRecorder.append((sent, total)) }
        )

        XCTAssertEqual(createdLocation, transferURL)
        XCTAssertEqual(receipt.bytesUploaded, 6)
        XCTAssertEqual(receipt.uploadLocation, transferURL)
        XCTAssertEqual(receipt.etag, #""final-etag""#)
        XCTAssertEqual(uploadedBytes, Data("abcdef".utf8))
        XCTAssertTrue(auth.forces.contains(true), "401 mid-PATCH triggers single-flight refresh")
        XCTAssertEqual(
            DriveWriteTestProtocol.state.requests.map(\.httpMethod),
            ["POST", "PATCH", "PATCH", "PATCH", "HEAD", "PATCH"]
        )
        XCTAssertEqual(progressRecorder.values.first?.0, 0)
        XCTAssertEqual(progressRecorder.values.last?.0, 6)
        XCTAssertEqual(progressRecorder.values.last?.1, 6)
    }

    func testTUSResumeViaHEADAndFallbackToFreshPOSTOn404Or410() async throws {
        let fileURL = try makeTempFile(name: "sample.txt", contents: Data("abcdef".utf8))
        let client = try makeClient(chunkSize: 3)
        let existingLocation = URL(string: "https://drive.atum.test/data/fixture-existing?resume=fixture")!

        // Case A: HEAD returns Upload-Offset: 3 -> only second chunk "def" is PATCHed.
        var patchedChunks = [Data]()
        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "HEAD":
                XCTAssertEqual(request.url, existingLocation)
                return .init(status: 200, headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": "3"])
            case "PATCH":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Upload-Offset"), "3")
                patchedChunks.append(DriveWriteTestProtocol.body(of: request))
                return .init(status: 204, headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": "6"])
            default:
                XCTFail("Unexpected method \(request.httpMethod ?? "")")
                return .init(status: 500)
            }
        }

        let resumedReceipt = try await client.uploadFile(
            driveID: spaceID,
            parentPath: [],
            fileURL: fileURL,
            fileName: "sample.txt",
            contentType: "text/plain",
            resumeLocation: existingLocation,
            onCreatedLocation: { _ in XCTFail("Should reuse existing location") },
            progress: { _, _ in }
        )
        XCTAssertEqual(resumedReceipt.uploadLocation, existingLocation)
        XCTAssertEqual(patchedChunks, [Data("def".utf8)])

        // Case B: HEAD returns 404 or 410 on an existing transfer handle -> fail closed
        // with `.uploadNotFound` and NEVER issue a blind fresh POST (even when
        // `previousBytesSent == 0`, e.g., crash after final PATCH before progress persisted).
        for expiredStatus in [404, 410] {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { request in
                switch request.httpMethod {
                case "HEAD":
                    return .init(status: expiredStatus, headers: ["X-Atum-Drive-Denial": "upload_not_found"])
                default:
                    XCTFail("Must not issue \(request.httpMethod ?? "") after HEAD \(expiredStatus) on persisted handle")
                    return .init(status: 500)
                }
            }

            do {
                _ = try await client.uploadFile(
                    driveID: spaceID,
                    parentPath: [],
                    fileURL: fileURL,
                    fileName: "sample.txt",
                    contentType: "text/plain",
                    resumeLocation: existingLocation,
                    onCreatedLocation: { _ in XCTFail("Must not create fresh session") },
                    progress: { _, _ in }
                )
                XCTFail("Expected .uploadNotFound on HEAD \(expiredStatus)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .uploadNotFound)
            }
            XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["HEAD"])
        }
    }

    func testTUSRefusesCrossOriginLocationRedirectAndCancelSendsDeleteOnlyOnSameOrigin() async throws {
        let fileURL = try makeTempFile(name: "sample.txt", contents: Data("abcdef".utf8))
        let client = try makeClient(chunkSize: 3)

        let badLocations = [
            "https://evil.example/data/fixture-1",
            "http://drive.atum.test/data/fixture-1",
            "https://drive.atum.test:8443/data/fixture-1",
            "https://user@drive.atum.test/data/fixture-1",
            "https://drive.atum.test/data/../graph/v1.0/me/drives",
            "https://drive.atum.test/graph/v1.0/me/drives",
        ]
        for bad in badLocations {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { _ in
                .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": bad])
            }
            do {
                _ = try await client.uploadFile(
                    driveID: spaceID,
                    parentPath: [],
                    fileURL: fileURL,
                    fileName: "sample.txt",
                    contentType: "text/plain"
                )
                XCTFail("Foreign Location must fail closed: \(bad)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .redirectRefused, bad)
            }
            XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 1, "No follow-up request after bad Location")
        }

        // Cross-origin resumeLocation fails before any wire call.
        DriveWriteTestProtocol.state.reset()
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentPath: [],
                fileURL: fileURL,
                fileName: "sample.txt",
                contentType: "text/plain",
                resumeLocation: URL(string: "https://evil.example/data/fixture-1")!,
                onCreatedLocation: { _ in },
                progress: { _, _ in }
            )
            XCTFail("Foreign resumeLocation must fail closed")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .redirectRefused)
        }
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)

        // Cancel on foreign origin sends nothing; cancel on same origin sends DELETE with Tus-Resumable.
        await client.cancelUpload(location: URL(string: "https://evil.example/data/fixture-1")!)
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)

        let validLocation = URL(string: "https://drive.atum.test/data/fixture-9?resume=fixture")!
        DriveWriteTestProtocol.state.handler = { _ in .init(status: 204, headers: ["Tus-Resumable": "1.0.0"]) }
        await client.cancelUpload(location: validLocation)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 1)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.first?.httpMethod, "DELETE")
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.first?.url, validLocation)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.first?.value(forHTTPHeaderField: "Tus-Resumable"), "1.0.0")
    }

    func testTUS507QuotaFailureAndZeroByteUpload() async throws {
        let fileURL = try makeTempFile(name: "big.bin", contents: Data(repeating: 7, count: 9))
        let client = try makeClient(chunkSize: 3)
        DriveWriteTestProtocol.state.handler = { _ in
            .init(status: 507, headers: ["Content-Type": "application/xml"], body: Data("<error>quota</error>".utf8))
        }
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentPath: ["nested"],
                fileURL: fileURL,
                fileName: "big.bin",
                contentType: "application/octet-stream"
            )
            XCTFail("507 must throw storageFull")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .storageFull)
        }

        // Zero-byte file completes on POST 201 without any PATCH.
        DriveWriteTestProtocol.state.reset()
        let emptyFile = try makeTempFile(name: "empty.txt", contents: Data())
        let zeroLocation = URL(string: "https://drive.atum.test/data/fixture-zero")!
        DriveWriteTestProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Upload-Length"), "0")
            return .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": zeroLocation.absoluteString])
        }
        let receipt = try await client.uploadFile(
            driveID: spaceID,
            parentPath: [],
            fileURL: emptyFile,
            fileName: "empty.txt",
            contentType: "text/plain"
        )
        XCTAssertEqual(receipt.bytesUploaded, 0)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST"])
    }

    // MARK: - 3. DriveFeatureModel Creation, Upload Queue, Retry, Cancel & Withdraw

    func testCreateFolderAndDocumentWithCollisionSuffixingAndAutomaticRefresh() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let existingFolder = try makeFolderItem(id: "f1", name: "Untitled folder")
        let existingFolder2 = try makeFolderItem(id: "f2", name: "Untitled folder 2")
        let existingDoc = try makeFileItem(id: "d1", name: "Untitled document.md")

        let initialRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [existingFolder, existingFolder2, existingDoc]
        )
        let afterFolder = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [
                existingFolder,
                existingFolder2,
                try makeFolderItem(id: "f3", name: "Untitled folder 3"),
                existingDoc,
            ]
        )
        let afterDoc = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [
                existingFolder,
                existingFolder2,
                try makeFolderItem(id: "f3", name: "Untitled folder 3"),
                existingDoc,
                try makeFileItem(id: "d2", name: "Untitled document 2.md", size: 0),
            ]
        )

        let reader = FakeDriveReadWriteClient(
            rootPages: [
                initialRoot, // 1: start()
                initialRoot, // 2: createFolder live pre-flight
                afterFolder, // 3: createFolder post-create reload
                afterFolder, // 4: createDocument live pre-flight
                afterDoc,    // 5: createDocument post-create reload
            ]
        )

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        XCTAssertTrue(model.canWrite)

        XCTAssertEqual(model.suggestedUniqueFolderName(base: "Untitled folder"), "Untitled folder 3")
        XCTAssertEqual(
            model.suggestedUniqueDocumentName(base: "Untitled document", kind: .document),
            "Untitled document 2.md"
        )
        XCTAssertEqual(
            model.suggestedUniqueDocumentName(base: "Untitled spreadsheet", kind: .spreadsheet),
            "Untitled spreadsheet.csv"
        )

        let createdFolder = try await model.createFolder(named: "Untitled folder", deduplicateOnCollision: true)
        XCTAssertEqual(createdFolder.name, "Untitled folder 3")
        XCTAssertEqual(reader.createdFolders.map(\.name), ["Untitled folder 3"])
        XCTAssertEqual(reader.rootCalls, 3, "folder creation runs live pre-flight and refreshes current directory")
        XCTAssertTrue(model.directory(parentID: DrivePage.rootParentID).items.contains(where: { $0.name == "Untitled folder 3" }))

        let createdDoc = try await model.createDocument(named: "Untitled document", kind: .document, deduplicateOnCollision: true)
        XCTAssertEqual(createdDoc.name, "Untitled document 2.md")
        XCTAssertEqual(reader.createdDocs.map(\.name), ["Untitled document 2.md"])
        XCTAssertEqual(reader.rootCalls, 5, "document creation runs live pre-flight and refreshes current directory")
    }

    func testUploadQueueEnqueueProgressCompleteAndReloadsDestinationFolder() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let sourceDir = try makeScratchDir("source")
        let sourceFile = sourceDir.appendingPathComponent("scan.pdf")
        try Data("hello-world!".utf8).write(to: sourceFile)

        let invoicesFolder = try makeFolderItem(id: "invoices", name: "Invoices")
        let yearFolder = try makeFolderItem(id: "nested-1", name: "2026", parentID: invoicesFolder.id)
        let nestedID = yearFolder.id
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [invoicesFolder])]
        )
        reader.childPages[invoicesFolder.id] = [
            try DrivePage(driveID: modelSpaceID, parentID: invoicesFolder.id, items: [yearFolder]),
        ]
        reader.childPages[nestedID] = [
            try DrivePage(driveID: modelSpaceID, parentID: nestedID, items: []),
            try DrivePage(driveID: modelSpaceID, parentID: nestedID, items: [
                try makeFileItem(
                    id: "uploaded-1",
                    name: "scan.pdf",
                    parentID: nestedID,
                    parentPath: ["Invoices", "2026"],
                    size: 12
                ),
            ]),
        ]
        var seenBytesSent = [Int64]()
        reader.uploadHandler = { driveID, parentPath, fileURL, fileName, contentType, _, _, onCreated, progress, _ in
            XCTAssertEqual(driveID, self.modelSpaceID)
            XCTAssertEqual(parentPath, ["Invoices", "2026"])
            XCTAssertEqual(fileName, "scan.pdf")
            XCTAssertEqual(contentType, "application/pdf")
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            let loc = URL(string: "https://drive.atum.test/data/upload-1")!
            try onCreated(loc)
            progress(6, 12)
            seenBytesSent.append(6)
            progress(12, 12)
            seenBytesSent.append(12)
            return DriveUploadReceipt(
                driveID: driveID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 12,
                uploadLocation: loc,
                provisionalFileID: "\(self.modelSpaceID)!uploaded-1"
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        model.setCurrentFolder(parentID: nestedID, parentPath: ["Invoices", "2026"])

        let queued = try model.enqueueUpload(
            fileURL: sourceFile,
            fileName: "scan.pdf",
            contentType: "application/pdf"
        )
        XCTAssertNotEqual(queued.stagedURL, sourceFile, "uploads must stage a private copy")
        await model.waitForUploads()

        let finished = try XCTUnwrap(model.uploads.first(where: { $0.id == queued.id }))
        XCTAssertEqual(finished.state, .completed)
        XCTAssertEqual(finished.bytesSent, 12)
        XCTAssertEqual(seenBytesSent, [6, 12])
        XCTAssertFalse(FileManager.default.fileExists(atPath: queued.stagedURL.path), "staged file deleted after confirmed publication")
        XCTAssertEqual(reader.childCalls[nestedID], 2, "pre-flight + post-upload publication check reload destination folder")
        XCTAssertEqual(model.directory(parentID: nestedID).items.map(\.name), ["scan.pdf"])
    }

    func testUploadRetryAfterTransientFailureResumesFromPersistedLocation() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let publishedRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "notes-1", name: "notes.txt", size: 10)]
        )
        let reader = FakeDriveReadWriteClient(
            rootPages: [
                emptyRoot,     // start()
                emptyRoot,     // attempt 1 pre-flight
                publishedRoot, // attempt 2 post-upload publication verification
            ]
        )
        let savedLocation = URL(string: "https://drive.atum.test/data/upload-retry?resume=1")!
        var attempt = 0
        var resumedWithLocation: URL?

        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, resumeLocation, _, onCreated, progress, _ in
            attempt += 1
            if attempt == 1 {
                try onCreated(savedLocation)
                progress(4, 10)
                throw DriveWriteFailure.serviceUnavailable(retryAfter: 5)
            }
            resumedWithLocation = resumeLocation
            progress(10, 10)
            return DriveUploadReceipt(
                driveID: driveID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 10,
                uploadLocation: savedLocation
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(
            data: Data("0123456789".utf8),
            fileName: "notes.txt",
            contentType: "text/plain"
        )
        await model.waitForUploads()

        let failed = try XCTUnwrap(model.uploads.first)
        XCTAssertEqual(failed.state, .failed(.serviceUnavailable(retryAfter: 5)))
        XCTAssertEqual(failed.resumeLocation, savedLocation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failed.stagedURL.path), "staged file kept for retry")

        model.retryUpload(id: item.id)
        await model.waitForUploads()

        XCTAssertEqual(resumedWithLocation, savedLocation, "retry passes persisted TUS Location")
        XCTAssertEqual(model.uploads.first?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.stagedURL.path))
    }

    func testCancelUploadRemovesStagedFileAndIssuesBestEffortTUSDelete() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        let activeLocation = URL(string: "https://drive.atum.test/data/upload-cancel")!
        let startedGate = UploadGate()

        reader.uploadHandler = { _, _, _, _, _, _, _, onCreated, _, _ in
            try onCreated(activeLocation)
            await startedGate.signalAndWaitUntilCancelled()
            throw DriveWriteFailure.cancelled
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(
            data: Data("abcdef".utf8),
            fileName: "cancel-me.bin",
            contentType: "application/octet-stream"
        )
        await startedGate.waitForStart()
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.stagedURL.path))

        await model.cancelUpload(id: item.id)

        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
        XCTAssertEqual(reader.cancelledLocations, [activeLocation])
    }

    func testPersistedUploadQueueRestoresOnRelaunchAndNeverLeaksAcrossAccounts() async throws {
        let cacheA = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let failingReader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        let savedLoc = URL(string: "https://drive.atum.test/data/relaunch-1")!
        failingReader.uploadHandler = { _, _, _, _, _, _, _, onCreated, _, _ in
            try onCreated(savedLoc)
            throw DriveWriteFailure.offline
        }

        let firstLaunch = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        firstLaunch.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .active(failingReader)) },
            connect: { LiveDriveAccess(cache: cacheA, state: .active(failingReader)) }
        )
        await firstLaunch.start()
        let queued = try firstLaunch.enqueueUpload(data: Data("relaunch".utf8), fileName: "doc.txt", contentType: "text/plain")
        await firstLaunch.waitForUploads()
        XCTAssertEqual(firstLaunch.uploads.first?.state, .failed(.offline))

        // Relaunch with Account B sees zero uploads from Account A.
        let secondLaunch = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        let cacheB = try makeCache()
        secondLaunch.configure(
            accountID: "account-b",
            resume: { LiveDriveAccess(cache: cacheB, state: .offline) },
            connect: { LiveDriveAccess(cache: cacheB, state: .offline) }
        )
        XCTAssertTrue(secondLaunch.uploads.isEmpty)

        // Relaunch with Account A restores the persisted failed upload with its resumeLocation.
        let restoredA = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        restoredA.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .offline) },
            connect: { LiveDriveAccess(cache: cacheA, state: .offline) }
        )
        XCTAssertEqual(restoredA.uploads.count, 1)
        XCTAssertEqual(restoredA.uploads.first?.id, queued.id)
        XCTAssertEqual(restoredA.uploads.first?.resumeLocation, savedLoc)
        XCTAssertEqual(restoredA.uploads.first?.state, .failed(.offline))
    }

    func testWithdrawCancelsInFlightUploadsDeletesEveryStagedFileAndClearsState() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        let gate = UploadGate()
        var wasCancelled = false

        reader.uploadHandler = { _, _, _, _, _, _, _, onCreated, _, _ in
            try onCreated(URL(string: "https://drive.atum.test/data/upload-withdraw")!)
            await gate.signalAndWaitUntilCancelled()
            wasCancelled = true
            await gate.markCancelled()
            throw DriveWriteFailure.cancelled
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let first = try model.enqueueUpload(data: Data("secret-a-1".utf8), fileName: "a1.txt", contentType: "text/plain")
        let second = try model.enqueueUpload(data: Data("secret-a-2".utf8), fileName: "a2.txt", contentType: "text/plain")
        await gate.waitForStart()
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.stagedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.stagedURL.path))

        await model.withdraw(reason: .signOut)
        await gate.waitForCancel()

        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.stagedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.stagedURL.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: first.stagedURL.deletingLastPathComponent().path),
            "account staging directory wiped on withdraw"
        )
        XCTAssertTrue(wasCancelled)

        let cacheB = try makeCache()
        model.configure(
            accountID: "account-b",
            resume: { LiveDriveAccess(cache: cacheB, state: .offline) },
            connect: { LiveDriveAccess(cache: cacheB, state: .offline) }
        )
        XCTAssertTrue(model.uploads.isEmpty)
    }

    // MARK: - 4. DriveCreatePendingCopy (43 x 5 = 215 Strings)

    func testAll43PendingCopyKeysAcross5LocalesAreNonEmptyNFCNormalizedAndPlaceholderMatched() {
        XCTAssertEqual(DriveCreatePendingCopy.Key.allCases.count, 43)
        XCTAssertEqual(DriveCreatePendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])

        let forbiddenJargon = [
            "MKCOL", "WebDAV", "TUS", "507", "409", "412", "UUID", "OpenCloud", "URLSession", "ETag",
        ]
        var totalChecked = 0
        for locale in DriveCreatePendingCopy.locales {
            for key in DriveCreatePendingCopy.Key.allCases {
                let template = DriveCreatePendingCopy.fallbackTemplate(key, locale: locale)
                XCTAssertFalse(
                    template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "\(locale).\(key.rawValue)"
                )
                XCTAssertEqual(
                    template,
                    template.precomposedStringWithCanonicalMapping,
                    "Must be NFC-normalized: \(locale).\(key.rawValue)"
                )
                XCTAssertTrue(
                    key.exportKey.hasPrefix("src.matrix.mobile-drive-create.copy.copies."),
                    key.exportKey
                )
                for term in forbiddenJargon {
                    XCTAssertFalse(
                        template.localizedCaseInsensitiveContains(term),
                        "User-facing copy must not contain wire jargon '\(term)': \(locale).\(key.rawValue)"
                    )
                }

                let foundPlaceholders = extractPlaceholders(from: template)
                XCTAssertEqual(
                    Set(foundPlaceholders),
                    Set(key.placeholders),
                    "Placeholder mismatch in \(locale).\(key.rawValue)"
                )
                totalChecked += 1
            }
        }
        XCTAssertEqual(totalChecked, 215)
    }

    func testPendingCopyExportLookupFirstAndSinglePassInterpolation() {
        let exported = DriveCreatePendingCopy.text(
            .destinationInFolder,
            locale: "en",
            exportLookup: { key in
                XCTAssertEqual(key, "src.matrix.mobile-drive-create.copy.copies.destinationInFolder")
                return "Inside {folder}"
            },
            replacements: ["folder": "Receipts"]
        )
        XCTAssertEqual(exported, "Inside Receipts")

        let fallback = DriveCreatePendingCopy.text(
            .destinationInFolder,
            locale: "vi",
            exportLookup: { _ in nil },
            replacements: ["folder": "Hóa đơn"]
        )
        XCTAssertEqual(fallback, "Trong Hóa đơn")

        let emptyExportFallback = DriveCreatePendingCopy.text(
            .sheetTitle,
            locale: "ja",
            exportLookup: { _ in "" }
        )
        XCTAssertEqual(emptyExportFallback, "Drive に新規作成")

        let singlePass = DriveCreatePendingCopy.text(
            .uploadByteProgress,
            locale: "en",
            replacements: ["sent": "{total}", "total": "10 MB"]
        )
        XCTAssertEqual(singlePass, "{total} of 10 MB")
    }

    // MARK: - 5. Sol R1 Regression Suite (P1 #1 - P1 #6 & P2)

    // P1 #1: Cancel can never delete an existing Drive item under /dav/spaces/...
    func testP1_1_RejectsDavSpacesTUSLocationOnPostAndRefusesDeleteOnCancel() async throws {
        let fileURL = try makeTempFile(name: "sample.txt", contents: Data("abcdef".utf8))
        let client = try makeClient(chunkSize: 3)

        let forbiddenLocations = [
            "https://drive.atum.test/dav/spaces/\(spaceID)/existing.txt",
            "/dav/spaces/\(spaceID)/existing.txt",
            "existing.txt",
            "https://drive.atum.test/data/",
            "https://drive.atum.test/data///",
            "https://drive.atum.test/data/%2e%2e/dav/spaces/\(spaceID)/existing.txt",
            "https://drive.atum.test/data/..%2fdav/spaces/\(spaceID)/existing.txt",
            "https://drive.atum.test/data/upload-1#frag",
        ]
        for bad in forbiddenLocations {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { _ in
                .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": bad])
            }
            do {
                _ = try await client.uploadFile(
                    driveID: spaceID,
                    parentPath: [],
                    fileURL: fileURL,
                    fileName: "sample.txt",
                    contentType: "text/plain"
                )
                XCTFail("Non-/data/ Location must be refused: \(bad)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .redirectRefused, bad)
            }
            XCTAssertEqual(
                DriveWriteTestProtocol.state.requests.count,
                1,
                "Must issue 0 follow-up PATCH/DELETE after rejecting \(bad)"
            )
        }

        // Direct cancelUpload on /dav/spaces/... MUST send 0 HTTP DELETE requests.
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { request in
            XCTFail("cancelUpload must NEVER send HTTP \(request.httpMethod ?? "") to /dav/spaces/...")
            return .init(status: 204)
        }
        let davItemURL = URL(string: "https://drive.atum.test/dav/spaces/\(spaceID)/existing.txt")!
        await client.cancelUpload(location: davItemURL)
        await client.cancelUpload(location: URL(string: "https://drive.atum.test/data/")!)
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)

        // DriveFeatureModel refuses unverified /dav/spaces/... handles onCreatedLocation and cancelUpload.
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-1")
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        let gate = UploadGate()
        reader.uploadHandler = { _, _, _, _, _, _, _, onCreated, _, _ in
            try? onCreated(davItemURL)
            await gate.signalAndWaitUntilCancelled()
            throw DriveWriteFailure.cancelled
        }
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-p1-1",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let queued = try model.enqueueUpload(data: Data("abc".utf8), fileName: "test.txt", contentType: "text/plain")
        await gate.waitForStart()
        XCTAssertNil(model.uploads.first?.resumeLocation, "/dav/spaces/... must never be recorded as resumeLocation")
        await model.cancelUpload(id: queued.id)
        XCTAssertTrue(reader.cancelledLocations.isEmpty, "cancelUpload must never dispatch DELETE for /dav/spaces/...")
    }

    // P1 #2a: DriveClient.createDocument rejects 200/204 overwrite responses as alreadyExists.
    func testP1_2_CreateDocumentAccepts201AndRejects200And204OverwriteStatuses() async throws {
        let client = try makeClient()
        for overwriteStatus in [200, 204] {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { request in
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "*")
                return .init(status: overwriteStatus)
            }
            do {
                _ = try await client.createDocument(
                    driveID: spaceID,
                    parentPath: [],
                    name: "Existing",
                    kind: .document
                )
                XCTFail("PUT returning \(overwriteStatus) must throw .alreadyExists")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .alreadyExists)
            }
        }
    }

    // P1 #2b: Live pre-flight catches existing files & deleted/renamed/replaced parent folders before PUT or TUS POST.
    func testP1_2_LivePreFlightBlocksOverwriteAndReplacementFolderWrites() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-2")

        // Stale cache says root is empty, but live server ALREADY has "Report.md" and "scan.pdf".
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let serverRootWithCollisions = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [
                try makeFileItem(id: "existing-doc", name: "Report.md", size: 42),
                try makeFileItem(id: "existing-pdf", name: "scan.pdf", size: 100),
            ]
        )
        let reader = FakeDriveReadWriteClient(
            rootPages: [
                emptyRoot,                // start()
                serverRootWithCollisions, // createDocument pre-flight
                serverRootWithCollisions, // upload (deduplicateOnCollision: false) pre-flight
                serverRootWithCollisions, // upload (deduplicateOnCollision: true) pre-flight
                try DrivePage(
                    driveID: modelSpaceID,
                    parentID: DrivePage.rootParentID,
                    items: serverRootWithCollisions.items + [
                        try makeFileItem(id: "dedup-pdf", name: "scan 2.pdf", size: 5),
                    ]
                ),
            ]
        )
        var uploadedNames = [String]()
        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, _, _, _, _, _ in
            uploadedNames.append(fileName)
            return DriveUploadReceipt(
                driveID: driveID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 5,
                uploadLocation: URL(string: "https://drive.atum.test/data/dedup-1")!
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-p1-2",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        // 1. createDocument must fail with .alreadyExists BEFORE issuing PUT.
        do {
            _ = try await model.createDocument(named: "Report", kind: .document, deduplicateOnCollision: false)
            XCTFail("Expected .alreadyExists from live pre-flight")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .alreadyExists)
        }
        XCTAssertTrue(reader.createdDocs.isEmpty, "No PUT may be issued when live server already has Report.md")

        // 2. Upload without deduplication must fail .alreadyExists BEFORE issuing TUS POST.
        let blockedUpload = try model.enqueueUpload(
            data: Data("12345".utf8),
            fileName: "scan.pdf",
            contentType: "application/pdf",
            deduplicateOnCollision: false
        )
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first(where: { $0.id == blockedUpload.id })?.state, .failed(.alreadyExists))
        XCTAssertTrue(uploadedNames.isEmpty, "No TUS POST may be issued when live server already has scan.pdf")

        // 3. Upload WITH deduplication recomputes collision-free name against live server listing.
        let dedupUpload = try model.enqueueUpload(
            data: Data("12345".utf8),
            fileName: "scan.pdf",
            contentType: "application/pdf",
            deduplicateOnCollision: true
        )
        await model.waitForUploads()
        XCTAssertEqual(uploadedNames, ["scan 2.pdf"])
        let dedupResult = try XCTUnwrap(model.uploads.first(where: { $0.id == dedupUpload.id }))
        XCTAssertEqual(dedupResult.fileName, "scan 2.pdf")
        XCTAssertEqual(dedupResult.state, .completed)

        // 4. Replacement folder at same path with different ID must be refused with .parentNotFound (0 writes).
        let originalFolder = try makeFolderItem(id: "folder-orig", name: "Projects")
        let replacementFolder = try makeFolderItem(id: "folder-replacement", name: "Projects")
        reader.rootPages = [
            try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [replacementFolder]),
        ]
        reader.childPages[originalFolder.id] = [
            try DrivePage(driveID: modelSpaceID, parentID: originalFolder.id, items: []),
        ]
        model.setCurrentFolder(parentID: originalFolder.id, parentPath: ["Projects"])

        do {
            _ = try await model.createDocument(named: "Spec", kind: .document)
            XCTFail("Expected .parentNotFound for replacement folder")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .parentNotFound)
        }
        XCTAssertTrue(reader.createdDocs.isEmpty, "Must never PUT into replacement folder")

        uploadedNames.removeAll()
        let replacementUpload = try model.enqueueUpload(
            data: Data("abc".utf8),
            fileName: "draft.txt",
            contentType: "text/plain"
        )
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first(where: { $0.id == replacementUpload.id })?.state, .failed(.parentNotFound))
        XCTAssertTrue(uploadedNames.isEmpty, "Must never TUS POST into replacement folder")
    }

    // P1 #3a: Zero-byte TUS POST with empty or omitted Location completes cleanly and captures OC-FileId.
    func testP1_3_ZeroByteTUSPostWithEmptyOrOmittedLocationCompletesAndCapturesFileID() async throws {
        let emptyFile = try makeTempFile(name: "zero.txt", contents: Data())
        let client = try makeClient()

        for headers in [
            ["Tus-Resumable": "1.0.0", "OC-FileId": "\(spaceID)!zero-omitted"],
            ["Tus-Resumable": "1.0.0", "Location": "", "OC-FileId": "\(spaceID)!zero-empty"],
        ] {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Upload-Length"), "0")
                return .init(status: 201, headers: headers)
            }
            var createdCalled = false
            let receipt = try await client.uploadFile(
                driveID: spaceID,
                parentPath: [],
                fileURL: emptyFile,
                fileName: "zero.txt",
                contentType: "text/plain",
                resumeLocation: nil,
                onCreatedLocation: { _ in createdCalled = true },
                progress: { _, _ in }
            )
            XCTAssertFalse(createdCalled)
            XCTAssertNil(receipt.uploadLocation)
            XCTAssertEqual(receipt.bytesUploaded, 0)
            XCTAssertEqual(receipt.provisionalFileID, headers["OC-FileId"])
            XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST"])
        }
    }

    // P1 #3b: Lost final ack (HEAD 404/410 when prior bytes were sent) refuses blind fresh POST.
    func testP1_3_ResumeWithPriorBytesSentRefusesFreshPOSTOnHead404Or410() async throws {
        let fileURL = try makeTempFile(name: "sample.txt", contents: Data("abcdef".utf8))
        let client = try makeClient(chunkSize: 3)
        let existingLocation = URL(string: "https://drive.atum.test/data/fixture-sent-bytes?resume=1")!

        for missingStatus in [404, 410] {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { request in
                if request.httpMethod == "HEAD" {
                    return .init(status: missingStatus)
                }
                XCTFail("Must NOT fall back to \(request.httpMethod ?? "") when bytes were already sent")
                return .init(status: 500)
            }
            do {
                _ = try await client.uploadFile(
                    driveID: spaceID,
                    parentPath: [],
                    fileURL: fileURL,
                    fileName: "sample.txt",
                    contentType: "text/plain",
                    resumeLocation: existingLocation,
                    previousBytesSent: 3,
                    onCreatedLocation: { _ in XCTFail("Must not create a new session") },
                    progress: { _, _ in }
                )
                XCTFail("Expected .uploadNotFound on HEAD \(missingStatus) after bytes sent")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .uploadNotFound)
            }
            XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["HEAD"])
        }
    }

    // P1 #3c: DriveFeatureModel verifies live publication before deleting staged copy or marking .completed.
    func testP1_3_UploadVerifiesLivePublicationBeforeDeletingStagedCopyOrCompleting() async throws {
        XCTAssertEqual(
            DriveCreatePendingCopy.key(for: .publicationUnconfirmed, isUpload: true),
            .uploadFailedBody
        )
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-3")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let wrongSizeRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "file-ok", name: "report.pdf", size: 999)]
        )
        let wrongIDRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "file-wrong-id", name: "report.pdf", size: 12)]
        )
        let confirmedRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "file-ok", name: "report.pdf", size: 12)]
        )

        let reader = FakeDriveReadWriteClient(
            rootPages: [
                emptyRoot,     // start()
                emptyRoot,     // attempt 1 pre-flight
                emptyRoot,     // attempt 1 post-upload check -> missing!
                wrongSizeRoot, // attempt 2 post-upload check (resumed) -> size mismatch!
                wrongIDRoot,   // attempt 3 post-upload check (resumed) -> OC-FileId mismatch!
                confirmedRoot, // attempt 4 post-upload check (resumed) -> confirmed!
            ]
        )
        let transferLoc = URL(string: "https://drive.atum.test/data/verify-pub-1")!
        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, _, _, onCreated, progress, _ in
            try onCreated(transferLoc)
            progress(12, 12)
            return DriveUploadReceipt(
                driveID: driveID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 12,
                uploadLocation: transferLoc,
                provisionalFileID: "\(self.modelSpaceID)!file-ok"
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-p1-3",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(
            data: Data("hello-report".utf8),
            fileName: "report.pdf",
            contentType: "application/pdf"
        )
        await model.waitForUploads()

        // Attempt 1: file missing from live listing -> .publicationUnconfirmed, staged copy KEPT!
        XCTAssertEqual(model.uploads.first?.state, .failed(.publicationUnconfirmed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.stagedURL.path))

        // Attempt 2: size mismatch -> .publicationUnconfirmed, staged copy KEPT!
        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.publicationUnconfirmed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.stagedURL.path))

        // Attempt 3: OC-FileId mismatch -> .publicationUnconfirmed, staged copy KEPT!
        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.publicationUnconfirmed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.stagedURL.path))

        // Attempt 4: name + size + OC-FileId confirmed -> .completed and staged copy DELETED!
        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
    }

    // P1 #4: Switching accounts during load/upload refresh after refreshKept never writes A's page into B's cache.
    func testP1_4_AccountSwitchDuringLoadRefreshNeverPollutesAccountBCache() async throws {
        let cacheA = try makeCache()
        let cacheB = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-4")

        let secretA = try makeFileItem(id: "secret-a", name: "AccountA-Secret.txt", size: 8)
        let itemB = try makeFileItem(id: "public-b", name: "AccountB-File.txt", size: 8)

        let readerA = FakeDriveReadWriteClient(
            rootPages: [
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: []),
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [secretA]),
            ]
        )
        let readerB = FakeDriveReadWriteClient(
            rootPages: [
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [itemB]),
            ]
        )

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) },
            connect: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) }
        )
        await model.start()

        // Deterministically switch from Account A -> Account B right between
        // `await refreshKept(...)` and `cache.store(page:)` inside Account A's `load`.
        var switched = false
        model.testHookAfterRefreshKept = { [weak model] in
            guard let model, !switched else { return }
            switched = true
            model.testHookAfterRefreshKept = nil
            model.configure(
                accountID: "account-b",
                resume: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) },
                connect: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) }
            )
            await model.start()
        }

        await model.load(parentID: DrivePage.rootParentID, driveID: modelSpaceID)

        XCTAssertTrue(switched)
        XCTAssertEqual(model.directory(parentID: DrivePage.rootParentID).items.map(\.name), ["AccountB-File.txt"])
        let persistedB = try await cacheB.page(parentID: DrivePage.rootParentID)
        XCTAssertEqual(persistedB?.items.map(\.name), ["AccountB-File.txt"], "Account B's cache must never contain Account A's listing")
    }

    // P1 #5: Withdrawal during bearer lookup or 401 refresh blocks all HTTP write/upload/cancel dispatch.
    func testP1_5_WithdrawDuringBearerLookupOr401RefreshBlocksWriteUploadAndCancelDispatch() async throws {
        // 1. Direct createDocument suspended in initial bearer lookup -> withdraw() -> 0 HTTP requests!
        do {
            DriveWriteTestProtocol.state.reset()
            let authGate = AsyncResumeGate()
            let client = try DriveClient(
                serverURL: URL(string: "https://drive.atum.test")!,
                testAuthorization: { _ in
                    await authGate.wait()
                    return "token-late"
                },
                protocolClasses: [DriveWriteTestProtocol.self]
            )
            let cache = try makeCache()
            let stagingRoot = try makeScratchDir("uploads-p1-5-a")
            let reader = FakeDriveReadWriteClient(
                rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
            )
            let model = DriveFeatureModel(writer: client, uploadStagingRoot: stagingRoot)
            model.configure(
                accountID: "account-a",
                resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
                connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
            )
            await model.start()

            let createTask = Task<DriveWriteFailure?, Never> { @MainActor in
                do {
                    _ = try await model.createDocument(named: "LateDoc", kind: .document)
                    return nil
                } catch let failure as DriveWriteFailure {
                    return failure
                } catch {
                    return nil
                }
            }
            await authGate.waitUntilEntered()
            await model.withdraw(reason: .signOut)
            await authGate.release()

            let failure = await createTask.value
            XCTAssertEqual(failure, .cancelled)
            XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty, "0 PUT requests after withdraw during bearer lookup")
        }

        // 2. Direct createDocument gets 401 -> suspended in 401 refresh -> withdraw() -> 0 retry PUTs!
        do {
            DriveWriteTestProtocol.state.reset()
            let refreshGate = AsyncResumeGate()
            DriveWriteTestProtocol.state.handler = { _ in .init(status: 401) }
            let client = try DriveClient(
                serverURL: URL(string: "https://drive.atum.test")!,
                testAuthorization: { forceRefresh in
                    if forceRefresh {
                        await refreshGate.wait()
                        return "token-refreshed"
                    }
                    return "token-initial"
                },
                protocolClasses: [DriveWriteTestProtocol.self]
            )
            let cache = try makeCache()
            let stagingRoot = try makeScratchDir("uploads-p1-5-b")
            let reader = FakeDriveReadWriteClient(
                rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
            )
            let model = DriveFeatureModel(writer: client, uploadStagingRoot: stagingRoot)
            model.configure(
                accountID: "account-a",
                resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
                connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
            )
            await model.start()

            let createTask = Task<DriveWriteFailure?, Never> { @MainActor in
                do {
                    _ = try await model.createDocument(named: "RetryDoc", kind: .document)
                    return nil
                } catch let failure as DriveWriteFailure {
                    return failure
                } catch {
                    return nil
                }
            }
            await refreshGate.waitUntilEntered()
            await model.withdraw(reason: .signOut)
            await refreshGate.release()

            let failure = await createTask.value
            XCTAssertEqual(failure, .cancelled)
            XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 1, "Only initial 401 PUT; 0 retry PUT after withdraw")
        }

        // 3. Upload suspended in bearer lookup -> withdraw() -> 0 POST requests!
        do {
            DriveWriteTestProtocol.state.reset()
            let authGate = AsyncResumeGate()
            let client = try DriveClient(
                serverURL: URL(string: "https://drive.atum.test")!,
                testAuthorization: { _ in
                    await authGate.wait()
                    return "token-late"
                },
                protocolClasses: [DriveWriteTestProtocol.self]
            )
            let cache = try makeCache()
            let stagingRoot = try makeScratchDir("uploads-p1-5-c")
            let reader = FakeDriveReadWriteClient(
                rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
            )
            let model = DriveFeatureModel(writer: client, uploadStagingRoot: stagingRoot)
            model.configure(
                accountID: "account-a",
                resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
                connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
            )
            await model.start()

            _ = try model.enqueueUpload(data: Data("abc".utf8), fileName: "late.bin", contentType: "application/octet-stream")
            await authGate.waitUntilEntered()
            await model.withdraw(reason: .signOut)
            await authGate.release()
            await model.waitForUploads()

            XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty, "0 TUS POST requests after withdraw during bearer lookup")
        }

        // 4. cancelUpload suspended in bearer lookup -> isCurrent becomes false -> 0 DELETE requests!
        do {
            DriveWriteTestProtocol.state.reset()
            let authGate = AsyncResumeGate()
            let client = try DriveClient(
                serverURL: URL(string: "https://drive.atum.test")!,
                testAuthorization: { _ in
                    await authGate.wait()
                    return "token-late"
                },
                protocolClasses: [DriveWriteTestProtocol.self]
            )
            var current = true
            let cancelTask = Task { @MainActor in
                await client.cancelUpload(
                    location: URL(string: "https://drive.atum.test/data/cancel-gated")!,
                    isCurrent: { current }
                )
            }
            await authGate.waitUntilEntered()
            current = false
            await authGate.release()
            await cancelTask.value

            XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty, "0 DELETE requests after withdrawal during bearer lookup")
        }
    }

    // P1 #6a: Failing queue journal save deletes newly staged file, rolls back uploads, and throws.
    func testP1_6_EnqueueUploadRollsBackStagedFileAndThrowsWhenJournalSaveFails() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-6-journal")
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])]
        )

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-p1-6",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        // Sabotage queue.json by placing a directory at its exact path so atomic write throws.
        let store = DriveUploadStagingStore(root: stagingRoot, accountID: "account-p1-6")
        try FileManager.default.createDirectory(at: store.queueURL, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try model.enqueueUpload(data: Data("important".utf8), fileName: "important.txt", contentType: "text/plain")
        )
        XCTAssertTrue(model.uploads.isEmpty, "In-memory queue must roll back on journal failure")
        let stagedFiles = (try? FileManager.default.contentsOfDirectory(
            at: store.stagedDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(stagedFiles.isEmpty, "Newly staged file must be deleted on journal failure")
    }

    // P1 #6b: CancellationError during upload (not from cancelUpload) never stalls the queue and stays retryable.
    func testP1_6_AuthorizationCancellationDuringUploadNeverStallsQueueAndAllowsRetry() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-6-stall")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let secondConfirmed = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "item-2", name: "second.txt", size: 6)]
        )
        let bothConfirmed = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [
                try makeFileItem(id: "item-1", name: "first.txt", size: 5),
                try makeFileItem(id: "item-2", name: "second.txt", size: 6),
            ]
        )

        let reader = FakeDriveReadWriteClient(
            rootPages: [
                emptyRoot,       // start()
                emptyRoot,       // first.txt attempt 1 pre-flight
                emptyRoot,       // second.txt pre-flight
                secondConfirmed, // second.txt publication check
                secondConfirmed, // first.txt retry pre-flight
                bothConfirmed,   // first.txt retry publication check
            ]
        )
        var firstAttempts = 0
        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, _, _, _, _, _ in
            if fileName == "first.txt" {
                firstAttempts += 1
                if firstAttempts == 1 {
                    // Simulate internal authorization cancellation while item is NOT removed.
                    throw CancellationError()
                }
            }
            return DriveUploadReceipt(
                driveID: driveID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: fileName == "first.txt" ? 5 : 6,
                uploadLocation: URL(string: "https://drive.atum.test/data/u-\(fileName)")!
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-p1-6-stall",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let first = try model.enqueueUpload(data: Data("12345".utf8), fileName: "first.txt", contentType: "text/plain")
        let second = try model.enqueueUpload(data: Data("123456".utf8), fileName: "second.txt", contentType: "text/plain")
        await model.waitForUploads()

        // Zero rows stuck in .uploading; first transitioned to .failed(.cancelled); second completed!
        XCTAssertFalse(model.uploads.contains(where: { $0.state == .uploading }))
        XCTAssertEqual(model.uploads.first(where: { $0.id == first.id })?.state, .failed(.cancelled))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.stagedURL.path), "staged file kept for retry")
        XCTAssertEqual(model.uploads.first(where: { $0.id == second.id })?.state, .completed)

        // Retrying first.txt proceeds cleanly and reaches .completed.
        model.retryUpload(id: first.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first(where: { $0.id == first.id })?.state, .completed)
    }

    // P2: Path-relative TUS Location resolves against POST collectionURL (not serverURL).
    func testP2_TUSResolvesPathRelativeLocationAgainstPOSTCollectionURL() async throws {
        let fileURL = try makeTempFile(name: "rel.txt", contents: Data("abc".utf8))
        let client = try makeClient(chunkSize: 3)

        // collectionURL is /dav/spaces/{spaceID}/fixture/nested/ (5 path segments).
        // "../../../../data/wrong" resolves against collectionURL to /dav/data/wrong -> MUST be refused!
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in
            .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": "../../../../data/wrong"])
        }
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentPath: ["fixture", "nested"],
                fileURL: fileURL,
                fileName: "rel.txt",
                contentType: "text/plain"
            )
            XCTFail("../../../../data/wrong relative to /dav/spaces/{id}/fixture/nested/ resolves to /dav/data/wrong and must be refused")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .redirectRefused)
        }
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 1)

        // "../../../../../data/relative-ok?resume=1" resolves against collectionURL to /data/relative-ok?resume=1 -> ACCEPTED!
        DriveWriteTestProtocol.state.reset()
        let expectedURL = URL(string: "https://drive.atum.test/data/relative-ok?resume=1")!
        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "POST":
                return .init(
                    status: 201,
                    headers: ["Tus-Resumable": "1.0.0", "Location": "../../../../../data/relative-ok?resume=1"]
                )
            case "PATCH":
                XCTAssertEqual(request.url, expectedURL)
                return .init(status: 204, headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": "3"])
            default:
                return .init(status: 500)
            }
        }
        let receipt = try await client.uploadFile(
            driveID: spaceID,
            parentPath: ["fixture", "nested"],
            fileURL: fileURL,
            fileName: "rel.txt",
            contentType: "text/plain"
        )
        XCTAssertEqual(receipt.uploadLocation, expectedURL)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST", "PATCH"])

        // Root-relative "/data/root-relative?resume=2" also resolves cleanly to same-origin /data/...
        DriveWriteTestProtocol.state.reset()
        let rootRelativeExpected = URL(string: "https://drive.atum.test/data/root-relative?resume=2")!
        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "POST":
                return .init(
                    status: 201,
                    headers: ["Tus-Resumable": "1.0.0", "Location": "/data/root-relative?resume=2"]
                )
            case "PATCH":
                XCTAssertEqual(request.url, rootRelativeExpected)
                return .init(status: 204, headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": "3"])
            default:
                return .init(status: 500)
            }
        }
        let rootRelReceipt = try await client.uploadFile(
            driveID: spaceID,
            parentPath: ["fixture", "nested"],
            fileURL: fileURL,
            fileName: "rel.txt",
            contentType: "text/plain"
        )
        XCTAssertEqual(rootRelReceipt.uploadLocation, rootRelativeExpected)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST", "PATCH"])
    }

    private func extractPlaceholders(from text: String) -> [String] {
        var result = [String]()
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "{",
               let close = text[text.index(after: index)...].firstIndex(of: "}") {
                result.append(String(text[text.index(after: index)..<close]))
                index = text.index(after: close)
            } else {
                index = text.index(after: index)
            }
        }
        return result
    }
}

// MARK: - Test Support

@MainActor
private final class DriveWriteTestAuth {
    private(set) var forces = [Bool]()

    func token(forceRefresh: Bool) throws -> String {
        forces.append(forceRefresh)
        return forceRefresh ? "token-refreshed" : "token-1"
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries = [(Int64, Int64)]()
    var values: [(Int64, Int64)] { lock.withLock { entries } }
    func append(_ entry: (Int64, Int64)) { lock.withLock { entries.append(entry) } }
}

private actor AsyncResumeGate {
    private var entered = false
    private var released = false
    private var enterWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        enterWaiter?.resume()
        enterWaiter = nil
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enterWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

@MainActor
@available(macOS 14.0, *)
extension DriveCreateAndUploadTests {
    // MARK: - R3 Regression Tests (Sol R2 P1s + narrow gaps)

    func testR3_DriveClientItemExistsProbesWebDAVDepthZero() async throws {
        let client = try makeClient()
        DriveWriteTestProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "PROPFIND")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Depth"), "0")
            XCTAssertEqual(request.url?.path, "/dav/spaces/\(self.spaceID)/Docs/existing.md")
            return .init(status: 207)
        }
        let exists = try await client.itemExists(driveID: spaceID, parentPath: ["Docs"], name: "existing.md", isCurrent: { true })
        XCTAssertTrue(exists)

        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in .init(status: 404) }
        let missing = try await client.itemExists(driveID: spaceID, parentPath: ["Docs"], name: "missing.md", isCurrent: { true })
        XCTAssertFalse(missing)
    }

    func testR3_TruncatedAndDotfilePreflightRejectsIncumbentBeforeWrite() async throws {
        let truncatedRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [], isTruncated: true)
        let fake = FakeDriveReadWriteClient(rootPages: [truncatedRoot])
        fake.existingPaths.insert("hidden-beyond-500.md")
        fake.existingPaths.insert(".env.md")

        let stagingRoot = try makeScratchDir("staging-r3-truncated")
        let cache = try makeCache()
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "acct-r3-trunc",
            resume: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(fake)) }
        )
        await model.start()

        do {
            _ = try await model.createDocument(named: "hidden-beyond-500", kind: .document, deduplicateOnCollision: false)
            XCTFail("Expected .alreadyExists from truncated PROPFIND preflight")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .alreadyExists)
        }
        XCTAssertTrue(fake.createdDocs.isEmpty, "PUT must not dispatch when truncated preflight detects incumbent")

        let nonTruncatedRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [], isTruncated: false)
        fake.rootPages = [nonTruncatedRoot]
        do {
            _ = try await model.createDocument(named: ".env", kind: .document, deduplicateOnCollision: false)
            XCTFail("Expected .alreadyExists from dotfile PROPFIND preflight")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .alreadyExists)
        }
        XCTAssertTrue(fake.createdDocs.isEmpty, "PUT must not dispatch when dotfile preflight detects hidden incumbent")
    }

    func testR3_PersistedProvisionalFileIDPreventsWrongFileConfirmationOnRetry() async throws {
        let wrongFile = try makeFileItem(id: "file-wrong", name: "photo.jpg", size: 6)
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let wrongRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [wrongFile])
        let fake = FakeDriveReadWriteClient(rootPages: [emptyRoot, emptyRoot, wrongRoot, wrongRoot])

        var attempt = 0
        fake.uploadWithProvisionalHandler = { (
            driveID: String,
            parentPath: [String],
            _: URL,
            fileName: String,
            contentType: String,
            resumeLocation: URL?,
            _: Int64,
            onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
            onProvisionalFileID: @escaping @MainActor (String) -> Void,
            _: @escaping @Sendable (Int64, Int64) -> Void,
            _: @escaping NativeDispatchGate
        ) async throws -> DriveUploadReceipt in
            attempt += 1
            let loc = resumeLocation ?? URL(string: "https://drive.atum.test/data/prov-test")!
            if attempt == 1 {
                try onCreatedLocation(loc)
                onProvisionalFileID("\(self.modelSpaceID)!file-real")
                return DriveUploadReceipt(
                    driveID: driveID,
                    parentPath: parentPath,
                    fileName: fileName,
                    contentType: contentType,
                    bytesUploaded: 6,
                    uploadLocation: loc,
                    provisionalFileID: "\(self.modelSpaceID)!file-real"
                )
            } else {
                // Retry HEAD returns full offset with NO OC-FileId header.
                return DriveUploadReceipt(
                    driveID: driveID,
                    parentPath: parentPath,
                    fileName: fileName,
                    contentType: contentType,
                    bytesUploaded: 6,
                    uploadLocation: loc,
                    provisionalFileID: nil
                )
            }
        }

        let stagingRoot = try makeScratchDir("staging-r3-prov")
        let cache = try makeCache()
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "acct-r3-prov",
            resume: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(fake)) }
        )
        await model.start()

        let task = try model.enqueueUpload(data: Data("abcdef".utf8), fileName: "photo.jpg", contentType: "image/jpeg")
        for _ in 0..<200 where model.uploads.first(where: { $0.id == task.id })?.state != .failed(.publicationUnconfirmed) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.uploads.first?.state, .failed(.publicationUnconfirmed))
        XCTAssertEqual(model.uploads.first?.provisionalFileID, "\(modelSpaceID)!file-real")
        XCTAssertTrue(FileManager.default.fileExists(atPath: task.stagedURL.path))

        // Retry without OC-FileId in receipt MUST still enforce persisted "file-real" and NOT delete staged file.
        model.retryUpload(id: task.id)
        for _ in 0..<200 where !(attempt == 2 && model.uploads.first(where: { $0.id == task.id })?.state == .failed(.publicationUnconfirmed)) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(attempt, 2)
        XCTAssertEqual(model.uploads.first?.state, .failed(.publicationUnconfirmed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: task.stagedURL.path))
    }

    func testR3_JournalRestoreStripsForeignOriginDataLocation() async throws {
        let stagingRoot = try makeScratchDir("staging-r3-origin")
        let cache = try makeCache()
        let fake = FakeDriveReadWriteClient(rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])])
        fake.writeServerOrigin = URL(string: "https://drive.atum.test")!

        let store = DriveUploadStagingStore(root: stagingRoot, accountID: "acct-r3-origin")
        let staged = try store.stageData(Data("abc".utf8), id: UUID(), fileName: "foreign.txt")
        let item = DriveUploadTaskItem(
            fileName: "foreign.txt",
            contentType: "text/plain",
            stagedURL: staged.url,
            parentDriveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            parentPath: [],
            totalBytes: staged.totalBytes,
            resumeLocation: URL(string: "https://evil.example/data/hijack")!,
            state: .failed(.offline)
        )
        try store.save([item])

        let modelB = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        modelB.configure(
            accountID: "acct-r3-origin",
            resume: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            writer: fake
        )
        XCTAssertEqual(modelB.uploads.count, 1)
        XCTAssertNil(modelB.uploads[0].resumeLocation, "Foreign-origin /data/ handle must be stripped on restore")
    }

    func testR4_FailedHandlePersistAbortsBeforePatchAndCancelsUnusedSession() async throws {
        let fileURL = try makeTempFile(name: "journal-fail.txt", contents: Data("abcdef".utf8))
        let client = try makeClient(chunkSize: 3)
        let createdLocation = URL(string: "https://drive.atum.test/data/unpersisted-handle")!

        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "POST":
                return .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": createdLocation.absoluteString])
            case "DELETE":
                XCTAssertEqual(request.url, createdLocation)
                return .init(status: 204)
            default:
                XCTFail("Must not send \(request.httpMethod ?? "") after onCreatedLocation throws")
                return .init(status: 500)
            }
        }

        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentPath: [],
                fileURL: fileURL,
                fileName: "journal-fail.txt",
                contentType: "text/plain",
                resumeLocation: nil,
                onCreatedLocation: { _ in throw DriveWriteFailure.lowDisk },
                progress: { _, _ in }
            )
            XCTFail("Expected .lowDisk from throwing onCreatedLocation")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .lowDisk)
        }
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST", "DELETE"])
    }

    func testR4_Malformed2xxPatchStillReportsProvisionalFileIDBeforeThrowing() async throws {
        let fileURL = try makeTempFile(name: "bad-offset.txt", contents: Data("abc".utf8))
        let client = try makeClient(chunkSize: 3)
        let location = URL(string: "https://drive.atum.test/data/bad-offset")!
        var observedFileID: String?

        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "POST":
                return .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": location.absoluteString])
            case "PATCH":
                // 204 with OC-FileId but missing Upload-Offset header.
                return .init(status: 204, headers: ["Tus-Resumable": "1.0.0", "OC-FileId": "file-captured-before-throw"])
            default:
                return .init(status: 500)
            }
        }

        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentPath: [],
                fileURL: fileURL,
                fileName: "bad-offset.txt",
                contentType: "text/plain",
                resumeLocation: nil,
                previousBytesSent: 0,
                onCreatedLocation: { _ in },
                onProvisionalFileID: { observedFileID = $0 },
                progress: { _, _ in },
                isCurrent: { true }
            )
            XCTFail("Expected .invalidResponse when Upload-Offset is missing")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
        XCTAssertEqual(observedFileID, "file-captured-before-throw")
    }

    func testR4_NonDeduplicatedDotExtensionDocumentDoesNotDoubleSuffix() async throws {
        let root = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let fake = FakeDriveReadWriteClient(rootPages: [root])
        fake.existingPaths.insert(".md")

        let stagingRoot = try makeScratchDir("staging-r4-dotmd")
        let cache = try makeCache()
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "acct-r4-dotmd",
            resume: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(fake)) }
        )
        await model.start()

        do {
            _ = try await model.createDocument(named: ".md", kind: .document, deduplicateOnCollision: false)
            XCTFail("Expected .alreadyExists on exact .md name, not .md.md")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .alreadyExists)
        }
        XCTAssertTrue(fake.createdDocs.isEmpty)
    }
}

private actor UploadGate {
    private var started = false
    private var cancelled = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var cancelWaiter: CheckedContinuation<Void, Never>?

    func waitForStart() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func waitForCancel() async {
        if cancelled { return }
        await withCheckedContinuation { cancelWaiter = $0 }
    }

    func markStarted() {
        started = true
        startWaiter?.resume()
        startWaiter = nil
    }

    func markCancelled() {
        cancelled = true
        cancelWaiter?.resume()
        cancelWaiter = nil
    }

    nonisolated func signalAndWaitUntilCancelled() async {
        await markStarted()
        do {
            try await Task.sleep(for: .seconds(30))
        } catch {
            // Task cancelled as expected.
        }
    }
}

@MainActor
private final class FakeDriveReadWriteClient: DriveReading, DriveWriting {
    var rootPages: [DrivePage]
    var rootCalls = 0
    var childPages = [String: [DrivePage]]()
    var childCalls = [String: Int]()
    var createdFolders = [DriveCreatedItem]()
    var createdDocs = [DriveCreatedItem]()
    var cancelledLocations = [URL]()
    var writeServerOrigin: URL? = URL(string: "https://drive.atum.test")
    var existingPaths = Set<String>()
    /// The `atum.drive-write/1` grants this double answers; every kind by
    /// default so the write tests exercise the writes they name.
    var capability = DriveWriteCapability(isSupported: true, grants: Set(DriveWriteGrant.allCases))
    var capabilityReads = 0
    var createFolderFailure: DriveWriteFailure?

    var uploadHandler: (
        _ driveID: String,
        _ parentPath: [String],
        _ fileURL: URL,
        _ fileName: String,
        _ contentType: String,
        _ resumeLocation: URL?,
        _ previousBytesSent: Int64,
        _ onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
        _ progress: @escaping @Sendable (Int64, Int64) -> Void,
        _ isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt = { driveID, parentPath, _, fileName, contentType, _, _, _, _, _ in
        DriveUploadReceipt(
            driveID: driveID,
            parentPath: parentPath,
            fileName: fileName,
            contentType: contentType,
            bytesUploaded: 0,
            uploadLocation: URL(string: "https://drive.atum.test/data/default")!
        )
    }

    var uploadWithProvisionalHandler: ((
        _ driveID: String,
        _ parentPath: [String],
        _ fileURL: URL,
        _ fileName: String,
        _ contentType: String,
        _ resumeLocation: URL?,
        _ previousBytesSent: Int64,
        _ onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
        _ onProvisionalFileID: @escaping @MainActor (String) -> Void,
        _ progress: @escaping @Sendable (Int64, Int64) -> Void,
        _ isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt)?

    init(rootPages: [DrivePage]) {
        self.rootPages = rootPages
    }

    func rootPage() async throws -> DrivePage {
        rootCalls += 1
        guard !rootPages.isEmpty else { throw DriveFailure.invalidResponse }
        return rootPages.count > 1 ? rootPages.removeFirst() : rootPages[0]
    }

    func children(driveID: String, parentID: String) async throws -> DrivePage {
        childCalls[parentID, default: 0] += 1
        guard var pages = childPages[parentID], !pages.isEmpty else {
            return try DrivePage(driveID: driveID, parentID: parentID, items: [])
        }
        let page = pages.count > 1 ? pages.removeFirst() : pages[0]
        childPages[parentID] = pages
        return page
    }

    func download(_ item: DriveItem, to destination: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        try Data().write(to: destination)
        progress(0, 0)
    }

    func readWriteCapability() async -> DriveWriteCapability {
        capabilityReads += 1
        return capability
    }

    func createFolder(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        if let createFolderFailure { throw createFolderFailure }
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let url = URL(string: "https://drive.atum.test/dav/spaces/\(driveID)/\(encoded)")!
        let item = DriveCreatedItem(driveID: driveID, parentPath: parentPath, name: name, kind: .folder, webDavURL: url)
        createdFolders.append(item)
        return item
    }

    func createDocument(
        driveID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        let normalized = kind.normalizedFileName(from: name)
        let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? normalized
        let url = URL(string: "https://drive.atum.test/dav/spaces/\(driveID)/\(encoded)")!
        let item = DriveCreatedItem(
            driveID: driveID,
            parentPath: parentPath,
            name: normalized,
            kind: .file,
            webDavURL: url,
            contentType: kind.contentType,
            size: 0
        )
        createdDocs.append(item)
        return item
    }

    func itemExists(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> Bool {
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        let key = (parentPath + [name]).joined(separator: "/")
        return existingPaths.contains(key) || existingPaths.contains(name)
    }

    func uploadFile(
        driveID: String,
        parentPath: [String],
        fileURL: URL,
        fileName: String,
        contentType: String,
        resumeLocation: URL?,
        previousBytesSent: Int64,
        onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
        onProvisionalFileID: @escaping @MainActor (String) -> Void,
        progress: @escaping @Sendable (Int64, Int64) -> Void,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt {
        if let uploadWithProvisionalHandler {
            return try await uploadWithProvisionalHandler(
                driveID,
                parentPath,
                fileURL,
                fileName,
                contentType,
                resumeLocation,
                previousBytesSent,
                onCreatedLocation,
                onProvisionalFileID,
                progress,
                isCurrent
            )
        }
        return try await uploadHandler(
            driveID,
            parentPath,
            fileURL,
            fileName,
            contentType,
            resumeLocation,
            previousBytesSent,
            onCreatedLocation,
            progress,
            isCurrent
        )
    }

    func cancelUpload(location: URL, isCurrent: @escaping NativeDispatchGate) async {
        guard isCurrent() else { return }
        cancelledLocations.append(location)
    }
}

private final class DriveWriteTestProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: @unchecked Sendable {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body: Data = Data()
        var error: (any Error)?
        var redirect: URL?
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var block: ((URLRequest) -> Reply)?
        private var observed = [URLRequest]()

        var handler: ((URLRequest) -> Reply)? {
            get { lock.withLock { block } }
            set { lock.withLock { block = newValue } }
        }

        var requests: [URLRequest] { lock.withLock { observed } }

        func receive(_ request: URLRequest) -> Reply {
            let action = lock.withLock {
                observed.append(request)
                return block
            }
            return action?(request) ?? .init(error: URLError(.unsupportedURL))
        }

        func reset() {
            lock.withLock {
                block = nil
                observed = []
            }
        }
    }

    static let state = State()

    static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(buffer, count: count)
        }
        return result
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "drive.atum.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.state.receive(request)
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let target = reply.redirect {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: nil,
                headerFields: ["Location": target.absoluteString]
            )!
            client?.urlProtocol(
                self,
                wasRedirectedTo: URLRequest(url: target),
                redirectResponse: response
            )
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: nil,
            headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty {
            client?.urlProtocol(self, didLoad: reply.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - Sol R1 (RD-9 UI): grants, account fence, sign-in and offline resume

/// A writer that never reads the server's grants (an older server, or a
/// double nobody configured): it must enable nothing.
@MainActor
private final class GrantlessWriter: DriveReading, DriveWriting {
    let page: DrivePage
    init(page: DrivePage) { self.page = page }
    func rootPage() async throws -> DrivePage { page }
    func children(driveID: String, parentID: String) async throws -> DrivePage {
        try DrivePage(driveID: driveID, parentID: parentID, items: [])
    }
    func download(_ item: DriveItem, to destination: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        throw DriveFailure.invalidRequest
    }
    func createFolder(driveID: String, parentPath: [String], name: String,
                      isCurrent: @escaping NativeDispatchGate) async throws -> DriveCreatedItem {
        XCTFail("a grantless writer must never be asked to create")
        throw DriveWriteFailure.invalidRequest
    }
    func createDocument(driveID: String, parentPath: [String], name: String, kind: DriveNewFileKind,
                        isCurrent: @escaping NativeDispatchGate) async throws -> DriveCreatedItem {
        XCTFail("a grantless writer must never be asked to create")
        throw DriveWriteFailure.invalidRequest
    }
    func uploadFile(driveID: String, parentPath: [String], fileURL: URL, fileName: String,
                    contentType: String, resumeLocation: URL?, previousBytesSent: Int64,
                    onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
                    onProvisionalFileID: @escaping @MainActor (String) -> Void,
                    progress: @escaping @Sendable (Int64, Int64) -> Void,
                    isCurrent: @escaping NativeDispatchGate) async throws -> DriveUploadReceipt {
        XCTFail("a grantless writer must never be asked to upload")
        throw DriveWriteFailure.invalidRequest
    }
    func cancelUpload(location: URL, isCurrent: @escaping NativeDispatchGate) async {}
}

@MainActor
@available(macOS 14.0, *)
extension DriveCreateAndUploadTests {
    private func capabilityBody(
        schemaVersion: Int = 1,
        contract: String = "atum.drive-write/1",
        profiles: [String]? = ["atum.mobile-drive/2"],
        rollout: String = "on",
        kind: String = "personal",
        eligible: Bool = true,
        grants: [String] = ["upload", "document", "spreadsheet", "folder"]
    ) -> Data {
        var object: [String: Any] = [
            "schemaVersion": schemaVersion,
            "contract": contract,
            "rollout": rollout,
            "space": ["kind": kind, "eligible": eligible, "id": "s$p", "rootId": "s$p!p"],
            "grants": grants,
            "limits": ["maxUploadBytes": 1_073_741_824],
            "teamSpace": ["grants": [String]()],
        ]
        if let profiles { object["profiles"] = profiles }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    private func readCapability(_ reply: DriveWriteTestProtocol.Reply) async throws -> DriveWriteCapability {
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in reply }
        let client = try makeClient()
        return await client.fetchWriteCapability()
    }

    func testSolR2_LiveDriveClientKeepsProductionWritesCompiledOffUntilContractedWriterLands() async throws {
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in .init(status: 200, body: self.capabilityBody()) }
        let client = try makeClient()
        XCTAssertFalse(DriveClient.contractedWriteTransportAvailable)
        let cap = await client.readWriteCapability()
        XCTAssertEqual(cap, .disabled, "production DAV/TUS client must not activate on live capability 200")
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)
    }

    func testSolR1_CapabilityReadFailsClosedOnEveryRefusalAndKeepsOnlyKnownGrants() async throws {
        // Engine absent today: every /atum/drive-write/ path is 403 route_not_allowed.
        var capability = try await readCapability(.init(status: 403, headers: ["x-atum-drive-denial": "route_not_allowed"],
                                                        body: Data(#"{"schemaVersion":1,"error":"route_not_allowed"}"#.utf8)))
        XCTAssertEqual(capability, .disabled)
        let request = try XCTUnwrap(DriveWriteTestProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "https://drive.atum.test/atum/drive-write/v1/capability")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")
        assertNoForbiddenHeaders(request)

        for status in [404, 500, 503] {
            capability = try await readCapability(.init(status: status, body: capabilityBody()))
            XCTAssertEqual(capability, .disabled, "HTTP \(status) is off")
        }
        capability = try await readCapability(.init(status: 401))
        XCTAssertEqual(capability, .disabled, "401 after one refresh is off")
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 2, "one refresh, then off")
        capability = try await readCapability(.init(error: URLError(.notConnectedToInternet)))
        XCTAssertEqual(capability, .disabled, "network loss is off")
        capability = try await readCapability(.init(redirect: URL(string: "https://evil.example/capability")!))
        XCTAssertEqual(capability, .disabled, "a redirect is never followed")
        capability = try await readCapability(.init(status: 204, body: capabilityBody()))
        XCTAssertEqual(capability, .disabled, "only 200 counts")

        let refused: [(String, Data)] = [
            ("rollout off", capabilityBody(rollout: "off", grants: [])),
            ("rollout off with stray grants", capabilityBody(rollout: "off")),
            ("company space", capabilityBody(kind: "company")),
            ("ineligible space", capabilityBody(eligible: false)),
            ("missing mobile profile", capabilityBody(profiles: ["atum.mobile-drive/1"])),
            ("no profiles", capabilityBody(profiles: nil)),
            ("schema 2", capabilityBody(schemaVersion: 2)),
            ("other contract", capabilityBody(contract: "atum.drive-write/2")),
            ("undecodable", Data("{not json".utf8)),
            ("empty", Data()),
        ]
        for (label, body) in refused {
            capability = try await readCapability(.init(status: 200, body: body))
            XCTAssertEqual(capability, .disabled, label)
            XCTAssertFalse(capability.canWrite, label)
        }

        capability = try await readCapability(.init(status: 200, body: capabilityBody(grants: ["folder", "teleport"])))
        XCTAssertTrue(capability.isSupported)
        XCTAssertEqual(capability.grants, [.folder], "unknown kinds are dropped")
        XCTAssertTrue(capability.allows(.folder))
        XCTAssertFalse(capability.allows(.upload))

        capability = try await readCapability(.init(status: 200, body: capabilityBody()))
        XCTAssertEqual(capability, DriveWriteCapability(isSupported: true, grants: Set(DriveWriteGrant.allCases)))

        capability = try await readCapability(.init(status: 200, body: capabilityBody(grants: [])))
        XCTAssertFalse(capability.canWrite, "no grants, no +")
    }

    func testSolR1_ModelGatesEveryWriteOnServerGrantsAndFailsClosedOnWithdrawal() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-grants")
        let root = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])

        // A writer that never reads grants enables nothing.
        let grantless = GrantlessWriter(page: root)
        let closed = DriveFeatureModel(uploadStagingRoot: try makeScratchDir("uploads-grantless"))
        closed.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(grantless)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(grantless)) }
        )
        await closed.start()
        XCTAssertEqual(closed.connection, .ready)
        XCTAssertEqual(closed.writeCapability, .disabled)
        XCTAssertFalse(closed.canWrite, "no + without a capability read")
        XCTAssertThrowsError(try closed.enqueueUpload(data: Data("x".utf8), fileName: "x.txt",
                                                      contentType: "text/plain")) {
            XCTAssertEqual($0 as? DriveWriteFailure, .denied(.notAllowed))
        }

        // Partial grants: only folders.
        let fake = FakeDriveReadWriteClient(rootPages: [root])
        fake.capability = DriveWriteCapability(isSupported: true, grants: [.folder])
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(fake)) }
        )
        await model.start()
        XCTAssertEqual(fake.capabilityReads, 1, "grants read once the session is active")
        XCTAssertTrue(model.canWrite)
        XCTAssertTrue(model.canPerform(.folder))
        XCTAssertFalse(model.canPerform(.document))
        XCTAssertFalse(model.canPerform(.spreadsheet))
        XCTAssertFalse(model.canPerform(.upload))

        XCTAssertThrowsError(try model.enqueueUpload(data: Data("abc".utf8), fileName: "a.txt",
                                                     contentType: "text/plain")) {
            XCTAssertEqual($0 as? DriveWriteFailure, .denied(.notAllowed))
        }
        XCTAssertTrue(model.uploads.isEmpty, "nothing staged without the upload grant")
        do {
            _ = try await model.createDocument(named: "Notes", kind: .document)
            XCTFail("document not granted")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .denied(.notAllowed))
        }
        do {
            _ = try await model.createDocument(named: "Budget", kind: .spreadsheet)
            XCTFail("spreadsheet not granted")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .denied(.notAllowed))
        }
        XCTAssertTrue(fake.createdDocs.isEmpty)
        let created = try await model.createFolder(named: "Reports")
        XCTAssertEqual(created.name, "Reports")

        // Re-read when the New sheet opens: rollout withdrawn → nothing.
        fake.capability = .disabled
        await model.refreshWriteCapability()
        XCTAssertFalse(model.canWrite)
        XCTAssertFalse(model.canPerform(.folder))

        // Withdrawal mid-session: the server refuses a write (403
        // rollout_withdrawn); the phone fails closed at once and re-reads.
        fake.capability = DriveWriteCapability(isSupported: true, grants: Set(DriveWriteGrant.allCases))
        await model.refreshWriteCapability()
        XCTAssertTrue(model.canPerform(.folder))
        let readsBefore = fake.capabilityReads
        fake.createFolderFailure = .denied(.unknown)
        fake.capability = .disabled
        do {
            _ = try await model.createFolder(named: "Late")
            XCTFail("refused")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .denied(.unknown))
        }
        XCTAssertEqual(fake.capabilityReads, readsBefore + 1, "a refusal re-reads the grants")
        XCTAssertEqual(model.writeCapability, .disabled)
        XCTAssertFalse(model.canWrite)
    }

    func testSolR1_StaleWriteSessionNeverStagesCreatesOrChangesAnotherAccountsQueue() async throws {
        let cacheA = try makeCache()
        let cacheB = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-fence")
        let root = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let readerA = FakeDriveReadWriteClient(rootPages: [root])
        let readerB = FakeDriveReadWriteClient(rootPages: [root])
        readerB.uploadHandler = { _, _, _, _, _, _, _, _, _, _ in
            throw DriveWriteFailure.serviceUnavailable(retryAfter: nil)
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) },
            connect: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) }
        )
        await model.start()
        let sessionA = model.writeSession(parentID: DrivePage.rootParentID)
        XCTAssertTrue(model.isCurrent(sessionA))
        XCTAssertEqual(sessionA.generation, model.writeSessionGeneration)

        // Account B signs in while A's picker / New sheet is still open.
        model.configure(
            accountID: "account-b",
            resume: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) },
            connect: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) }
        )
        XCTAssertEqual(model.writeCapability, .disabled, "grants reset on account change")
        await model.start()
        XCTAssertFalse(model.isCurrent(sessionA))
        XCTAssertNotEqual(model.writeSessionGeneration, sessionA.generation)
        XCTAssertTrue(model.canPerform(.upload), "B's own session is writable")

        let source = try makeTempFile(name: "a-secret.pdf", contents: Data("account-a bytes".utf8))
        XCTAssertThrowsError(try model.enqueueUpload(fileURL: source, fileName: "a-secret.pdf",
                                                     contentType: "application/pdf",
                                                     expectedGeneration: sessionA.generation)) {
            XCTAssertEqual($0 as? DriveWriteFailure, .cancelled)
        }
        XCTAssertThrowsError(try model.enqueueUpload(data: Data("scan".utf8), fileName: "scan.pdf",
                                                     contentType: "application/pdf",
                                                     expectedGeneration: sessionA.generation)) {
            XCTAssertEqual($0 as? DriveWriteFailure, .cancelled)
        }
        XCTAssertTrue(model.uploads.isEmpty)
        let staged = FileManager.default.enumerator(at: stagingRoot, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { ["a-secret.pdf", "scan.pdf"].contains($0.lastPathComponent) } ?? []
        XCTAssertTrue(staged.isEmpty, "A's bytes are never copied into B's staging store")

        do {
            _ = try await model.createFolder(named: "From A", expectedGeneration: sessionA.generation)
            XCTFail("stale session")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .cancelled)
        }
        do {
            _ = try await model.createDocument(named: "From A", kind: .document,
                                               expectedGeneration: sessionA.generation)
            XCTFail("stale session")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .cancelled)
        }
        XCTAssertTrue(readerA.createdFolders.isEmpty && readerB.createdFolders.isEmpty)
        XCTAssertTrue(readerA.createdDocs.isEmpty && readerB.createdDocs.isEmpty)

        // B's own failed upload; a stale Uploads sheet from A changes nothing.
        let itemB = try model.enqueueUpload(data: Data("b".utf8), fileName: "b.txt", contentType: "text/plain",
                                            expectedGeneration: model.writeSessionGeneration)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.serviceUnavailable(retryAfter: nil)))
        await model.cancelAllUploads(expectedGeneration: sessionA.generation)
        await model.cancelUpload(id: itemB.id, expectedGeneration: sessionA.generation)
        model.retryAllFailedUploads(expectedGeneration: sessionA.generation)
        model.retryUpload(id: itemB.id, expectedGeneration: sessionA.generation)
        model.clearCompletedUploads(expectedGeneration: sessionA.generation)
        XCTAssertEqual(model.uploads.map(\.id), [itemB.id])
        XCTAssertEqual(model.uploads.first?.state, .failed(.serviceUnavailable(retryAfter: nil)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: itemB.stagedURL.path))

        // The current session's Cancel all still works.
        await model.cancelAllUploads(expectedGeneration: model.writeSessionGeneration)
        XCTAssertTrue(model.uploads.isEmpty)

        // Sign-out bumps the generation and closes every grant.
        let before = model.writeSessionGeneration
        await model.withdraw(reason: .signOut)
        XCTAssertNotEqual(model.writeSessionGeneration, before)
        XCTAssertEqual(model.writeCapability, .disabled)
    }

    func testSolR1_OfflineUploadResumesAutomaticallyOnConfirmedReconnection() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-offline")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let publishedRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "trip-1", name: "trip.txt", size: 10)]
        )
        let reader = FakeDriveReadWriteClient(rootPages: [
            emptyRoot,     // start()
            emptyRoot,     // attempt 1 pre-flight
            emptyRoot,     // reconnection: root listing confirms the connection
            publishedRoot, // attempt 2 publication check
        ])
        let location = URL(string: "https://drive.atum.test/data/upload-offline")!
        var attempts = 0
        var resumedFrom: URL?
        var resumedBytes: Int64 = 0
        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, resumeLocation, previous, onCreated, progress, _ in
            attempts += 1
            if attempts == 1 {
                try onCreated(location)
                progress(4, 10)
                throw DriveWriteFailure.offline
            }
            resumedFrom = resumeLocation
            resumedBytes = previous
            progress(10, 10)
            return DriveUploadReceipt(driveID: driveID, parentPath: parentPath, fileName: fileName,
                                      contentType: contentType, bytesUploaded: 10, uploadLocation: location)
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let item = try model.enqueueUpload(data: Data("0123456789".utf8), fileName: "trip.txt",
                                           contentType: "text/plain")
        await model.waitForUploads()

        let paused = try XCTUnwrap(model.uploads.first)
        XCTAssertEqual(paused.state, .failed(.offline))
        XCTAssertEqual(model.connection, .offline)
        XCTAssertEqual(paused.resumeLocation, location, "resume handle kept")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paused.stagedURL.path), "staged file kept")

        // The network returns (sync recovered / foreground): no Retry tapped.
        await model.networkRecovered()
        await model.waitForUploads()

        XCTAssertEqual(attempts, 2, "resumed on its own")
        XCTAssertEqual(resumedFrom, location, "resumed from the verified TUS handle")
        XCTAssertGreaterThan(resumedBytes, 0, "bytes already sent are carried over")
        XCTAssertEqual(model.connection, .ready)
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
    }

    func testSolR1_AccountRebindNeverRequeuesAnotherAccountsOfflineUploads() async throws {
        let cacheA = try makeCache()
        let cacheB = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-offline-rebind")
        let root = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let readerA = FakeDriveReadWriteClient(rootPages: [root])
        let readerB = FakeDriveReadWriteClient(rootPages: [root])
        var attemptsA = 0
        var attemptsB = 0
        readerA.uploadHandler = { _, _, _, _, _, _, _, onCreated, _, _ in
            attemptsA += 1
            try onCreated(URL(string: "https://drive.atum.test/data/upload-a")!)
            throw DriveWriteFailure.offline
        }
        readerB.uploadHandler = { _, _, _, _, _, _, _, _, _, _ in
            attemptsB += 1
            throw DriveWriteFailure.invalidResponse
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) },
            connect: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) }
        )
        await model.start()
        let itemA = try model.enqueueUpload(data: Data("a-bytes".utf8), fileName: "a.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.offline))

        model.configure(
            accountID: "account-b",
            resume: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) },
            connect: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) }
        )
        await model.start()
        await model.networkRecovered()
        await model.waitForUploads()

        XCTAssertEqual(model.connection, .ready, "B is connected")
        XCTAssertFalse(model.uploads.contains { $0.id == itemA.id }, "A's row never shows in B")
        XCTAssertEqual(attemptsA, 1, "A's offline upload is not resumed under B")
        XCTAssertEqual(attemptsB, 0, "B's writer never sees A's upload")
        XCTAssertTrue(FileManager.default.fileExists(atPath: itemA.stagedURL.path),
                      "A's staged copy stays in A's own store for A's next session")
    }

    func testSolR1_SignInAgainRenewsAndRequeuesSignInFailuresOnlyForTheSameAccount() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-reauth")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let publishedRoot = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "memo-1", name: "memo.txt", size: 4)]
        )
        let reader = FakeDriveReadWriteClient(rootPages: [
            emptyRoot,     // start()
            emptyRoot,     // attempt 1 pre-flight
            emptyRoot,     // reconnect after sign-in
            publishedRoot, // attempt 2 publication check
        ])
        let location = URL(string: "https://drive.atum.test/data/upload-reauth")!
        var attempts = 0
        var resumedFrom: URL?
        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, resumeLocation, _, onCreated, progress, _ in
            attempts += 1
            if attempts == 1 {
                try onCreated(location)
                throw DriveWriteFailure.unauthenticated
            }
            resumedFrom = resumeLocation
            progress(4, 4)
            return DriveUploadReceipt(driveID: driveID, parentPath: parentPath, fileName: fileName,
                                      contentType: contentType, bytesUploaded: 4, uploadLocation: location)
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let item = try model.enqueueUpload(data: Data("memo".utf8), fileName: "memo.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.unauthenticated))
        XCTAssertEqual(model.connection, .reauthenticationRequired)

        // A failed or skipped renewal does NOT requeue sign-in failures (Sol R2 P1 #3).
        var renewals = 0
        await model.reauthenticate(renewing: {
            renewals += 1
            return false
        })
        await model.waitForUploads()
        XCTAssertEqual(renewals, 1)
        XCTAssertEqual(attempts, 1, "skipped renewal must not resubmit")
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .failed(.unauthenticated))

        // Confirmed same-account renewal reconnects and requeues without Retry.
        await model.reauthenticate(renewing: {
            renewals += 1
            return true
        })
        await model.waitForUploads()

        XCTAssertEqual(renewals, 2, "the account grant is renewed first")
        XCTAssertEqual(attempts, 2, "requeued after sign-in without Retry")
        XCTAssertEqual(resumedFrom, location, "staged file and resume handle kept")
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .completed)

        // Signing in as someone else: the old account's failure is never resubmitted.
        let cacheB = try makeCache()
        let readerB = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attemptsB = 0
        readerB.uploadHandler = { _, _, _, _, _, _, _, _, _, _ in
            attemptsB += 1
            throw DriveWriteFailure.invalidResponse
        }
        let readerA2 = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attemptsA2 = 0
        readerA2.uploadHandler = { _, _, _, _, _, _, _, _, _, _ in
            attemptsA2 += 1
            throw DriveWriteFailure.unauthenticated
        }
        let model2 = DriveFeatureModel(uploadStagingRoot: try makeScratchDir("uploads-reauth-2"))
        model2.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(readerA2)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(readerA2)) }
        )
        await model2.start()
        let stuck = try model2.enqueueUpload(data: Data("old".utf8), fileName: "old.txt", contentType: "text/plain")
        await model2.waitForUploads()
        XCTAssertEqual(model2.uploads.first?.state, .failed(.unauthenticated))
        await model2.reauthenticate(renewing: {
            model2.configure(
                accountID: "account-b",
                resume: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) },
                connect: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) }
            )
            return true
        })
        await model2.waitForUploads()
        XCTAssertFalse(model2.uploads.contains { $0.id == stuck.id })
        XCTAssertEqual(attemptsA2, 1)
        XCTAssertEqual(attemptsB, 0)
    }

    func testSolR2_SameAccountInstallationRebindFencesGenerationWhilePreservingQueue() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-install-fence")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        reader.uploadHandler = { _, _, _, _, _, _, _, _, _, _ in
            throw DriveWriteFailure.offline
        }
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            installationGeneration: 1,
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let gen1 = model.writeSessionGeneration
        let item = try model.enqueueUpload(data: Data("keep".utf8), fileName: "keep.txt", contentType: "text/plain")
        await model.waitForUploads()

        // Same account, new installation generation: bumps generation, clears capability, preserves queue.
        model.configure(
            accountID: "account-a",
            installationGeneration: 2,
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        XCTAssertNotEqual(model.writeSessionGeneration, gen1)
        XCTAssertEqual(model.writeCapability, .disabled)
        XCTAssertEqual(model.uploads.map(\.id), [item.id], "same-account queue preserved across installation rebind")
        // Stale gen1 mutator is refused.
        await model.cancelAllUploads(expectedGeneration: gen1)
        XCTAssertEqual(model.uploads.map(\.id), [item.id])
    }

    func testSolR2_ListingRecoveryRefreshesClearedCapabilityAndPumpsOfflineUploads() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-cap-recovery")
        let emptyRoot = try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])
        let afterPage = try DrivePage(
            driveID: modelSpaceID,
            parentID: DrivePage.rootParentID,
            items: [try makeFileItem(id: "f-rec", name: "recovered.txt", size: 3)]
        )
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot, emptyRoot, emptyRoot, emptyRoot, afterPage])
        reader.capability = DriveWriteCapability(isSupported: true, grants: [.upload])
        var failUploadOnce = true
        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, _, _, _, progress, _ in
            if failUploadOnce {
                failUploadOnce = false
                throw DriveWriteFailure.offline
            }
            progress(3, 3)
            return DriveUploadReceipt(driveID: driveID, parentPath: parentPath, fileName: fileName,
                                      contentType: contentType, bytesUploaded: 3, uploadLocation: nil)
        }
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let item = try model.enqueueUpload(data: Data("abc".utf8), fileName: "recovered.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.offline))

        // Simulate capability probe failing while offline -> capability becomes .disabled.
        reader.capability = .disabled
        await model.refreshWriteCapability()
        XCTAssertEqual(model.writeCapability, .disabled)

        // Network returns: server grants upload again, and a confirmed listing refresh
        // restores capability and pumps the paused offline upload to completion.
        reader.capability = DriveWriteCapability(isSupported: true, grants: [.upload])
        await model.load(parentID: DrivePage.rootParentID, driveID: modelSpaceID)
        await model.waitForUploads()
        XCTAssertTrue(model.writeCapability.allows(.upload))
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .completed)
    }
}
