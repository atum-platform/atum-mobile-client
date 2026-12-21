import Foundation

/// Shared HTTP response value returned by `AtumHTTPTransport` without
/// retaining `URLResponse` objects or request credentials.
public struct AtumHTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func retryAfter(maximum: Int = 300) -> Int? {
        guard let value = header("retry-after"), let seconds = Int(value), (1...maximum).contains(seconds) else {
            return nil
        }
        return seconds
    }
}

/// Credential-scrubbed transport failures: closed tokens that never echo URLs,
/// bearer tokens, response bodies, or raw NSError descriptions.
public enum AtumHTTPTransportError: String, Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalidRequest, invalidResponse, responseTooLarge, redirectRefused
    case authenticationRefused, offline, timedOut, secureConnectionFailed
    case transportUnavailable, cancelled, dispatchBlocked

    public var description: String { "AtumHTTPTransportError." + rawValue }
    public var debugDescription: String { description }
}

/// Per-request policy governing ephemeral session pooling, timeouts, response
/// caps, media-type enforcement, and auth-challenge handling.
public struct AtumHTTPRequestPolicy: Sendable {
    public var requestTimeout: TimeInterval
    public var resourceTimeout: TimeInterval
    public var maximumBodyBytes: Int
    public var expectedMediaType: String?
    public var requireMatchingResponseURL: Bool
    public var refuseNonServerTrustChallenge: Bool
    public var waitsForConnectivity: Bool
    public var protocolClasses: [URLProtocol.Type]?
    public var onSendProgress: (@Sendable (Int64, Int64) -> Void)?

    public static let `default` = AtumHTTPRequestPolicy()

    public init(requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 60,
                maximumBodyBytes: Int = 4 * 1024 * 1024, expectedMediaType: String? = nil,
                requireMatchingResponseURL: Bool = true, refuseNonServerTrustChallenge: Bool = false,
                waitsForConnectivity: Bool = false, protocolClasses: [URLProtocol.Type]? = nil,
                onSendProgress: (@Sendable (Int64, Int64) -> Void)? = nil) {
        self.requestTimeout = requestTimeout
        self.resourceTimeout = resourceTimeout
        self.maximumBodyBytes = max(0, maximumBodyBytes)
        self.expectedMediaType = expectedMediaType
        self.requireMatchingResponseURL = requireMatchingResponseURL
        self.refuseNonServerTrustChallenge = refuseNonServerTrustChallenge
        self.waitsForConnectivity = waitsForConnectivity
        self.protocolClasses = protocolClasses
        self.onSendProgress = onSendProgress
    }
}

