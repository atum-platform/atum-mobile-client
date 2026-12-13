import Foundation

@MainActor public protocol DriveReading: AnyObject {
    func rootPage() async throws -> DrivePage
    func children(driveID: String, parentID: String) async throws -> DrivePage
    func download(_ item: DriveItem, to destination: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws
}

public extension DriveReading {
    func download(_ item: DriveItem, to destination: URL) async throws {
        try await download(item, to: destination, progress: { _, _ in })
    }
}

/// Contracted `atum.drive-write/1` `/operations` writer for `drive.atumplatform.com`.
/// All creates, uploads, reconciliations, and cancellations travel exclusively
/// through `/atum/drive-write/v1/...` — zero stock DAV or `/data/` writes.
@MainActor public protocol DriveWriting: AnyObject {
    var writeServerOrigin: URL? { get }
    /// What this account may create here (`atum.drive-write/1` §4.2).
    /// Fails closed: any error or unknown answer is `.disabled`.
    func readWriteCapability() async -> DriveWriteCapability
    func createFolder(
        driveID: String,
        parentID: String,
        parentPath: [String],
        name: String,
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem
    func createDocument(
        driveID: String,
        parentID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind,
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem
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
    ) async throws -> DriveUploadReceipt
    func readOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument
    func cancelOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument?
}

public extension DriveWriting {
    var writeServerOrigin: URL? { nil }

    /// A writer that does not read the server's capability grants nothing,
    /// so an older server or an unconfigured double never enables `+`.
    func readWriteCapability() async -> DriveWriteCapability { .disabled }

    func readOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument {
        throw DriveWriteFailure.uploadNotFound
    }

    func readOperation(operationKey: String) async throws -> DriveWriteOperationDocument {
        try await readOperation(operationKey: operationKey, isCurrent: { true })
    }

    func cancelOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument? {
        nil
    }

    func cancelOperation(operationKey: String) async throws -> DriveWriteOperationDocument? {
        try await cancelOperation(operationKey: operationKey, isCurrent: { true })
    }

    func createFolder(
        driveID: String,
        parentID: String = DrivePage.rootParentID,
        parentPath: [String] = [],
        name: String,
        operationKey: String = UUID().uuidString.lowercased()
    ) async throws -> DriveCreatedItem {
        try await createFolder(
            driveID: driveID,
            parentID: parentID,
            parentPath: parentPath,
            name: name,
            operationKey: operationKey,
            isCurrent: { true }
        )
    }

    func createDocument(
        driveID: String,
        parentID: String = DrivePage.rootParentID,
        parentPath: [String] = [],
        name: String,
        kind: DriveNewFileKind,
        operationKey: String = UUID().uuidString.lowercased()
    ) async throws -> DriveCreatedItem {
        try await createDocument(
            driveID: driveID,
            parentID: parentID,
            parentPath: parentPath,
            name: name,
            kind: kind,
            operationKey: operationKey,
            isCurrent: { true }
        )
    }

    func uploadFile(
        driveID: String,
        parentID: String = DrivePage.rootParentID,
        parentPath: [String] = [],
        fileURL: URL,
        fileName: String,
        contentType: String,
        operationKey: String = UUID().uuidString.lowercased(),
        resumeExistingOperation: Bool = false,
        onOperationAccepted: @escaping @MainActor (String, URL) throws -> Void = { _, _ in },
        progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }
    ) async throws -> DriveUploadReceipt {
        try await uploadFile(
            driveID: driveID,
            parentID: parentID,
            parentPath: parentPath,
            fileURL: fileURL,
            fileName: fileName,
            contentType: contentType,
            operationKey: operationKey,
            resumeExistingOperation: resumeExistingOperation,
            onOperationAccepted: onOperationAccepted,
            progress: progress,
            isCurrent: { true }
        )
    }
}

/// Graph/WebDAV reader (`atum.mobile-drive/1`) and contracted `/operations`
/// writer (`atum.drive-write/1`) for `drive.atumplatform.com`.
@MainActor public final class DriveClient: DriveReading, DriveWriting {
    typealias Authorization = @MainActor @Sendable (_ forceRefresh: Bool) async throws -> String
    private static let listingLimit = 500
    static let defaultUploadChunkSize = 1_048_576
    static let writeCapabilityPath = DriveWriteContract.capabilityPath
    static let defaultSettlementPollAttempts = 8
    static let defaultSettlementPollDelayNanoseconds: UInt64 = 150_000_000

    private var usesAccountGrant = false
    private let serverURL: URL
    private let authorization: @MainActor @Sendable (MatrixBearerRejection?) async throws -> String
    private let onRepeatedRejection: @MainActor (String) -> Void
    private let protocolClasses: [URLProtocol.Type]?
    private let permitsTestHost: Bool
    private let uploadChunkSize: Int
    private let settlementPollAttempts: Int
    private let settlementPollDelayNanoseconds: UInt64
    private var cachedCapabilityDocument: DriveWriteCapabilityDocument?

    public init(serverURL: URL, refresh: OIDCGrantRefresh,
                exchange: @escaping OIDCGrantRefresh.Exchange) throws {
        try Self.validateServer(serverURL, permitsTestHost: false)
        self.serverURL = serverURL
        authorization = { rejected in
            if rejected != nil {
                return try await refresh.refresh(now: Date(), exchange: exchange)
            }
            return try await refresh.accessToken(now: Date(), exchange: exchange)
        }
        onRepeatedRejection = { _ in }
        protocolClasses = nil
        permitsTestHost = false
        uploadChunkSize = Self.defaultUploadChunkSize
        settlementPollAttempts = Self.defaultSettlementPollAttempts
        settlementPollDelayNanoseconds = Self.defaultSettlementPollDelayNanoseconds
    }

    /// Shares the account client's single refresh chain and recovery observer.
    public convenience init(serverURL: URL, domainClient: NativeDomainClient) throws {
        try self.init(serverURL: serverURL, domainClient: domainClient, protocolClasses: nil)
    }

    init(serverURL: URL, domainClient: NativeDomainClient,
         protocolClasses: [URLProtocol.Type]?,
         uploadChunkSize: Int = DriveClient.defaultUploadChunkSize,
         settlementPollAttempts: Int = DriveClient.defaultSettlementPollAttempts,
         settlementPollDelayNanoseconds: UInt64 = DriveClient.defaultSettlementPollDelayNanoseconds) throws {
        try Self.validateServer(serverURL, permitsTestHost: protocolClasses != nil)
        self.serverURL = serverURL
        authorization = { try await domainClient.authorize(rejecting: $0) }
        onRepeatedRejection = { domainClient.reportDriveRejection($0) }
        self.protocolClasses = protocolClasses
        permitsTestHost = protocolClasses != nil
        usesAccountGrant = true
        self.uploadChunkSize = max(1, min(uploadChunkSize, DriveWriteContract.maxChunkBytes))
        self.settlementPollAttempts = max(1, settlementPollAttempts)
        self.settlementPollDelayNanoseconds = settlementPollDelayNanoseconds
    }

    init(serverURL: URL, testAuthorization: @escaping Authorization,
         protocolClasses: [URLProtocol.Type],
         uploadChunkSize: Int = DriveClient.defaultUploadChunkSize,
         settlementPollAttempts: Int = DriveClient.defaultSettlementPollAttempts,
         settlementPollDelayNanoseconds: UInt64 = 1_000_000) throws {
        try Self.validateServer(serverURL, permitsTestHost: true)
        self.serverURL = serverURL
        authorization = { try await testAuthorization($0 != nil) }
        onRepeatedRejection = { _ in }
        self.protocolClasses = protocolClasses
        permitsTestHost = true
        self.uploadChunkSize = max(1, min(uploadChunkSize, DriveWriteContract.maxChunkBytes))
        self.settlementPollAttempts = max(1, settlementPollAttempts)
        self.settlementPollDelayNanoseconds = settlementPollDelayNanoseconds
    }

