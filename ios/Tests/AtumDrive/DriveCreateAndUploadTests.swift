import Foundation
import XCTest
@testable import AtumDrive
@testable import AtumNativeAPI

@MainActor
@available(macOS 14.0, *)
final class DriveCreateAndUploadTests: XCTestCase {
    private let spaceID = "1284d238-aa92-42ce-bdc4-0b0000009157$aaaaaaaa-0000-4000-8000-00000000000a"
    private var rootNodeID: String { "\(spaceID)!aaaaaaaa-0000-4000-8000-00000000000a" }
    private var subfolderNodeID: String { "\(spaceID)!bbbbbbbb-0000-4000-8000-00000000000b" }
    private let teamSpaceID = "1284d238-aa92-42ce-bdc4-0b0000009157$cccccccc-0000-4000-8000-00000000000c"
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
        chunkSize: Int = 3,
        pollAttempts: Int = 4
    ) throws -> DriveClient {
        let auth = auth ?? DriveWriteTestAuth()
        return try DriveClient(
            serverURL: URL(string: "https://drive.atum.test")!,
            testAuthorization: { force in try auth.token(forceRefresh: force) },
            protocolClasses: [DriveWriteTestProtocol.self],
            uploadChunkSize: chunkSize,
            settlementPollAttempts: pollAttempts,
            settlementPollDelayNanoseconds: 1_000_000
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
        let encodedSegments = ([spaceID] + parentPath + [name]).map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0
        }
        return try DriveItem(
            id: "\(spaceID)!\(id)",
            name: name,
            kind: .file,
            etag: "etag-\(id)",
            size: size,
            webDavURL: URL(string: "https://drive.atum.test/dav/spaces/" + encodedSegments.joined(separator: "/"))!,
            mimeType: "text/plain",
            parentDriveID: spaceID,
            parentID: parentID
        )
    }

    private func makeFolderItem(id: String, name: String, parentID: String = DrivePage.rootParentID) throws -> DriveItem {
        try DriveItem(
            id: "\(spaceID)!\(id)",
            name: name,
            kind: .folder,
            etag: "etag-\(id)",
            size: 0,
            webDavURL: nil,
            parentDriveID: spaceID,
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

    private func assertOnlyContractedWritePaths(_ requests: [URLRequest], file: StaticString = #filePath, line: UInt = #line) {
        for request in requests {
            let path = request.url?.path ?? ""
            XCTAssertTrue(
                path.hasPrefix("/atum/drive-write/v1/"),
                "Write request hit non-contracted path \(path) (\(request.httpMethod ?? ""))",
                file: file,
                line: line
            )
            XCTAssertFalse(path.hasPrefix("/dav/spaces/"), "Stock DAV write forbidden: \(path)", file: file, line: line)
            XCTAssertFalse(path.hasPrefix("/data/"), "Stock /data/ write forbidden: \(path)", file: file, line: line)
        }
    }

    private func operationJSON(
        key: String,
        kind: String,
        version: Int = 1,
        state: String,
        phase: String,
        sealed: Bool = false,
        transfer: [String: Any]? = nil,
        receipt: [String: Any]? = nil,
        current: [String: Any]? = nil,
        reason: String? = nil,
        retryAfterSeconds: Int? = nil,
        resume: String? = nil
    ) -> Data {
        let obj: [String: Any] = [
            "schemaVersion": 1,
            "operationKey": key,
            "kind": kind,
            "version": version,
            "state": state,
            "phase": phase,
            "sealed": sealed,
            "transfer": transfer ?? NSNull(),
            "receipt": receipt ?? NSNull(),
            "current": current ?? NSNull(),
            "reason": reason ?? NSNull(),
            "retryAfterSeconds": retryAfterSeconds ?? NSNull(),
            "resume": resume ?? NSNull(),
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    private func refusalJSON(status: Int, reason: String) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "error": "drive_write_\(status)",
            "reason": reason,
        ])
    }

    private func folderReceipt(
        id: String = "1284d238-aa92-42ce-bdc4-0b0000009157$aaaaaaaa-0000-4000-8000-00000000000a!44444444-4444-4444-8444-444444444444",
        parentID: String? = nil
    ) -> [String: Any] {
        [
            "id": id,
            "parentIdAtCreation": parentID ?? rootNodeID,
            "createdAt": "2026-12-13T18:05:15Z",
        ]
    }

    private func fileReceipt(
        id: String = "1284d238-aa92-42ce-bdc4-0b0000009157$aaaaaaaa-0000-4000-8000-00000000000a!22222222-2222-4222-8222-222222222222",
        parentID: String? = nil,
        size: Int,
        checksum: String
    ) -> [String: Any] {
        [
            "id": id,
            "parentIdAtCreation": parentID ?? rootNodeID,
            "size": size,
            "checksum": checksum,
            "publishedAt": "2026-12-13T18:05:12Z",
        ]
    }

    private func currentObservation(
        name: String,
        parentID: String? = nil,
        etag: String = #""etag-1""#,
        size: Int = 0,
        sameContent: Bool? = true
    ) -> [String: Any] {
        [
            "present": true,
            "inTrash": false,
            "name": name,
            "parentId": parentID ?? rootNodeID,
            "etag": etag,
            "size": size,
            "sameContentAsReceipt": sameContent ?? NSNull(),
        ]
    }

    private func transferURL(for key: String) -> URL {
        URL(string: "https://drive.atum.test/atum/drive-write/v1/operations/\(key)/transfer")!
    }

    // MARK: - 1. Contracted `/operations` Folder & Template Creation

    func testCreateFolderOperationsWireContractAnd401SingleFlightRefresh() async throws {
        let auth = DriveWriteTestAuth()
        let client = try makeClient(auth: auth)
        let opKey = "33333333-3333-4333-8333-333333333333"

        DriveWriteTestProtocol.state.handler = { request in
            self.assertNoForbiddenHeaders(request)
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" {
                return .init(status: 401, headers: ["X-Atum-Drive-Denial": "expired"])
            }
            let body = try! JSONSerialization.jsonObject(with: DriveWriteTestProtocol.body(of: request)) as! [String: Any]
            XCTAssertEqual(body["kind"] as? String, "folder")
            XCTAssertEqual(body["parentId"] as? String, self.subfolderNodeID)
            XCTAssertEqual(body["name"] as? String, "Specs & Plans")
            XCTAssertEqual(body["onConflict"] as? String, "fail")
            return .init(
                status: 201,
                body: self.operationJSON(
                    key: opKey,
                    kind: "folder",
                    version: 4,
                    state: "committed",
                    phase: "committed",
                    receipt: self.folderReceipt(parentID: self.subfolderNodeID),
                    current: self.currentObservation(name: "Specs & Plans", parentID: self.subfolderNodeID, etag: #""folder-etag""#, sameContent: nil)
                )
            )
        }

        let created = try await client.createFolder(
            driveID: spaceID,
            parentID: subfolderNodeID,
            parentPath: ["Project Notes"],
            name: "Specs & Plans",
            operationKey: opKey
        )

        XCTAssertEqual(auth.forces, [false, true])
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 2)
        assertOnlyContractedWritePaths(DriveWriteTestProtocol.state.requests)
        let finalRequest = try XCTUnwrap(DriveWriteTestProtocol.state.requests.last)
        XCTAssertEqual(finalRequest.httpMethod, "POST")
        XCTAssertEqual(finalRequest.url?.path, "/atum/drive-write/v1/operations")
        XCTAssertEqual(finalRequest.value(forHTTPHeaderField: "Atum-Operation-Key"), opKey)
        XCTAssertEqual(finalRequest.value(forHTTPHeaderField: "Authorization"), "Bearer token-refreshed")
        XCTAssertEqual(created.kind, .folder)
        XCTAssertEqual(created.name, "Specs & Plans")
        XCTAssertEqual(created.operationKey, opKey)
        XCTAssertEqual(created.parentIDAtCreation, subfolderNodeID)
        XCTAssertEqual(created.etag, #""folder-etag""#)
    }

    func testNativeDomainClientSharesSingleFlight401RefreshForContractedWrites() async throws {
        let auth = DriveWriteTestAuth()
        let domain = NativeDomainClient(
            testAuthorization: { force in try auth.token(forceRefresh: force) },
            protocolClasses: [DriveWriteTestProtocol.self]
        )
        let client = try DriveClient(
            serverURL: URL(string: "https://drive.atum.test")!,
            domainClient: domain,
            protocolClasses: [DriveWriteTestProtocol.self],
            settlementPollDelayNanoseconds: 1_000_000
        )
        let opKey = "11111111-1111-4111-8111-111111111111"
        DriveWriteTestProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" {
                return .init(status: 401)
            }
            return .init(
                status: 201,
                body: self.operationJSON(
                    key: opKey,
                    kind: "folder",
                    state: "committed",
                    phase: "committed",
                    receipt: self.folderReceipt(),
                    current: self.currentObservation(name: "Shared", sameContent: nil)
                )
            )
        }
        let created = try await client.createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, parentPath: [], name: "Shared", operationKey: opKey)
        XCTAssertEqual(created.name, "Shared")
        XCTAssertEqual(auth.forces, [false, true])
        XCTAssertEqual(
            DriveWriteTestProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer token-1", "Bearer token-refreshed"]
        )
        assertOnlyContractedWritePaths(DriveWriteTestProtocol.state.requests)
    }

    func testCreateFolderSettles202DispatchedViaGetAndRefusesMismatchedParentReceipt() async throws {
        let client = try makeClient()
        let opKey = "22222222-2222-4222-8222-222222222222"
        var getCount = 0
        DriveWriteTestProtocol.state.handler = { request in
            if request.httpMethod == "POST" {
                return .init(
                    status: 202,
                    body: self.operationJSON(key: opKey, kind: "folder", version: 2, state: "pending", phase: "dispatched")
                )
            }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/atum/drive-write/v1/operations/\(opKey)")
            getCount += 1
            if getCount == 1 {
                return .init(
                    status: 200,
                    body: self.operationJSON(key: opKey, kind: "folder", version: 2, state: "pending", phase: "dispatched")
                )
            }
            return .init(
                status: 200,
                body: self.operationJSON(
                    key: opKey,
                    kind: "folder",
                    version: 3,
                    state: "committed",
                    phase: "committed",
                    receipt: self.folderReceipt(),
                    current: self.currentObservation(name: "AsyncFolder", sameContent: nil)
                )
            )
        }
        let created = try await client.createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, name: "AsyncFolder", operationKey: opKey)
        XCTAssertEqual(created.name, "AsyncFolder")
        XCTAssertEqual(getCount, 2)

        // Proof with wrong parentIdAtCreation must fail closed (never accepted as relocated!).
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in
            .init(
                status: 201,
                body: self.operationJSON(
                    key: opKey,
                    kind: "folder",
                    state: "committed",
                    phase: "committed",
                    receipt: self.folderReceipt(parentID: self.subfolderNodeID)
                )
            )
        }
        do {
            _ = try await client.createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, name: "BadParent", operationKey: opKey)
            XCTFail("Mismatched parentIdAtCreation in receipt must fail closed")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }

    func testCreateFolderRefusalMappingRedirectRefusalTeamSpaceBlockAndRepeated401() async throws {
        let cases: [(DriveWriteTestProtocol.Reply, DriveWriteFailure)] = [
            (.init(status: 409, body: refusalJSON(status: 409, reason: "name_taken")), .alreadyExists),
            (.init(status: 400, body: refusalJSON(status: 400, reason: "invalid_name")), .invalidName),
            (.init(status: 507, body: refusalJSON(status: 507, reason: "quota_exceeded")), .storageFull),
            (.init(status: 403, headers: ["X-Atum-Drive-Denial": "rollout_withdrawn"], body: refusalJSON(status: 403, reason: "rollout_withdrawn")), .denied(.rolloutWithdrawn)),
            (.init(status: 403, headers: ["X-Atum-Drive-Denial": "not_owner"], body: refusalJSON(status: 403, reason: "not_owner")), .denied(.notOwner)),
            (.init(status: 404, body: refusalJSON(status: 404, reason: "stale_parent")), .parentNotFound),
            (.init(status: 429, headers: ["Retry-After": "30"], body: refusalJSON(status: 429, reason: "too_many_uploads")), .rateLimited(retryAfter: 30)),
            (.init(status: 503, headers: ["Retry-After": "10"], body: refusalJSON(status: 503, reason: "drive_write_starting")), .serviceUnavailable(retryAfter: 10)),
            (.init(redirect: URL(string: "https://evil.example/atum/drive-write/v1/operations")!), .redirectRefused),
        ]
        for (reply, expected) in cases {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { _ in reply }
            do {
                _ = try await makeClient().createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, name: "Docs")
                XCTFail("Expected failure \(expected)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, expected)
            }
        }

        // Team Space / foreign parentId rejected BEFORE wire!
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in
            XCTFail("Foreign/Team Space parentId must never hit the wire")
            return .init(status: 500)
        }
        do {
            _ = try await makeClient().createFolder(
                driveID: spaceID,
                parentID: "\(teamSpaceID)!dddddddd-0000-4000-8000-00000000000d",
                name: "TeamFolder"
            )
            XCTFail("Team Space parentId must be refused")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .denied(.notOwner))
        }
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)

        // Repeated 401 refreshes once and throws .unauthenticated.
        DriveWriteTestProtocol.state.reset()
        let auth = DriveWriteTestAuth()
        DriveWriteTestProtocol.state.handler = { _ in .init(status: 401) }
        do {
            _ = try await makeClient(auth: auth).createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, name: "Docs")
            XCTFail("Expected unauthenticated")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .unauthenticated)
        }
        XCTAssertEqual(auth.forces, [false, true])
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 2)
    }

    func testCreateFolderAndDocumentRejectInvalidAndWorkspaceExcludedNamesBeforeWire() async throws {
        DriveWriteTestProtocol.state.handler = { _ in
            XCTFail("Invalid name or path must never hit the wire")
            return .init(status: 500)
        }
        let client = try makeClient()

        for raw in ["", "   ", "\t", "\n"] {
            do {
                _ = try await client.createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, name: raw)
                XCTFail("Empty name should fail: \(raw.debugDescription)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .emptyName)
            }
        }

        let invalidNames = [
            ".", "..", ".env", ".DS_Store", "trailing.", "a/b", "a\\b", "bad\u{0000}name",
            "line\nbreak", "bell\u{0007}", "bad:name", "bad?name", "CON", "nul.txt",
            "node_modules", "secret.pem", "app.sqlite", "cache-wal",
            String(repeating: "a", count: 256),
        ]
        for raw in invalidNames {
            do {
                _ = try await client.createFolder(driveID: spaceID, parentID: DrivePage.rootParentID, name: raw)
                XCTFail("Invalid/excluded name should fail: \(raw.debugDescription)")
            } catch let failure as DriveWriteFailure {
                XCTAssertEqual(failure, .invalidName, raw)
            }
        }

        for badParent in [[".."], ["ok", "."], ["a/b"], [""], ["bad\\seg"], ["ok", "x\u{0000}y"]] {
            do {
                _ = try await client.createDocument(
                    driveID: spaceID,
                    parentID: DrivePage.rootParentID,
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

    func testCreateDocumentAndSpreadsheetVerifyFrozenTemplateReceiptsAndRejectMismatchedProof() async throws {
        let client = try makeClient()
        let docKey = "44444444-4444-4444-8444-444444444444"
        let sheetKey = "55555555-5555-4555-8555-555555555555"

        DriveWriteTestProtocol.state.handler = { request in
            self.assertNoForbiddenHeaders(request)
            let body = try! JSONSerialization.jsonObject(with: DriveWriteTestProtocol.body(of: request)) as! [String: Any]
            let kind = body["kind"] as! String
            let opKey = request.value(forHTTPHeaderField: "Atum-Operation-Key")!
            if kind == "document" {
                XCTAssertEqual(body["name"] as? String, "Meeting Notes.md")
                XCTAssertEqual(body["onConflict"] as? String, "fail")
                return .init(
                    status: 201,
                    body: self.operationJSON(
                        key: opKey,
                        kind: "document",
                        state: "committed",
                        phase: "committed",
                        receipt: self.fileReceipt(
                            parentID: self.subfolderNodeID,
                            size: 1,
                            checksum: DriveWriteContract.documentTemplate.checksum
                        ),
                        current: self.currentObservation(name: "Meeting Notes.md", parentID: self.subfolderNodeID, etag: #""doc-etag""#, size: 1)
                    )
                )
            }
            XCTAssertEqual(kind, "spreadsheet")
            XCTAssertEqual(body["name"] as? String, "Budget.csv")
            return .init(
                status: 201,
                body: self.operationJSON(
                    key: opKey,
                    kind: "spreadsheet",
                    state: "committed",
                    phase: "committed",
                    receipt: self.fileReceipt(
                        size: 2,
                        checksum: DriveWriteContract.spreadsheetTemplate.checksum
                    ),
                    current: self.currentObservation(name: "Budget.csv", etag: #""sheet-etag""#, size: 2)
                )
            )
        }

        let doc = try await client.createDocument(
            driveID: spaceID,
            parentID: subfolderNodeID,
            parentPath: ["Notes"],
            name: "Meeting Notes",
            kind: .document,
            operationKey: docKey
        )
        XCTAssertEqual(doc.name, "Meeting Notes.md")
        XCTAssertEqual(doc.size, 1)
        XCTAssertEqual(doc.checksum, DriveWriteContract.documentTemplate.checksum)
        XCTAssertEqual(doc.contentType, "text/markdown")

        let sheet = try await client.createDocument(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            parentPath: [],
            name: "Budget.csv",
            kind: .spreadsheet,
            operationKey: sheetKey
        )
        XCTAssertEqual(sheet.name, "Budget.csv")
        XCTAssertEqual(sheet.size, 2)
        XCTAssertEqual(sheet.checksum, DriveWriteContract.spreadsheetTemplate.checksum)
        assertOnlyContractedWritePaths(DriveWriteTestProtocol.state.requests)

        // Wrong checksum in document receipt must fail closed!
        DriveWriteTestProtocol.state.handler = { _ in
            .init(
                status: 201,
                body: self.operationJSON(
                    key: docKey,
                    kind: "document",
                    state: "committed",
                    phase: "committed",
                    receipt: self.fileReceipt(size: 1, checksum: "sha1 0000000000000000000000000000000000000000")
                )
            )
        }
        do {
            _ = try await client.createDocument(driveID: spaceID, parentID: DrivePage.rootParentID, name: "Tampered", kind: .document, operationKey: docKey)
            XCTFail("Mismatched template checksum in receipt must be rejected")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }

        // Receipt carrying forbidden `etag` must be rejected!
        DriveWriteTestProtocol.state.handler = { _ in
            var badReceipt = self.fileReceipt(size: 1, checksum: DriveWriteContract.documentTemplate.checksum)
            badReceipt["etag"] = #""forbidden-in-receipt""#
            return .init(
                status: 201,
                body: self.operationJSON(key: docKey, kind: "document", state: "committed", phase: "committed", receipt: badReceipt)
            )
        }
        do {
            _ = try await client.createDocument(driveID: spaceID, parentID: DrivePage.rootParentID, name: "BadReceipt", kind: .document, operationKey: docKey)
            XCTFail("Receipt with etag must be rejected")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }

    // MARK: - 2. Contracted `/operations/{key}/transfer` Upload, Resync, Settlement & Cancel

    func testContractedUploadPostPatch409Resync401RefreshAndProofSettlement() async throws {
        let payload = Data("abcdef".utf8)
        let checksum = DriveWriteContract.sha1Checksum(of: payload)
        let fileURL = try makeTempFile(name: "sample.txt", contents: payload)
        let auth = DriveWriteTestAuth()
        let client = try makeClient(auth: auth, chunkSize: 3)
        let opKey = "11111111-1111-4111-8111-111111111111"
        let expectedTransferURL = transferURL(for: opKey)

        let lock = NSLock()
        var uploadedBytes = Data()
        var injected401Once = false
        var injectedOffsetConflictOnce = false
        var settlementReads = 0

        DriveWriteTestProtocol.state.handler = { request in
            self.assertNoForbiddenHeaders(request)
            let path = request.url?.path ?? ""
            switch (request.httpMethod, path) {
            case ("POST", "/atum/drive-write/v1/operations"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Operation-Key"), opKey)
                let body = try! JSONSerialization.jsonObject(with: DriveWriteTestProtocol.body(of: request)) as! [String: Any]
                XCTAssertEqual(body["kind"] as? String, "upload")
                XCTAssertEqual(body["parentId"] as? String, self.subfolderNodeID)
                XCTAssertEqual(body["name"] as? String, "sample.txt")
                XCTAssertEqual(body["byteLength"] as? Int, 6)
                XCTAssertEqual(body["mediaType"] as? String, "text/plain")
                XCTAssertEqual(body["onConflict"] as? String, "keep_both")
                XCTAssertEqual(body["checksum"] as? String, checksum)
                return .init(
                    status: 201,
                    body: self.operationJSON(
                        key: opKey,
                        kind: "upload",
                        version: 3,
                        state: "pending",
                        phase: "uploading",
                        transfer: ["offset": 0, "length": 6, "expiresAt": "2026-12-14T18:00:00Z"]
                    )
                )

            case ("PATCH", "/atum/drive-write/v1/operations/\(opKey)/transfer"):
                XCTAssertEqual(request.value(forHTTPHeaderField: "Tus-Resumable"), "1.0.0")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/offset+octet-stream")
                let body = DriveWriteTestProtocol.body(of: request)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Length"), String(body.count))
                let sentOffset = Int(request.value(forHTTPHeaderField: "Upload-Offset") ?? "-1") ?? -1
                return lock.withLock {
                    if sentOffset == 0 && !injected401Once {
                        injected401Once = true
                        return .init(status: 401, headers: ["X-Atum-Drive-Denial": "expired"])
                    }
                    if sentOffset == 3 && !injectedOffsetConflictOnce {
                        injectedOffsetConflictOnce = true
                        return .init(
                            status: 409,
                            headers: ["X-Atum-Drive-Denial": "invalid_chunk", "Upload-Offset": "3"],
                            body: self.refusalJSON(status: 409, reason: "invalid_chunk")
                        )
                    }
                    guard sentOffset == uploadedBytes.count else {
                        return .init(status: 409, body: self.refusalJSON(status: 409, reason: "invalid_chunk"))
                    }
                    uploadedBytes.append(body)
                    return .init(
                        status: 204,
                        headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": String(uploadedBytes.count)]
                    )
                }

            case ("GET", "/atum/drive-write/v1/operations/\(opKey)"):
                return lock.withLock {
                    if uploadedBytes.count < 6 {
                        return .init(
                            status: 200,
                            body: self.operationJSON(
                                key: opKey,
                                kind: "upload",
                                version: 4,
                                state: "pending",
                                phase: "uploading",
                                transfer: ["offset": uploadedBytes.count, "length": 6, "expiresAt": "2026-12-14T18:00:00Z"]
                            )
                        )
                    }
                    settlementReads += 1
                    if settlementReads == 1 {
                        return .init(
                            status: 200,
                            body: self.operationJSON(key: opKey, kind: "upload", version: 5, state: "pending", phase: "finalizing")
                        )
                    }
                    return .init(
                        status: 200,
                        body: self.operationJSON(
                            key: opKey,
                            kind: "upload",
                            version: 6,
                            state: "committed",
                            phase: "committed",
                            receipt: self.fileReceipt(parentID: self.subfolderNodeID, size: 6, checksum: checksum),
                            current: self.currentObservation(name: "sample (2).txt", parentID: self.subfolderNodeID, etag: #""final-etag""#, size: 6)
                        )
                    )
                }

            default:
                XCTFail("Unexpected request \(request.httpMethod ?? "") \(path)")
                return .init(status: 500)
            }
        }

        var acceptedKey: String?
        var acceptedURL: URL?
        let progressRecorder = ProgressLog()
        let receipt = try await client.uploadFile(
            driveID: spaceID,
            parentID: subfolderNodeID,
            parentPath: ["nested"],
            fileURL: fileURL,
            fileName: "sample.txt",
            contentType: "text/plain",
            operationKey: opKey,
            resumeExistingOperation: false,
            onOperationAccepted: { key, url in
                acceptedKey = key
                acceptedURL = url
            },
            progress: { sent, total in progressRecorder.append((sent, total)) }
        )

        XCTAssertEqual(acceptedKey, opKey)
        XCTAssertEqual(acceptedURL, expectedTransferURL)
        XCTAssertEqual(receipt.operationKey, opKey)
        XCTAssertEqual(receipt.bytesUploaded, 6)
        XCTAssertEqual(receipt.checksum, checksum)
        XCTAssertEqual(receipt.fileName, "sample (2).txt", "server-chosen keep_both suffix preserved")
        XCTAssertEqual(receipt.parentIDAtCreation, subfolderNodeID)
        XCTAssertEqual(receipt.etag, #""final-etag""#)
        XCTAssertEqual(uploadedBytes, payload)
        XCTAssertTrue(auth.forces.contains(true))
        assertOnlyContractedWritePaths(DriveWriteTestProtocol.state.requests)
        XCTAssertEqual(progressRecorder.values.first?.0, 0)
        XCTAssertEqual(progressRecorder.values.last?.0, 6)
        XCTAssertEqual(progressRecorder.values.last?.1, 6)
    }

    func testUploadResumeReconcilesViaGetHandlesRepostSealedUpgradeAndCancelDelete() async throws {
        let payload = Data("abcdef".utf8)
        let checksum = DriveWriteContract.sha1Checksum(of: payload)
        let fileURL = try makeTempFile(name: "resume.txt", contents: payload)
        let client = try makeClient(chunkSize: 3)
        let opKey = "66666666-6666-4666-8666-666666666666"

        // Case A: Resume when server already upgraded sealed_unknown -> committed -> returns receipt with 0 PATCHes!
        DriveWriteTestProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/atum/drive-write/v1/operations/\(opKey)")
            return .init(
                status: 200,
                body: self.operationJSON(
                    key: opKey,
                    kind: "upload",
                    version: 8,
                    state: "committed",
                    phase: "committed",
                    receipt: self.fileReceipt(size: 6, checksum: checksum),
                    current: self.currentObservation(name: "resume.txt", size: 6)
                )
            )
        }
        let upgraded = try await client.uploadFile(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            fileURL: fileURL,
            fileName: "resume.txt",
            contentType: "text/plain",
            operationKey: opKey,
            resumeExistingOperation: true
        )
        XCTAssertEqual(upgraded.bytesUploaded, 6)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["GET"])

        // Case B: Resume when server returns `sealed_unknown` -> throws .publicationUnconfirmed, sends 0 PATCH/POST!
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return .init(
                status: 200,
                body: self.operationJSON(
                    key: opKey,
                    kind: "upload",
                    version: 6,
                    state: "unknown",
                    phase: "unknown",
                    sealed: true,
                    reason: "deadline_elapsed"
                )
            )
        }
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentID: DrivePage.rootParentID,
                fileURL: fileURL,
                fileName: "resume.txt",
                contentType: "text/plain",
                operationKey: opKey,
                resumeExistingOperation: true
            )
            XCTFail("Sealed unknown must fail closed with .publicationUnconfirmed")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .publicationUnconfirmed)
        }
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["GET"])

        // Case C: Resume when GET returns `pending / opened` with `resume: "repost"` -> replays POST with SAME key!
        DriveWriteTestProtocol.state.reset()
        var patched = Data()
        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "GET":
                if patched.count == 6 {
                    return .init(
                        status: 200,
                        body: self.operationJSON(
                            key: opKey,
                            kind: "upload",
                            version: 6,
                            state: "committed",
                            phase: "committed",
                            receipt: self.fileReceipt(size: 6, checksum: checksum)
                        )
                    )
                }
                return .init(
                    status: 200,
                    body: self.operationJSON(key: opKey, kind: "upload", version: 1, state: "pending", phase: "opened", resume: "repost")
                )
            case "POST":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Operation-Key"), opKey)
                return .init(
                    status: 200,
                    body: self.operationJSON(
                        key: opKey,
                        kind: "upload",
                        version: 3,
                        state: "pending",
                        phase: "uploading",
                        transfer: ["offset": 3, "length": 6, "expiresAt": "2026-12-14T18:00:00Z"]
                    )
                )
            case "PATCH":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Upload-Offset"), "3")
                patched = Data("abc".utf8) + DriveWriteTestProtocol.body(of: request)
                return .init(status: 204, headers: ["Tus-Resumable": "1.0.0", "Upload-Offset": "6"])
            default:
                return .init(status: 500)
            }
        }
        let reposted = try await client.uploadFile(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            fileURL: fileURL,
            fileName: "resume.txt",
            contentType: "text/plain",
            operationKey: opKey,
            resumeExistingOperation: true
        )
        XCTAssertEqual(reposted.bytesUploaded, 6)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["GET", "POST", "PATCH", "GET"])

        // Case D: cancelOperation sends DELETE /atum/drive-write/v1/operations/{key} (even if finalizing returns 200 doc).
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/atum/drive-write/v1/operations/\(opKey)")
            return .init(
                status: 200,
                body: self.operationJSON(key: opKey, kind: "upload", version: 5, state: "pending", phase: "finalizing")
            )
        }
        let cancelDoc = try await client.cancelOperation(operationKey: opKey)
        XCTAssertEqual(cancelDoc?.phase, .finalizing)
    }

    func testUploadRejectsZeroLengthAndOversizedFilesBeforeWireAndMaps507Quota() async throws {
        let client = try makeClient(chunkSize: 3)

        // Zero-byte file rejected BEFORE wire per `operation-upload-zero-length.request.json`.
        DriveWriteTestProtocol.state.handler = { _ in
            XCTFail("Zero-length upload must never hit the wire")
            return .init(status: 500)
        }
        let emptyFile = try makeTempFile(name: "empty.txt", contents: Data())
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentID: DrivePage.rootParentID,
                fileURL: emptyFile,
                fileName: "empty.txt",
                contentType: "text/plain"
            )
            XCTFail("Zero-length upload must throw .invalidRequest")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .invalidRequest)
        }
        XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)

        // 507 quota_exceeded maps to .storageFull.
        let fileURL = try makeTempFile(name: "big.bin", contents: Data(repeating: 7, count: 9))
        DriveWriteTestProtocol.state.handler = { _ in
            .init(status: 507, body: self.refusalJSON(status: 507, reason: "quota_exceeded"))
        }
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentID: DrivePage.rootParentID,
                fileURL: fileURL,
                fileName: "big.bin",
                contentType: "application/octet-stream"
            )
            XCTFail("507 must throw .storageFull")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .storageFull)
        }
    }

    func testOperationTransferURLValidatorRejectsLegacyDataAndDavPaths() {
        let origin = URL(string: "https://drive.atum.test")!
        let validKey = "11111111-1111-4111-8111-111111111111"
        XCTAssertTrue(
            DrivePathValidation.isVerifiedOperationTransferURL(
                URL(string: "https://drive.atum.test/atum/drive-write/v1/operations/\(validKey)/transfer")!,
                matchingOrigin: origin
            )
        )
        let forbidden = [
            "https://drive.atum.test/data/fixture-1",
            "https://drive.atum.test/dav/spaces/\(spaceID)/existing.txt",
            "https://evil.example/atum/drive-write/v1/operations/\(validKey)/transfer",
            "http://drive.atum.test/atum/drive-write/v1/operations/\(validKey)/transfer",
            "https://drive.atum.test/atum/drive-write/v1/operations/not-a-uuid/transfer",
            "https://drive.atum.test/atum/drive-write/v1/operations/\(validKey)/transfer?extra=1",
            "https://drive.atum.test/atum/drive-write/v1/operations/\(validKey)/transfer#frag",
            "https://drive.atum.test/atum/drive-write/v1/operations/../capability",
        ]
        for raw in forbidden {
            XCTAssertFalse(
                DrivePathValidation.isVerifiedOperationTransferURL(URL(string: raw)!, matchingOrigin: origin),
                raw
            )
        }
    }

    // MARK: - 3. DriveFeatureModel Operations, Queue, Sealed Upgrade, 429 & Rollout Withdrawn

    func testCreateFolderAndDocumentWithCollisionSuffixingAndAutomaticRefresh() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let existingFolder = try makeFolderItem(id: "f1", name: "Untitled folder")
        let existingFolder2 = try makeFolderItem(id: "f2", name: "Untitled folder 2")
        let existingDoc = try makeFileItem(id: "d1", name: "Untitled document.md")

        let initialRoot = try DrivePage(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            items: [existingFolder, existingFolder2, existingDoc]
        )
        let afterFolder = try DrivePage(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            items: [existingFolder, existingFolder2, try makeFolderItem(id: "f3", name: "Untitled folder 3"), existingDoc]
        )
        let afterDoc = try DrivePage(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            items: [existingFolder, existingFolder2, try makeFolderItem(id: "f3", name: "Untitled folder 3"), existingDoc, try makeFileItem(id: "d2", name: "Untitled document 2.md", size: 1)]
        )

        let reader = FakeDriveReadWriteClient(rootPages: [initialRoot, afterFolder, afterDoc])
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        XCTAssertTrue(model.canWrite)

        let createdFolder = try await model.createFolder(named: "Untitled folder", deduplicateOnCollision: true)
        XCTAssertEqual(createdFolder.name, "Untitled folder 3")
        XCTAssertEqual(reader.createdFolders.map(\.name), ["Untitled folder 3"])
        XCTAssertTrue(model.directory(parentID: DrivePage.rootParentID).items.contains(where: { $0.name == "Untitled folder 3" }))

        let createdDoc = try await model.createDocument(named: "Untitled document", kind: .document, deduplicateOnCollision: true)
        XCTAssertEqual(createdDoc.name, "Untitled document 2.md")
        XCTAssertEqual(reader.createdDocs.map(\.name), ["Untitled document 2.md"])
    }

    func testUploadQueueEnqueueProgressCompleteAndReloadsDestinationFolder() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let sourceDir = try makeScratchDir("source")
        let sourceFile = sourceDir.appendingPathComponent("scan.pdf")
        try Data("hello-world!".utf8).write(to: sourceFile)

        let nestedID = subfolderNodeID
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        reader.childPages[nestedID] = [
            try DrivePage(driveID: spaceID, parentID: nestedID, items: [
                try makeFileItem(id: "uploaded-1", name: "scan.pdf", parentID: nestedID, parentPath: ["Invoices", "2026"], size: 12),
            ]),
        ]
        var seenBytesSent = [Int64]()
        reader.uploadHandler = { driveID, parentID, parentPath, fileURL, fileName, contentType, opKey, resume, onAccepted, progress, _ in
            XCTAssertEqual(driveID, self.spaceID)
            XCTAssertEqual(parentID, nestedID)
            XCTAssertEqual(parentPath, ["Invoices", "2026"])
            XCTAssertFalse(resume)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            let loc = self.transferURL(for: opKey)
            try onAccepted(opKey, loc)
            progress(6, 12)
            seenBytesSent.append(6)
            progress(12, 12)
            seenBytesSent.append(12)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 12,
                uploadLocation: loc,
                provisionalFileID: "\(self.spaceID)!uploaded-1"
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

        let queued = try model.enqueueUpload(fileURL: sourceFile, fileName: "scan.pdf", contentType: "application/pdf")
        XCTAssertNotEqual(queued.stagedURL, sourceFile)
        await model.waitForUploads()

        let finished = try XCTUnwrap(model.uploads.first(where: { $0.id == queued.id }))
        XCTAssertEqual(finished.state, .completed)
        XCTAssertEqual(finished.bytesSent, 12)
        XCTAssertEqual(seenBytesSent, [6, 12])
        XCTAssertFalse(FileManager.default.fileExists(atPath: queued.stagedURL.path))
        XCTAssertEqual(model.directory(parentID: nestedID).items.map(\.name), ["scan.pdf"])
    }

    func testSealedUnknownNeverAutoRetriesAndUpgradesToCommittedOnManualRetry() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-sealed")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var calls = 0
        var seenKeys = [String]()
        var seenResumeFlags = [Bool]()

        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, resume, onAccepted, progress, _ in
            calls += 1
            seenKeys.append(opKey)
            seenResumeFlags.append(resume)
            if calls == 1 {
                try onAccepted(opKey, self.transferURL(for: opKey))
                progress(4, 4)
                throw DriveWriteFailure.publicationUnconfirmed
            }
            // Manual retry reconciles via same key and upgrades sealed_unknown -> committed!
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 4,
                uploadLocation: self.transferURL(for: opKey),
                provisionalFileID: "\(self.spaceID)!upgraded-1"
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(data: Data("data".utf8), fileName: "sealed.bin", contentType: "application/octet-stream")
        await model.waitForUploads()

        let sealedRow = try XCTUnwrap(model.uploads.first)
        XCTAssertEqual(sealedRow.state, .failed(.publicationUnconfirmed))
        XCTAssertTrue(sealedRow.isSealedUnknown)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sealedRow.stagedURL.path))
        XCTAssertGreaterThanOrEqual(reader.rootCalls, 2, "sealed_unknown must re-list folder")

        // Automatic network recovery MUST NOT auto-retry a sealed_unknown row!
        await model.networkRecovered()
        await model.waitForUploads()
        XCTAssertEqual(calls, 1, "sealed_unknown must never auto-retry")

        // User-tapped Retry keeps the EXACT same operationKey with resumeExistingOperation = true.
        model.retryUpload(id: item.id)
        await model.waitForUploads()

        XCTAssertEqual(calls, 2)
        XCTAssertEqual(seenKeys[0], seenKeys[1], "manual retry of sealed_unknown must reconcile the same key")
        XCTAssertEqual(seenResumeFlags, [false, true])
        XCTAssertEqual(model.uploads.first?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sealedRow.stagedURL.path))
    }

    func testTooManyUploads429KeepsRowQueuedAndAutomaticallyResumes() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-429")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attempts = 0

        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, _, onAccepted, progress, _ in
            attempts += 1
            if attempts == 1 {
                throw DriveWriteFailure.rateLimited(retryAfter: 10)
            }
            try onAccepted(opKey, self.transferURL(for: opKey))
            progress(5, 5)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 5,
                uploadLocation: self.transferURL(for: opKey)
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.uploadRateLimitDelayOverride = 0.02
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        _ = try model.enqueueUpload(data: Data("hello".utf8), fileName: "queued.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .queued, "429 too_many_uploads must keep row in .queued (uploadQueued)")

        try await waitForScheduledUploads(model) { attempts >= 2 }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(model.uploads.first?.state, .completed)
    }

    func testTerminalFailureRetryMintsNewOperationKeyWhileTransientFailureKeepsSameKey() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-keys")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var keys = [String]()
        var resumes = [Bool]()
        var attempt = 0

        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, resume, onAccepted, progress, _ in
            attempt += 1
            keys.append(opKey)
            resumes.append(resume)
            if attempt == 1 {
                try onAccepted(opKey, self.transferURL(for: opKey))
                throw DriveWriteFailure.serviceUnavailable(retryAfter: 5)
            }
            if attempt == 2 {
                // Definitive terminal server conflict -> next retry must mint a NEW operation key.
                throw DriveWriteFailure.alreadyExists
            }
            try onAccepted(opKey, self.transferURL(for: opKey))
            progress(4, 4)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 4,
                uploadLocation: self.transferURL(for: opKey)
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(data: Data("test".utf8), fileName: "k.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.serviceUnavailable(retryAfter: 5)))

        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.alreadyExists))

        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .completed)

        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(keys[0], keys[1], "transient failure keeps same operationKey")
        XCTAssertNotEqual(keys[1], keys[2], "definitive conflict rotates to a fresh operationKey")
        XCTAssertEqual(resumes, [false, true, false])
    }

    func testRolloutWithdrawnFailsClosedWhileDeleteOperationStillCancels() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-withdrawn")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        reader.uploadHandler = { _, _, _, _, _, _, opKey, _, onAccepted, _, _ in
            try onAccepted(opKey, self.transferURL(for: opKey))
            reader.capability = .disabled
            throw DriveWriteFailure.denied(.rolloutWithdrawn)
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(data: Data("rollout".utf8), fileName: "r.txt", contentType: "text/plain")
        await model.waitForUploads()

        XCTAssertEqual(model.writeCapability, .disabled)
        XCTAssertFalse(model.canWrite)
        XCTAssertEqual(model.uploads.first?.state, .failed(.denied(.rolloutWithdrawn)))

        // Even while rollout is off, DELETE /operations/{key} is still served and dispatched!
        await model.cancelUpload(id: item.id)
        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertEqual(reader.cancelledOperationKeys, [item.operationKey])
    }

    func testCancelUploadRemovesStagedFileAndIssuesDeleteOperation() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        let startedGate = UploadGate()

        reader.uploadHandler = { _, _, _, _, _, _, opKey, _, onAccepted, _, _ in
            try onAccepted(opKey, self.transferURL(for: opKey))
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

        let item = try model.enqueueUpload(data: Data("cancel-me".utf8), fileName: "cancel.txt", contentType: "text/plain")
        await startedGate.waitForStart()
        await model.cancelUpload(id: item.id)

        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
        XCTAssertEqual(reader.cancelledOperationKeys, [item.operationKey])
    }

    func testPersistedUploadQueueRestoresOnRelaunchAndNeverLeaksAcrossAccounts() async throws {
        let cacheA = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let failingReader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        var capturedURL: URL?
        failingReader.uploadHandler = { _, _, _, _, _, _, opKey, _, onAccepted, _, _ in
            let loc = self.transferURL(for: opKey)
            capturedURL = loc
            try onAccepted(opKey, loc)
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

        // Relaunch with Account A restores persisted upload with operationKey and transfer handle.
        let restoredA = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        restoredA.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .offline) },
            connect: { LiveDriveAccess(cache: cacheA, state: .offline) }
        )
        XCTAssertEqual(restoredA.uploads.count, 1)
        XCTAssertEqual(restoredA.uploads.first?.id, queued.id)
        XCTAssertEqual(restoredA.uploads.first?.operationKey, queued.operationKey)
        XCTAssertEqual(restoredA.uploads.first?.resumeLocation, capturedURL)
        XCTAssertTrue(restoredA.uploads.first?.hasServerOperation == true)
        XCTAssertEqual(restoredA.uploads.first?.state, .failed(.offline))
    }

    func testWithdrawCancelsInFlightUploadsDeletesEveryStagedFileAndClearsState() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads")
        let reader = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])]
        )
        let gate = UploadGate()
        var wasCancelled = false

        reader.uploadHandler = { _, _, _, _, _, _, opKey, _, onAccepted, _, _ in
            try onAccepted(opKey, self.transferURL(for: opKey))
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

        await model.withdraw(reason: .signOut)
        await gate.waitForCancel()

        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.stagedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.stagedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.stagedURL.deletingLastPathComponent().path))
        XCTAssertTrue(wasCancelled)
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
                XCTAssertFalse(template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale).\(key.rawValue)")
                XCTAssertEqual(template, template.precomposedStringWithCanonicalMapping, "\(locale).\(key.rawValue)")
                XCTAssertTrue(key.exportKey.hasPrefix("src.matrix.mobile-drive-create.copy.copies."), key.exportKey)
                for term in forbiddenJargon {
                    XCTAssertFalse(template.localizedCaseInsensitiveContains(term), "\(locale).\(key.rawValue): \(term)")
                }
                XCTAssertEqual(Set(extractPlaceholders(from: template)), Set(key.placeholders), "\(locale).\(key.rawValue)")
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

        let singlePass = DriveCreatePendingCopy.text(
            .uploadByteProgress,
            locale: "en",
            replacements: ["sent": "{total}", "total": "10 MB"]
        )
        XCTAssertEqual(singlePass, "{total} of 10 MB")
    }

    // MARK: - 5. Regression Invariants (Account Switch, Withdrawal, Journal Rollback, Handle Strip)

    func testP1_4_AccountSwitchDuringLoadRefreshNeverPollutesAccountBCache() async throws {
        let cacheA = try makeCache()
        let cacheB = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-4")

        let secretA = try makeFileItem(id: "secret-a", name: "AccountA-Secret.txt", size: 8)
        let itemB = try makeFileItem(id: "public-b", name: "AccountB-File.txt", size: 8)

        let readerA = FakeDriveReadWriteClient(
            rootPages: [
                try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: []),
                try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [secretA]),
            ]
        )
        let readerB = FakeDriveReadWriteClient(
            rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [itemB])]
        )

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) },
            connect: { LiveDriveAccess(cache: cacheA, state: .active(readerA)) }
        )
        await model.start()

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

        await model.load(parentID: DrivePage.rootParentID, driveID: spaceID)
        XCTAssertTrue(switched)
        XCTAssertEqual(model.directory(parentID: DrivePage.rootParentID).items.map(\.name), ["AccountB-File.txt"])
        let persistedB = try await cacheB.page(parentID: DrivePage.rootParentID)
        XCTAssertEqual(persistedB?.items.map(\.name), ["AccountB-File.txt"])
    }

    func testP1_5_WithdrawDuringBearerLookupOr401RefreshBlocksWriteUploadAndCancelDispatch() async throws {
        // 1. createDocument suspended in initial bearer lookup -> withdraw() -> 0 HTTP requests!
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
            let reader = FakeDriveReadWriteClient(rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])])
            let model = DriveFeatureModel(writer: client, uploadStagingRoot: try makeScratchDir("p1-5-a"))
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
                } catch let failure as DriveWriteFailure { return failure }
                catch { return nil }
            }
            await authGate.waitUntilEntered()
            await model.withdraw(reason: .signOut)
            await authGate.release()

            let failure = await createTask.value
            XCTAssertEqual(failure, .cancelled)
            XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)
        }

        // 2. createDocument gets 401 -> suspended in refresh -> withdraw() -> 0 retry POSTs!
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
            let reader = FakeDriveReadWriteClient(rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])])
            let model = DriveFeatureModel(writer: client, uploadStagingRoot: try makeScratchDir("p1-5-b"))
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
                } catch let failure as DriveWriteFailure { return failure }
                catch { return nil }
            }
            await refreshGate.waitUntilEntered()
            await model.withdraw(reason: .signOut)
            await refreshGate.release()

            let failure = await createTask.value
            XCTAssertEqual(failure, .cancelled)
            XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 1)
        }

        // 3. cancelOperation suspended in bearer lookup -> isCurrent becomes false -> 0 DELETE requests!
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
                _ = try? await client.cancelOperation(
                    operationKey: "11111111-1111-4111-8111-111111111111",
                    isCurrent: { current }
                )
            }
            await authGate.waitUntilEntered()
            current = false
            await authGate.release()
            await cancelTask.value
            XCTAssertTrue(DriveWriteTestProtocol.state.requests.isEmpty)
        }
    }

    func testP1_6_EnqueueUploadRollsBackStagedFileAndThrowsWhenJournalSaveFails() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-6-journal")
        let reader = FakeDriveReadWriteClient(rootPages: [try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])])
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-p1-6",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let store = DriveUploadStagingStore(root: stagingRoot, accountID: "account-p1-6")
        try FileManager.default.createDirectory(at: store.queueURL, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try model.enqueueUpload(data: Data("important".utf8), fileName: "important.txt", contentType: "text/plain")
        )
        XCTAssertTrue(model.uploads.isEmpty)
        let stagedFiles = (try? FileManager.default.contentsOfDirectory(at: store.stagedDirectory, includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(stagedFiles.isEmpty)
    }

    func testP1_6_AuthorizationCancellationDuringUploadNeverStallsQueueAndAllowsRetry() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-p1-6-stall")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var firstAttempts = 0
        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, _, _, _, _ in
            if fileName == "first.txt" {
                firstAttempts += 1
                if firstAttempts == 1 { throw CancellationError() }
            }
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: fileName == "first.txt" ? 5 : 6,
                uploadLocation: self.transferURL(for: opKey)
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

        XCTAssertFalse(model.uploads.contains(where: { $0.state == .uploading }))
        XCTAssertEqual(model.uploads.first(where: { $0.id == first.id })?.state, .failed(.cancelled))
        XCTAssertEqual(model.uploads.first(where: { $0.id == second.id })?.state, .completed)

        model.retryUpload(id: first.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first(where: { $0.id == first.id })?.state, .completed)
    }

    func testR3_JournalRestoreStripsLegacyDataAndForeignOriginLocation() async throws {
        let stagingRoot = try makeScratchDir("uploads-r3-origin")
        let store = DriveUploadStagingStore(root: stagingRoot, accountID: "account-r3")
        let id = UUID()
        let staged = try store.stageData(Data("abc".utf8), id: id, fileName: "a.txt")
        let legacyDataItem = DriveUploadTaskItem(
            id: id,
            fileName: "a.txt",
            contentType: "text/plain",
            stagedURL: staged.url,
            parentDriveID: spaceID,
            parentID: DrivePage.rootParentID,
            parentPath: [],
            totalBytes: 3,
            resumeLocation: URL(string: "https://drive.atum.test/data/legacy-token")!,
            state: .failed(.offline)
        )
        try store.save([legacyDataItem])

        let restored = store.load(allowedOrigin: URL(string: "https://drive.atum.test")!)
        XCTAssertEqual(restored.count, 1)
        XCTAssertNil(restored.first?.resumeLocation, "legacy /data/ handle must be stripped on restore")
        XCTAssertEqual(restored.first?.hasServerOperation, false)
    }

    func testR4_FailedHandlePersistAbortsBeforePatchAndCancelsOperation() async throws {
        let fileURL = try makeTempFile(name: "abort.bin", contents: Data("abcdef".utf8))
        let client = try makeClient(chunkSize: 3)
        let opKey = "77777777-7777-4777-8777-777777777777"
        DriveWriteTestProtocol.state.handler = { request in
            switch request.httpMethod {
            case "POST":
                return .init(
                    status: 201,
                    body: self.operationJSON(
                        key: opKey,
                        kind: "upload",
                        version: 3,
                        state: "pending",
                        phase: "uploading",
                        transfer: ["offset": 0, "length": 6, "expiresAt": "2026-12-14T18:00:00Z"]
                    )
                )
            case "DELETE":
                return .init(
                    status: 200,
                    body: self.operationJSON(key: opKey, kind: "upload", version: 4, state: "failed", phase: "failed", reason: "cancelled")
                )
            default:
                XCTFail("Must never send \(request.httpMethod ?? "") after onOperationAccepted throws")
                return .init(status: 500)
            }
        }
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentID: DrivePage.rootParentID,
                fileURL: fileURL,
                fileName: "abort.bin",
                contentType: "application/octet-stream",
                operationKey: opKey,
                onOperationAccepted: { _, _ in throw DriveWriteFailure.lowDisk }
            )
            XCTFail("Expected .lowDisk")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .lowDisk)
        }
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST", "DELETE"])
    }

    // MARK: - 6. Sol R1–R4: Strict Capability Gate, Account Fence, Offline & Sign-In Resume

    private func capabilityBody(
        schemaVersion: Int = 1,
        contract: String = "atum.drive-write/1",
        profiles: [String]? = ["atum.mobile-drive/2"],
        rollout: String = "on",
        kind: String = "personal",
        eligible: Bool = true,
        grants: [String] = ["upload", "document", "spreadsheet", "folder"],
        teamSpaceGrants: [String] = [],
        extraTopLevel: [String: Any] = [:]
    ) -> Data {
        var object: [String: Any] = [
            "schemaVersion": schemaVersion,
            "contract": contract,
            "rollout": rollout,
            "space": [
                "kind": kind,
                "eligible": eligible,
                "id": spaceID,
                "rootId": rootNodeID,
            ],
            "grants": grants,
            "templates": [
                "document": ["extension": "md", "version": "md-empty/1"],
                "spreadsheet": ["extension": "csv", "version": "csv-empty/1"],
            ],
            "limits": [
                "maxUploadBytes": 1_073_741_824,
                "maxChunkBytes": 16_777_216,
                "maxNameBytes": 255,
                "maxLiveOperations": 64,
            ],
            "quota": [
                "state": "finite",
                "remainingBytes": 912_345_678,
            ],
            "teamSpace": [
                "grants": teamSpaceGrants,
            ],
        ]
        if let profiles { object["profiles"] = profiles }
        for (k, v) in extraTopLevel { object[k] = v }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    private func readCapability(_ reply: DriveWriteTestProtocol.Reply) async throws -> DriveWriteCapability {
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { _ in reply }
        let client = try makeClient()
        return await client.readWriteCapability()
    }

    func testW1a_ContractedWriteTransportIsActiveAndStillFailClosedBehindCapability() async throws {
        XCTAssertTrue(DriveClient.contractedWriteTransportAvailable)

        // Stock OpenCloud 7.2.5 / engine absent -> 403 route_not_allowed -> .disabled!
        let stockDenied = try await readCapability(
            .init(status: 403, headers: ["x-atum-drive-denial": "route_not_allowed"], body: refusalJSON(status: 403, reason: "route_not_allowed"))
        )
        XCTAssertEqual(stockDenied, .disabled)
        XCTAssertFalse(stockDenied.canWrite)

        // Live contracted capability 200 -> active grants!
        let active = try await readCapability(.init(status: 200, body: capabilityBody()))
        XCTAssertTrue(active.isSupported)
        XCTAssertEqual(active.grants, Set(DriveWriteGrant.allCases))
        XCTAssertEqual(active.spaceID, spaceID)
        XCTAssertEqual(active.spaceRootID, rootNodeID)
    }

    func testSolR1_CapabilityReadFailsClosedOnEveryRefusalAndContractViolation() async throws {
        var capability = try await readCapability(
            .init(status: 403, headers: ["x-atum-drive-denial": "route_not_allowed"], body: refusalJSON(status: 403, reason: "route_not_allowed"))
        )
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
        XCTAssertEqual(capability, .disabled)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.count, 2)
        capability = try await readCapability(.init(error: URLError(.notConnectedToInternet)))
        XCTAssertEqual(capability, .disabled)
        capability = try await readCapability(.init(redirect: URL(string: "https://evil.example/capability")!))
        XCTAssertEqual(capability, .disabled)
        capability = try await readCapability(.init(status: 204, body: capabilityBody()))
        XCTAssertEqual(capability, .disabled)

        let refused: [(String, Data)] = [
            ("rollout off", capabilityBody(rollout: "off", grants: [])),
            ("rollout off with stray grants", capabilityBody(rollout: "off", grants: ["upload"])),
            ("subject leak", capabilityBody(extraTopLevel: ["subject": "01HZZZZZZZZZZZZZZZZZZZZZZA"])),
            ("unknown top-level field", capabilityBody(extraTopLevel: ["futureField": true])),
            ("teamSpace non-empty grants", capabilityBody(teamSpaceGrants: ["upload"])),
            ("unknown grant enum", capabilityBody(grants: ["folder", "teleport"])),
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

        capability = try await readCapability(.init(status: 200, body: capabilityBody(grants: ["folder"])))
        XCTAssertTrue(capability.isSupported)
        XCTAssertEqual(capability.grants, [.folder])
        XCTAssertTrue(capability.allows(.folder))
        XCTAssertFalse(capability.allows(.upload))

        capability = try await readCapability(.init(status: 200, body: capabilityBody(grants: [])))
        XCTAssertFalse(capability.canWrite, "no grants, no +")
    }

    func testSolR1_ModelGatesEveryWriteOnServerGrantsAndFailsClosedOnWithdrawal() async throws {
        let cache = try makeCache()
        let root = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])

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
        XCTAssertFalse(closed.canWrite)
        XCTAssertThrowsError(try closed.enqueueUpload(data: Data("x".utf8), fileName: "x.txt", contentType: "text/plain")) {
            XCTAssertEqual($0 as? DriveWriteFailure, .denied(.notAllowed))
        }

        // Partial grants + personal space enforcement.
        let fake = FakeDriveReadWriteClient(rootPages: [root])
        fake.capability = DriveWriteCapability(isSupported: true, grants: [.folder], spaceID: spaceID, spaceRootID: rootNodeID)
        let model = DriveFeatureModel(uploadStagingRoot: try makeScratchDir("uploads-grants"))
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(fake)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(fake)) }
        )
        await model.start()
        XCTAssertEqual(fake.capabilityReads, 1)
        XCTAssertTrue(model.canPerform(.folder))
        XCTAssertFalse(model.canPerform(.upload))

        // Team Space write refused even when folder grant is on!
        do {
            _ = try await model.createFolder(named: "TeamDenied", driveID: teamSpaceID)
            XCTFail("Team Space must remain strictly read-only")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .denied(.notOwner))
        }

        let created = try await model.createFolder(named: "Reports")
        XCTAssertEqual(created.name, "Reports")

        // Withdrawal mid-session fails closed and re-reads capability.
        let readsBefore = fake.capabilityReads
        fake.createFolderFailure = .denied(.rolloutWithdrawn)
        fake.capability = .disabled
        do {
            _ = try await model.createFolder(named: "Late")
            XCTFail("refused")
        } catch {
            XCTAssertEqual(error as? DriveWriteFailure, .denied(.rolloutWithdrawn))
        }
        XCTAssertEqual(fake.capabilityReads, readsBefore + 1)
        XCTAssertEqual(model.writeCapability, .disabled)
        XCTAssertFalse(model.canWrite)
    }

    func testSolR1_StaleWriteSessionNeverStagesCreatesOrChangesAnotherAccountsQueue() async throws {
        let cacheA = try makeCache()
        let cacheB = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-fence")
        let root = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let readerA = FakeDriveReadWriteClient(rootPages: [root])
        let readerB = FakeDriveReadWriteClient(rootPages: [root])
        readerB.uploadHandler = { _, _, _, _, _, _, _, _, _, _, _ in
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

        model.configure(
            accountID: "account-b",
            resume: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) },
            connect: { LiveDriveAccess(cache: cacheB, state: .active(readerB)) }
        )
        XCTAssertEqual(model.writeCapability, .disabled)
        await model.start()
        XCTAssertFalse(model.isCurrent(sessionA))

        let source = try makeTempFile(name: "a-secret.pdf", contents: Data("account-a bytes".utf8))
        XCTAssertThrowsError(try model.enqueueUpload(fileURL: source, fileName: "a-secret.pdf", contentType: "application/pdf", expectedGeneration: sessionA.generation)) {
            XCTAssertEqual($0 as? DriveWriteFailure, .cancelled)
        }
        XCTAssertTrue(model.uploads.isEmpty)

        let itemB = try model.enqueueUpload(data: Data("b".utf8), fileName: "b.txt", contentType: "text/plain", expectedGeneration: model.writeSessionGeneration)
        await model.waitForUploads()
        await model.cancelAllUploads(expectedGeneration: sessionA.generation)
        await model.cancelUpload(id: itemB.id, expectedGeneration: sessionA.generation)
        model.retryAllFailedUploads(expectedGeneration: sessionA.generation)
        model.retryUpload(id: itemB.id, expectedGeneration: sessionA.generation)
        XCTAssertEqual(model.uploads.map(\.id), [itemB.id])

        await model.cancelAllUploads(expectedGeneration: model.writeSessionGeneration)
        XCTAssertTrue(model.uploads.isEmpty)
    }

    func testSolR1_OfflineUploadResumesAutomaticallyOnConfirmedReconnection() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-offline")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attempts = 0
        var resumedFlags = [Bool]()
        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, resume, onAccepted, progress, _ in
            attempts += 1
            resumedFlags.append(resume)
            let loc = self.transferURL(for: opKey)
            if attempts == 1 {
                try onAccepted(opKey, loc)
                progress(4, 10)
                throw DriveWriteFailure.offline
            }
            progress(10, 10)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 10,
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
        let item = try model.enqueueUpload(data: Data("0123456789".utf8), fileName: "trip.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.offline))
        XCTAssertEqual(model.connection, .offline)

        await model.networkRecovered()
        await model.waitForUploads()
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(resumedFlags, [false, true])
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .completed)
    }

    func testSolR1_SignInAgainRenewsAndRequeuesSignInFailuresOnlyForTheSameAccount() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-reauth")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attempts = 0
        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, _, onAccepted, progress, _ in
            attempts += 1
            let loc = self.transferURL(for: opKey)
            if attempts == 1 {
                try onAccepted(opKey, loc)
                throw DriveWriteFailure.unauthenticated
            }
            progress(4, 4)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 4,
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
        let item = try model.enqueueUpload(data: Data("memo".utf8), fileName: "memo.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.unauthenticated))
        XCTAssertEqual(model.connection, .reauthenticationRequired)

        await model.reauthenticate(renewing: { false })
        await model.waitForUploads()
        XCTAssertEqual(attempts, 1)

        await model.reauthenticate(renewing: { true })
        await model.waitForUploads()
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .completed)
    }

    func testSolR2_SameAccountInstallationRebindFencesGenerationWhilePreservingQueue() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-install-fence")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        reader.uploadHandler = { _, _, _, _, _, _, _, _, _, _, _ in throw DriveWriteFailure.offline }
        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        let firstInstallation = UUID()
        let secondInstallation = UUID()
        model.configure(
            accountID: "account-a",
            installationGeneration: firstInstallation,
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let gen1 = model.writeSessionGeneration
        let item = try model.enqueueUpload(data: Data("keep".utf8), fileName: "keep.txt", contentType: "text/plain")
        await model.waitForUploads()

        model.configure(
            accountID: "account-a",
            installationGeneration: secondInstallation,
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        XCTAssertNotEqual(model.writeSessionGeneration, gen1)
        XCTAssertEqual(model.writeCapability, .disabled)
        XCTAssertEqual(model.uploads.map(\.id), [item.id])
        await model.cancelAllUploads(expectedGeneration: gen1)
        XCTAssertEqual(model.uploads.map(\.id), [item.id])
    }

    func testSolR2_ListingRecoveryRefreshesClearedCapabilityAndPumpsOfflineUploads() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-cap-recovery")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        reader.capability = DriveWriteCapability(isSupported: true, grants: [.upload])
        var failOnce = true
        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, _, _, progress, _ in
            if failOnce {
                failOnce = false
                throw DriveWriteFailure.offline
            }
            progress(3, 3)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 3,
                uploadLocation: self.transferURL(for: opKey)
            )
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

        reader.capability = .disabled
        await model.refreshWriteCapability()
        XCTAssertEqual(model.writeCapability, .disabled)

        reader.capability = DriveWriteCapability(isSupported: true, grants: [.upload])
        await model.load(parentID: DrivePage.rootParentID, driveID: spaceID)
        await model.waitForUploads()
        XCTAssertTrue(model.writeCapability.allows(.upload))
        XCTAssertEqual(model.uploads.first(where: { $0.id == item.id })?.state, .completed)
    }

    private func extractPlaceholders(from template: String) -> [String] {
        var names = [String]()
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{",
               let close = template[template.index(after: index)...].firstIndex(of: "}") {
                let start = template.index(after: index)
                names.append(String(template[start..<close]))
                index = template.index(after: close)
            } else {
                index = template.index(after: index)
            }
        }
        return names
    }

    func testSolR1W1aP1_Patch409InvalidRequestReconcilesViaGetAndKeyRotationFollowsAuthoritativeOutcome() async throws {
        // Part A: PATCH returning 409 invalid_request (finalize deadline elapsed) reconciles via GET /operations/{key}.
        let opKey = "eeeeeeee-1111-4111-8111-111111111111"
        let payload = Data("finalize-deadline-reconcile".utf8)
        let checksum = DriveWriteContract.sha1Checksum(of: payload)
        let fileURL = try makeTempFile(name: "deadline.txt", contents: payload)
        let client = try makeClient(chunkSize: 64, pollAttempts: 3)
        let postBody = operationJSON(
            key: opKey,
            kind: "upload",
            state: "pending",
            phase: "uploading",
            transfer: ["offset": 0, "length": payload.count, "expiresAt": "2026-12-14T18:00:00Z"]
        )
        let refusal409 = refusalJSON(status: 409, reason: "invalid_request")
        let committedBody = operationJSON(
            key: opKey,
            kind: "upload",
            version: 3,
            state: "committed",
            phase: "committed",
            receipt: fileReceipt(parentID: rootNodeID, size: payload.count, checksum: checksum),
            current: currentObservation(name: "deadline.txt", parentID: rootNodeID, size: payload.count)
        )

        let getCounter = LockedInt()
        DriveWriteTestProtocol.state.handler = { request in
            if request.httpMethod == "POST" {
                return .init(status: 201, body: postBody)
            }
            if request.httpMethod == "PATCH" {
                return .init(status: 409, body: refusal409)
            }
            if request.httpMethod == "GET",
               request.url?.path == "/atum/drive-write/v1/operations/\(opKey)" {
                getCounter.increment()
                return .init(status: 200, body: committedBody)
            }
            return .init(status: 500)
        }

        let receipt = try await client.uploadFile(
            driveID: spaceID,
            parentID: DrivePage.rootParentID,
            parentPath: [],
            fileURL: fileURL,
            fileName: "deadline.txt",
            contentType: "text/plain",
            operationKey: opKey,
            resumeExistingOperation: false,
            onOperationAccepted: { _, _ in },
            progress: { _, _ in }
        )
        XCTAssertEqual(getCounter.value, 1, "409 invalid_request on PATCH must reconcile via same-key GET")
        XCTAssertEqual(receipt.operationKey, opKey)
        XCTAssertEqual(receipt.checksum, checksum)

        // Part B: Definitive `failed: provider_unqualified` maps to `.operationFailed` (rotates key on Retry),
        // whereas `.cancelled` / `.invalidRequest` on an already-accepted server operation MUST keep the same key.
        let failedOpKey = "eeeeeeee-2222-4222-8222-222222222222"
        let failedBody = operationJSON(
            key: failedOpKey,
            kind: "upload",
            version: 2,
            state: "failed",
            phase: "failed",
            reason: "provider_unqualified"
        )
        DriveWriteTestProtocol.state.reset()
        DriveWriteTestProtocol.state.handler = { request in
            if request.httpMethod == "GET",
               request.url?.path == "/atum/drive-write/v1/operations/\(failedOpKey)" {
                return .init(status: 200, body: failedBody)
            }
            return .init(status: 500)
        }
        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentID: DrivePage.rootParentID,
                parentPath: [],
                fileURL: fileURL,
                fileName: "deadline.txt",
                contentType: "text/plain",
                operationKey: failedOpKey,
                resumeExistingOperation: true,
                onOperationAccepted: { _, _ in },
                progress: { _, _ in }
            )
            XCTFail("Expected authoritative .operationFailed")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .operationFailed(reason: "provider_unqualified"))
        }

        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-sol-r1-p1")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var seenKeys = [String]()
        var seenResumes = [Bool]()
        var attempt = 0
        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, key, resume, onAccepted, progress, _ in
            attempt += 1
            seenKeys.append(key)
            seenResumes.append(resume)
            if attempt == 1 {
                try onAccepted(key, self.transferURL(for: key))
                // Grant lost between final PATCH and settlement GET -> .cancelled must NOT rotate key!
                throw DriveWriteFailure.cancelled
            }
            if attempt == 2 {
                // Non-authoritative .invalidRequest after server operation accepted -> must NOT rotate key!
                throw DriveWriteFailure.invalidRequest
            }
            if attempt == 3 {
                // Authoritative server `failed: provider_unqualified` -> MUST rotate key on next Retry!
                throw DriveWriteFailure.operationFailed(reason: "provider_unqualified")
            }
            try onAccepted(key, self.transferURL(for: key))
            progress(4, 4)
            return DriveUploadReceipt(
                operationKey: key,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 4,
                uploadLocation: self.transferURL(for: key)
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        let item = try model.enqueueUpload(data: Data("data".utf8), fileName: "k2.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.cancelled))

        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.invalidRequest))

        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.operationFailed(reason: "provider_unqualified")))

        model.retryUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .completed)

        XCTAssertEqual(seenKeys.count, 4)
        XCTAssertEqual(seenKeys[0], seenKeys[1], ".cancelled after server accept must keep same key")
        XCTAssertEqual(seenKeys[1], seenKeys[2], ".invalidRequest after server accept must keep same key")
        XCTAssertNotEqual(seenKeys[2], seenKeys[3], "authoritative provider_unqualified failure must rotate to fresh key")
        XCTAssertEqual(seenResumes, [false, true, true, false])
    }

    func testSolR1W1aP2_NormalFinalizationAndUnsealedUnknownStayInProgressWithoutSealing() async throws {
        // Part A: DriveClient throws .settlementPending (NEVER .publicationUnconfirmed) when pending/finalizing
        // or unsealed unknown exceeds the inline poll budget.
        let opKey = "eeeeeeee-3333-4333-8333-333333333333"
        let payload = Data("slow-finalize".utf8)
        let fileURL = try makeTempFile(name: "slow.txt", contents: payload)
        let client = try makeClient(chunkSize: 64, pollAttempts: 2)
        let finalizingBody = operationJSON(
            key: opKey,
            kind: "upload",
            version: 2,
            state: "pending",
            phase: "finalizing"
        )
        let unsealedUnknownBody = operationJSON(
            key: opKey,
            kind: "upload",
            version: 3,
            state: "unknown",
            phase: "unknown",
            sealed: false,
            retryAfterSeconds: 3
        )

        let getCounter = LockedInt()
        DriveWriteTestProtocol.state.handler = { request in
            if request.httpMethod == "GET",
               request.url?.path == "/atum/drive-write/v1/operations/\(opKey)" {
                let n = getCounter.increment()
                return .init(status: 200, body: n == 1 ? finalizingBody : unsealedUnknownBody)
            }
            return .init(status: 500)
        }

        do {
            _ = try await client.uploadFile(
                driveID: spaceID,
                parentID: DrivePage.rootParentID,
                parentPath: [],
                fileURL: fileURL,
                fileName: "slow.txt",
                contentType: "text/plain",
                operationKey: opKey,
                resumeExistingOperation: true,
                onOperationAccepted: { _, _ in },
                progress: { _, _ in }
            )
            XCTFail("Expected .settlementPending, not committed or .publicationUnconfirmed")
        } catch let failure as DriveWriteFailure {
            XCTAssertEqual(failure, .settlementPending(retryAfter: 3))
        }

        // Part B: DriveFeatureModel keeps .settlementPending in progress (.queued, isSealedUnknown == false)
        // and continues same-key polling until committed.
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-sol-r1-p2")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attempts = 0
        var seenKeys = [String]()
        var seenResumes = [Bool]()
        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, key, resume, onAccepted, progress, _ in
            attempts += 1
            seenKeys.append(key)
            seenResumes.append(resume)
            if attempts == 1 {
                try onAccepted(key, self.transferURL(for: key))
                progress(13, 13)
                throw DriveWriteFailure.settlementPending(retryAfter: 2)
            }
            progress(13, 13)
            return DriveUploadReceipt(
                operationKey: key,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 13,
                uploadLocation: self.transferURL(for: key)
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.uploadRateLimitDelayOverride = 0.03
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        _ = try model.enqueueUpload(data: payload, fileName: "slow.txt", contentType: "text/plain")
        await model.waitForUploads()
        let inProgress = try XCTUnwrap(model.uploads.first)
        XCTAssertEqual(inProgress.state, .queued, "normal finalization / unsealed unknown must stay in progress")
        XCTAssertFalse(inProgress.isSealedUnknown, "must NEVER persist isSealedUnknown unless server sealed it")
        XCTAssertTrue(inProgress.hasServerOperation)

        try await waitForScheduledUploads(model) { attempts >= 2 }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(seenKeys.count, 2)
        if seenKeys.count == 2 {
            XCTAssertEqual(seenKeys[0], seenKeys[1])
        }
        XCTAssertEqual(seenResumes, [false, true])
        XCTAssertEqual(model.uploads.first?.state, .completed)
    }

    func testSolR1W1aP3_CancelPreservesStateWhenServerFinalizationWinsOrDeleteFails() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-sol-r1-p3")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        let payload = Data("already-published".utf8)
        let checksum = DriveWriteContract.sha1Checksum(of: payload)

        // Case 1: DELETE returns 200 committed (finalization beat cancel) -> row completes & refreshes folder!
        reader.uploadHandler = { _, _, _, _, _, _, key, _, onAccepted, _, _ in
            try onAccepted(key, self.transferURL(for: key))
            throw DriveWriteFailure.offline
        }
        reader.cancelHandler = { key in
            let data = self.operationJSON(
                key: key,
                kind: "upload",
                version: 3,
                state: "committed",
                phase: "committed",
                receipt: self.fileReceipt(parentID: self.rootNodeID, size: payload.count, checksum: checksum),
                current: self.currentObservation(name: "won.txt", parentID: self.rootNodeID, size: payload.count)
            )
            return try DriveWriteOperationDocument.decode(data)
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.uploadRateLimitDelayOverride = 0.3
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        let rootsBefore = reader.rootCalls

        let wonItem = try model.enqueueUpload(data: payload, fileName: "won.txt", contentType: "text/plain")
        await model.waitForUploads()
        await model.cancelUpload(id: wonItem.id)
        XCTAssertEqual(model.uploads.first?.state, .completed, "DELETE returning 200 committed must surface completion, not vanish")
        XCTAssertFalse(FileManager.default.fileExists(atPath: wonItem.stagedURL.path))
        XCTAssertGreaterThan(reader.rootCalls, rootsBefore, "Committed cancel outcome must refresh destination folder")

        // Case 2: DELETE returns 200 pending(finalizing) -> row and staged file MUST be preserved!
        model.clearCompletedUploads()
        reader.cancelHandler = { key in
            let data = self.operationJSON(
                key: key,
                kind: "upload",
                version: 2,
                state: "pending",
                phase: "finalizing"
            )
            return try DriveWriteOperationDocument.decode(data)
        }
        let pendingItem = try model.enqueueUpload(data: payload, fileName: "finalizing.txt", contentType: "text/plain")
        await model.waitForUploads()
        await model.cancelUpload(id: pendingItem.id)
        let preserved = try XCTUnwrap(model.uploads.first(where: { $0.id == pendingItem.id }))
        XCTAssertEqual(preserved.state, .queued, "DELETE returning pending/finalizing must preserve row for settlement tracking")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingItem.stagedURL.path), "Staged file must survive unresolved cancel")
        XCTAssertEqual(preserved.operationKey, pendingItem.operationKey)

        // Case 3: DELETE fails with transient transport error -> row and staged file MUST be preserved!
        reader.cancelHandler = { _ in throw DriveWriteFailure.offline }
        await model.cancelUpload(id: pendingItem.id)
        let failedCancel = try XCTUnwrap(model.uploads.first(where: { $0.id == pendingItem.id }))
        XCTAssertEqual(failedCancel.state, .failed(.offline))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingItem.stagedURL.path))

        // Case 4: cancelAllUploads removes a confirmed cancelled item while preserving a pending/finalizing item!
        reader.cancelHandler = { key in
            if key == pendingItem.operationKey {
                let data = self.operationJSON(
                    key: key,
                    kind: "upload",
                    version: 2,
                    state: "pending",
                    phase: "finalizing"
                )
                return try DriveWriteOperationDocument.decode(data)
            }
            let data = self.operationJSON(
                key: key,
                kind: "upload",
                version: 2,
                state: "failed",
                phase: "failed",
                reason: "cancelled"
            )
            return try DriveWriteOperationDocument.decode(data)
        }
        let cancelledItem = try model.enqueueUpload(data: Data("drop".utf8), fileName: "drop.txt", contentType: "text/plain")
        await model.waitForUploads()
        await model.cancelAllUploads()
        XCTAssertNil(model.uploads.first(where: { $0.id == cancelledItem.id }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledItem.stagedURL.path))
        XCTAssertNotNil(model.uploads.first(where: { $0.id == pendingItem.id }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingItem.stagedURL.path))
    }

    private func makeOperationQueue(
        reader: FakeDriveReadWriteClient, writer: (any DriveWriting)? = nil, root: URL
    ) async throws -> DriveFeatureModel {
        let cache = try makeCache()
        let model = DriveFeatureModel(writer: writer, uploadStagingRoot: root)
        model.uploadRateLimitDelayOverride = 0
        model.configure(
            accountID: "queue-test",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()
        return model
    }

    func testPendingCancelOnlyReadsEvenWhenServerOffersMoreBytesOrRepost() async throws {
        let reader = FakeDriveReadWriteClient(rootPages: [
            try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        ])
        let root = try makeScratchDir("cancel-poll")
        let model = try await makeOperationQueue(reader: reader, writer: makeClient(), root: root)
        DriveWriteTestProtocol.state.handler = { _ in .init(error: URLError(.timedOut)) }
        let item = try model.enqueueUpload(data: Data("abc".utf8), fileName: "a.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.timedOut))

        let key = item.operationKey
        let replies = [
            operationJSON(key: key, kind: "upload", state: "pending", phase: "cancelling"),
            operationJSON(key: key, kind: "upload", state: "pending", phase: "uploading",
                          transfer: ["offset": 1, "length": 3, "expiresAt": "2026-12-14T18:00:00Z"]),
            operationJSON(key: key, kind: "upload", state: "pending", phase: "opened", resume: "repost"),
            operationJSON(key: key, kind: "upload", state: "unknown", phase: "unknown"),
            operationJSON(key: key, kind: "upload", state: "failed", phase: "failed", reason: "cancelled")
        ]
        let count = LockedInt()
        DriveWriteTestProtocol.state.handler = { request in
            let index = count.increment() - 1
            XCTAssertEqual(request.url?.lastPathComponent, key)
            XCTAssertEqual(request.httpMethod, index == 0 ? "DELETE" : "GET")
            guard replies.indices.contains(index) else { return .init(status: 500) }
            return .init(body: replies[index])
        }
        await model.cancelUpload(id: item.id)
        await model.waitForUploads()
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST", "DELETE", "GET", "GET", "GET", "GET"])
        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
    }

    func testRestoredCancelPollsWithoutGrantAndSealedRetryOnlyChecksProof() async throws {
        let reader = FakeDriveReadWriteClient(rootPages: [
            try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        ])
        let root = try makeScratchDir("cancel-restore")
        let client = try makeClient()
        let model = try await makeOperationQueue(reader: reader, writer: client, root: root)
        let payload = Data("abc".utf8)
        DriveWriteTestProtocol.state.handler = { _ in .init(error: URLError(.timedOut)) }
        let item = try model.enqueueUpload(data: payload, fileName: "a.txt", contentType: "text/plain")
        await model.waitForUploads()
        let key = item.operationKey
        let pending = operationJSON(key: key, kind: "upload", state: "unknown", phase: "unknown")
        DriveWriteTestProtocol.state.handler = { _ in .init(body: pending) }
        model.uploadRateLimitDelayOverride = 60
        await model.cancelUpload(id: item.id)
        XCTAssertTrue(model.uploads.first?.isPendingCancellation == true)
        // Retire the timer and restart from the journal with the poll due.
        model.configure(accountID: "other", resume: { throw DriveFailure.offline }, connect: { throw DriveFailure.offline })
        let store = DriveUploadStagingStore(root: root, accountID: "queue-test")
        var row = try XCTUnwrap(store.load().first)
        XCTAssertTrue(row.isPendingCancellation)
        row.retryNotBefore = nil
        try store.save([row])
        reader.capability = .disabled
        let sealed = operationJSON(key: key, kind: "upload", state: "unknown", phase: "unknown",
                                   sealed: true, reason: "deadline_elapsed")
        DriveWriteTestProtocol.state.handler = { _ in .init(body: sealed) }
        let restored = try await makeOperationQueue(reader: reader, writer: client, root: root)
        await restored.waitForUploads()
        XCTAssertEqual(restored.uploads.first?.state, .failed(.publicationUnconfirmed))
        XCTAssertTrue(restored.uploads.first?.isSealedUnknown == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.stagedURL.path))
        let before = reader.rootCalls
        let committed = operationJSON(key: key, kind: "upload", state: "committed", phase: "committed",
                                      receipt: fileReceipt(size: 3, checksum: DriveWriteContract.sha1Checksum(of: payload)))
        DriveWriteTestProtocol.state.handler = { _ in .init(body: committed) }
        restored.retryUpload(id: item.id)
        await restored.waitForUploads()
        XCTAssertEqual(restored.uploads.first?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
        XCTAssertGreaterThan(reader.rootCalls, before)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["POST", "DELETE", "GET", "GET"])
    }

    func testCancelPollWithoutStagedBytesNeverAssumesProofOrRepostsOn404() async throws {
        let reader = FakeDriveReadWriteClient(rootPages: [
            try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        ])
        let root = try makeScratchDir("cancel-no-staged-file")
        let store = DriveUploadStagingStore(root: root, accountID: "queue-test")
        let item = DriveUploadTaskItem(
            fileName: "missing.txt", contentType: "text/plain",
            stagedURL: store.stagedDirectory.appendingPathComponent("missing.txt"),
            parentDriveID: spaceID, parentID: DrivePage.rootParentID, parentPath: [],
            totalBytes: 3, hasServerOperation: true, isPendingCancellation: true
        )
        try store.save([item])
        let committed = operationJSON(
            key: item.operationKey, kind: "upload", state: "committed", phase: "committed",
            receipt: fileReceipt(size: 3, checksum: DriveWriteContract.sha1Checksum(of: Data("abc".utf8)))
        )
        DriveWriteTestProtocol.state.handler = { _ in .init(body: committed) }
        let model = try await makeOperationQueue(reader: reader, writer: makeClient(), root: root)
        await model.waitForUploads()
        XCTAssertEqual(model.uploads.first?.state, .failed(.fileUnreadable))
        let missing = refusalJSON(status: 404, reason: "operation_not_found")
        DriveWriteTestProtocol.state.handler = { _ in .init(status: 404, body: missing) }
        model.retryAllFailedUploads()
        await model.waitForUploads()
        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertEqual(DriveWriteTestProtocol.state.requests.map(\.httpMethod), ["GET", "GET"])
    }

    func testLostPostRetryGetsOriginalKeyAndRepostsOnlyOnNotFound() async throws {
        let reader = FakeDriveReadWriteClient(rootPages: [
            try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        ])
        let root = try makeScratchDir("lost-post")
        let model = try await makeOperationQueue(reader: reader, writer: makeClient(), root: root)
        let payload = Data("abc".utf8)
        for missing in [false, true] {
            DriveWriteTestProtocol.state.reset()
            DriveWriteTestProtocol.state.handler = { _ in .init(error: URLError(.timedOut)) }
            let item = try model.enqueueUpload(data: payload, fileName: "lost.txt", contentType: "text/plain")
            await model.waitForUploads()
            let key = item.operationKey
            XCTAssertEqual(model.uploads.first?.state, .failed(.timedOut))
            XCTAssertNil(model.uploads.first?.resumeLocation)
            let missingBody = refusalJSON(status: 404, reason: "operation_not_found")
            let committed = operationJSON(key: key, kind: "upload", state: "committed", phase: "committed",
                                          receipt: fileReceipt(size: 3, checksum: DriveWriteContract.sha1Checksum(of: payload)))
            DriveWriteTestProtocol.state.handler = { request in
                if request.httpMethod == "GET" {
                    XCTAssertEqual(request.url?.lastPathComponent, key)
                    if missing { return .init(status: 404, body: missingBody) }
                }
                return .init(body: committed)
            }
            model.retryUpload(id: item.id)
            await model.waitForUploads()
            let requests = DriveWriteTestProtocol.state.requests
            XCTAssertEqual(requests.map(\.httpMethod), missing ? ["POST", "GET", "POST"] : ["POST", "GET"])
            for request in requests where request.httpMethod == "POST" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Operation-Key"), key)
            }
            XCTAssertEqual(model.uploads.first?.state, .completed)
            model.clearCompletedUploads()
        }
    }

    func testCancelBeforePostReturnsUsesJournaledKeyAndDeletesMissingOperation() async throws {
        let reader = FakeDriveReadWriteClient(rootPages: [
            try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        ])
        let root = try makeScratchDir("cancel-lost-post")
        let model = try await makeOperationQueue(reader: reader, root: root)
        let gate = UploadGate()
        reader.uploadHandler = { _, _, _, _, _, _, _, _, _, _, _ in
            await gate.signalAndWaitUntilCancelled()
            throw CancellationError()
        }
        let item = try model.enqueueUpload(data: Data("abc".utf8), fileName: "a.txt", contentType: "text/plain")
        await gate.waitForStart()
        let store = DriveUploadStagingStore(root: root, accountID: "queue-test")
        let journal = try JSONDecoder().decode([DriveUploadTaskItem].self, from: Data(contentsOf: store.queueURL))
        XCTAssertEqual(journal.first?.operationKey, item.operationKey)
        XCTAssertTrue(journal.first?.hasServerOperation == true)
        XCTAssertNil(journal.first?.resumeLocation)
        await model.cancelUpload(id: item.id)
        XCTAssertEqual(reader.cancelledOperationKeys, [item.operationKey])
        XCTAssertTrue(model.uploads.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
    }

    func testOverlappingCancelAndCancelAllShareOneDeleteAndKeepCompletion() async throws {
        let reader = FakeDriveReadWriteClient(rootPages: [
            try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        ])
        let root = try makeScratchDir("cancel-overlap")
        let model = try await makeOperationQueue(reader: reader, root: root)
        let payload = Data("abc".utf8)
        reader.uploadHandler = { _, _, _, _, _, _, key, _, accepted, _, _ in
            try accepted(key, self.transferURL(for: key))
            throw DriveWriteFailure.timedOut
        }
        let item = try model.enqueueUpload(data: payload, fileName: "a.txt", contentType: "text/plain")
        await model.waitForUploads()
        let gate = AsyncResumeGate()
        let deleteCount = LockedInt()
        reader.cancelHandler = { key in
            if deleteCount.increment() > 1 {
                XCTFail("Overlapping cancellations issued two DELETEs")
                return try DriveWriteOperationDocument.decode(
                    self.operationJSON(key: key, kind: "upload", state: "pending", phase: "finalizing")
                )
            }
            await gate.wait()
            return try DriveWriteOperationDocument.decode(self.operationJSON(
                key: key, kind: "upload", state: "committed", phase: "committed",
                receipt: self.fileReceipt(size: 3, checksum: DriveWriteContract.sha1Checksum(of: payload))
            ))
        }
        let first = Task { await model.cancelUpload(id: item.id) }
        await gate.waitUntilEntered()
        let release = Task { await gate.release() }
        await model.cancelAllUploads()
        XCTAssertEqual(model.uploads.first?.state, .completed, "Cancel All must await the shared outcome")
        await release.value
        await first.value
        await model.waitForUploads()
        XCTAssertEqual(reader.cancelledOperationKeys, [item.operationKey])
        XCTAssertEqual(model.uploads.first?.state, .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.stagedURL.path))
    }

    func testSolR1W1aP4_RateLimit429RetryAfterCannotBeBypassedByNewEnqueueOrListingRefresh() async throws {
        let cache = try makeCache()
        let stagingRoot = try makeScratchDir("uploads-sol-r1-p4")
        let emptyRoot = try DrivePage(driveID: spaceID, parentID: DrivePage.rootParentID, items: [])
        let reader = FakeDriveReadWriteClient(rootPages: [emptyRoot])
        var attempts = 0
        var startedNames = [String]()

        reader.uploadHandler = { driveID, parentID, parentPath, _, fileName, contentType, opKey, _, onAccepted, progress, _ in
            attempts += 1
            startedNames.append(fileName)
            if attempts == 1 {
                throw DriveWriteFailure.rateLimited(retryAfter: 30)
            }
            try onAccepted(opKey, self.transferURL(for: opKey))
            progress(4, 4)
            return DriveUploadReceipt(
                operationKey: opKey,
                driveID: driveID,
                parentIDAtCreation: parentID,
                parentPath: parentPath,
                fileName: fileName,
                contentType: contentType,
                bytesUploaded: 4,
                uploadLocation: self.transferURL(for: opKey)
            )
        }

        let model = DriveFeatureModel(uploadStagingRoot: stagingRoot)
        model.uploadRateLimitDelayOverride = 0.2
        model.configure(
            accountID: "account-a",
            resume: { LiveDriveAccess(cache: cache, state: .active(reader)) },
            connect: { LiveDriveAccess(cache: cache, state: .active(reader)) }
        )
        await model.start()

        _ = try model.enqueueUpload(data: Data("one!".utf8), fileName: "first.txt", contentType: "text/plain")
        await model.waitForUploads()
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(model.uploads.first?.state, .queued)

        // Immediately enqueue a second file AND refresh a listing BEFORE Retry-After elapses.
        _ = try model.enqueueUpload(data: Data("two!".utf8), fileName: "second.txt", contentType: "text/plain")
        await model.load(parentID: DrivePage.rootParentID, driveID: spaceID)
        await model.waitForUploads()
        XCTAssertEqual(attempts, 1, "New enqueue and listing refresh must NOT bypass Retry-After deadline")

        // After Retry-After elapses, the timer resumes and drains both queued uploads cleanly.
        try await waitForScheduledUploads(model) { attempts >= 3 }
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(startedNames, ["first.txt", "first.txt", "second.txt"])
        XCTAssertTrue(model.uploads.allSatisfy { $0.state == .completed })
    }

    private func waitForScheduledUploads(
        _ model: DriveFeatureModel,
        timeout: TimeInterval = 5.0,
        until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
            await model.waitForUploads()
        }
        await model.waitForUploads()
    }
}