/// Shared redirect-refusing `URLSessionTaskDelegate` so bearer tokens and
/// assertions never leak across HTTP redirects.
public final class AtumNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = AtumNoRedirectDelegate()
    private let refuseNonServerTrustChallenge: Bool
    private let onSendProgress: (@Sendable (Int64, Int64) -> Void)?

    public init(refuseNonServerTrustChallenge: Bool = false,
                onSendProgress: (@Sendable (Int64, Int64) -> Void)? = nil) {
        self.refuseNonServerTrustChallenge = refuseNonServerTrustChallenge
        self.onSendProgress = onSendProgress
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handleChallenge(challenge, completionHandler)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handleChallenge(challenge, completionHandler)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                           totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onSendProgress?(totalBytesSent, totalBytesExpectedToSend)
    }

    private func handleChallenge(_ challenge: URLAuthenticationChallenge,
                                 _ completionHandler: @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if refuseNonServerTrustChallenge,
           challenge.protectionSpace.authenticationMethod != NSURLAuthenticationMethodServerTrust {
            completionHandler(.cancelAuthenticationChallenge, nil)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// Coalesces concurrent 401 forced bearer refreshes for the same rejected token
/// into a single flight so parallel callers never trigger redundant rotations.
@MainActor
public final class AtumSingleFlightBearerRefresh {
    private var inFlight: (id: UInt64, rejectedToken: String, task: Task<String, any Error>)?
    private var nextID: UInt64 = 0

    public init() {}

    public func refresh(
        rejecting rejectedToken: String,
        perform: @escaping @MainActor @Sendable (MatrixBearerRejection) async throws -> String
    ) async throws -> String {
        if let active = inFlight, active.rejectedToken == rejectedToken {
            return try await active.task.value
        }
        nextID &+= 1
        let id = nextID
        let rejection = MatrixBearerRejection(accessToken: rejectedToken)
        let task = Task { @MainActor [weak self] () async throws -> String in
            defer { if let self, self.inFlight?.id == id { self.inFlight = nil } }
            return try await perform(rejection)
        }
        inFlight = (id, rejectedToken, task)
        return try await task.value
    }
}

/// Unified ephemeral HTTP transport with connection-pool reuse, strict redirect
/// refusal, bounded body reads, dispatch-gate checks, and 401 refresh retries.
public enum AtumHTTPTransport {
    private struct PoolKey: Hashable {
        let requestTimeoutMillis: Int
        let resourceTimeoutMillis: Int
        let waitsForConnectivity: Bool
    }

    private final class SessionPool: @unchecked Sendable {
        private let lock = NSLock()
        private var sessions: [PoolKey: URLSession] = [:]

        func session(requestTimeout: TimeInterval, resourceTimeout: TimeInterval,
                     waitsForConnectivity: Bool) -> URLSession {
            let key = PoolKey(
                requestTimeoutMillis: max(1, Int((requestTimeout * 1_000).rounded())),
                resourceTimeoutMillis: max(1, Int((resourceTimeout * 1_000).rounded())),
                waitsForConnectivity: waitsForConnectivity
            )
            return lock.withLock {
                if let existing = sessions[key] { return existing }
                let config = AtumHTTPTransport.ephemeralConfiguration(
                    requestTimeout: requestTimeout, resourceTimeout: resourceTimeout,
                    waitsForConnectivity: waitsForConnectivity
                )
                let queue = OperationQueue()
                queue.name = "com.atum.http.transport.pool"
                queue.maxConcurrentOperationCount = 1
                let created = URLSession(configuration: config, delegate: AtumNoRedirectDelegate.shared, delegateQueue: queue)
                sessions[key] = created
                return created
            }
        }
    }

    private static let pool = SessionPool()

    /// Builds a cookie-free, cache-free, credential-storage-free ephemeral configuration.
    public static func ephemeralConfiguration(
        requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 60,
        waitsForConnectivity: Bool = false, protocolClasses: [URLProtocol.Type]? = nil
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = waitsForConnectivity
        if let protocolClasses { config.protocolClasses = protocolClasses }
        return config
    }

    /// Returns a shared pooled ephemeral `URLSession` with `AtumNoRedirectDelegate.shared`
    /// so callers reuse HTTP/2 connections instead of opening per-client pools.
    public static func sharedSession(
        requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 60,
        waitsForConnectivity: Bool = false
    ) -> URLSession {
        pool.session(requestTimeout: requestTimeout, resourceTimeout: resourceTimeout,
                     waitsForConnectivity: waitsForConnectivity)
    }

    /// Validates a bearer token against whitespace, control characters, and size caps.
    public static func isValidBearerToken(_ value: String, maxUTF8Bytes: Int = 8_192, asciiOnly: Bool = false) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxUTF8Bytes else { return false }
        if asciiOnly { return value.utf8.allSatisfy { (33...126).contains($0) } }
        return !value.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }
    }

    /// Maps Foundation/URL errors into credential-scrubbed transport tokens.
    public static func mapTransportError(_ error: any Error) -> AtumHTTPTransportError {
        if let mapped = error as? AtumHTTPTransportError { return mapped }
        if error is NativeDispatchBlocked { return .dispatchBlocked }
        if error is CancellationError { return .cancelled }
        let code = (error as? URLError)?.code ?? URLError.Code(rawValue: (error as NSError).code)
        switch code {
        case .cancelled: return .cancelled
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: return .offline
        case .timedOut: return .timedOut
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired: return .secureConnectionFailed
        default: return .transportUnavailable
        }
    }

    /// Sends one bounded HTTP request with a synchronous `@MainActor` dispatch-gate check.
    @MainActor
    public static func send(_ request: URLRequest, policy: AtumHTTPRequestPolicy = .default,
                            dispatchGate: NativeDispatchGate = { true }) async throws -> AtumHTTPResponse {
        let operation = BoundedOperation(request: request, policy: policy, stream: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, dispatchGate() else {
                    continuation.resume(throwing: AtumHTTPTransportError.dispatchBlocked)
                    return
                }
                operation.start(continuation)
            }
        } onCancel: { operation.cancel() }
    }

    /// Sends one bounded HTTP request from any isolation context.
    public static func send(_ request: URLRequest, policy: AtumHTTPRequestPolicy = .default) async throws -> AtumHTTPResponse {
        try await executeNonIsolated(request: request, policy: policy, stream: nil)
    }

    /// Streams response chunks directly to caller-supplied hooks (e.g. disk staging)
    /// while sharing redirect refusal, URL match checks, and error mapping.
    public static func stream(
        _ request: URLRequest, policy: AtumHTTPRequestPolicy = .default,
        onResponse: @escaping @Sendable (_ status: Int, _ headers: [String: String]) throws -> Void,
        onChunk: @escaping @Sendable (Data) throws -> Void,
        onComplete: @escaping @Sendable () throws -> Void = {},
        onFailure: @escaping @Sendable () -> Void = {}
    ) async throws -> AtumHTTPResponse {
        let sink = BoundedOperation.StreamSink(onResponse: onResponse, onChunk: onChunk,
                                               onComplete: onComplete, onFailure: onFailure)
        return try await executeNonIsolated(request: request, policy: policy, stream: sink)
    }

    /// Executes an authenticated request with `NativeDispatchGate` enforcement,
    /// bearer validation/injection, and single-flight 401 forced-refresh retry.
    @MainActor
    public static func sendAuthorized(
        policy: AtumHTTPRequestPolicy = .default,
        isCurrent: @escaping NativeDispatchGate = { true },
        singleFlight: AtumSingleFlightBearerRefresh? = nil,
        authorize: @escaping @MainActor @Sendable (MatrixBearerRejection?) async throws -> String,
        onRepeatedUnauthorized: @escaping @MainActor (String) -> Void = { _ in },
        buildRequest: (_ bearer: String) throws -> URLRequest
    ) async throws -> AtumHTTPResponse {
        func requireActive() throws {
            guard !Task.isCancelled else { throw AtumHTTPTransportError.cancelled }
            guard isCurrent() else { throw AtumHTTPTransportError.dispatchBlocked }
        }
        func makeRequest(with token: String) throws -> URLRequest {
            guard isValidBearerToken(token) else { throw AtumHTTPTransportError.authenticationRefused }
            var request = try buildRequest(token)
            if request.value(forHTTPHeaderField: "Authorization") == nil {
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            }
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            return request
        }

        try requireActive()
        let token = try await authorize(nil)
        try requireActive()
        let first = try await send(try makeRequest(with: token), policy: policy, dispatchGate: isCurrent)
        guard first.status == 401 else { return first }

        try requireActive()
        let refreshed: String = if let singleFlight {
            try await singleFlight.refresh(rejecting: token) { try await authorize($0) }
        } else {
            try await authorize(MatrixBearerRejection(accessToken: token))
        }
        try requireActive()
        let second = try await send(try makeRequest(with: refreshed), policy: policy, dispatchGate: isCurrent)
        if second.status == 401, isCurrent() { onRepeatedUnauthorized(refreshed) }
        return second
    }

    private static func executeNonIsolated(request: URLRequest, policy: AtumHTTPRequestPolicy,
                                           stream: BoundedOperation.StreamSink?) async throws -> AtumHTTPResponse {
        let operation = BoundedOperation(request: request, policy: policy, stream: stream)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: AtumHTTPTransportError.cancelled)
                    return
                }
                operation.start(continuation)
            }
        } onCancel: { operation.cancel() }
    }
}