    public func personalDrive() async throws -> DriveSpace {
        let url = try endpoint(path: "/graph/v1.0/me/drives")
        let response = try await json(url)
        let decoded: GraphCollection<ListedDrive>
        do {
            decoded = try NativeAPI.decode(
                GraphCollection<ListedDrive>.self,
                from: response,
                forbidden: DriveContract.forbiddenRawGraphFields
            )
        } catch {
            throw DriveFailure.invalidResponse
        }
        // `/me/drives` lists every space the account can see, not only the
        // personal one: OpenCloud adds the virtual "Shares" space and project or
        // mount-point spaces whose shape this client does not read. One such
        // element must not fail the whole listing; only well-formed personal
        // drives count, and there must be exactly one.
        let personal = decoded.value.compactMap(\.drive).filter { $0.driveType == "personal" }
        guard personal.count == 1, decoded.nextLink == nil else {
            throw DriveFailure.invalidResponse
        }
        return try DriveSpace(id: personal[0].id, name: personal[0].name)
    }

    public func rootPage() async throws -> DrivePage {
        let drive = try await personalDrive()
        return try await list(
            endpoint: endpoint(path: "/graph/v1.0/me/drive/root/children"),
            driveID: drive.id,
            parentID: DrivePage.rootParentID
        )
    }

    public func children(driveID: String, parentID: String) async throws -> DrivePage {
        _ = try DriveSpace(id: driveID, name: "Drive")
        _ = try checkedString(parentID, minimum: 1, maximum: 1_024)
        let drive = try encodedPathComponent(driveID)
        let parent = try encodedPathComponent(parentID)
        return try await list(
            endpoint: endpoint(
                percentEncodedPath: "/graph/v1.0/drives/\(drive)/items/\(parent)/children"
            ),
            driveID: driveID,
            parentID: parentID
        )
    }

    /// Streams the exact selected ETag to an account-cache staging file. The
    /// caller atomically promotes it only after this method verifies headers
    /// and length.
    public func download(_ item: DriveItem, to destination: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        guard item.kind == .file, let webDavURL = item.webDavURL, isDownloadURL(webDavURL),
              item.size <= Int64(Int.max) else {
            throw DriveFailure.invalidRequest
        }
        let token = try await bearer()
        let response = try await downloadAttempt(item, to: destination, token: token, progress: progress)
        if response.status == 401 {
            try? FileManager.default.removeItem(at: destination)
            let refreshed = try await bearer(rejecting: MatrixBearerRejection(accessToken: token))
            let second = try await downloadAttempt(item, to: destination, token: refreshed, progress: progress)
            if second.status == 401 { onRepeatedRejection(refreshed) }
            try validateDownload(second, item: item, destination: destination)
        } else {
            try validateDownload(response, item: item, destination: destination)
        }
    }

    private func list(endpoint first: URL, driveID: String,
                      parentID: String) async throws -> DrivePage {
        var next: URL? = first
        var seen = Set<String>()
        var items = [DriveItem]()
        var pages = 0
        var truncated = false

        while let current = next {
            guard pages < 100, allowedPageURL(current, matchingPath: first.path) else {
                throw DriveFailure.invalidResponse
            }
            pages += 1
            let body = try await json(current)
            let page: GraphCollection<GraphItem.Listed>
            do {
                page = try NativeAPI.decode(
                    GraphCollection<GraphItem.Listed>.self,
                    from: body,
                    forbidden: DriveContract.forbiddenRawGraphFields
                )
            } catch {
                throw DriveFailure.invalidResponse
            }
            for entry in page.value {
                if let id = entry.id, !seen.insert(id).inserted {
                    throw DriveFailure.invalidResponse
                }
                let suppliedURL: URL?
                if let rawURL = entry.rawWebDavURL {
                    guard let url = URL(string: rawURL), isDownloadURL(url) else {
                        throw DriveFailure.invalidResponse
                    }
                    suppliedURL = url
                } else {
                    suppliedURL = nil
                }
                guard let wire = entry.item else { continue }
                guard items.count < Self.listingLimit else {
                    truncated = true
                    continue
                }
                let url = try suppliedURL ?? fileURL(for: wire, in: driveID)
                guard let item = try? wire.item(webDavURL: url) else { continue }
                items.append(item)
            }
            if let value = page.nextLink {
                guard value.utf8.count <= 4_096, let url = URL(string: value),
                      allowedPageURL(url, matchingPath: first.path) else {
                    throw DriveFailure.invalidResponse
                }
                if items.count >= Self.listingLimit {
                    truncated = true
                    break
                }
                next = url
            } else {
                next = nil
            }
        }
        return try DrivePage(driveID: driveID, parentID: parentID, items: items,
                             isTruncated: truncated)
    }

    private func fileURL(for item: GraphItem, in driveID: String) throws -> URL? {
        // OpenCloud's Graph children omit webDavUrl. Its DAV space endpoint reads
        // the same file by the space-relative parentReference.path and name.
        guard item.file != nil, item.id.hasPrefix(driveID + "!"),
              let parent = item.parentReference, let path = parent.path,
              parent.driveId == nil || parent.driveId == driveID,
              path == "." || path.hasPrefix("/"), path.utf8.count <= 4_096 else { return nil }
        let folders = path == "/" || path == "." ? [] : path.dropFirst()
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let segments = [driveID] + folders + [item.name]
        guard segments.allSatisfy({ segment in
            !segment.isEmpty && segment != "." && segment != ".."
                && !segment.contains("/") && !segment.contains("\\")
                && !segment.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                && segment.utf8.count <= 1_024
        }) else { return nil }
        let encoded = try segments.map(encodedPathComponent)
        return try endpoint(percentEncodedPath: "/dav/spaces/" + encoded.joined(separator: "/"))
    }

    private func json(_ url: URL) async throws -> Data {
        let token = try await bearer()
        let first = try await response(url, token: token, maximumBodyBytes: 4_500_000)
        if first.status == 401 {
            let refreshed = try await bearer(rejecting: MatrixBearerRejection(accessToken: token))
            let second = try await response(url, token: refreshed, maximumBodyBytes: 4_500_000)
            if second.status == 401 { onRepeatedRejection(refreshed) }
            guard (200...299).contains(second.status) else { throw failure(second) }
            return second.body
        }
        guard (200...299).contains(first.status) else { throw failure(first) }
        return first.body
    }

    private func bearer(rejecting rejected: MatrixBearerRejection? = nil) async throws -> String {
        do { try Task.checkCancellation() }
        catch { throw DriveFailure.cancelled }
        do { return try await authorization(rejected) }
        catch { throw usesAccountGrant ? DriveFailure.serviceUnavailable(retryAfter: nil) : DriveFailure.reauthenticationRequired }
    }

