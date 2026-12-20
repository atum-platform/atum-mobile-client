import Foundation
import Observation

// MARK: - Models (REQ-MOBILE-WORK-GRAFT-NAV-01)

enum WorkMobileSyncPlatformRoute: Sendable {
    case hosts
    case assertion
}

public enum WorkMobileSyncLivenessState: String, Codable, Equatable, Sendable {
    case online
    case sleeping
    case offline
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

public struct WorkMobileSyncHost: Codable, Equatable, Sendable, Identifiable {
    public let deviceServiceId: String
    public let displayName: String
    public let enrollmentEpoch: Int64
    public let livenessState: WorkMobileSyncLivenessState
    public let lastSeenAt: String?
    public let reachable: Bool
    public let endpoint: String?
    public let environmentId: String?
    public let routeEpoch: Int64?
    public let expiresAtMs: Int64?

    public var id: String { deviceServiceId }

    public var isOnlineAndReachable: Bool {
        livenessState == .online && reachable
    }

    public init(
        deviceServiceId: String,
        displayName: String,
        enrollmentEpoch: Int64,
        livenessState: WorkMobileSyncLivenessState,
        lastSeenAt: String? = nil,
        reachable: Bool,
        endpoint: String? = nil,
        environmentId: String? = nil,
        routeEpoch: Int64? = nil,
        expiresAtMs: Int64? = nil
    ) {
        self.deviceServiceId = deviceServiceId
        self.displayName = displayName
        self.enrollmentEpoch = enrollmentEpoch
        self.livenessState = livenessState
        self.lastSeenAt = lastSeenAt
        self.reachable = reachable
        self.endpoint = endpoint
        self.environmentId = environmentId
        self.routeEpoch = routeEpoch
        self.expiresAtMs = expiresAtMs
    }
}

public struct WorkMobileSyncHostsResponse: Codable, Equatable, Sendable {
    public let revision: String
    public let hosts: [WorkMobileSyncHost]

    public init(revision: String, hosts: [WorkMobileSyncHost]) {
        self.revision = revision
        self.hosts = hosts
    }
}

public struct WorkMobileSyncAssertionRequest: Encodable, Equatable, Sendable {
    public let targetDeviceServiceId: String

    public init(targetDeviceServiceId: String) {
        self.targetDeviceServiceId = targetDeviceServiceId
    }
}

public struct WorkMobileSyncAssertionResponse: Codable, Equatable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible
{
    public let assertion: String
    public let expiresAt: Int64
    public let endpoint: String
    public let environmentId: String
    public let targetDeviceServiceId: String
    public let targetEnrollmentEpoch: Int64
    public let targetRouteEpoch: Int64

    public init(
        assertion: String,
        expiresAt: Int64,
        endpoint: String,
        environmentId: String,
        targetDeviceServiceId: String,
        targetEnrollmentEpoch: Int64,
        targetRouteEpoch: Int64
    ) {
        self.assertion = assertion
        self.expiresAt = expiresAt
        self.endpoint = endpoint
        self.environmentId = environmentId
        self.targetDeviceServiceId = targetDeviceServiceId
        self.targetEnrollmentEpoch = targetEnrollmentEpoch
        self.targetRouteEpoch = targetRouteEpoch
    }

    public var description: String {
        "WorkMobileSyncAssertionResponse(targetDeviceServiceId: \(targetDeviceServiceId), environmentId: \(environmentId), assertion: <redacted>)"
    }
    public var debugDescription: String { description }
}

public struct WorkMobileSyncExchangeResponse: Codable, Equatable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible
{
    public let bootstrapToken: String
    public let environmentId: String
    public let expiresAtMs: Int64

    public init(bootstrapToken: String, environmentId: String, expiresAtMs: Int64) {
        self.bootstrapToken = bootstrapToken
        self.environmentId = environmentId
        self.expiresAtMs = expiresAtMs
    }

    public var description: String {
        "WorkMobileSyncExchangeResponse(environmentId: \(environmentId), expiresAtMs: \(expiresAtMs), bootstrapToken: <redacted>)"
    }
    public var debugDescription: String { description }
}

public struct WorkMobileSyncBrowserSession: Equatable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible
{
    public let hostID: String
    public let hostName: String
    public let originURL: URL
    public let environmentId: String
    public let expiresAtMs: Int64
    public let sessionNonce: UInt64
    public let setCookieHeaders: [String: String]

