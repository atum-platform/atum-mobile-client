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

/// Live WebDAV (`MKCOL`, `PUT`) and nested TUS 1.0.0 upload writer for
/// `drive.atumplatform.com`.
@MainActor public protocol DriveWriting: AnyObject {
    var writeServerOrigin: URL? { get }
    /// What this account may create here (`atum.drive-write/1` §4.2).
    /// Fails closed: any error or unknown answer is `.disabled`.
    func readWriteCapability() async -> DriveWriteCapability
    func itemExists(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> Bool
    func createFolder(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem
    func createDocument(
        driveID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem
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
    ) async throws -> DriveUploadReceipt
    func cancelUpload(location: URL, isCurrent: @escaping NativeDispatchGate) async
}

public extension DriveWriting {
    var writeServerOrigin: URL? { nil }

    /// A writer that does not read the server's capability grants nothing,
    /// so an older server or an unconfigured double never enables `+`.
    func readWriteCapability() async -> DriveWriteCapability { .disabled }

    func itemExists(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> Bool {
        false
    }

    func createFolder(
        driveID: String,
        parentPath: [String],
        name: String
    ) async throws -> DriveCreatedItem {
        try await createFolder(
            driveID: driveID,
            parentPath: parentPath,
            name: name,
            isCurrent: { true }
        )
    }

    func createDocument(
        driveID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind
    ) async throws -> DriveCreatedItem {
        try await createDocument(
            driveID: driveID,
            parentPath: parentPath,
            name: name,
            kind: kind,
            isCurrent: { true }
        )
    }

    func uploadFile(
        driveID: String,
        parentPath: [String],
        fileURL: URL,
        fileName: String,
        contentType: String
    ) async throws -> DriveUploadReceipt {
        try await uploadFile(
            driveID: driveID,
            parentPath: parentPath,
            fileURL: fileURL,
            fileName: fileName,
            contentType: contentType,
            resumeLocation: nil,
            previousBytesSent: 0,
            onCreatedLocation: { _ in },
            onProvisionalFileID: { _ in },
            progress: { _, _ in },
            isCurrent: { true }
        )
    }

    func uploadFile(
        driveID: String,
        parentPath: [String],
        fileURL: URL,
        fileName: String,
        contentType: String,
        resumeLocation: URL?,
        onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DriveUploadReceipt {
        try await uploadFile(
            driveID: driveID,
            parentPath: parentPath,
            fileURL: fileURL,
            fileName: fileName,
            contentType: contentType,
            resumeLocation: resumeLocation,
            previousBytesSent: 0,
            onCreatedLocation: onCreatedLocation,
            onProvisionalFileID: { _ in },
            progress: progress,
            isCurrent: { true }
        )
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
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> DriveUploadReceipt {
        try await uploadFile(
            driveID: driveID,
            parentPath: parentPath,
            fileURL: fileURL,
            fileName: fileName,
            contentType: contentType,
            resumeLocation: resumeLocation,
            previousBytesSent: previousBytesSent,
            onCreatedLocation: onCreatedLocation,
            onProvisionalFileID: { _ in },
            progress: progress,
            isCurrent: { true }
        )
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
        progress: @escaping @Sendable (Int64, Int64) -> Void,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveUploadReceipt {
        try await uploadFile(
            driveID: driveID,
            parentPath: parentPath,
            fileURL: fileURL,
            fileName: fileName,
            contentType: contentType,
            resumeLocation: resumeLocation,
            previousBytesSent: previousBytesSent,
            onCreatedLocation: onCreatedLocation,
            onProvisionalFileID: { _ in },
            progress: progress,
            isCurrent: isCurrent
        )
    }

    func cancelUpload(location: URL) async {
        await cancelUpload(location: location, isCurrent: { true })
    }
}

/// Graph/WebDAV and nested TUS 1.0.0 client for `drive.atumplatform.com`.
@MainActor public final class DriveClient: DriveReading, DriveWriting {
    typealias Authorization = @MainActor @Sendable (_ forceRefresh: Bool) async throws -> String
    private static let listingLimit = 500
    static let defaultUploadChunkSize = 1_048_576
    static let writeCapabilityPath = "/atum/drive-write/v1/capability"

    private var usesAccountGrant = false
    private let serverURL: URL
    private let authorization: @MainActor @Sendable (MatrixBearerRejection?) async throws -> String
    private let onRepeatedRejection: @MainActor (String) -> Void
    private let protocolClasses: [URLProtocol.Type]?
    private let permitsTestHost: Bool
    private let uploadChunkSize: Int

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
    }

    /// Shares the account client's single refresh chain and recovery observer.
    public convenience init(serverURL: URL, domainClient: NativeDomainClient) throws {
        try self.init(serverURL: serverURL, domainClient: domainClient, protocolClasses: nil)
    }

    init(serverURL: URL, domainClient: NativeDomainClient,
         protocolClasses: [URLProtocol.Type]?,
         uploadChunkSize: Int = DriveClient.defaultUploadChunkSize) throws {
        try Self.validateServer(serverURL, permitsTestHost: protocolClasses != nil)
        self.serverURL = serverURL
        authorization = { try await domainClient.authorize(rejecting: $0) }
        onRepeatedRejection = { domainClient.reportDriveRejection($0) }
        self.protocolClasses = protocolClasses
        permitsTestHost = protocolClasses != nil
        usesAccountGrant = true
        self.uploadChunkSize = max(1, uploadChunkSize)
    }

    init(serverURL: URL, testAuthorization: @escaping Authorization,
         protocolClasses: [URLProtocol.Type],
         uploadChunkSize: Int = DriveClient.defaultUploadChunkSize) throws {
        try Self.validateServer(serverURL, permitsTestHost: true)
        self.serverURL = serverURL
        authorization = { try await testAuthorization($0 != nil) }
        onRepeatedRejection = { _ in }
        self.protocolClasses = protocolClasses
        permitsTestHost = true
        self.uploadChunkSize = max(1, uploadChunkSize)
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

    private static func retryAfter(_ headers: [String: String]) -> Int? {
        guard let value = header("retry-after", in: headers),
              let seconds = Int(value), (1...300).contains(seconds) else { return nil }
        return seconds
    }

    // MARK: - DriveWriting (WebDAV MKCOL/PUT & Nested TUS 1.0.0)

    private enum WriteContext {
        case webDAVWrite
        case tusCreate
        case tusTransfer
    }

    public func createFolder(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedDriveID = try validateWriteDriveID(driveID)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedName = try DrivePathValidation.validateSegment(name)
        let url = try webDAVItemURL(driveID: validatedDriveID, parentPath: validatedPath, name: validatedName)

        let response = try await sendWrite(isCurrent: isCurrent) { token in
            try makeWriteRequest(url: url, method: "MKCOL", token: token)
        }
        guard (200...299).contains(response.status) else {
            throw writeFailure(response, context: .webDAVWrite)
        }
        return DriveCreatedItem(
            driveID: validatedDriveID,
            parentPath: validatedPath,
            name: validatedName,
            kind: .folder,
            webDavURL: url,
            etag: Self.nonEmptyHeader("etag", in: response.headers),
            contentType: nil,
            size: 0
        )
    }

    public func createDocument(
        driveID: String,
        parentPath: [String],
        name: String,
        kind: DriveNewFileKind,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> DriveCreatedItem {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedDriveID = try validateWriteDriveID(driveID)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedRawName = try DrivePathValidation.validateSegment(name)
        let normalizedName = try DrivePathValidation.validateSegment(kind.normalizedFileName(from: validatedRawName))
        let url = try webDAVItemURL(driveID: validatedDriveID, parentPath: validatedPath, name: normalizedName)
        let payload = kind.starterData

        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeWriteRequest(url: url, method: "PUT", token: token, body: payload)
            request.setValue(kind.contentType, forHTTPHeaderField: "Content-Type")
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
            request.setValue(String(payload.count), forHTTPHeaderField: "Content-Length")
            return request
        }
        // OpenCloud PUT returns 201 Created for a new file and 204 No Content
        // (or 200 OK) when overwriting an existing resource. Only 201 proves
        // create-only semantics; treat 200/204 as a collision rather than
        // silently claiming a new document was created.
        if response.status == 200 || response.status == 204 {
            throw DriveWriteFailure.alreadyExists
        }
        guard response.status == 201 else {
            throw writeFailure(response, context: .webDAVWrite)
        }
        return DriveCreatedItem(
            driveID: validatedDriveID,
            parentPath: validatedPath,
            name: normalizedName,
            kind: .file,
            webDavURL: url,
            etag: Self.nonEmptyHeader("etag", in: response.headers),
            contentType: kind.contentType,
            size: Int64(payload.count)
        )
    }

    public var writeServerOrigin: URL? { serverURL }

    /// Sol R2 P1 #2: `DriveClient` does not yet implement the contracted
    /// `atum.drive-write/1` `/operations` transport (Platform `OD-5` / `W1a`).
    /// Keep production RD-9 writes compiled OFF so a live capability `200` can
    /// never activate ordinary WebDAV or `/data/` writes outside the contracted
    /// operation routes.
    public static let contractedWriteTransportAvailable = false

    public func readWriteCapability() async -> DriveWriteCapability {
        guard Self.contractedWriteTransportAvailable else { return .disabled }
        return await fetchWriteCapability()
    }

    /// `GET /atum/drive-write/v1/capability` with the Drive bearer (one
    /// refresh on `401`) over the no-redirect transport. Only a `200` whose
    /// body passes `DriveWriteCapability.decode` enables anything; `403
    /// route_not_allowed` (engine absent), `404`, `401`, `5xx`, a transport
    /// error or a redirect are all `.disabled`.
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
            guard reply.status == 200 else { return .disabled }
            return DriveWriteCapability.decode(reply.body)
        } catch {
            return .disabled
        }
    }

    public func itemExists(
        driveID: String,
        parentPath: [String],
        name: String,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> Bool {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedDriveID = try validateWriteDriveID(driveID)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedName = try DrivePathValidation.validateSegment(name)
        let url = try webDAVItemURL(driveID: validatedDriveID, parentPath: validatedPath, name: validatedName)
        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeWriteRequest(url: url, method: "PROPFIND", token: token)
            request.setValue("0", forHTTPHeaderField: "Depth")
            return request
        }
        if response.status == 404 { return false }
        if (200...299).contains(response.status) { return true }
        throw writeFailure(response, context: .webDAVWrite)
    }

    public func uploadFile(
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
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let validatedDriveID = try validateWriteDriveID(driveID)
        let validatedPath = try DrivePathValidation.validatePath(parentPath)
        let validatedName = try DrivePathValidation.validateSegment(fileName)
        guard !contentType.isEmpty, contentType.utf8.count <= 255,
              !contentType.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
            throw DriveWriteFailure.invalidRequest
        }
        let totalBytes = try readableFileLength(at: fileURL)
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }

        var uploadURL: URL?
        var offset: Int64
        var finalETag: String?
        var provisionalFileID: String?

        if let resumeLocation {
            guard allowedTUSTransferURL(resumeLocation) else {
                throw DriveWriteFailure.redirectRefused
            }
            guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
            if let existing = try await headUploadOffset(
                at: resumeLocation,
                totalBytes: totalBytes,
                isCurrent: isCurrent
            ) {
                uploadURL = resumeLocation
                offset = existing.offset
                finalETag = existing.etag
                if let fileID = existing.provisionalFileID {
                    provisionalFileID = fileID
                    onProvisionalFileID(fileID)
                }
                progress(offset, totalBytes)
            } else {
                // Once a transfer handle was created and persisted, a 404/410 on
                // HEAD can mean the final PATCH was already accepted/published
                // before the app exited or before progress persisted. Never
                // blindly start a fresh POST that could duplicate or overwrite.
                _ = previousBytesSent
                throw DriveWriteFailure.uploadNotFound
            }
        } else {
            let created = try await createUploadSession(
                driveID: validatedDriveID,
                parentPath: validatedPath,
                fileName: validatedName,
                totalBytes: totalBytes,
                onCreatedLocation: onCreatedLocation,
                isCurrent: isCurrent
            )
            uploadURL = created.location
            offset = created.offset
            finalETag = created.etag
            if let fileID = created.provisionalFileID {
                provisionalFileID = fileID
                onProvisionalFileID(fileID)
            }
            progress(offset, totalBytes)
        }

        if offset == totalBytes {
            return DriveUploadReceipt(
                driveID: validatedDriveID,
                parentPath: validatedPath,
                fileName: validatedName,
                contentType: contentType,
                bytesUploaded: totalBytes,
                uploadLocation: uploadURL,
                etag: finalETag,
                provisionalFileID: provisionalFileID
            )
        }

        guard let activeUploadURL = uploadURL else {
            throw DriveWriteFailure.invalidResponse
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw DriveWriteFailure.fileUnreadable
        }
        defer { try? handle.close() }

        var conflictRetries = 0
        while offset < totalBytes {
            guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
            let remaining = totalBytes - offset
            let chunkCount = Int(min(Int64(uploadChunkSize), remaining))
            let chunk: Data
            do {
                try handle.seek(toOffset: UInt64(offset))
                guard let readData = try handle.read(upToCount: chunkCount), !readData.isEmpty else {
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
                var request = try makeTransferRequest(url: activeUploadURL, method: "PATCH", token: token, body: chunk)
                request.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
                request.setValue(String(patchOffset), forHTTPHeaderField: "Upload-Offset")
                request.setValue("application/offset+octet-stream", forHTTPHeaderField: "Content-Type")
                request.setValue(String(chunk.count), forHTTPHeaderField: "Content-Length")
                return request
            }

            if (200...299).contains(response.status) {
                // Capture OC-FileId before checking Upload-Offset so even a
                // malformed 2xx response never discards a server-issued file ID.
                if let fileID = Self.nonEmptyHeader("oc-fileid", in: response.headers) {
                    provisionalFileID = fileID
                    onProvisionalFileID(fileID)
                }
                let expected = patchOffset + Int64(chunk.count)
                guard let rawOffset = Self.header("upload-offset", in: response.headers),
                      let acknowledged = Int64(rawOffset),
                      acknowledged == expected else {
                    throw DriveWriteFailure.invalidResponse
                }
                offset = acknowledged
                conflictRetries = 0
                if let etag = Self.nonEmptyHeader("etag", in: response.headers) {
                    finalETag = etag
                }
                progress(offset, totalBytes)
            } else if response.status == 409, conflictRetries < 2 {
                conflictRetries += 1
                guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
                guard let authoritative = try await headUploadOffset(
                    at: activeUploadURL,
                    totalBytes: totalBytes,
                    isCurrent: isCurrent
                ) else {
                    throw DriveWriteFailure.uploadNotFound
                }
                offset = authoritative.offset
                if let etag = authoritative.etag { finalETag = etag }
                if let fileID = authoritative.provisionalFileID {
                    provisionalFileID = fileID
                    onProvisionalFileID(fileID)
                }
                progress(offset, totalBytes)
            } else {
                throw writeFailure(response, context: .tusTransfer)
            }
        }

        return DriveUploadReceipt(
            driveID: validatedDriveID,
            parentPath: validatedPath,
            fileName: validatedName,
            contentType: contentType,
            bytesUploaded: totalBytes,
            uploadLocation: activeUploadURL,
            etag: finalETag,
            provisionalFileID: provisionalFileID
        )
    }

    public func cancelUpload(location: URL, isCurrent: @escaping NativeDispatchGate) async {
        guard !Task.isCancelled, isCurrent(), allowedTUSTransferURL(location) else { return }
        _ = try? await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeTransferRequest(url: location, method: "DELETE", token: token)
            request.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
            return request
        }
    }

    private func createUploadSession(
        driveID: String,
        parentPath: [String],
        fileName: String,
        totalBytes: Int64,
        onCreatedLocation: @escaping @MainActor (URL) throws -> Void,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> (
        location: URL?,
        offset: Int64,
        etag: String?,
        provisionalFileID: String?,
        completedOnCreate: Bool
    ) {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        let collectionURL = try webDAVCollectionURL(driveID: driveID, parentPath: parentPath)
        let metadata = "filename " + Data(fileName.utf8).base64EncodedString()
        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeWriteRequest(url: collectionURL, method: "POST", token: token)
            request.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
            request.setValue(String(totalBytes), forHTTPHeaderField: "Upload-Length")
            request.setValue(metadata, forHTTPHeaderField: "Upload-Metadata")
            return request
        }
        guard (200...299).contains(response.status) else {
            throw writeFailure(response, context: .tusCreate)
        }
        let etag = Self.nonEmptyHeader("etag", in: response.headers)
        let provisionalFileID = Self.nonEmptyHeader("oc-fileid", in: response.headers)
        let rawLocation = Self.nonEmptyHeader("location", in: response.headers)

        // OpenCloud's zero-byte TUS POST creates the file immediately and returns
        // 201 Created with an empty or omitted Location header.
        if totalBytes == 0, rawLocation == nil {
            return (nil, 0, etag, provisionalFileID, true)
        }
        guard let rawLocation else {
            throw DriveWriteFailure.invalidResponse
        }
        guard let resolved = URL(string: rawLocation, relativeTo: collectionURL)?.absoluteURL,
              allowedTUSTransferURL(resolved) else {
            throw DriveWriteFailure.redirectRefused
        }
        guard isCurrent() else {
            throw DriveWriteFailure.cancelled
        }
        do {
            try onCreatedLocation(resolved)
        } catch {
            // If persisting the transfer handle fails, abort before sending
            // any PATCH bytes and best-effort cancel the unused server session.
            await cancelUpload(location: resolved, isCurrent: isCurrent)
            throw error
        }
        return (resolved, 0, etag, provisionalFileID, totalBytes == 0)
    }

    private func headUploadOffset(
        at location: URL,
        totalBytes: Int64,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> (offset: Int64, etag: String?, provisionalFileID: String?)? {
        guard !Task.isCancelled, isCurrent() else { throw DriveWriteFailure.cancelled }
        guard allowedTUSTransferURL(location) else {
            throw DriveWriteFailure.redirectRefused
        }
        let response = try await sendWrite(isCurrent: isCurrent) { token in
            var request = try makeTransferRequest(url: location, method: "HEAD", token: token)
            request.setValue("1.0.0", forHTTPHeaderField: "Tus-Resumable")
            return request
        }
        if response.status == 404 || response.status == 410 {
            return nil
        }
        guard (200...299).contains(response.status) else {
            throw writeFailure(response, context: .tusTransfer)
        }
        guard let rawOffset = Self.header("upload-offset", in: response.headers),
              let parsedOffset = Int64(rawOffset),
              (0...totalBytes).contains(parsedOffset) else {
            throw DriveWriteFailure.invalidResponse
        }
        return (
            parsedOffset,
            Self.nonEmptyHeader("etag", in: response.headers),
            Self.nonEmptyHeader("oc-fileid", in: response.headers)
        )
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

    private func makeWriteRequest(
        url: URL,
        method: String,
        token: String,
        body: Data? = nil
    ) throws -> URLRequest {
        guard allowedDAVWriteURL(url), Self.isBearer(token) else {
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
        guard allowedTUSTransferURL(url) else {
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

    private func validateWriteDriveID(_ driveID: String) throws -> String {
        guard !driveID.isEmpty, driveID.utf8.count >= 3, driveID.utf8.count <= 512,
              !driveID.contains("/"), !driveID.contains("\\"),
              !driveID.contains("?"), !driveID.contains("#"),
              !driveID.unicodeScalars.contains(where: { $0.value == 0 || CharacterSet.controlCharacters.contains($0) }) else {
            throw DriveWriteFailure.invalidRequest
        }
        return driveID
    }

    private func webDAVItemURL(driveID: String, parentPath: [String], name: String) throws -> URL {
        do {
            let encoded = try ([driveID] + parentPath + [name]).map(encodedPathComponent)
            return try endpoint(percentEncodedPath: "/dav/spaces/" + encoded.joined(separator: "/"))
        } catch {
            throw DriveWriteFailure.invalidRequest
        }
    }

    private func webDAVCollectionURL(driveID: String, parentPath: [String]) throws -> URL {
        do {
            let encoded = try ([driveID] + parentPath).map(encodedPathComponent)
            let suffix = parentPath.isEmpty ? "" : "/"
            return try endpoint(percentEncodedPath: "/dav/spaces/" + encoded.joined(separator: "/") + suffix)
        } catch {
            throw DriveWriteFailure.invalidRequest
        }
    }

    private func allowedDAVWriteURL(_ url: URL) -> Bool {
        guard sameOrigin(url), url.scheme == "https",
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              !Self.hasDotSegment(in: url.path) else {
            return false
        }
        return url.path.hasPrefix("/dav/spaces/") && url.path.count > "/dav/spaces/".count
    }

    private func allowedTUSTransferURL(_ url: URL) -> Bool {
        sameOrigin(url) && DrivePathValidation.isVerifiedTUSTransferURL(url)
    }

    private static func hasDotSegment(in path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).contains {
            $0 == "." || $0 == ".."
        }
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

    private func writeFailure(_ response: DriveHTTPResponse, context: WriteContext) -> DriveWriteFailure {
        let raw = Self.header("x-atum-drive-denial", in: response.headers)
        let reason = raw.flatMap(DriveDenialReason.init(rawValue:)) ?? .unknown
        switch response.status {
        case 400 where reason == .invalidPath:
            return .denied(.invalidPath)
        case 400:
            return .invalidRequest
        case 401:
            return .unauthenticated
        case 403:
            return .denied(reason)
        case 404:
            return context == .tusTransfer ? .uploadNotFound : .parentNotFound
        case 405, 409, 412:
            return .alreadyExists
        case 410:
            return context == .tusTransfer ? .uploadNotFound : .parentNotFound
        case 413:
            return .fileTooLarge(limitBytes: nil)
        case 429:
            return .rateLimited(retryAfter: Self.retryAfter(response.headers))
        case 507:
            return .storageFull
        case 503:
            return .serviceUnavailable(retryAfter: Self.retryAfter(response.headers))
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
