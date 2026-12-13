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

    private func makeFileItem(id: String, name: String, parentID: String = DrivePage.rootParentID) throws -> DriveItem {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        return try DriveItem(
            id: "\(modelSpaceID)!\(id)",
            name: name,
            kind: .file,
            etag: "etag-\(id)",
            size: 12,
            webDavURL: URL(string: "https://drive.atum.test/dav/spaces/\(modelSpaceID)/\(encoded)")!,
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

        // Case B: HEAD returns 404 or 410 -> falls back to fresh POST at root /dav/spaces/{spaceID}.
        for expiredStatus in [404, 410] {
            DriveWriteTestProtocol.state.reset()
            let freshLocation = URL(string: "https://drive.atum.test/data/fixture-fresh-\(expiredStatus)?resume=1")!
            var freshBytes = Data()
            var announcedFreshLocation: URL?

            DriveWriteTestProtocol.state.handler = { request in
                switch request.httpMethod {
                case "HEAD":
                    return .init(status: expiredStatus, headers: ["X-Atum-Drive-Denial": "upload_not_found"])
                case "POST":
                    XCTAssertEqual(request.url?.path, "/dav/spaces/\(self.spaceID)")
                    return .init(status: 201, headers: ["Tus-Resumable": "1.0.0", "Location": freshLocation.absoluteString])
                case "PATCH":
                    let chunk = DriveWriteTestProtocol.body(of: request)
                    freshBytes.append(chunk)
                    return .init(status: 204, headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": String(freshBytes.count)])
                default:
                    return .init(status: 500)
                }
            }

            let fallbackReceipt = try await client.uploadFile(
                driveID: spaceID,
                parentPath: [],
                fileURL: fileURL,
                fileName: "sample.txt",
                contentType: "text/plain",
                resumeLocation: existingLocation,
                onCreatedLocation: { announcedFreshLocation = $0 },
                progress: { _, _ in }
            )
            XCTAssertEqual(announcedFreshLocation, freshLocation)
            XCTAssertEqual(fallbackReceipt.uploadLocation, freshLocation)
            XCTAssertEqual(freshBytes, Data("abcdef".utf8))
            XCTAssertEqual(
                DriveWriteTestProtocol.state.requests.map(\.httpMethod),
                ["HEAD", "POST", "PATCH", "PATCH"]
            )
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

        let reader = FakeDriveReadWriteClient(
            rootPages: [
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [existingFolder, existingFolder2, existingDoc]),
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [
                    existingFolder,
                    existingFolder2,
                    try makeFolderItem(id: "f3", name: "Untitled folder 3"),
                    existingDoc,
                ]),
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [
                    existingFolder,
                    existingFolder2,
                    try makeFolderItem(id: "f3", name: "Untitled folder 3"),
                    existingDoc,
                    try makeFileItem(id: "d2", name: "Untitled document 2.md"),
                ]),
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
        XCTAssertEqual(reader.rootCalls, 2, "folder creation refreshes current directory")
        XCTAssertTrue(model.directory(parentID: DrivePage.rootParentID).items.contains(where: { $0.name == "Untitled folder 3" }))

        let createdDoc = try await model.createDocument(named: "Untitled document", kind: .document, deduplicateOnCollision: true)
        XCTAssertEqual(createdDoc.name, "Untitled document 2.md")
        XCTAssertEqual(reader.createdDocs.map(\.name), ["Untitled document 2.md"])
        XCTAssertEqual(reader.rootCalls, 3, "document creation refreshes current directory")
    }

    func testUploadQueueEnqueueProgressCompleteAndReloadsDestinationFolder() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let sourceDir = try makeScratchDir("source")
        let sourceFile = sourceDir.appendingPathComponent("scan.pdf")
        try Data("hello-world!".utf8).write(to: sourceFile)

        let nestedID = "\(modelSpaceID)!nested-1"
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        reader.childPages[nestedID] = [
            try DrivePage(driveID: modelSpaceID, parentID: nestedID, items: [
                try makeFileItem(id: "uploaded-1", name: "scan.pdf", parentID: nestedID),
            ])
        ]
        var seenBytesSent = [Int64]()
        reader.uploadHandler = { driveID, parentPath, fileURL, fileName, contentType, _, onCreated, progress in
            XCTAssertEqual(driveID, self.modelSpaceID)
            XCTAssertEqual(parentPath, ["Invoices", "2026"])
            XCTAssertEqual(fileName, "scan.pdf")
            XCTAssertEqual(contentType, "application/pdf")
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            let loc = URL(string: "https://drive.atum.test/data/upload-1")!
            onCreated(loc)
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
                uploadLocation: loc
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
        XCTAssertFalse(FileManager.default.fileExists(atPath: queued.stagedURL.path), "staged file deleted after completion")
        XCTAssertEqual(reader.childCalls[nestedID], 1, "completed upload reloads destination folder")
        XCTAssertEqual(model.directory(parentID: nestedID).items.map(\.name), ["scan.pdf"])
    }

    func testUploadRetryAfterTransientFailureResumesFromPersistedLocation() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let reader = FakeDriveReadWriteClient(
            rootPages: [
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: []),
                try DrivePage(driveID: modelSpaceID, parentID: DrivePage.rootParentID, items: []),
            ]
        )
        let savedLocation = URL(string: "https://drive.atum.test/data/upload-retry?resume=1")!
        var attempt = 0
        var resumedWithLocation: URL?

        reader.uploadHandler = { driveID, parentPath, _, fileName, contentType, resumeLocation, onCreated, progress in
            attempt += 1
            if attempt == 1 {
                onCreated(savedLocation)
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

        reader.uploadHandler = { _, _, _, _, _, _, onCreated, _ in
            onCreated(activeLocation)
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
        failingReader.uploadHandler = { _, _, _, _, _, _, onCreated, _ in
            onCreated(savedLoc)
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

        reader.uploadHandler = { _, _, _, _, _, _, onCreated, _ in
            onCreated(URL(string: "https://drive.atum.test/data/upload-withdraw")!)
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

    var uploadHandler: (
        _ driveID: String,
        _ parentPath: [String],
        _ fileURL: URL,
        _ fileName: String,
        _ contentType: String,
        _ resumeLocation: URL?,
        _ onCreatedLocation: @escaping @MainActor (URL) -> Void,
        _ progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DriveUploadReceipt = { driveID, parentPath, _, fileName, contentType, _, _, _ in
        DriveUploadReceipt(
            driveID: driveID,
            parentPath: parentPath,
            fileName: fileName,
            contentType: contentType,
            bytesUploaded: 0,
            uploadLocation: URL(string: "https://drive.atum.test/data/default")!
        )
    }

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

    func createFolder(driveID: String, parentPath: [String], name: String) async throws -> DriveCreatedItem {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let url = URL(string: "https://drive.atum.test/dav/spaces/\(driveID)/\(encoded)")!
        let item = DriveCreatedItem(driveID: driveID, parentPath: parentPath, name: name, kind: .folder, webDavURL: url)
        createdFolders.append(item)
        return item
    }

    func createDocument(driveID: String, parentPath: [String], name: String, kind: DriveNewFileKind) async throws -> DriveCreatedItem {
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

    func uploadFile(
        driveID: String,
        parentPath: [String],
        fileURL: URL,
        fileName: String,
        contentType: String,
        resumeLocation: URL?,
        onCreatedLocation: @escaping @MainActor (URL) -> Void,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DriveUploadReceipt {
        try await uploadHandler(driveID, parentPath, fileURL, fileName, contentType, resumeLocation, onCreatedLocation, progress)
    }

    func cancelUpload(location: URL) async {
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
