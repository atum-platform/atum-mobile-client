import Foundation

// MARK: - Platform Work Phone API (`atum.mobile-native-api/1.6` + `atum.work-phone/1`)

public protocol MobileWorkPlatformAPI: Sendable {
    @MainActor func fetchWorkCapabilities(
        account: OIDCRestoredAccount?,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkNativeMeResponse

    @MainActor func registerWorkPhone(
        _ request: MobileWorkPhoneRegisterRequest,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkPhoneRegisterResponse

    @MainActor func revokeWorkPhone(
        phoneID: NativeID,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkPhoneRevokeResponse

    @MainActor func workPhoneHosts(
        phoneID: NativeID,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkHostsResponse

    @MainActor func mintWorkPhoneAssertion(
        phoneID: NativeID,
        request: MobileWorkMintRequest,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkMintResponse
}

public enum MobileWorkClientFailure: Error, Equatable, Sendable {
    case invalidEndpoint
    case requestTooLarge
    case responseTooLarge
    case redirectRefused
    case authenticationRefused
    case transportUnavailable
    case invalidResponse
    case cancelled
    case platform(MobileWorkPlatformError)
    case door(MobileWorkDoorError)
}

extension NativeDomainClient: MobileWorkPlatformAPI {
    private static let workPhoneBase = "https://api.atumplatform.com/api/matrix/v1/work/phone"

    public func fetchWorkCapabilities(
        account: OIDCRestoredAccount? = nil,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> MobileWorkNativeMeResponse {
        try await meWithWorkCapabilities(for: account, dispatchGate: dispatchGate)
    }

    public func registerWorkPhone(
        _ request: MobileWorkPhoneRegisterRequest,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> MobileWorkPhoneRegisterResponse {
        let url = URL(string: Self.workPhoneBase + "/registration")!
        let body: Data
        do { body = try JSONEncoder().encode(request) }
        catch { throw MobileWorkClientFailure.invalidResponse }
        guard body.count <= MobileWorkContract.doorRequestMaxBytes else {
            throw MobileWorkClientFailure.requestTooLarge
        }
        let response = try await workPhoneResponse(url: url, method: "POST", body: body, dispatchGate: dispatchGate)
        return try Self.decodePlatformResponse(response, acceptedStatuses: [200, 201]) {
            try MobileWorkPhoneRegisterResponse.decode($0)
        }
    }

    public func revokeWorkPhone(
        phoneID: NativeID,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> MobileWorkPhoneRevokeResponse {
        guard let url = URL(string: Self.workPhoneBase + "/registration/" + phoneID.rawValue) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let response = try await workPhoneResponse(url: url, method: "DELETE", body: Data(), dispatchGate: dispatchGate)
        return try Self.decodePlatformResponse(response, acceptedStatuses: [200]) {
            try MobileWorkPhoneRevokeResponse.decode($0)
        }
    }

    public func workPhoneHosts(
        phoneID: NativeID,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> MobileWorkHostsResponse {
        guard let url = URL(string: Self.workPhoneBase + "/" + phoneID.rawValue + "/hosts") else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let response = try await workPhoneResponse(url: url, method: "GET", body: nil, dispatchGate: dispatchGate)
        return try Self.decodePlatformResponse(response, acceptedStatuses: [200]) {
            try MobileWorkHostsResponse.decode($0)
        }
    }

    public func mintWorkPhoneAssertion(
        phoneID: NativeID,
        request: MobileWorkMintRequest,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> MobileWorkMintResponse {
        guard let url = URL(string: Self.workPhoneBase + "/" + phoneID.rawValue + "/assertion") else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let body: Data
        do { body = try JSONEncoder().encode(request) }
        catch { throw MobileWorkClientFailure.invalidResponse }
        let response = try await workPhoneResponse(url: url, method: "POST", body: body, dispatchGate: dispatchGate)
        return try Self.decodePlatformResponse(response, acceptedStatuses: [200]) {
            try MobileWorkMintResponse.decode($0)
        }
    }

    private static func decodePlatformResponse<T>(
        _ response: (status: Int, headers: [String: String], body: Data),
        acceptedStatuses: Set<Int>,
        decode: (Data) throws -> T
    ) throws -> T {
        if acceptedStatuses.contains(response.status) {
            do { return try decode(response.body) }
            catch { throw MobileWorkClientFailure.invalidResponse }
        }
        if response.status == 401 {
            throw MobileWorkClientFailure.authenticationRefused
        }
        if let error = try? MobileWorkPlatformError.decode(response.body),
           error.error.expectedStatus == response.status {
            throw MobileWorkClientFailure.platform(error)
        }
        if response.status >= 500 {
            throw MobileWorkClientFailure.transportUnavailable
        }
        throw MobileWorkClientFailure.invalidResponse
    }
}

// MARK: - Direct Mac Door API (`/atum/phone/v1/*`)

public protocol MobileWorkDoorAPI: Sendable {
    @MainActor func status(
        endpoint: String, assertion: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkDoorStatusResponse

    @MainActor func threadsFirstPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadsFirstPageResponse

    @MainActor func threadsNextPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup, cursor: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadsNextPageResponse

    @MainActor func threadDetail(
        endpoint: String, assertion: String, threadID: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadDetailResponse

    @MainActor func threadHistory(
        endpoint: String, assertion: String, threadID: String, cursor: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadHistoryResponse

    @MainActor func threadEvents(
        endpoint: String, assertion: String, threadID: String, after: String, waitSeconds: Int,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkEventsResponse

    @MainActor func sendReply(
        endpoint: String, assertion: String, threadID: String, request: MobileWorkReplyRequest,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkReplyResponse

    @MainActor func submitAnswer(
        endpoint: String, assertion: String, threadID: String, requestID: String, wireBody: Data,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkAnswerResponse

    @MainActor func requestChallenge(
        endpoint: String, assertion: String, threadID: String, requestID: String,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkChallengeResponse

    @MainActor func submitDecision(
        endpoint: String, assertion: String, threadID: String, requestID: String,
        request: MobileWorkDecisionRequest, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkDecisionResponse
}

/// Hardened direct HTTP client for the Mac phone door (`/atum/phone/v1/*`).
///
/// Enforces:
/// - `https://` Platform-returned endpoint matching the suffix allowlist (D-7).
/// - Zero cookies, zero redirects, `Cache-Control: no-store`, bounded request/response bodies.
/// - `Authorization: AtumWorkPhone <assertion>` (never an owner bearer!) + `x-atum-work-phone-contract: 1`.
/// - Synchronous `NativeDispatchGate` check on `@MainActor` right before `URLSession` start.
@MainActor
public final class MobileWorkDoorClient: MobileWorkDoorAPI {
    private let allowedEndpointSuffixes: [String]
    private let protocolClasses: [URLProtocol.Type]?

    public init(
        allowedEndpointSuffixes: [String] = MobileWorkContract.defaultAllowedEndpointSuffixes,
        protocolClasses: [URLProtocol.Type]? = nil
    ) {
        self.allowedEndpointSuffixes = allowedEndpointSuffixes.map { $0.lowercased() }
        self.protocolClasses = protocolClasses
    }

    public func isAllowedEndpoint(_ endpoint: String) -> Bool {
        guard let url = URL(string: endpoint),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil,
              url.path.isEmpty || url.path == "/" else {
            return false
        }
        return allowedEndpointSuffixes.contains { suffix in
            host.hasSuffix(suffix) && host.count > suffix.count
        }
    }

    public func status(
        endpoint: String, assertion: String, dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkDoorStatusResponse {
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/status")
        let data = try await send(url: url, method: "GET", assertion: assertion, body: nil,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkDoorStatusResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func threadsFirstPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkThreadsFirstPageResponse {
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads",
                               queryItems: [URLQueryItem(name: "group", value: group.rawValue)])
        let data = try await send(url: url, method: "GET", assertion: assertion, body: nil,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkThreadsFirstPageResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func threadsNextPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup, cursor: String,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkThreadsNextPageResponse {
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads",
                               queryItems: [
                                   URLQueryItem(name: "group", value: group.rawValue),
                                   URLQueryItem(name: "cursor", value: cursor),
                               ])
        let data = try await send(url: url, method: "GET", assertion: assertion, body: nil,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkThreadsNextPageResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func threadDetail(
        endpoint: String, assertion: String, threadID: String,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkThreadDetailResponse {
        let safeID = try validateOpaqueSegment(threadID)
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeID)")
        let data = try await send(url: url, method: "GET", assertion: assertion, body: nil,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkThreadDetailResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func threadHistory(
        endpoint: String, assertion: String, threadID: String, cursor: String,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkThreadHistoryResponse {
        let safeID = try validateOpaqueSegment(threadID)
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeID)/history",
                               queryItems: [URLQueryItem(name: "cursor", value: cursor)])
        let data = try await send(url: url, method: "GET", assertion: assertion, body: nil,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkThreadHistoryResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    nonisolated static func eventsTimeout(waitSeconds: Int) -> TimeInterval {
        let clampedWait = max(0, min(MobileWorkContract.eventsWaitMaxSeconds, waitSeconds))
        return TimeInterval(clampedWait + 10)
    }

    nonisolated static func sessionConfiguration(
        timeout: TimeInterval,
        protocolClasses: [URLProtocol.Type]?
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeout
        // Plan §10 / P2: resource deadline never outlives the request timeout (e.g. `wait + 10 s`).
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        if let protocolClasses { config.protocolClasses = protocolClasses }
        return config
    }

    public func threadEvents(
        endpoint: String, assertion: String, threadID: String, after: String, waitSeconds: Int,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkEventsResponse {
        let safeID = try validateOpaqueSegment(threadID)
        let clampedWait = max(0, min(MobileWorkContract.eventsWaitMaxSeconds, waitSeconds))
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeID)/events",
                               queryItems: [
                                   URLQueryItem(name: "after", value: after),
                                   URLQueryItem(name: "wait", value: String(clampedWait)),
                               ])
        // Plan §10: phone's request & resource timeout for events is `wait + 10 s`.
        let data = try await send(url: url, method: "GET", assertion: assertion, body: nil,
                                  timeout: Self.eventsTimeout(waitSeconds: clampedWait),
                                  dispatchGate: dispatchGate)
        do { return try MobileWorkEventsResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func sendReply(
        endpoint: String, assertion: String, threadID: String, request: MobileWorkReplyRequest,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkReplyResponse {
        let safeID = try validateOpaqueSegment(threadID)
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeID)/reply")
        let body: Data
        do { body = try JSONEncoder().encode(request) }
        catch { throw MobileWorkClientFailure.invalidResponse }
        let data = try await send(url: url, method: "POST", assertion: assertion, body: body,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkReplyResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func submitAnswer(
        endpoint: String, assertion: String, threadID: String, requestID: String, wireBody: Data,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkAnswerResponse {
        let safeThread = try validateOpaqueSegment(threadID)
        let safeReq = try validateOpaqueSegment(requestID)
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeThread)/requests/\(safeReq)/answer")
        let data = try await send(url: url, method: "POST", assertion: assertion, body: wireBody,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkAnswerResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func requestChallenge(
        endpoint: String, assertion: String, threadID: String, requestID: String,
        dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkChallengeResponse {
        let safeThread = try validateOpaqueSegment(threadID)
        let safeReq = try validateOpaqueSegment(requestID)
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeThread)/requests/\(safeReq)/challenge")
        let data = try await send(url: url, method: "POST", assertion: assertion, body: Data("{}".utf8),
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkChallengeResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    public func submitDecision(
        endpoint: String, assertion: String, threadID: String, requestID: String,
        request: MobileWorkDecisionRequest, dispatchGate: NativeDispatchGate = { true }
    ) async throws -> MobileWorkDecisionResponse {
        let safeThread = try validateOpaqueSegment(threadID)
        let safeReq = try validateOpaqueSegment(requestID)
        let url = try buildURL(endpoint: endpoint, pathSuffix: "/threads/\(safeThread)/requests/\(safeReq)/decision")
        let body: Data
        do { body = try JSONEncoder().encode(request) }
        catch { throw MobileWorkClientFailure.invalidResponse }
        let data = try await send(url: url, method: "POST", assertion: assertion, body: body,
                                  timeout: 15, dispatchGate: dispatchGate)
        do { return try MobileWorkDecisionResponse.decode(data) }
        catch { throw MobileWorkClientFailure.invalidResponse }
    }

    // MARK: Internals

    private func validateOpaqueSegment(_ value: String) throws -> String {
        do {
            return try checkedString(value, minimum: 1, maximum: 256, pattern: MobileWorkWireCheck.opaqueIDPattern)
        } catch {
            throw MobileWorkClientFailure.invalidEndpoint
        }
    }

    private func buildURL(endpoint: String, pathSuffix: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard isAllowedEndpoint(endpoint) else { throw MobileWorkClientFailure.invalidEndpoint }
        let trimmed = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
        guard var components = URLComponents(string: trimmed + MobileWorkContract.doorPrefix + pathSuffix) else {
            throw MobileWorkClientFailure.invalidEndpoint
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let url = components.url else { throw MobileWorkClientFailure.invalidEndpoint }
        return url
    }

    private func send(
        url: URL, method: String, assertion: String, body: Data?,
        timeout: TimeInterval, dispatchGate: NativeDispatchGate
    ) async throws -> Data {
        do { try Task.checkCancellation() }
        catch { throw MobileWorkClientFailure.cancelled }
        guard !assertion.isEmpty, assertion.utf8.count <= 13_314,
              !assertion.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else {
            throw MobileWorkClientFailure.authenticationRefused
        }
        if let body, body.count > MobileWorkContract.doorRequestMaxBytes {
            throw MobileWorkClientFailure.requestTooLarge
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("\(MobileWorkContract.authScheme) \(assertion)", forHTTPHeaderField: "Authorization")
        request.setValue(MobileWorkContract.workPhoneHeaderValue,
                         forHTTPHeaderField: MobileWorkContract.workPhoneHeader)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = timeout

        let op = MobileWorkDoorBoundedOperation(
            request: request, protocolClasses: protocolClasses, timeout: timeout,
            maximumBodyBytes: MobileWorkContract.doorResponseMaxBytes
        )
        let response: (status: Int, body: Data) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, dispatchGate() else {
                    continuation.resume(throwing: NativeDispatchBlocked())
                    return
                }
                op.start(continuation)
            }
        } onCancel: {
            op.cancel()
        }
        if (200..<300).contains(response.status) {
            return response.body
        }
        if response.status == 401 {
            throw MobileWorkClientFailure.authenticationRefused
        }
        if let doorError = try? MobileWorkDoorError.decode(response.body),
           doorError.expectedStatus == response.status {
            throw MobileWorkClientFailure.door(doorError)
        }
        if response.status >= 500 {
            throw MobileWorkClientFailure.transportUnavailable
        }
        throw MobileWorkClientFailure.invalidResponse
    }
}

private final class MobileWorkDoorBoundedOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let request: URLRequest
    private let protocolClasses: [URLProtocol.Type]?
    private let timeout: TimeInterval
    private let maximumBodyBytes: Int
    private var session: URLSession?
    private var continuation: CheckedContinuation<(status: Int, body: Data), any Error>?
    private var status: Int?
    private var bytes = Data()
    private var acceptedResponse = false
    private var finished = false

    init(request: URLRequest, protocolClasses: [URLProtocol.Type]?, timeout: TimeInterval, maximumBodyBytes: Int) {
        self.request = request
        self.protocolClasses = protocolClasses
        self.timeout = timeout
        self.maximumBodyBytes = maximumBodyBytes
    }

    func start(_ continuation: CheckedContinuation<(status: Int, body: Data), any Error>) {
        let task: URLSessionTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let config = MobileWorkDoorClient.sessionConfiguration(timeout: timeout, protocolClasses: protocolClasses)
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            self.session = session
            return session.dataTask(with: request)
        }
        guard let task else {
            // Cancelled before any URLSessionTask was created: definitively unsent.
            continuation.resume(throwing: NativeDispatchBlocked())
            return
        }
        task.resume()
    }

    func cancel() { finish(.failure(MobileWorkClientFailure.cancelled)) }

    private func finish(_ result: Result<(status: Int, body: Data), any Error>) {
        let done: (CheckedContinuation<(status: Int, body: Data), any Error>?, URLSession?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let pair = (continuation, session)
            continuation = nil
            session = nil
            status = nil
            bytes.removeAll(keepingCapacity: false)
            return pair
        }
        guard let done else { return }
        done.1?.invalidateAndCancel()
        done.0?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(MobileWorkClientFailure.redirectRefused))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            finish(.failure(MobileWorkClientFailure.authenticationRefused))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            completionHandler(.cancel)
            finish(.failure(MobileWorkClientFailure.invalidResponse))
            return
        }
        guard let contentType = http.value(forHTTPHeaderField: "Content-Type"),
              let mediaType = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
              mediaType.trimmingCharacters(in: .whitespacesAndNewlines)
                  .caseInsensitiveCompare("application/json") == .orderedSame else {
            completionHandler(.cancel)
            finish(.failure(MobileWorkClientFailure.invalidResponse))
            return
        }
        if let rawLength = http.value(forHTTPHeaderField: "Content-Length"),
           let length = Int64(rawLength), length > maximumBodyBytes {
            completionHandler(.cancel)
            finish(.failure(MobileWorkClientFailure.responseTooLarge))
            return
        }
        lock.withLock {
            guard !finished else { return }
            status = http.statusCode
            acceptedResponse = true
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock {
            guard !finished else { return false }
            guard data.count <= maximumBodyBytes, bytes.count <= maximumBodyBytes - data.count else { return true }
            bytes.append(data)
            return false
        }
        if oversized { finish(.failure(MobileWorkClientFailure.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error != nil {
            finish(.failure(MobileWorkClientFailure.transportUnavailable))
            return
        }
        let result: Result<(status: Int, body: Data), any Error> = lock.withLock {
            guard acceptedResponse, let status else { return .failure(MobileWorkClientFailure.invalidResponse) }
            return .success((status: status, body: bytes))
        }
        finish(result)
    }
}