// MARK: - Test Doubles

@MainActor
private final class DriveWriteTestAuth {
    var forces = [Bool]()
    func token(forceRefresh: Bool) throws -> String {
        forces.append(forceRefresh)
        return forceRefresh ? "token-refreshed" : "token-1"
    }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var value: Int { lock.withLock { storage } }
    @discardableResult func increment() -> Int {
        lock.withLock {
            storage += 1
            return storage
        }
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
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        entryWaiter?.resume()
        entryWaiter = nil
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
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
        do { try await Task.sleep(for: .seconds(30)) }
        catch {}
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
    var cancelledOperationKeys = [String]()
    var cancelHandler: ((_ operationKey: String) async throws -> DriveWriteOperationDocument?)?
    var writeServerOrigin: URL? = URL(string: "https://drive.atum.test")
    var capability = DriveWriteCapability(isSupported: true, grants: Set(DriveWriteGrant.allCases))
    var capabilityReads = 0
    var createFolderFailure: DriveWriteFailure?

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
        parentID: String,
        parentPath: [String],
        name: String,
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        if let createFolderFailure { throw createFolderFailure }
        let item = DriveCreatedItem(
            id: "\(driveID)!folder-\(operationKey)",
            operationKey: operationKey,
            driveID: driveID,
            parentIDAtCreation: parentID,
            parentPath: parentPath,
            name: name,
            kind: .folder
        )
        createdFolders.append(item)
        return item
    }