    private func response(_ url: URL, token: String,
                          maximumBodyBytes: Int) async throws -> DriveHTTPResponse {
        guard allowedReadURL(url), Self.isBearer(token) else {
            throw DriveFailure.invalidRequest
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let operation = DriveDataOperation(
            request: request,
            protocolClasses: protocolClasses,
            maximumBodyBytes: maximumBodyBytes
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { operation.start($0) }
        } onCancel: {
            operation.cancel()
        }
    }

    private func downloadAttempt(_ item: DriveItem, to destination: URL,
                                 token: String,
                                 progress: @escaping @Sendable (Int64, Int64) -> Void)
        async throws -> DriveHTTPResponse {
        guard Self.isBearer(token), let webDavURL = item.webDavURL, allowedReadURL(webDavURL) else {
            throw DriveFailure.invalidRequest
        }
        var request = URLRequest(url: webDavURL)
        request.httpMethod = "GET"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue(item.etag, forHTTPHeaderField: "If-Match")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let operation = DriveDownloadOperation(
            request: request,
            destination: destination,
            protocolClasses: protocolClasses,
            maximumBodyBytes: item.size,
            progress: progress
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { operation.start($0) }
        } onCancel: {
            operation.cancel()
        }
    }

    private func validateDownload(_ response: DriveHTTPResponse, item: DriveItem,
                                  destination: URL) throws {
        guard (200...299).contains(response.status) else {
            try? FileManager.default.removeItem(at: destination)
            throw failure(response)
        }
        let values = try destination.resourceValues(forKeys: [.fileSizeKey])
        guard Int64(values.fileSize ?? -1) == item.size,
              Self.header("etag", in: response.headers) == item.etag else {
            try? FileManager.default.removeItem(at: destination)
            throw DriveFailure.invalidResponse
        }
    }

    private func failure(_ response: DriveHTTPResponse) -> DriveFailure {
        let raw = Self.header("x-atum-drive-denial", in: response.headers)
        let reason = raw.flatMap(DriveDenialReason.init(rawValue:)) ?? .unknown
        switch response.status {
        case 400 where reason == .invalidPath:
            return .denied(reason)
        case 401:
            return usesAccountGrant ? .serviceUnavailable(retryAfter: nil) : .reauthenticationRequired
        case 403:
            return .denied(reason)
        case 404:
            return .notFound
        case 409, 412:
            return .changed
        case 429:
            return .rateLimited(retryAfter: Self.retryAfter(response.headers))
        case 507:
            return .serverQuota
        case 503 where reason == .provisioning:
            return .provisioning(retryAfter: Self.retryAfter(response.headers))
        case 503:
            return .serviceUnavailable(retryAfter: Self.retryAfter(response.headers))
        default:
            return .invalidResponse
        }
    }

    private func endpoint(path: String) throws -> URL {
        guard path.first == "/", !path.contains("?") else { throw DriveFailure.invalidRequest }
        return try endpoint(percentEncodedPath: path)
    }

    private func endpoint(percentEncodedPath: String) throws -> URL {
        var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false)
        components?.percentEncodedPath = percentEncodedPath
        guard let url = components?.url, sameOrigin(url) else { throw DriveFailure.invalidRequest }
        return url
    }

    private func encodedPathComponent(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.count <= 1_024 else { throw DriveFailure.invalidRequest }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        guard let result = value.addingPercentEncoding(withAllowedCharacters: allowed),
              !result.isEmpty else { throw DriveFailure.invalidRequest }
        return result
    }

    private func allowedReadURL(_ url: URL) -> Bool {
        guard sameOrigin(url), url.user == nil, url.password == nil, url.fragment == nil else {
            return false
        }
        if url.path == Self.writeCapabilityPath { return url.query == nil }
        return url.path.hasPrefix("/graph/v1.0/") || url.path.hasPrefix("/dav/spaces/")
    }

    private func isDownloadURL(_ url: URL) -> Bool {
        allowedReadURL(url) && url.path.hasPrefix("/dav/spaces/") && url.query == nil
    }

    private func allowedPageURL(_ url: URL, matchingPath path: String) -> Bool {
        guard allowedReadURL(url), url.path == path else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        return (components.queryItems ?? []).allSatisfy {
            ["$skiptoken", "$top"].contains($0.name) && $0.value?.isEmpty == false
        }
    }

    private func sameOrigin(_ url: URL) -> Bool {
        url.scheme == serverURL.scheme && url.host == serverURL.host && url.port == serverURL.port
    }

    private static func validateServer(_ url: URL, permitsTestHost: Bool) throws {
        guard url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
              url.path.isEmpty, url.query == nil, url.fragment == nil,
              url.host == "drive.atumplatform.com"
                || (permitsTestHost && url.host == "drive.atum.test") else {
            throw DriveFailure.invalidAccount
        }
    }

