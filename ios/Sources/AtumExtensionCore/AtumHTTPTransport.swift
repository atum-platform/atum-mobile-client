import Foundation

/// Rechecked synchronously on the main actor right before a request's bytes go
/// out (both on initial send and on a 401 retry): `false` sends nothing.
public typealias NativeDispatchGate = @MainActor @Sendable () -> Bool

/// A dispatch gate said no: nothing was sent for this attempt.
public struct NativeDispatchBlocked: Error, Equatable, Sendable {
    public init() {}
}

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
/// caps, media-type enforcement, header-time hooks, and auth-challenge handling.
public struct AtumHTTPRequestPolicy: Sendable {
    public var requestTimeout: TimeInterval
    public var resourceTimeout: TimeInterval
    public var maximumBodyBytes: Int
    public var expectedMediaType: String?
    public var allowNonJSONStatuses: Set<Int>
    public var requireMatchingResponseURL: Bool
    public var refuseNonServerTrustChallenge: Bool
    public var waitsForConnectivity: Bool
    public var protocolClasses: [URLProtocol.Type]?
    public var onSendProgress: (@Sendable (Int64, Int64) -> Void)?
    public var onResponseHeaders: (@Sendable (_ status: Int, _ headers: [String: String]) throws -> Void)?
    public var onRedirect: (@Sendable (_ status: Int) -> any Error)?
    public var oneShotBody: (@Sendable () throws -> InputStream)?
    public var onTaskError: (@Sendable (_ error: any Error, _ bytesSent: Int64, _ acceptedResponse: Bool) -> any Error)?

    public static let `default` = AtumHTTPRequestPolicy()

    public init(requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 60,
                maximumBodyBytes: Int = 4 * 1024 * 1024, expectedMediaType: String? = nil,
                allowNonJSONStatuses: Set<Int> = [],
                requireMatchingResponseURL: Bool = true, refuseNonServerTrustChallenge: Bool = false,
                waitsForConnectivity: Bool = false, protocolClasses: [URLProtocol.Type]? = nil,
                onSendProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
                onResponseHeaders: (@Sendable (_ status: Int, _ headers: [String: String]) throws -> Void)? = nil,
                onRedirect: (@Sendable (_ status: Int) -> any Error)? = nil,
                oneShotBody: (@Sendable () throws -> InputStream)? = nil,
                onTaskError: (@Sendable (_ error: any Error, _ bytesSent: Int64, _ acceptedResponse: Bool) -> any Error)? = nil) {
        self.requestTimeout = requestTimeout
        self.resourceTimeout = resourceTimeout
        self.maximumBodyBytes = max(0, maximumBodyBytes)
        self.expectedMediaType = expectedMediaType
        self.allowNonJSONStatuses = allowNonJSONStatuses
        self.requireMatchingResponseURL = requireMatchingResponseURL
        self.refuseNonServerTrustChallenge = refuseNonServerTrustChallenge
        self.waitsForConnectivity = waitsForConnectivity
        self.protocolClasses = protocolClasses
        self.onSendProgress = onSendProgress
        self.onResponseHeaders = onResponseHeaders
        self.onRedirect = onRedirect
        self.oneShotBody = oneShotBody
        self.onTaskError = onTaskError
    }
}