    public init(
        hostID: String,
        hostName: String,
        originURL: URL,
        environmentId: String,
        expiresAtMs: Int64,
        sessionNonce: UInt64,
        setCookieHeaders: [String: String]
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.originURL = originURL
        self.environmentId = environmentId
        self.expiresAtMs = expiresAtMs
        self.sessionNonce = sessionNonce
        self.setCookieHeaders = setCookieHeaders
    }

    /// Materializes `HTTPCookie` instances scoped strictly to `originURL`'s host.
    public func makeCookies() -> [HTTPCookie] {
        Self.extractCookies(from: setCookieHeaders, originURL: originURL)
    }

    public static func extractCookies(from headerFields: [String: String], originURL: URL) -> [HTTPCookie] {
        guard let originHost = originURL.host?.lowercased(), !originHost.isEmpty else { return [] }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: originURL)
        return parsed.filter { cookie in
            let domain = cookie.domain.lowercased()
            if domain == originHost { return true }
            if domain.hasPrefix(".") {
                let bare = String(domain.dropFirst())
                return originHost == bare || originHost.hasSuffix(domain)
            }
            return false
        }
    }

    public var description: String {
        "WorkMobileSyncBrowserSession(hostID: \(hostID), originHost: \(originURL.host ?? ""), sessionNonce: \(sessionNonce), cookies: <redacted>)"
    }
    public var debugDescription: String { description }
}

// MARK: - Errors

public enum WorkMobileSyncServerErrorCode: String, Codable, Equatable, Sendable {
    case invalid
    case unauthenticated
    case capabilityOff = "capability_off"
    case companyHostRestricted = "company_host_restricted"
    case targetUnknown = "target_unknown"
    case targetOffline = "target_offline"
    case targetUnavailable = "target_unavailable"
    case rateLimited = "rate_limited"
    case unavailable
    case signerUnavailable = "signer_unavailable"
}

public enum WorkMobileSyncError: Error, Equatable, Sendable,
    CustomStringConvertible, CustomDebugStringConvertible
{
    case invalidEndpoint
    case redirectRefused
    case transportUnavailable
    case invalidResponse
    case missingSessionCookie
    case cancelled
    case server(WorkMobileSyncServerErrorCode)

    public var description: String {
        switch self {
        case .invalidEndpoint: return "WorkMobileSyncError.invalidEndpoint"
        case .redirectRefused: return "WorkMobileSyncError.redirectRefused"
        case .transportUnavailable: return "WorkMobileSyncError.transportUnavailable"
        case .invalidResponse: return "WorkMobileSyncError.invalidResponse"
        case .missingSessionCookie: return "WorkMobileSyncError.missingSessionCookie"
        case .cancelled: return "WorkMobileSyncError.cancelled"
        case let .server(code): return "WorkMobileSyncError.server(\(code.rawValue))"
        }
    }
    public var debugDescription: String { description }
}

private struct WorkMobileSyncErrorEnvelope: Decodable {
    let error: String
}

// MARK: - Strict Endpoint Validation

public enum WorkMobileSyncEndpointValidator {
    public static let allowedHostSuffix = ".atumplatform.com"

    /// Validates a Desktop tunnel endpoint strictly: `https` scheme, non-empty subdomain
    /// ending in `.atumplatform.com`, no credentials/port/query/fragment/path, and returns
    /// the normalized origin URL (`https://<host>`).
    public static func validatedOriginURL(from raw: String) throws -> URL {
        guard !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) }),
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty,
              rawHost.hasSuffix(allowedHostSuffix),
              rawHost.count > allowedHostSuffix.count,
              !rawHost.hasPrefix("."),
              !rawHost.contains(".."),
              rawHost.unicodeScalars.allSatisfy({
                  ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57)
                      || $0 == "-" || $0 == "."
              }),
              let normalized = URL(string: "https://" + rawHost) else {
            throw WorkMobileSyncError.invalidEndpoint
        }
        let subdomain = rawHost.dropLast(allowedHostSuffix.count)
        guard !subdomain.isEmpty, !subdomain.hasPrefix("-"), !subdomain.hasSuffix("-") else {
            throw WorkMobileSyncError.invalidEndpoint
        }
        return normalized
    }

    public static func isSameOrigin(_ url: URL, origin: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              let originHost = origin.host?.lowercased(),
              host == originHost,
              url.port == origin.port,
              url.user == nil,
              url.password == nil else {
            return false
        }
        return true
    }
}