    private static func isBearer(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 8_192 && !value.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0)
                || CharacterSet.controlCharacters.contains($0)
        }
    }

    private static func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private static func nonEmptyHeader(_ name: String, in headers: [String: String]) -> String? {
        guard let value = header(name, in: headers)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func retryAfter(_ headers: [String: String], maximum: Int = 300) -> Int? {
        guard let value = header("retry-after", in: headers),
              let seconds = Int(value), (1...maximum).contains(seconds) else { return nil }
        return seconds
    }

    // MARK: - DriveWriting (`atum.drive-write/1` `/operations` Transport)

    public var writeServerOrigin: URL? { serverURL }

    /// Every write path in `DriveClient` executes exclusively through the
    /// contracted `atum.drive-write/1` `/operations` and `/transfer` routes and
    /// stays 100% fail-closed behind `GET /atum/drive-write/v1/capability`.
    /// Zero stock DAV (`MKCOL`, `PUT`, `PROPFIND`) or `/data/` writes remain.
    public nonisolated static let contractedWriteTransportAvailable = true

    public func readWriteCapability() async -> DriveWriteCapability {
        guard Self.contractedWriteTransportAvailable else { return .disabled }
        return await fetchWriteCapability()
    }

    /// `GET /atum/drive-write/v1/capability` with the Drive bearer (one
    /// refresh on `401`) over the no-redirect transport. Only a `200` whose
    /// body passes strict `DriveWriteCapabilityDocument.decode` enables
    /// anything; `403 route_not_allowed` (stock / engine absent), `404`,
    /// `401`, `5xx`, `rollout: "off"`, forbidden fields, unknown fields,
    /// non-empty `teamSpace.grants`, a transport error, or a redirect all
    /// fail closed to `.disabled`.
    public func fetchWriteCapability() async -> DriveWriteCapability {
        do {
            let url = try endpoint(path: Self.writeCapabilityPath)
            let token = try await bearer()
            var reply = try await response(url, token: token, maximumBodyBytes: 65_536)
            if reply.status == 401 {
                let refreshed = try await bearer(rejecting: MatrixBearerRejection(accessToken: token))
                reply = try await response(url, token: refreshed, maximumBodyBytes: 65_536)
                if reply.status == 401 { onRepeatedRejection(refreshed) }
            }
            guard reply.status == 200 else {
                cachedCapabilityDocument = nil
                return .disabled
            }
            let document = try DriveWriteCapabilityDocument.decode(reply.body)
            let capability = document.toCapability()
            cachedCapabilityDocument = capability.isSupported ? document : nil
            return capability
        } catch {
            cachedCapabilityDocument = nil
            return .disabled
        }
    }

    public func createFolder(
        driveID: String,
        parentID: String,
        parentPath: [String],
        name: String,
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedKey = try validateOperationKey(operationKey)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedName = try DrivePathValidation.validateSegment(name)
        let resolvedParentID = try resolvePersonalParentID(driveID: driveID, parentID: parentID)

        let requestModel = DriveWriteOperationRequest.nonUpload(
            kind: .folder,
            parentID: resolvedParentID,
            name: validatedName
        )
        let bodyData: Data
        do {
            bodyData = try requestModel.encode()
        } catch {
            throw DriveWriteFailure.invalidRequest
        }

        let initial = try await postOperation(
            operationKey: validatedKey,
            body: bodyData,
            expectedKind: .folder,
            isCurrent: isCurrent
        )
        let settled = try await settleNonUploadOperation(
            initial: initial,
            operationKey: validatedKey,
            repostBody: bodyData,
            expectedKind: .folder,
            isCurrent: isCurrent
        )
        guard case let .folder(receipt) = settled.receipt,
              receipt.parentIDAtCreation == resolvedParentID else {
            throw DriveWriteFailure.invalidResponse
        }
        return DriveCreatedItem(
            id: receipt.id,
            operationKey: validatedKey,
            driveID: driveID,
            parentIDAtCreation: receipt.parentIDAtCreation,
            parentPath: validatedPath,
            name: settled.current?.name ?? validatedName,
            kind: .folder,
            webDavURL: nil,
            etag: settled.current?.etag,
            contentType: nil,
            size: 0,
            checksum: nil,
            publishedAt: receipt.createdAt
        )
    }

    public func createDocument(
        driveID: String,
        parentID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind,
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedKey = try validateOperationKey(operationKey)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedRawName = try DrivePathValidation.validateSegment(name)
        let normalizedName = try DrivePathValidation.validateSegment(kind.normalizedFileName(from: validatedRawName))
        let resolvedParentID = try resolvePersonalParentID(driveID: driveID, parentID: parentID)
        let template = DriveWriteContract.template(for: kind)
        let nonUploadKind: DriveWriteOperationRequest.NonUploadKind = kind == .spreadsheet ? .spreadsheet : .document
        let expectedGrant: DriveWriteGrant = kind == .spreadsheet ? .spreadsheet : .document

        let requestModel = DriveWriteOperationRequest.nonUpload(
            kind: nonUploadKind,
            parentID: resolvedParentID,
            name: normalizedName
        )
        let bodyData: Data
        do {
            bodyData = try requestModel.encode()
        } catch {
            throw DriveWriteFailure.invalidRequest
        }

        let initial = try await postOperation(
            operationKey: validatedKey,
            body: bodyData,
            expectedKind: expectedGrant,
            isCurrent: isCurrent
        )
        let settled = try await settleNonUploadOperation(
            initial: initial,
            operationKey: validatedKey,
            repostBody: bodyData,
            expectedKind: expectedGrant,
            isCurrent: isCurrent
        )
        guard case let .file(receipt) = settled.receipt,
              receipt.parentIDAtCreation == resolvedParentID,
              receipt.size == template.byteLength,
              receipt.checksum == template.checksum else {
            throw DriveWriteFailure.invalidResponse
        }
        return DriveCreatedItem(
            id: receipt.id,
            operationKey: validatedKey,
            driveID: driveID,
            parentIDAtCreation: receipt.parentIDAtCreation,
            parentPath: validatedPath,
            name: settled.current?.name ?? normalizedName,
            kind: .file,
            webDavURL: nil,
            etag: settled.current?.etag,
            contentType: template.mediaType,
            size: receipt.size,
            checksum: receipt.checksum,
            publishedAt: receipt.publishedAt
        )
    }

    public func uploadFile(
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
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedKey = try validateOperationKey(operationKey)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedName = try DrivePathValidation.validateSegment(fileName)
        let resolvedParentID = try resolvePersonalParentID(driveID: driveID, parentID: parentID)
        let effectiveMediaType = DriveWriteContract.isMediaType(contentType)
            ? contentType : "application/octet-stream"

        let totalBytes = try readableFileLength(at: fileURL)
        guard totalBytes >= 1 else {
            throw DriveWriteFailure.invalidRequest
        }
        let maxBytes = cachedCapabilityDocument?.limits.maxUploadBytes ?? DriveWriteContract.maxUploadBytes
        if totalBytes > maxBytes {
            throw DriveWriteFailure.fileTooLarge(limitBytes: maxBytes)
        }
        let checksum = try await DriveWriteContract.computeSHA1Checksum(ofFileAt: fileURL)
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }

        let requestModel = DriveWriteOperationRequest.upload(
            parentID: resolvedParentID,
            name: validatedName,
            byteLength: totalBytes,
            mediaType: effectiveMediaType,
            checksum: checksum
        )
        let requestBody: Data
        do {
            requestBody = try requestModel.encode()
        } catch {
            throw DriveWriteFailure.invalidRequest
        }

        let transferURL = try operationTransferURL(key: validatedKey)
        var existing: DriveWriteOperationDocument?
        if resumeExistingOperation {
            do {
                let doc = try await readOperation(operationKey: validatedKey, isCurrent: isCurrent)
                guard doc.operationKey == validatedKey, doc.kind == .upload else {
                    throw DriveWriteFailure.invalidResponse
                }
                if doc.state != .pending || doc.resume != "repost" {
                    existing = doc
                }
            } catch DriveWriteFailure.uploadNotFound {
                // The journal precedes POST. If it never arrived, create with the same key.
            }
        }
        let currentDoc: DriveWriteOperationDocument
        if let existing {
            currentDoc = existing
        } else {
            currentDoc = try await postOperation(
                operationKey: validatedKey,
                body: requestBody,
                expectedKind: .upload,
                isCurrent: isCurrent
            )
            guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
            do {
                try onOperationAccepted(validatedKey, transferURL)
            } catch {
                _ = try? await cancelOperation(operationKey: validatedKey, isCurrent: isCurrent)
                throw error
            }
        }

        if let committed = try verifyOrThrowTerminalUpload(
            currentDoc,
            driveID: driveID,
            expectedParentID: resolvedParentID,
            parentPath: validatedPath,
            fallbackFileName: validatedName,
            contentType: effectiveMediaType,
            totalBytes: totalBytes,
            checksum: checksum,
            transferURL: transferURL
        ) {
            progress(totalBytes, totalBytes)
            return committed
        }

        var offset: Int64
        if currentDoc.state == .unknown || currentDoc.phase == .finalizing || currentDoc.phase == .cancelling {
            // A stale transfer offset cannot authorize more bytes during settlement.
            offset = totalBytes
        } else if let transfer = currentDoc.transfer {
            guard transfer.length == totalBytes, (0...totalBytes).contains(transfer.offset) else {
                throw DriveWriteFailure.invalidResponse
            }
            offset = transfer.offset
            progress(offset, totalBytes)
        } else {
            throw DriveWriteFailure.invalidResponse
        }

        if offset < totalBytes {
            let handle: FileHandle
            do {
                handle = try FileHandle(forReadingFrom: fileURL)
            } catch {
                throw DriveWriteFailure.fileUnreadable
            }
            defer { try? handle.close() }

            let effectiveChunkLimit = min(
                uploadChunkSize,
                cachedCapabilityDocument?.limits.maxChunkBytes ?? DriveWriteContract.maxChunkBytes
            )
            var conflictRetries = 0

            while offset < totalBytes {
                guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
                let remaining = totalBytes - offset
                let chunkCount = Int(min(Int64(effectiveChunkLimit), remaining))
                let chunk: Data
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    guard let readData = try handle.read(upToCount: chunkCount),
                          readData.count == chunkCount else {
                        throw DriveWriteFailure.fileUnreadable
                    }
                    chunk = readData
                } catch let failure as DriveWriteFailure {
                    throw failure
                } catch {
                    throw DriveWriteFailure.fileUnreadable
                }

                let patchOffset = offset
                let response = try await sendWrite(isCurrent: isCurrent) { token in
                    var request = try makeTransferRequest(
                        url: transferURL,
                        method: "PATCH",
                        token: token,
                        body: chunk
                    )
                    request.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
                    request.setValue(String(patchOffset), forHTTPHeaderField: "Upload-Offset")
                    request.setValue("application/offset+octet-stream", forHTTPHeaderField: "Content-Type")
                    request.setValue(String(chunk.count), forHTTPHeaderField: "Content-Length")
                    return request
                }

                if response.status == 204 {
                    let expected = patchOffset + Int64(chunk.count)
                    guard let rawOffset = Self.header("upload-offset", in: response.headers),
                          let acknowledged = Int64(rawOffset),
                          acknowledged == expected else {
                        throw DriveWriteFailure.invalidResponse
                    }
                    offset = acknowledged
                    conflictRetries = 0
                    progress(offset, totalBytes)
                    continue
                }

                if response.status == 409 {
                    // Case 1: CAS conflict returning the winning OperationDocument.
                    if let doc = try? DriveWriteOperationDocument.decode(response.body) {
                        guard doc.operationKey == validatedKey, doc.kind == .upload else {
                            throw DriveWriteFailure.invalidResponse
                        }
                        if let committed = try verifyOrThrowTerminalUpload(
                            doc,
                            driveID: driveID,
                            expectedParentID: resolvedParentID,
                            parentPath: validatedPath,
                            fallbackFileName: validatedName,
                            contentType: effectiveMediaType,
                            totalBytes: totalBytes,
                            checksum: checksum,
                            transferURL: transferURL
                        ) {
                            progress(totalBytes, totalBytes)
                            return committed
                        }
                        if doc.state == .unknown || doc.phase == .finalizing || doc.phase == .cancelling {
                            break
                        }
                        if let transfer = doc.transfer,
                           transfer.length == totalBytes,
                           (0...totalBytes).contains(transfer.offset) {
                            offset = transfer.offset
                            progress(offset, totalBytes)
                            if offset == totalBytes {
                                break
                            }
                            if conflictRetries < 2 {
                                conflictRetries += 1
                                continue
                            }
                        }
                        throw DriveWriteFailure.invalidResponse
                    }

                    // Case 2: Refusal envelope (`name_taken` vs `invalid_chunk` / `invalid_request` reconciliation).
                    if let refusal = try? DriveWriteRefusalDocument.decode(response.body) {
                        if refusal.reason == .nameTaken {
                            throw DriveWriteFailure.alreadyExists
                        }
                        if refusal.reason == .invalidChunk || refusal.reason == .invalidRequest {
                            let reconciled = try await readOperation(operationKey: validatedKey, isCurrent: isCurrent)
                            guard reconciled.operationKey == validatedKey, reconciled.kind == .upload else {
                                throw DriveWriteFailure.invalidResponse
                            }
                            if let committed = try verifyOrThrowTerminalUpload(
                                reconciled,
                                driveID: driveID,
                                expectedParentID: resolvedParentID,
                                parentPath: validatedPath,
                                fallbackFileName: validatedName,
                                contentType: effectiveMediaType,
                                totalBytes: totalBytes,
                                checksum: checksum,
                                transferURL: transferURL
                            ) {
                                progress(totalBytes, totalBytes)
                                return committed
                            }
                            if reconciled.state == .unknown
                                || reconciled.phase == .finalizing
                                || reconciled.phase == .cancelling {
                                break
                            }
                            if let transfer = reconciled.transfer {
                                guard transfer.length == totalBytes,
                                      (0...totalBytes).contains(transfer.offset) else {
                                    throw DriveWriteFailure.invalidResponse
                                }
                                offset = transfer.offset
                                progress(offset, totalBytes)
                                if offset == totalBytes {
                                    break
                                }
                                if refusal.reason == .invalidChunk, conflictRetries < 2 {
                                    conflictRetries += 1
                                    continue
                                }
                            }
                        }
                        throw mapRefusal(refusal, headers: response.headers)
                    }
                    throw DriveWriteFailure.invalidResponse
                }

                throw writeFailure(response, operationContext: true)
            }
        }

        // All bytes sent (or finalizing): settle via `GET /atum/drive-write/v1/operations/{key}`
        // until the provider publication proof commits or reaches a terminal/sealed state.
        return try await settleUploadOperation(
            operationKey: validatedKey,
            driveID: driveID,
            expectedParentID: resolvedParentID,
            parentPath: validatedPath,
            fallbackFileName: validatedName,
            contentType: effectiveMediaType,
            totalBytes: totalBytes,
            checksum: checksum,
            transferURL: transferURL,
            isCurrent: isCurrent
        )
    }

    public func readOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedKey = try validateOperationKey(operationKey)
        let url = try operationURL(key: validatedKey)
        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeOperationRequest(url: url, method: "GET", token: token)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }
        guard response.status == 200 else {
            throw writeFailure(response, operationContext: true)
        }
        do {
            let doc = try DriveWriteOperationDocument.decode(response.body)
            guard doc.operationKey == validatedKey else { throw DriveWriteFailure.invalidResponse }
            return doc
        } catch let failure as DriveWriteFailure {
            throw failure
        } catch {
            throw DriveWriteFailure.invalidResponse
        }
    }

    public func cancelOperation(
        operationKey: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument? {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedKey = try validateOperationKey(operationKey)
        let url = try operationURL(key: validatedKey)
        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeOperationRequest(url: url, method: "DELETE", token: token)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }
        if response.status == 404 {
            return nil
        }
        guard response.status == 200 else {
            throw writeFailure(response, operationContext: true)
        }
        do {
            let doc = try DriveWriteOperationDocument.decode(response.body)
            guard doc.operationKey == validatedKey else { throw DriveWriteFailure.invalidResponse }
            return doc
        } catch let failure as DriveWriteFailure {
            throw failure
        } catch {
            throw DriveWriteFailure.invalidResponse
        }
    }

    private func postOperation(
        operationKey: String,
        body: Data,
        expectedKind: DriveWriteGrant,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument {
        let url = try operationsCollectionURL()
        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeOperationRequest(url: url, method: "POST", token: token, body: body)
            request.setValue(operationKey, forHTTPHeaderField: "Atum-Operation-Key")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
            return request
        }
        guard [200, 201, 202].contains(response.status) else {
            throw writeFailure(response, operationContext: false)
        }
        do {
            let doc = try DriveWriteOperationDocument.decode(response.body)
            guard doc.operationKey == operationKey, doc.kind == expectedKind else {
                throw DriveWriteFailure.invalidResponse
            }
            return doc
        } catch let failure as DriveWriteFailure {
            throw failure
        } catch {
            throw DriveWriteFailure.invalidResponse
        }
    }

    private func settleNonUploadOperation(
        initial: DriveWriteOperationDocument,
        operationKey: String,
        repostBody: Data,
        expectedKind: DriveWriteGrant,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveWriteOperationDocument {
        var doc = initial
        var reposted = false
        for attempt in 0..<settlementPollAttempts {
            switch doc.state {
            case .committed:
                return doc
            case .conflict:
                throw DriveWriteFailure.alreadyExists
            case .failed:
                throw mapOperationFailureReason(doc.reason)
            case .unknown:
                if doc.sealed {
                    throw DriveWriteFailure.publicationUnconfirmed
                }
                if attempt + 1 >= settlementPollAttempts {
                    throw DriveWriteFailure.settlementPending(retryAfter: doc.retryAfterSeconds)
                }
                if settlementPollDelayNanoseconds > 0 {
                    try await Task.sleep(nanoseconds: settlementPollDelayNanoseconds)
                }
                guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
                doc = try await readOperation(operationKey: operationKey, isCurrent: isCurrent)
                guard doc.kind == expectedKind else { throw DriveWriteFailure.invalidResponse }
            case .pending:
                if attempt + 1 >= settlementPollAttempts {
                    throw DriveWriteFailure.settlementPending(retryAfter: doc.retryAfterSeconds)
                }
                if doc.resume == "repost", !reposted {
                    reposted = true
                    doc = try await postOperation(
                        operationKey: operationKey,
                        body: repostBody,
                        expectedKind: expectedKind,
                        isCurrent: isCurrent
                    )
                } else {
                    if settlementPollDelayNanoseconds > 0 {
                        try await Task.sleep(nanoseconds: settlementPollDelayNanoseconds)
                    }
                    guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
                    doc = try await readOperation(operationKey: operationKey, isCurrent: isCurrent)
                    guard doc.kind == expectedKind else { throw DriveWriteFailure.invalidResponse }
                }
            }
        }
        throw DriveWriteFailure.settlementPending(retryAfter: doc.retryAfterSeconds)
    }

    private func settleUploadOperation(
        operationKey: String,
        driveID: String,
        expectedParentID: String,
        parentPath: [String],
        fallbackFileName: String,
        contentType: String,
        totalBytes: Int64,
        checksum: String,
        transferURL: URL,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt {
        var lastRetryAfter: Int?
        for attempt in 0..<settlementPollAttempts {
            guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
            let doc = try await readOperation(operationKey: operationKey, isCurrent: isCurrent)
            guard doc.operationKey == operationKey, doc.kind == .upload else {
                throw DriveWriteFailure.invalidResponse
            }
            if let committed = try verifyOrThrowTerminalUpload(
                doc,
                driveID: driveID,
                expectedParentID: expectedParentID,
                parentPath: parentPath,
                fallbackFileName: fallbackFileName,
                contentType: contentType,
                totalBytes: totalBytes,
                checksum: checksum,
                transferURL: transferURL
            ) {
                return committed
            }
            lastRetryAfter = doc.retryAfterSeconds
            if attempt + 1 >= settlementPollAttempts {
                throw DriveWriteFailure.settlementPending(retryAfter: lastRetryAfter)
            }
            if settlementPollDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: settlementPollDelayNanoseconds)
            }
        }
        throw DriveWriteFailure.settlementPending(retryAfter: lastRetryAfter)
    }

    private func verifyOrThrowTerminalUpload(
        _ doc: DriveWriteOperationDocument,
        driveID: String,
        expectedParentID: String,
        parentPath: [String],
        fallbackFileName: String,
        contentType: String,
        totalBytes: Int64,
        checksum: String,
        transferURL: URL
    ) throws -> DriveUploadReceipt? {
        switch doc.state {
        case .committed:
            guard case let .file(receipt) = doc.receipt,
                  receipt.parentIDAtCreation == expectedParentID,
                  receipt.size == totalBytes,
                  receipt.checksum == checksum else {
                throw DriveWriteFailure.invalidResponse
            }
            return DriveUploadReceipt(
                operationKey: doc.operationKey,
                driveID: driveID,
                parentIDAtCreation: receipt.parentIDAtCreation,
                parentPath: parentPath,
                fileName: doc.current?.name ?? fallbackFileName,
                contentType: contentType,
                bytesUploaded: receipt.size,
                uploadLocation: transferURL,
                etag: doc.current?.etag,
                provisionalFileID: receipt.id,
                checksum: receipt.checksum,
                publishedAt: receipt.publishedAt
            )
        case .conflict:
            throw DriveWriteFailure.alreadyExists
        case .failed:
            throw mapOperationFailureReason(doc.reason)
        case .unknown:
            if doc.sealed {
                throw DriveWriteFailure.publicationUnconfirmed
            }
            // Plan §4.8: online unsealed `unknown` remains in progress for same-key status polling.
            return nil
        case .pending:
            return nil
        }
    }

    private func sendWrite(
        isCurrent: @escaping NativeDispatchGate = { true },
        _ buildRequest: (String) throws -> URLRequest
    ) async throws -> DriveHTTPResponse {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let token = try await writeBearer()
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let firstRequest = try buildRequest(token)
        try assertNoForbiddenWriteHeaders(firstRequest)
        let first = try await performWriteOperation(firstRequest)
        if first.status == 401 {
            guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
            let refreshed = try await writeBearer(rejecting: MatrixBearerRejection(accessToken: token))
            guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
            let secondRequest = try buildRequest(refreshed)
            try assertNoForbiddenWriteHeaders(secondRequest)
            let second = try await performWriteOperation(secondRequest)
            if second.status == 401, isCurrent() {
                onRepeatedRejection(refreshed)
            }
            return second
        }
        return first
    }

    private func writeBearer(rejecting rejected: MatrixBearerRejection? = nil) async throws -> String {
        if Task.isCancelled { throw DriveWriteFailure.cancelled }
        do {
            let token = try await authorization(rejected)
            guard Self.isBearer(token) else { throw DriveWriteFailure.unauthenticated }
            return token
        } catch let failure as DriveWriteFailure {
            throw failure
        } catch is CancellationError {
            throw DriveWriteFailure.cancelled
        } catch {
            throw DriveWriteFailure.unauthenticated
        }
    }

    private func performWriteOperation(_ request: URLRequest) async throws -> DriveHTTPResponse {
        let operation = DriveDataOperation(
            request: request,
            protocolClasses: protocolClasses,
            maximumBodyBytes: 1_048_576
        )
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { operation.start($0) }
            } onCancel: {
                operation.cancel()
            }
        } catch let failure as DriveFailure {
            throw mapTransportFailure(failure)
        } catch is CancellationError {
            throw DriveWriteFailure.cancelled
        } catch {
            throw DriveWriteFailure.serviceUnavailable(retryAfter: nil)
        }
    }

    private func makeOperationRequest(
        url: URL,
        method: String,
        token: String,
        body: Data? = nil
    ) throws -> URLRequest {
        guard allowedOperationURL(url), Self.isBearer(token) else {
            throw DriveWriteFailure.invalidRequest
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpBody = body
        return request
    }

    private func makeTransferRequest(
        url: URL,
        method: String,
        token: String,
        body: Data? = nil
    ) throws -> URLRequest {
        guard allowedOperationTransferURL(url) else {
            throw DriveWriteFailure.redirectRefused
        }
        guard Self.isBearer(token) else {
            throw DriveWriteFailure.unauthenticated
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpBody = body
        return request
    }

    private func assertNoForbiddenWriteHeaders(_ request: URLRequest) throws {
        for key in (request.allHTTPHeaderFields ?? [:]).keys {
            let lowered = key.lowercased()
            if lowered == "cookie" || lowered == "origin" || lowered.hasPrefix("x-atum-") {
                throw DriveWriteFailure.invalidRequest
            }
        }
    }

    private func validateOperationKey(_ raw: String) throws -> String {
        guard DriveWriteContract.isUUID(raw) else {
            throw DriveWriteFailure.invalidRequest
        }
        return raw
    }

    private func resolvePersonalParentID(driveID: String, parentID: String) throws -> String {
        guard DriveWriteContract.isSpaceID(driveID) else {
            throw DriveWriteFailure.denied(.notOwner)
        }
        if let capabilitySpaceID = cachedCapabilityDocument?.space.id,
           capabilitySpaceID != driveID {
            throw DriveWriteFailure.denied(.notOwner)
        }
        if parentID == DrivePage.rootParentID {
            guard let rootID = cachedCapabilityDocument?.space.rootID
                ?? DriveWriteContract.personalRootID(from: driveID),
                  DriveWriteContract.isPersonalNodeID(rootID, inSpace: driveID) else {
                throw DriveWriteFailure.denied(.notOwner)
            }
            return rootID
        }
        guard DriveWriteContract.isPersonalNodeID(parentID, inSpace: driveID) else {
            throw DriveWriteFailure.denied(.notOwner)
        }
        return parentID
    }

    private func operationsCollectionURL() throws -> URL {
        do {
            return try endpoint(path: DriveWriteContract.operationsPath)
        } catch {
            throw DriveWriteFailure.invalidRequest
        }
    }

    private func operationURL(key: String) throws -> URL {
        guard DriveWriteContract.isUUID(key) else { throw DriveWriteFailure.invalidRequest }
        do {
            return try endpoint(path: "\(DriveWriteContract.operationsPath)/\(key)")
        } catch {
            throw DriveWriteFailure.invalidRequest
        }
    }

    private func operationTransferURL(key: String) throws -> URL {
        guard DriveWriteContract.isUUID(key) else { throw DriveWriteFailure.invalidRequest }
        do {
            return try endpoint(path: "\(DriveWriteContract.operationsPath)/\(key)/transfer")
        } catch {
            throw DriveWriteFailure.invalidRequest
        }
    }

    private func allowedOperationURL(_ url: URL) -> Bool {
        guard sameOrigin(url), url.scheme == "https",
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              !DrivePathValidation.hasDotSegment(in: url.path) else {
            return false
        }
        if url.path == DriveWriteContract.operationsPath {
            return true
        }
        let prefix = DriveWriteContract.operationsPath + "/"
        guard url.path.hasPrefix(prefix) else { return false }
        let suffix = String(url.path.dropFirst(prefix.count))
        return DriveWriteContract.isUUID(suffix)
    }

    private func allowedOperationTransferURL(_ url: URL) -> Bool {
        sameOrigin(url) && DrivePathValidation.isVerifiedOperationTransferURL(url, matchingOrigin: serverURL)
    }

    private func readableFileLength(at url: URL) throws -> Int64 {
        guard url.isFileURL else { throw DriveWriteFailure.fileUnreadable }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size >= 0 else {
                throw DriveWriteFailure.fileUnreadable
            }
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw DriveWriteFailure.fileUnreadable
            }
            return Int64(size)
        } catch let failure as DriveWriteFailure {
            throw failure
        } catch {
            throw DriveWriteFailure.fileUnreadable
        }
    }

    private func mapTransportFailure(_ failure: DriveFailure) -> DriveWriteFailure {
        switch failure {
        case .cancelled: .cancelled
        case .offline: .offline
        case .timedOut: .timedOut
        case .secureConnectionFailed: .secureConnectionFailed
        case .redirectRefused: .redirectRefused
        case let .serviceUnavailable(retryAfter): .serviceUnavailable(retryAfter: retryAfter)
        case let .rateLimited(retryAfter): .rateLimited(retryAfter: retryAfter)
        case .responseTooLarge, .invalidResponse: .invalidResponse
        case .invalidAccount, .invalidRequest: .invalidRequest
        case .reauthenticationRequired: .unauthenticated
        case let .denied(reason): .denied(reason)
        case .serverQuota: .storageFull
        case .lowDisk: .lowDisk
        case .notFound: .parentNotFound
        case .changed: .alreadyExists
        case .provisioning(let retryAfter): .serviceUnavailable(retryAfter: retryAfter)
        case .providerUnavailable: .serviceUnavailable(retryAfter: nil)
        case .storageUnavailable: .fileUnreadable
        }
    }

    private func mapOperationFailureReason(_ reason: String?) -> DriveWriteFailure {
        switch reason {
        case "name_taken":
            return .alreadyExists
        case "stale_parent":
            return .parentNotFound
        case "quota_exceeded":
            return .storageFull
        case "upload_lost", "expired", "abandoned":
            return .uploadNotFound
        case "invalid_name":
            return .invalidName
        default:
            // Any other authoritative `state == "failed"` document permanently closes this
            // operationKey on the server (`provider_unqualified`, `provider_unavailable`,
            // `cancelled`, `checksum_mismatch`, `invalid_request`, denial reasons, etc.).
            return .operationFailed(reason: reason)
        }
    }

    private func mapRefusal(_ refusal: DriveWriteRefusalDocument, headers: [String: String]) -> DriveWriteFailure {
        let retry = Self.retryAfter(headers, maximum: 3_600)
        switch refusal.reason {
        case .invalidName:
            return .invalidName
        case .invalidRequest, .invalidChunk, .invalidOperationKey, .lengthRequired,
             .operationKeyReused, .checksumMismatch:
            return .invalidRequest
        case .notOwner:
            return .denied(.notOwner)
        case .writeDenied:
            return .denied(.writeDenied)
        case .grantDisabled:
            return .denied(.grantDisabled)
        case .rolloutWithdrawn:
            return .denied(.rolloutWithdrawn)
        case .routeNotAllowed:
            return .denied(.routeNotAllowed)
        case .operationNotFound:
            return .uploadNotFound
        case .staleParent:
            return .parentNotFound
        case .nameTaken:
            return .alreadyExists
        case .tooLarge:
            let limit = cachedCapabilityDocument?.limits.maxUploadBytes ?? DriveWriteContract.maxUploadBytes
            return .fileTooLarge(limitBytes: limit)
        case .tooManyOperations, .tooManyUploads:
            return .rateLimited(retryAfter: retry)
        case .quotaExceeded:
            return .storageFull
        case .providerUnqualified, .providerUnavailable, .driveWriteStarting:
            return .serviceUnavailable(retryAfter: retry)
        }
    }

    private func writeFailure(_ response: DriveHTTPResponse, operationContext: Bool) -> DriveWriteFailure {
        if response.status == 401 {
            return .unauthenticated
        }
        if let refusal = try? DriveWriteRefusalDocument.decode(response.body) {
            return mapRefusal(refusal, headers: response.headers)
        }
        let raw = Self.header("x-atum-drive-denial", in: response.headers)
        if let raw, let refusalReason = DriveWriteRefusalReason(rawValue: raw) {
            return mapRefusal(
                DriveWriteRefusalDocument(schemaVersion: 1, error: "drive_write_\(response.status)", reason: refusalReason),
                headers: response.headers
            )
        }
        let reason = raw.flatMap(DriveDenialReason.init(rawValue:)) ?? .unknown
        let retry = Self.retryAfter(response.headers, maximum: 3_600)
        switch response.status {
        case 400 where reason == .invalidPath:
            return .denied(.invalidPath)
        case 400:
            return .invalidRequest
        case 403:
            return .denied(reason)
        case 404:
            return operationContext ? .uploadNotFound : .parentNotFound
        case 409:
            return .alreadyExists
        case 413:
            let limit = cachedCapabilityDocument?.limits.maxUploadBytes ?? DriveWriteContract.maxUploadBytes
            return .fileTooLarge(limitBytes: limit)
        case 429:
            return .rateLimited(retryAfter: retry)
        case 507:
            return .storageFull
        case 503:
            return .serviceUnavailable(retryAfter: retry)
        default:
            return .invalidResponse
        }
    }
}