/// Shared redirect-refusing `URLSessionTaskDelegate` so bearer tokens and
/// assertions never leak across HTTP redirects.
public final class AtumNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = AtumNoRedirectDelegate()
    private let refuseNonServerTrustChallenge: Bool
    public init(refuseNonServerTrustChallenge: Bool = false) {
        self.refuseNonServerTrustChallenge = refuseNonServerTrustChallenge
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if refuseNonServerTrustChallenge,
           challenge.protectionSpace.authenticationMethod != NSURLAuthenticationMethodServerTrust {
            completionHandler(.cancelAuthenticationChallenge, nil)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// Unified ephemeral HTTP transport with connection-pool reuse, strict redirect
/// refusal, bounded body reads, and dispatch-gate checks.
public enum AtumHTTPTransport {
    private struct PoolKey: Hashable {
        let requestTimeout: TimeInterval
        let resourceTimeout: TimeInterval
        let waitsForConnectivity: Bool
        let refuseNonServerTrustChallenge: Bool
    }

    private final class SessionPool: @unchecked Sendable {
        private let lock = NSLock()
        private var sessions: [PoolKey: URLSession] = [:]

        func session(requestTimeout: TimeInterval, resourceTimeout: TimeInterval,
                     waitsForConnectivity: Bool, refuseNonServerTrustChallenge: Bool) -> URLSession {
            let key = PoolKey(requestTimeout: requestTimeout, resourceTimeout: resourceTimeout,
                              waitsForConnectivity: waitsForConnectivity,
                              refuseNonServerTrustChallenge: refuseNonServerTrustChallenge)
            return lock.withLock {
                if let existing = sessions[key] { return existing }
                let config = AtumHTTPTransport.ephemeralConfiguration(
                    requestTimeout: requestTimeout, resourceTimeout: resourceTimeout,
                    waitsForConnectivity: waitsForConnectivity
                )
                let delegate = AtumNoRedirectDelegate(refuseNonServerTrustChallenge: refuseNonServerTrustChallenge)
                let created = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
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

    /// Returns a shared pooled ephemeral `URLSession` with redirect refusal
    /// so callers reuse HTTP/2 connections instead of opening per-client pools.
    public static func sharedSession(
        requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 60,
        waitsForConnectivity: Bool = false, refuseNonServerTrustChallenge: Bool = false
    ) -> URLSession {
        pool.session(requestTimeout: requestTimeout, resourceTimeout: resourceTimeout,
                     waitsForConnectivity: waitsForConnectivity, refuseNonServerTrustChallenge: refuseNonServerTrustChallenge)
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
        try await send(request, policy: policy, beforeSend: {
            guard !Task.isCancelled, dispatchGate() else { throw AtumHTTPTransportError.dispatchBlocked }
        })
    }

    /// Sends one bounded HTTP request after running a synchronous `@MainActor` preflight check.
    @MainActor
    public static func send(_ request: URLRequest, policy: AtumHTTPRequestPolicy = .default,
                            beforeSend: @MainActor () throws -> Void) async throws -> AtumHTTPResponse {
        let operation = BoundedOperation(request: request, policy: policy, stream: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    try beforeSend()
                } catch {
                    continuation.resume(throwing: error)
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

    private static func executeNonIsolated(request: URLRequest, policy: AtumHTTPRequestPolicy,
                                           stream: BoundedOperation.StreamSink?) async throws -> AtumHTTPResponse {
        let operation = BoundedOperation(request: request, policy: policy, stream: stream)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: AtumHTTPTransportError.cancelled)
                    return
                }
                operation.start(continuation, unsent: .cancelled)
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
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<AtumHTTPResponse, any Error>?
    private var status: Int?
    private var headers: [String: String] = [:]
    private var bytes = Data()
    private var received = 0
    private var cancelled = false

    init(request: URLRequest, policy: AtumHTTPRequestPolicy, stream: StreamSink?) {
        self.request = request
        self.policy = policy
        self.stream = stream
    }

    func start(_ continuation: CheckedContinuation<AtumHTTPResponse, any Error>,
               unsent: AtumHTTPTransportError = .dispatchBlocked) {
        let createdTask: URLSessionTask? = lock.withLock {
            guard !cancelled else { return nil }
            self.continuation = continuation
            let session: URLSession
            if let protocolClasses = policy.protocolClasses {
                let config = AtumHTTPTransport.ephemeralConfiguration(
                    requestTimeout: policy.requestTimeout, resourceTimeout: policy.resourceTimeout,
                    waitsForConnectivity: policy.waitsForConnectivity, protocolClasses: protocolClasses
                )
                let delegate = AtumNoRedirectDelegate(refuseNonServerTrustChallenge: policy.refuseNonServerTrustChallenge)
                let isolated = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                ownedSession = isolated
                session = isolated
            } else {
                session = AtumHTTPTransport.sharedSession(
                    requestTimeout: policy.requestTimeout, resourceTimeout: policy.resourceTimeout,
                    waitsForConnectivity: policy.waitsForConnectivity,
                    refuseNonServerTrustChallenge: policy.refuseNonServerTrustChallenge
                )
            }
            var sanitized = request
            sanitized.httpShouldHandleCookies = false
            sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let created: URLSessionTask
            if policy.oneShotBody != nil, sanitized.httpMethod == "POST", let body = sanitized.httpBody {
                sanitized.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
                sanitized.httpBody = nil
                created = session.uploadTask(withStreamedRequest: sanitized)
            } else {
                created = session.dataTask(with: sanitized)
            }
            created.delegate = self
            task = created
            return created
        }
        guard let createdTask else {
            continuation.resume(throwing: unsent)
            return
        }
        createdTask.resume()
    }

    func cancel() {
        // Once started, the session's serial delegate queue owns all sink callbacks,
        // including cleanup. Never race onFailure against a staging file being opened.
        let active = lock.withLock {
            cancelled = true
            return task
        }
        active?.cancel()
    }

    // Only delegate callbacks finish an active task. Consume its continuation once,
    // detach the task before calling user code, and invalidate only private sessions.
    private func finish(_ result: Result<AtumHTTPResponse, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        let (active, wasCancelled) = lock.withLock {
            defer { task = nil }
            return (task, cancelled)
        }
        var outcome = wasCancelled ? .failure(AtumHTTPTransportError.cancelled) : result
        if case .success = outcome {
            do { try stream?.onComplete() } catch { outcome = .failure(error) }
        }
        if case .failure = outcome {
            stream?.onFailure()
            active?.cancel()
        }
        ownedSession?.finishTasksAndInvalidate()
        ownedSession = nil
        continuation.resume(with: outcome)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void) {
        guard let provider = policy.oneShotBody else {
            completionHandler(nil)
            return
        }
        do {
            let bodyStream = try provider()
            completionHandler(bodyStream)
        } catch {
            completionHandler(nil)
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
        let error = policy.onRedirect?(response.statusCode) ?? AtumHTTPTransportError.redirectRefused
        finish(.failure(error))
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
        if (300..<400).contains(http.statusCode), http.statusCode != 304 {
            let error = policy.onRedirect?(http.statusCode) ?? AtumHTTPTransportError.redirectRefused
            completionHandler(.cancel); finish(.failure(error)); return
        }
        let responseHeaders = http.allHeaderFields.reduce(into: [String: String]()) { result, entry in
            guard let key = entry.key as? String else { return }
            result[key] = String(describing: entry.value)
        }
        if let onResponseHeaders = policy.onResponseHeaders {
            do { try onResponseHeaders(http.statusCode, responseHeaders) }
            catch { completionHandler(.cancel); finish(.failure(error)); return }
        }
        // RFC 9110: 304 Not Modified carries no message body and may omit Content-Type.
        if let expected = policy.expectedMediaType,
           http.statusCode != 304,
           !policy.allowNonJSONStatuses.contains(http.statusCode) {
            guard let contentType = http.value(forHTTPHeaderField: "Content-Type"),
                  let mediaType = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
                  mediaType.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(expected) == .orderedSame else {
                completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.invalidResponse)); return
            }
        }
        if let rawLength = http.value(forHTTPHeaderField: "Content-Length") {
            let trimmed = rawLength.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let length = Int64(trimmed) else {
                completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.invalidResponse)); return
            }
            guard length <= Int64(policy.maximumBodyBytes) else {
                completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.responseTooLarge)); return
            }
        }
        guard continuation != nil, status == nil, !lock.withLock({ cancelled }) else {
            completionHandler(.cancel); finish(.failure(AtumHTTPTransportError.invalidResponse)); return
        }
        if let stream {
            do { try stream.onResponse(http.statusCode, responseHeaders) }
            catch { completionHandler(.cancel); finish(.failure(error)); return }
        }
        status = http.statusCode
        headers = responseHeaders
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard continuation != nil, !lock.withLock({ cancelled }) else { return }
        guard status != nil else { finish(.failure(AtumHTTPTransportError.invalidResponse)); return }
        guard data.count <= policy.maximumBodyBytes - received else {
            finish(.failure(AtumHTTPTransportError.responseTooLarge)); return
        }
        received += data.count
        if let stream {
            do { try stream.onChunk(data) } catch { finish(.failure(error)) }
        } else {
            bytes.append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard continuation != nil else { return }
        if let error {
            if let onTaskError = policy.onTaskError {
                finish(.failure(onTaskError(error, task.countOfBytesSent, status != nil)))
                return
            }
            if policy.refuseNonServerTrustChallenge, (error as? URLError)?.code == .userCancelledAuthentication {
                finish(.failure(AtumHTTPTransportError.authenticationRefused))
            } else {
                finish(.failure(AtumHTTPTransport.mapTransportError(error)))
            }
            return
        }
        guard let status else { finish(.failure(AtumHTTPTransportError.invalidResponse)); return }
        finish(.success(AtumHTTPResponse(status: status, headers: headers, body: bytes)))
    }
}