private final class BoundedOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct StreamSink: Sendable {
        let onResponse: @Sendable (_ status: Int, _ headers: [String: String]) throws -> Void
        let onChunk: @Sendable (Data) throws -> Void
        let onComplete: @Sendable () throws -> Void
        let onFailure: @Sendable () -> Void
    }

    private let lock = NSLock()
    private let request: URLRequest
    private let policy: AtumHTTPRequestPolicy
    private let stream: StreamSink?
    private var ownedSession: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<AtumHTTPResponse, any Error>?
    private var status: Int?
    private var headers: [String: String] = [:]
    private var bytes = Data()
    private var acceptedResponse = false
    private var finished = false

    init(request: URLRequest, policy: AtumHTTPRequestPolicy, stream: StreamSink?) {
        self.request = request
        self.policy = policy
        self.stream = stream
    }

    func start(_ continuation: CheckedContinuation<AtumHTTPResponse, any Error>) {
        let createdTask: URLSessionDataTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let session: URLSession
            if let protocolClasses = policy.protocolClasses {
                let config = AtumHTTPTransport.ephemeralConfiguration(
                    requestTimeout: policy.requestTimeout, resourceTimeout: policy.resourceTimeout,
                    waitsForConnectivity: policy.waitsForConnectivity, protocolClasses: protocolClasses
                )
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let isolated = URLSession(configuration: config, delegate: AtumNoRedirectDelegate.shared, delegateQueue: queue)
                ownedSession = isolated
                session = isolated
            } else {
                session = AtumHTTPTransport.sharedSession(
                    requestTimeout: policy.requestTimeout, resourceTimeout: policy.resourceTimeout,
                    waitsForConnectivity: policy.waitsForConnectivity
                )
            }
            var sanitized = request
            sanitized.httpShouldHandleCookies = false
            sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let dataTask = session.dataTask(with: sanitized)
            dataTask.delegate = self
            task = dataTask
            return dataTask
        }
        guard let createdTask else {
            continuation.resume(throwing: AtumHTTPTransportError.dispatchBlocked)
            return
        }
        createdTask.resume()
    }

    func cancel() { finish(.failure(AtumHTTPTransportError.cancelled)) }

    private func finish(_ result: Result<AtumHTTPResponse, any Error>) {
        let state: (CheckedContinuation<AtumHTTPResponse, any Error>?, URLSessionDataTask?, URLSession?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let tuple = (continuation, task, ownedSession)
            continuation = nil; task = nil; ownedSession = nil; status = nil
            headers.removeAll(keepingCapacity: false)
            bytes.removeAll(keepingCapacity: false)
            return tuple
        }
        guard let state else { return }
        if case .failure = result {
            stream?.onFailure()
            state.1?.cancel()
        }
        state.2?.invalidateAndCancel()
        state.0?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(AtumHTTPTransportError.redirectRefused))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if policy.refuseNonServerTrustChallenge,
           challenge.protectionSpace.authenticationMethod != NSURLAuthenticationMethodServerTrust {
            completionHandler(.cancelAuthenticationChallenge, nil)
            finish(.failure(AtumHTTPTransportError.authenticationRefused))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        policy.onSendProgress?(totalBytesSent, totalBytesExpectedToSend)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              !policy.requireMatchingResponseURL || http.url == request.url else {
            completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.invalidResponse)); return
        }
        if (300..<400).contains(http.statusCode) {
            completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.redirectRefused)); return
        }
        if let expected = policy.expectedMediaType {
            guard let contentType = http.value(forHTTPHeaderField: "Content-Type"),
                  let mediaType = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
                  mediaType.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(expected) == .orderedSame else {
                completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.invalidResponse)); return
            }
        }
        if stream == nil, let rawLength = http.value(forHTTPHeaderField: "Content-Length"),
           let length = Int64(rawLength.trimmingCharacters(in: .whitespacesAndNewlines)),
           length > Int64(policy.maximumBodyBytes) {
            completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.responseTooLarge)); return
        }
        let responseHeaders = http.allHeaderFields.reduce(into: [String: String]()) { result, entry in
            guard let key = entry.key as? String else { return }
            result[key] = String(describing: entry.value)
        }
        if let stream {
            do { try stream.onResponse(http.statusCode, responseHeaders) }
            catch { completionHandler(.cancel); finish(.failure(error)); return }
        }
        lock.withLock {
            guard !finished else { return }
            status = http.statusCode; headers = responseHeaders; acceptedResponse = true
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let stream {
            guard lock.withLock({ !finished }) else { return }
            do { try stream.onChunk(data) } catch { finish(.failure(error)) }
            return
        }
        let oversized = lock.withLock { () -> Bool in
            guard !finished else { return false }
            guard data.count <= policy.maximumBodyBytes, bytes.count <= policy.maximumBodyBytes - data.count else { return true }
            bytes.append(data)
            return false
        }
        if oversized { finish(.failure(AtumHTTPTransportError.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { finish(.failure(AtumHTTPTransport.mapTransportError(error))); return }
        if let stream {
            do { try stream.onComplete() } catch { finish(.failure(error)); return }
        }
        let result: Result<AtumHTTPResponse, any Error> = lock.withLock {
            guard acceptedResponse, let status else { return .failure(AtumHTTPTransportError.invalidResponse) }
            return .success(AtumHTTPResponse(status: status, headers: headers, body: bytes))
        }
        finish(result)
    }
}