private struct GraphCollection<Value: Decodable>: Decodable {
    let value: [Value]
    let nextLink: String?

    private enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
    }
}

private struct GraphDrive: Decodable {
    let id: String
    let name: String
    let driveType: String
}

/// One element of `/me/drives`, kept only when it is a well-formed drive. The
/// credential scan still covers the whole raw collection before decoding.
private struct ListedDrive: Decodable {
    let drive: GraphDrive?

    init(from decoder: any Decoder) throws {
        drive = try? GraphDrive(from: decoder)
    }
}

private struct GraphItem: Decodable {
    struct Folder: Decodable { let childCount: Int? }
    struct File: Decodable { let mimeType: String? }
    struct ParentReference: Decodable {
        let driveId: String?
        let id: String?
        let path: String?
    }

    struct Listed: Decodable {
        let id: String?
        let rawWebDavURL: String?
        let item: GraphItem?

        private enum CodingKeys: String, CodingKey {
            case id
            case webDavURL = "webDavUrl"
        }

        init(from decoder: any Decoder) throws {
            // Check IDs and URLs even when unrelated metadata cannot be decoded.
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            id = try? fields?.decode(String.self, forKey: .id)
            do {
                rawWebDavURL = try fields?.decodeIfPresent(String.self, forKey: .webDavURL)
            } catch {
                rawWebDavURL = nil
                item = nil
                return
            }
            item = try? GraphItem(from: decoder)
        }
    }