// MARK: - Platform & Tunnel APIs

public protocol WorkMobileSyncPlatformAPI: Sendable {
    @MainActor func fetchWorkMobileSyncHosts(
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncHostsResponse

    @MainActor func mintWorkMobileSyncAssertion(
        targetDeviceServiceId: String,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncAssertionResponse
}

public protocol WorkMobileSyncTunnelAPI: Sendable {
    @MainActor func exchangeDesktopPeer(
        originURL: URL,
        assertion: String,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncExchangeResponse

    @MainActor func establishBrowserSession(
        originURL: URL,
        bootstrapToken: String,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> [String: String]
}

extension NativeDomainClient: WorkMobileSyncPlatformAPI {
    public func fetchWorkMobileSyncHosts(
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> WorkMobileSyncHostsResponse {
        let result = try await performWorkMobileSyncPlatform(route: .hosts, body: nil, dispatchGate: dispatchGate)
        guard result.status == 200 else {
            throw Self.mapWorkMobileSyncPlatformError(status: result.status, body: result.body)
        }
        do {
            return try JSONDecoder().decode(WorkMobileSyncHostsResponse.self, from: result.body)
        } catch {
            throw WorkMobileSyncError.invalidResponse
        }
    }

    public func mintWorkMobileSyncAssertion(
        targetDeviceServiceId: String,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> WorkMobileSyncAssertionResponse {
        guard !targetDeviceServiceId.isEmpty else {
            throw WorkMobileSyncError.server(.invalid)
        }
        let body: Data
        do {
            body = try JSONEncoder().encode(WorkMobileSyncAssertionRequest(targetDeviceServiceId: targetDeviceServiceId))
        } catch {
            throw WorkMobileSyncError.invalidResponse
        }
        let result = try await performWorkMobileSyncPlatform(route: .assertion, body: body, dispatchGate: dispatchGate)
        guard result.status == 200 else {
            throw Self.mapWorkMobileSyncPlatformError(status: result.status, body: result.body)
        }
        let decoded: WorkMobileSyncAssertionResponse
        do {
            decoded = try JSONDecoder().decode(WorkMobileSyncAssertionResponse.self, from: result.body)
        } catch {
            throw WorkMobileSyncError.invalidResponse
        }
        guard !decoded.assertion.isEmpty else {
            throw WorkMobileSyncError.invalidResponse
        }
        _ = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: decoded.endpoint)
        return decoded
    }

    private func performWorkMobileSyncPlatform(
        route: WorkMobileSyncPlatformRoute,
        body: Data?,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        do {
            return try await workMobileSyncHTTP(route: route, body: body, dispatchGate: dispatchGate)
        } catch is NativeDispatchBlocked {
            throw WorkMobileSyncError.cancelled
        } catch is CancellationError {
            throw WorkMobileSyncError.cancelled
        } catch let failure as NativeDomainClientFailure {
            switch failure {
            case .cancelled: throw WorkMobileSyncError.cancelled
            case .authenticationRefused: throw WorkMobileSyncError.server(.unauthenticated)
            case .redirectRefused: throw WorkMobileSyncError.redirectRefused
            case .transportUnavailable: throw WorkMobileSyncError.transportUnavailable
            case .invalidRequest, .invalidResponse, .responseTooLarge, .http, .assistantName:
                throw WorkMobileSyncError.invalidResponse
            }
        } catch {
            throw WorkMobileSyncError.transportUnavailable
        }
    }

    static func mapWorkMobileSyncPlatformError(status: Int, body: Data) -> WorkMobileSyncError {
        let envelopeCode = (try? JSONDecoder().decode(WorkMobileSyncErrorEnvelope.self, from: body))
            .flatMap { WorkMobileSyncServerErrorCode(rawValue: $0.error) }
        switch status {
        case 400:
            return .server(envelopeCode == .invalid ? .invalid : .invalid)
        case 401:
            return .server(.unauthenticated)
        case 403:
            if let envelopeCode, [.capabilityOff, .companyHostRestricted].contains(envelopeCode) {
                return .server(envelopeCode)
            }
            return .server(.capabilityOff)
        case 404:
            return .server(.targetUnknown)
        case 409:
            if let envelopeCode, [.targetOffline, .targetUnavailable].contains(envelopeCode) {
                return .server(envelopeCode)
            }
            return .server(.targetUnavailable)
        case 429:
            return .server(.rateLimited)
        case 503:
            if let envelopeCode, [.unavailable, .signerUnavailable].contains(envelopeCode) {
                return .server(envelopeCode)
            }
            return .server(.unavailable)
        case 500...599:
            return .transportUnavailable
        default:
            return .invalidResponse
        }
    }
}

/// Ephemeral, cookie-isolated, no-redirect direct tunnel client for Desktop `Work 0.1.47`.
///
/// Uses `URLSessionConfiguration.ephemeral` with `httpShouldSetCookies = false` and
/// `httpCookieStorage = nil` so `Set-Cookie` headers from `/api/auth/browser-session`
/// never leak into `HTTPCookieStorage.shared` and are handed directly to a scoped
/// `WKWebsiteDataStore.nonPersistent()`.
@MainActor
public final class WorkMobileSyncClient: WorkMobileSyncTunnelAPI {
    private static let exchangePath = "/api/atum/desktop-peer/exchange"
    private static let browserSessionPath = "/api/auth/browser-session"
    private static let maxResponseBytes = 65_536

    private let protocolClasses: [URLProtocol.Type]?

    public init(protocolClasses: [URLProtocol.Type]? = nil) {
        self.protocolClasses = protocolClasses
    }

    public func exchangeDesktopPeer(
        originURL: URL,
        assertion: String,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> WorkMobileSyncExchangeResponse {
        let validatedOrigin = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: originURL.absoluteString)
        guard !assertion.isEmpty,
              let url = URL(string: Self.exchangePath, relativeTo: validatedOrigin)?.absoluteURL else {
            throw WorkMobileSyncError.invalidEndpoint
        }
        let body = try JSONEncoder().encode(["assertion": assertion])
        let response = try await send(url: url, body: body, dispatchGate: dispatchGate)
        guard response.status == 200 else {
            throw Self.mapTunnelError(status: response.status)
        }
        let decoded: WorkMobileSyncExchangeResponse
        do {
            decoded = try JSONDecoder().decode(WorkMobileSyncExchangeResponse.self, from: response.body)
        } catch {
            throw WorkMobileSyncError.invalidResponse
        }
        guard !decoded.bootstrapToken.isEmpty else {
            throw WorkMobileSyncError.invalidResponse
        }
        return decoded
    }

    public func establishBrowserSession(
        originURL: URL,
        bootstrapToken: String,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> [String: String] {
        let validatedOrigin = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: originURL.absoluteString)
        guard !bootstrapToken.isEmpty,
              let url = URL(string: Self.browserSessionPath, relativeTo: validatedOrigin)?.absoluteURL else {
            throw WorkMobileSyncError.invalidEndpoint
        }
        let body = try JSONEncoder().encode(["credential": bootstrapToken])
        let response = try await send(url: url, body: body, dispatchGate: dispatchGate)
        guard response.status == 200 || response.status == 204 else {
            throw Self.mapTunnelError(status: response.status)
        }
        var setCookieHeaders: [String: String] = [:]
        for (key, value) in response.headers where key.caseInsensitiveCompare("Set-Cookie") == .orderedSame {
            setCookieHeaders["Set-Cookie"] = value
        }
        let cookies = WorkMobileSyncBrowserSession.extractCookies(from: setCookieHeaders, originURL: validatedOrigin)
        guard !cookies.isEmpty else {
            throw WorkMobileSyncError.missingSessionCookie
        }
        return setCookieHeaders
    }

    private static func mapTunnelError(status: Int) -> WorkMobileSyncError {
        switch status {
        case 401, 403: return .server(.unauthenticated)
        case 429: return .server(.rateLimited)
        case 503: return .server(.unavailable)
        case 500...599: return .transportUnavailable
        default: return .invalidResponse
        }
    }

    private func send(
        url: URL,
        body: Data,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 15

        let operation = WorkMobileSyncTunnelOperation(
            request: request,
            protocolClasses: protocolClasses,
            maximumBodyBytes: Self.maxResponseBytes
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, dispatchGate() else {
                    continuation.resume(throwing: WorkMobileSyncError.cancelled)
                    return
                }
                operation.start(continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }
}

private final class WorkMobileSyncTunnelOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let request: URLRequest
    private let protocolClasses: [URLProtocol.Type]?
    private let maximumBodyBytes: Int
    private var session: URLSession?
    private var continuation: CheckedContinuation<(status: Int, headers: [String: String], body: Data), any Error>?
    private var status: Int?
    private var headers: [String: String] = [:]
    private var bytes = Data()
    private var finished = false

    init(request: URLRequest, protocolClasses: [URLProtocol.Type]?, maximumBodyBytes: Int) {
        self.request = request
        self.protocolClasses = protocolClasses
        self.maximumBodyBytes = maximumBodyBytes
    }

    func start(_ continuation: CheckedContinuation<(status: Int, headers: [String: String], body: Data), any Error>) {
        let task: URLSessionTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 20
            if let protocolClasses {
                config.protocolClasses = protocolClasses
            }
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            self.session = session
            return session.dataTask(with: request)
        }
        guard let task else {
            continuation.resume(throwing: WorkMobileSyncError.cancelled)
            return
        }
        task.resume()
    }

    func cancel() {
        finish(.failure(WorkMobileSyncError.cancelled))
    }

    private func finish(_ result: Result<(status: Int, headers: [String: String], body: Data), any Error>) {
        let done: (CheckedContinuation<(status: Int, headers: [String: String], body: Data), any Error>?, URLSession?)? =
            lock.withLock {
                guard !finished else { return nil }
                finished = true
                let pair = (continuation, session)
                continuation = nil
                session = nil
                status = nil
                headers.removeAll(keepingCapacity: false)
                bytes.removeAll(keepingCapacity: false)
                return pair
            }
        guard let done else { return }
        done.1?.invalidateAndCancel()
        done.0?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
        finish(.failure(WorkMobileSyncError.redirectRefused))
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            finish(.failure(WorkMobileSyncError.server(.unauthenticated)))
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(WorkMobileSyncError.invalidResponse))
            return
        }
        if let rawLength = http.value(forHTTPHeaderField: "Content-Length"),
           let length = Int64(rawLength), length > maximumBodyBytes {
            completionHandler(.cancel)
            finish(.failure(WorkMobileSyncError.invalidResponse))
            return
        }
        var collected: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String {
                collected[k] = v
            }
        }
        lock.withLock {
            guard !finished else { return }
            status = http.statusCode
            headers = collected
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock {
            guard !finished else { return false }
            guard data.count <= maximumBodyBytes, bytes.count <= maximumBodyBytes - data.count else {
                return true
            }
            bytes.append(data)
            return false
        }
        if oversized {
            finish(.failure(WorkMobileSyncError.invalidResponse))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error != nil {
            finish(.failure(WorkMobileSyncError.transportUnavailable))
            return
        }
        let result: Result<(status: Int, headers: [String: String], body: Data), any Error> = lock.withLock {
            guard let status else { return .failure(WorkMobileSyncError.invalidResponse) }
            return .success((status: status, headers: headers, body: bytes))
        }
        finish(result)
    }
}

// MARK: - Account-Generation-Fenced Store

@available(macOS 14.0, *)
@MainActor @Observable
public final class WorkMobileSyncStore {
    public enum Phase: Equatable, Sendable {
        case idle
        case loadingHosts
        case noHosts
        case connecting(hostID: String)
        case ready(WorkMobileSyncBrowserSession)
        case hostUnavailable(WorkMobileSyncHost)
        case offline
        case failed(WorkMobileSyncError)
    }

    public private(set) var accountGeneration: UInt64 = 0
    public private(set) var accountID: String?
    public private(set) var isOffline: Bool = false
    public private(set) var hostsRevision: String?
    public private(set) var hosts: [WorkMobileSyncHost] = []
    public private(set) var selectedHostID: String?
    public private(set) var phase: Phase = .idle
    public private(set) var activeSession: WorkMobileSyncBrowserSession?

    public var selectedHost: WorkMobileSyncHost? {
        guard let selectedHostID else { return nil }
        return hosts.first { $0.deviceServiceId == selectedHostID }
    }

    @ObservationIgnored private var platform: (any WorkMobileSyncPlatformAPI)?
    @ObservationIgnored private let tunnel: any WorkMobileSyncTunnelAPI
    @ObservationIgnored private var inFlightTask: Task<Void, Never>?
    @ObservationIgnored private var requestSequence: UInt64 = 0
    @ObservationIgnored private var sessionNonce: UInt64 = 0
    @ObservationIgnored private var autoRebootstrapCount: Int = 0

    public init(tunnel: (any WorkMobileSyncTunnelAPI)? = nil) {
        self.tunnel = tunnel ?? WorkMobileSyncClient()
    }

    /// Binds the store to the signed-in account and platform client.
    /// Switching to a different account wipes all state and bumps `accountGeneration`.
    public func bind(accountID: String, platform: any WorkMobileSyncPlatformAPI) {
        if self.accountID == accountID {
            self.platform = platform
            return
        }
        reset()
        self.accountID = accountID
        self.platform = platform
    }

    /// Wipes all in-memory state, cancels any in-flight handshake, and bumps `accountGeneration`.
    public func reset() {
        inFlightTask?.cancel()
        inFlightTask = nil
        requestSequence &+= 1
        accountGeneration &+= 1
        accountID = nil
        platform = nil
        hostsRevision = nil
        hosts = []
        selectedHostID = nil
        activeSession = nil
        autoRebootstrapCount = 0
        phase = .idle
    }

    public func handleConnectivityChanged(isOffline offline: Bool) {
        isOffline = offline
        if offline {
            if activeSession == nil {
                inFlightTask?.cancel()
                inFlightTask = nil
                requestSequence &+= 1
                phase = .offline
            }
        } else if phase == .offline {
            phase = .idle
        }
    }

    /// Loads hosts from Platform, auto-selects the first reachable online Mac (else first host),
    /// and establishes a browser session when reachable.
    public func loadAndConnect(preferredHostID: String? = nil) async {
        await runTracked { [weak self] gen, seq in
            guard let self else { return }
            self.autoRebootstrapCount = 0
            guard !self.isOffline else {
                if self.activeSession == nil { self.phase = .offline }
                return
            }
            guard let platform = self.platform else { return }
            self.phase = .loadingHosts
            do {
                let response = try await platform.fetchWorkMobileSyncHosts(
                    dispatchGate: self.gate(generation: gen, sequence: seq)
                )
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                self.hostsRevision = response.revision
                self.hosts = response.hosts
                guard !response.hosts.isEmpty else {
                    self.selectedHostID = nil
                    self.activeSession = nil
                    self.phase = .noHosts
                    return
                }
                let chosen = Self.pickHost(
                    from: response.hosts,
                    explicitPreferredID: preferredHostID,
                    currentSelectedID: self.selectedHostID
                )
                self.selectedHostID = chosen.deviceServiceId
                await self.connect(host: chosen, generation: gen, sequence: seq)
            } catch let error as WorkMobileSyncError {
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                if error == .cancelled { return }
                self.activeSession = nil
                self.phase = .failed(error)
            } catch {
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                self.activeSession = nil
                self.phase = .failed(.transportUnavailable)
            }
        }
    }

    /// Manually switches to a different Mac, cancelling any stale in-flight handshake.
    public func selectHost(_ hostID: String) async {
        await runTracked { [weak self] gen, seq in
            guard let self else { return }
            guard let host = self.hosts.first(where: { $0.deviceServiceId == hostID }) else { return }
            self.autoRebootstrapCount = 0
            self.selectedHostID = host.deviceServiceId
            self.activeSession = nil
            guard !self.isOffline else {
                self.phase = .offline
                return
            }
            await self.connect(host: host, generation: gen, sequence: seq)
        }
    }

    /// Explicit user reload: clears retry guard and refreshes hosts + active Mac session.
    public func reload() async {
        await loadAndConnect(preferredHostID: selectedHostID)
    }

    /// Silent re-bootstrap triggered when the WebView sees a same-origin `/pair` redirect.
    /// Strictly guarded to at most 1 automatic retry per session to prevent infinite loops.
    public func handleSessionExpired(for expiredNonce: UInt64) async {
        guard activeSession?.sessionNonce == expiredNonce,
              let host = selectedHost else {
            return
        }
        guard autoRebootstrapCount < 1 else {
            inFlightTask?.cancel()
            inFlightTask = nil
            requestSequence &+= 1
            activeSession = nil
            phase = .failed(.server(.unauthenticated))
            return
        }
        autoRebootstrapCount += 1
        await runTracked { [weak self] gen, seq in
            guard let self else { return }
            guard !self.isOffline else {
                self.activeSession = nil
                self.phase = .offline
                return
            }
            self.activeSession = nil
            await self.connect(host: host, generation: gen, sequence: seq)
        }
    }

    // MARK: - Private

    private static func pickHost(
        from hosts: [WorkMobileSyncHost],
        explicitPreferredID: String?,
        currentSelectedID: String?
    ) -> WorkMobileSyncHost {
        if let explicitPreferredID,
           let matched = hosts.first(where: { $0.deviceServiceId == explicitPreferredID }) {
            return matched
        }
        if let currentSelectedID,
           let matched = hosts.first(where: { $0.deviceServiceId == currentSelectedID }),
           matched.isOnlineAndReachable || !hosts.contains(where: { $0.isOnlineAndReachable }) {
            return matched
        }
        if let onlineReachable = hosts.first(where: { $0.isOnlineAndReachable }) {
            return onlineReachable
        }
        if let reachable = hosts.first(where: { $0.reachable }) {
            return reachable
        }
        return hosts[0]
    }

    private func connect(host: WorkMobileSyncHost, generation: UInt64, sequence: UInt64) async {
        guard isCurrent(generation: generation, sequence: sequence) else { return }
        guard host.isOnlineAndReachable else {
            activeSession = nil
            phase = .hostUnavailable(host)
            return
        }
        guard let platform else { return }
        phase = .connecting(hostID: host.deviceServiceId)
        let gate = self.gate(generation: generation, sequence: sequence)
        do {
            let assertion = try await platform.mintWorkMobileSyncAssertion(
                targetDeviceServiceId: host.deviceServiceId,
                dispatchGate: gate
            )
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            let originURL = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: assertion.endpoint)
            let exchange = try await tunnel.exchangeDesktopPeer(
                originURL: originURL,
                assertion: assertion.assertion,
                dispatchGate: gate
            )
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            let cookies = try await tunnel.establishBrowserSession(
                originURL: originURL,
                bootstrapToken: exchange.bootstrapToken,
                dispatchGate: gate
            )
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            sessionNonce &+= 1
            let session = WorkMobileSyncBrowserSession(
                hostID: host.deviceServiceId,
                hostName: host.displayName,
                originURL: originURL,
                environmentId: exchange.environmentId,
                expiresAtMs: exchange.expiresAtMs,
                sessionNonce: sessionNonce,
                setCookieHeaders: cookies
            )
            activeSession = session
            phase = .ready(session)
        } catch let error as WorkMobileSyncError {
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            if error == .cancelled { return }
            activeSession = nil
            if case .server(.targetOffline) = error {
                phase = .hostUnavailable(host)
            } else {
                phase = .failed(error)
            }
        } catch {
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            activeSession = nil
            phase = .failed(.transportUnavailable)
        }
    }

    private func runTracked(_ work: @escaping @MainActor (UInt64, UInt64) async -> Void) async {
        inFlightTask?.cancel()
        requestSequence &+= 1
        let gen = accountGeneration
        let seq = requestSequence
        let task = Task { @MainActor in
            await work(gen, seq)
        }
        inFlightTask = task
        await task.value
        if requestSequence == seq {
            inFlightTask = nil
        }
    }

    private func isCurrent(generation: UInt64, sequence: UInt64) -> Bool {
        !Task.isCancelled && accountGeneration == generation && requestSequence == sequence
    }

    private func gate(generation: UInt64, sequence: UInt64) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.accountGeneration == generation && self.requestSequence == sequence
        }
    }
}