    func createDocument(
        driveID: String,
        parentID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind,
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard isCurrent() else { throw DriveWriteFailure.cancelled }
        let normalized = kind.normalizedFileName(from: name)
        let template = DriveWriteContract.template(for: kind)
        let item = DriveCreatedItem(
            id: "\(driveID)!doc-\(operationKey)",
            operationKey: operationKey,
            driveID: driveID,
            parentIDAtCreation: parentID,
            parentPath: parentPath,
            name: normalized,
            kind: .file,
            contentType: template.mediaType,
            size: template.byteLength,
            checksum: template.checksum
        )
        createdDocs.append(item)
        return item
    }

    func uploadFile(
        driveID: String,
        parentID: String,
        parentPath: [String],
        fileURL: URL,
        fileName: String,
        contentType: String,
        operationKey: String,
        resumeExistingOperation: Bool,
        onOperationAccepted: @escaping @MainActor (String, URL) throws -> Void,
        progress: @escaping @Sendable (Int64, Int64) -> Void,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt {
        try await uploadHandler(
            driveID,
            parentID,
            parentPath,
            fileURL,
            fileName,
            contentType,
            operationKey,
            resumeExistingOperation,
            onOperationAccepted,
            progress,
            isCurrent
        )
    }

    func cancelOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument? {
        guard isCurrent() else { return nil }
        cancelledOperationKeys.append(operationKey)
        if let cancelHandler {
            return try await cancelHandler(operationKey)
        }
        return nil
    }
}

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
    func createFolder(driveID: String, parentID: String, parentPath: [String], name: String,
                      operationKey: String, isCurrent: @escaping NativeDispatchGate) async throws -> DriveCreatedItem {
        XCTFail("a grantless writer must never be asked to create")
        throw DriveWriteFailure.invalidRequest
    }
    func createDocument(driveID: String, parentID: String, parentPath: [String], name: String,
                        kind: DriveNewFileKind, operationKey: String,
                        isCurrent: @escaping NativeDispatchGate) async throws -> DriveCreatedItem {
        XCTFail("a grantless writer must never be asked to create")
        throw DriveWriteFailure.invalidRequest
    }
    func uploadFile(driveID: String, parentID: String, parentPath: [String], fileURL: URL,
                    fileName: String, contentType: String, operationKey: String,
                    resumeExistingOperation: Bool,
                    onOperationAccepted: @escaping @MainActor (String, URL) throws -> Void,
                    progress: @escaping @Sendable (Int64, Int64) -> Void,
                    isCurrent: @escaping NativeDispatchGate) async throws -> DriveUploadReceipt {
        XCTFail("a grantless writer must never be asked to upload")
        throw DriveWriteFailure.invalidRequest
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