    let id: String
    let name: String
    let eTag: String
    let size: Int64
    let lastModifiedDateTime: String?
    let folder: Folder?
    let file: File?
    let parentReference: ParentReference?

    func item(webDavURL: URL?) throws -> DriveItem {
        guard (folder == nil) != (file == nil) else { throw DriveFailure.invalidResponse }
        // A file is read through its WebDAV address; only folders may lack one.
        guard file == nil || webDavURL != nil else { throw DriveFailure.invalidResponse }
        let modifiedAt: Date?
        if let lastModifiedDateTime {
            modifiedAt = Self.date(lastModifiedDateTime)
        } else {
            modifiedAt = nil
        }
        return try DriveItem(
            id: id,
            name: name,
            kind: folder == nil ? .file : .folder,
            etag: eTag,
            size: size,
            webDavURL: webDavURL,
            modifiedAt: modifiedAt,
            mimeType: file?.mimeType,
            parentDriveID: parentReference?.driveId,
            parentID: parentReference?.id
        )
    }

    private static func date(_ value: String) -> Date? {
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = precise.date(from: value) { return parsed }
        if let dot = value.firstIndex(of: ".") {
            let suffix = value[dot...]
            if let zone = suffix.firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
                let fraction = value[value.index(after: dot)..<zone]
                if fraction.count > 6 {
                    let shortened = String(value[..<value.index(after: dot)])
                        + String(fraction.prefix(6)) + String(value[zone...])
                    if let parsed = precise.date(from: shortened) { return parsed }
                }
            }
        }
        return ISO8601DateFormatter().date(from: value)
    }
}

private struct DriveHTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

private class DriveOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let lock = NSLock()
    let request: URLRequest
    let protocolClasses: [URLProtocol.Type]?
    var session: URLSession?
    var task: URLSessionTask?
    var continuation: CheckedContinuation<DriveHTTPResponse, any Error>?
    var status: Int?
    var headers = [String: String]()
    var accepted = false
    var finished = false

    init(request: URLRequest, protocolClasses: [URLProtocol.Type]?) {
        self.request = request
        self.protocolClasses = protocolClasses
    }

    func start(_ continuation: CheckedContinuation<DriveHTTPResponse, any Error>) {
        let newTask: URLSessionTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 300
            configuration.waitsForConnectivity = false
            if let protocolClasses { configuration.protocolClasses = protocolClasses }
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self,
                                     delegateQueue: queue)
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            return task
        }
        guard let newTask else {
            continuation.resume(throwing: DriveFailure.cancelled)
            return
        }
        newTask.resume()
    }

    func cancel() { finish(.failure(DriveFailure.cancelled)) }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(DriveFailure.redirectRefused))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              http.url == request.url else {
            completionHandler(.cancel)
            finish(.failure(DriveFailure.invalidResponse))
            return
        }
        do {
            try prepareForResponse(status: http.statusCode)
        } catch {
            completionHandler(.cancel)
            finish(.failure(error))
            return
        }
        lock.withLock {
            status = http.statusCode
            headers = http.allHeaderFields.reduce(into: [:]) { result, entry in
                guard let key = entry.key as? String else { return }
                result[key] = String(describing: entry.value)
            }
            accepted = true
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive data: Data) {
        consume(data)
    }

    func consume(_ data: Data) {}
    func prepareForResponse(status: Int) throws {}

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: (any Error)?) {
        if let error {
            finish(.failure(Self.transportFailure(error)))
        } else {
            complete()
        }
    }

    private static func transportFailure(_ error: any Error) -> DriveFailure {
        let code = (error as? URLError)?.code
            ?? URLError.Code(rawValue: (error as NSError).code)
        switch code {
        case .cancelled: return .cancelled
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return .offline
        case .timedOut: return .timedOut
        case .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired:
            return .secureConnectionFailed
        default:
            return .serviceUnavailable(retryAfter: nil)
        }
    }

    func complete() {
        let response: DriveHTTPResponse? = lock.withLock {
            guard accepted, let status else { return nil }
            return DriveHTTPResponse(status: status, headers: headers, body: Data())
        }
        finish(response.map(Result.success) ?? .failure(DriveFailure.invalidResponse))
    }

    func finish(_ result: Result<DriveHTTPResponse, any Error>) {
        let state: (CheckedContinuation<DriveHTTPResponse, any Error>?, URLSessionTask?, URLSession?) = lock.withLock {
            guard !finished else { return (nil, nil, nil) }
            finished = true
            let value = (continuation, task, session)
            continuation = nil
            task = nil
            session = nil
            return value
        }
        state.1?.cancel()
        state.2?.invalidateAndCancel()
        state.0?.resume(with: result)
    }
}

private final class DriveDataOperation: DriveOperation, @unchecked Sendable {
    private let maximumBodyBytes: Int
    private var bytes = Data()

    init(request: URLRequest, protocolClasses: [URLProtocol.Type]?, maximumBodyBytes: Int) {
        self.maximumBodyBytes = maximumBodyBytes
        super.init(request: request, protocolClasses: protocolClasses)
    }

    override func consume(_ data: Data) {
        let tooLarge = lock.withLock { () -> Bool in
            guard !finished else { return false }
            guard bytes.count <= maximumBodyBytes - data.count else { return true }
            bytes.append(data)
            return false
        }
        if tooLarge { finish(.failure(DriveFailure.responseTooLarge)) }
    }

    override func complete() {
        let response: DriveHTTPResponse? = lock.withLock {
            guard accepted, let status else { return nil }
            return DriveHTTPResponse(status: status, headers: headers, body: bytes)
        }
        finish(response.map(Result.success) ?? .failure(DriveFailure.invalidResponse))
    }
}

private final class DriveDownloadOperation: DriveOperation, @unchecked Sendable {
    private let destination: URL
    private let maximumBodyBytes: Int64
    private let progress: @Sendable (Int64, Int64) -> Void
    private let fileLock = NSLock()
    private var written: Int64 = 0
    private var handle: FileHandle?
    private var streamsBody = false

    init(request: URLRequest, destination: URL, protocolClasses: [URLProtocol.Type]?,
         maximumBodyBytes: Int64,
         progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destination = destination
        self.maximumBodyBytes = maximumBodyBytes
        self.progress = progress
        super.init(request: request, protocolClasses: protocolClasses)
    }

    override func start(_ continuation: CheckedContinuation<DriveHTTPResponse, any Error>) {
        try? FileManager.default.removeItem(at: destination)
        super.start(continuation)
    }

    override func prepareForResponse(status: Int) throws {
        guard (200...299).contains(status) else {
            try? FileManager.default.removeItem(at: destination)
            fileLock.withLock { streamsBody = false }
            return
        }
        do {
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw DriveFailure.storageUnavailable
            }
            var protectedURL = destination
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try protectedURL.setResourceValues(values)
            #if os(iOS)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: destination.path
            )
            #endif
            let opened = try FileHandle(forWritingTo: destination)
            fileLock.withLock {
                handle = opened
                streamsBody = true
                written = 0
            }
            progress(0, maximumBodyBytes)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw DriveFailure.storageUnavailable
        }
    }

    override func consume(_ data: Data) {
        do {
            guard fileLock.withLock({ streamsBody }) else { return }
            let completed: Int64 = try fileLock.withLock {
                guard streamsBody, let handle,
                      written <= maximumBodyBytes - Int64(data.count) else {
                    throw DriveFailure.responseTooLarge
                }
                try handle.write(contentsOf: data)
                written += Int64(data.count)
                return written
            }
            progress(completed, maximumBodyBytes)
        } catch let failure as DriveFailure {
            finish(.failure(failure))
        } catch {
            finish(.failure(DriveFailure.storageUnavailable))
        }
    }

    override func complete() {
        do {
            try closeHandle()
            super.complete()
        } catch {
            finish(.failure(DriveFailure.storageUnavailable))
        }
    }

    override func finish(_ result: Result<DriveHTTPResponse, any Error>) {
        try? closeHandle()
        if case .failure = result { try? FileManager.default.removeItem(at: destination) }
        super.finish(result)
    }

    private func closeHandle() throws {
        try fileLock.withLock {
            streamsBody = false
            if let handle {
                try handle.close()
                self.handle = nil
            }
        }
    }
}
