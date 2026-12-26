import Foundation

/// Single typed HTTP helper for authenticated Matrix homeserver calls
/// (`/_matrix/client/v3/...` and `/_matrix/media/v3/...`).
///
/// Shares `AtumHTTPTransport`'s pooled ephemeral `URLSession`, strict
/// redirect refusal, bounded body reads, and credential-scrubbed errors.
public enum MatrixHomeserverHTTP {
    public static let defaultTimeout: TimeInterval = 30
    public static let defaultMaximumBodyBytes = 4 * 1024 * 1024

    private static let allowedPrefixes = [
        "/_matrix/client/v3/",
        "/_matrix/client/unstable/",
        "/_matrix/media/v3/",
    ]
    private static let allowedExactPaths: Set<String> = ["/_matrix/client/versions"]
    private static let segmentAllowedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// Credential-scrubbed errors that never echo bearer tokens, URLs, or bodies.
    public enum Error: Swift.Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        case invalidEndpoint, invalidPath, invalidToken, redirectRefused, responseTooLarge
        case unexpectedStatus(Int)
        case offline, timedOut, secureConnectionFailed, transportUnavailable, cancelled

        public var description: String {
            switch self {
            case .invalidEndpoint: return "MatrixHomeserverHTTP.Error.invalidEndpoint"
            case .invalidPath: return "MatrixHomeserverHTTP.Error.invalidPath"
            case .invalidToken: return "MatrixHomeserverHTTP.Error.invalidToken"
            case .redirectRefused: return "MatrixHomeserverHTTP.Error.redirectRefused"
            case .responseTooLarge: return "MatrixHomeserverHTTP.Error.responseTooLarge"
            case let .unexpectedStatus(code): return "MatrixHomeserverHTTP.Error.unexpectedStatus(\(code))"
            case .offline: return "MatrixHomeserverHTTP.Error.offline"
            case .timedOut: return "MatrixHomeserverHTTP.Error.timedOut"
            case .secureConnectionFailed: return "MatrixHomeserverHTTP.Error.secureConnectionFailed"
            case .transportUnavailable: return "MatrixHomeserverHTTP.Error.transportUnavailable"
            case .cancelled: return "MatrixHomeserverHTTP.Error.cancelled"
            }
        }

        public var debugDescription: String { description }
    }

    public typealias Response = AtumHTTPResponse

    /// Percent-encodes a single Matrix path segment (room IDs, user IDs, event types).
    public static func encodePathSegment(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= 1_024 else { return nil }
        return value.addingPercentEncoding(withAllowedCharacters: segmentAllowedCharacters)
    }

    /// Builds a validated HTTPS Matrix homeserver URL for `/_matrix/client/v3/...`
    /// or `/_matrix/media/v3/...`.
    public static func url(homeserver: String, percentEncodedPath: String,
                           queryItems: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: homeserver),
              components.scheme == "https", components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw Error.invalidEndpoint
        }
        guard isAllowedMatrixPath(percentEncodedPath) else { throw Error.invalidPath }
        let base = components.percentEncodedPath
        guard isSafePath(base) else { throw Error.invalidEndpoint }
        components.percentEncodedPath = (base.hasSuffix("/") ? String(base.dropLast()) : base) + percentEncodedPath
        if !queryItems.isEmpty {
            components.queryItems = queryItems
            // Matrix pagination tokens are opaque; keep '+' from becoming a form-encoded space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let result = components.url else { throw Error.invalidEndpoint }
        return result
    }

    /// Appends query items (encoding `+` as `%2B`) to an already-validated Matrix URL.
    public static func appendingQueryItems(_ queryItems: [URLQueryItem], to baseURL: URL) throws -> URL {
        guard var components = validatedMatrixComponents(for: baseURL) else { throw Error.invalidEndpoint }
        if !queryItems.isEmpty {
            components.queryItems = (components.queryItems ?? []) + queryItems
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let result = components.url else { throw Error.invalidEndpoint }
        return result
    }

    /// Constructs a cookie-free, cache-free, bearer-authenticated Matrix `URLRequest`.
    public static func makeRequest(
        homeserver: String, percentEncodedPath: String, method: String = "GET",
        accessToken: String, queryItems: [URLQueryItem] = [], body: Data? = nil,
        contentType: String? = nil, timeout: TimeInterval = defaultTimeout
    ) throws -> URLRequest {
        let target = try url(homeserver: homeserver, percentEncodedPath: percentEncodedPath, queryItems: queryItems)
        return try makeRequest(url: target, method: method, accessToken: accessToken,
                               body: body, contentType: contentType, timeout: timeout)
    }

    /// Constructs a cookie-free, cache-free, bearer-authenticated Matrix `URLRequest`
    /// from an already-validated HTTPS Matrix URL.
    public static func makeRequest(
        url target: URL, method: String = "GET", accessToken: String,
        body: Data? = nil, contentType: String? = nil, timeout: TimeInterval = defaultTimeout
    ) throws -> URLRequest {
        guard validatedMatrixComponents(for: target) != nil else { throw Error.invalidEndpoint }
        guard AtumHTTPTransport.isValidBearerToken(accessToken, maxUTF8Bytes: 16_384) else {
            throw Error.invalidToken
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        return request
    }

    /// Retry once only when the homeserver explicitly rejected this token
    /// and the caller can safely replay the operation.
    @MainActor public static func sendAuthorized(
        timeout: TimeInterval = defaultTimeout, resourceTimeout: TimeInterval? = nil,
        acceptedStatuses: Set<Int>? = nil, replaySafe: Bool,
        protocolClasses: [URLProtocol.Type]? = nil,
        dispatchGate: NativeDispatchGate,
        authorize: @escaping @MainActor @Sendable (MatrixBearerRejection?) async throws -> String,
        build: (String) throws -> URLRequest
    ) async throws -> Response {
        struct MatrixError: Decodable { let errcode: String }
        let policy = AtumHTTPRequestPolicy(requestTimeout: timeout,
            resourceTimeout: resourceTimeout ?? max(timeout * 2, 60),
            maximumBodyBytes: defaultMaximumBodyBytes, protocolClasses: protocolClasses)
        do {
            let response = try await AtumHTTPTransport.sendAuthorized(
                policy: policy, isCurrent: dispatchGate, authorize: authorize,
                shouldRetryUnauthorized: { response in
                    replaySafe && response.status == 401 &&
                        (try? JSONDecoder().decode(MatrixError.self, from: response.body))?.errcode == "M_UNKNOWN_TOKEN"
                }, buildRequest: { token in
                    let request = try build(token)
                    guard let url = request.url, validatedMatrixComponents(for: url) != nil,
                          request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token else {
                        throw Error.invalidEndpoint
                    }
                    return request
                })
            try Task.checkCancellation()
            guard dispatchGate() else { throw Error.cancelled }
            if let acceptedStatuses, !acceptedStatuses.contains(response.status) {
                throw Error.unexpectedStatus(response.status)
            }
            return response
        } catch let error as AtumHTTPTransportError { throw mapError(error) }
    }

    /// Sends an authenticated Matrix homeserver request over the shared ephemeral
    /// no-redirect transport with bounded response size and optional status validation.
    public static func send(
        homeserver: String, percentEncodedPath: String, method: String = "GET",
        accessToken: String, queryItems: [URLQueryItem] = [], body: Data? = nil,
        contentType: String? = nil, timeout: TimeInterval = defaultTimeout,
        resourceTimeout: TimeInterval? = nil, maximumBodyBytes: Int = defaultMaximumBodyBytes,
        acceptedStatuses: Set<Int>? = nil, protocolClasses: [URLProtocol.Type]? = nil,
        onSendProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Response {
        let request = try makeRequest(
            homeserver: homeserver, percentEncodedPath: percentEncodedPath, method: method,
            accessToken: accessToken, queryItems: queryItems, body: body,
            contentType: contentType, timeout: timeout
        )
        return try await send(
            request, resourceTimeout: resourceTimeout ?? max(timeout * 2, 60),
            maximumBodyBytes: maximumBodyBytes, acceptedStatuses: acceptedStatuses,
            protocolClasses: protocolClasses, onSendProgress: onSendProgress
        )
    }

    /// Sends an authenticated Matrix homeserver request with a synchronous
    /// `@MainActor` dispatch gate right before the request leaves the device.
    @MainActor
    public static func send(
        homeserver: String, percentEncodedPath: String, method: String = "GET",
        accessToken: String, queryItems: [URLQueryItem] = [], body: Data? = nil,
        contentType: String? = nil, timeout: TimeInterval = defaultTimeout,
        resourceTimeout: TimeInterval? = nil, maximumBodyBytes: Int = defaultMaximumBodyBytes,
        acceptedStatuses: Set<Int>? = nil, protocolClasses: [URLProtocol.Type]? = nil,
        dispatchGate: NativeDispatchGate,
        onSendProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Response {
        let request = try makeRequest(
            homeserver: homeserver, percentEncodedPath: percentEncodedPath, method: method,
            accessToken: accessToken, queryItems: queryItems, body: body,
            contentType: contentType, timeout: timeout
        )
        let reqTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : defaultTimeout
        let policy = AtumHTTPRequestPolicy(
            requestTimeout: reqTimeout, resourceTimeout: resourceTimeout ?? max(reqTimeout * 2, 60),
            maximumBodyBytes: maximumBodyBytes, protocolClasses: protocolClasses, onSendProgress: onSendProgress
        )
        let response: AtumHTTPResponse
        do { response = try await AtumHTTPTransport.send(request, policy: policy, dispatchGate: dispatchGate) }
        catch let error as AtumHTTPTransportError { throw mapError(error) }
        catch { throw mapError(AtumHTTPTransport.mapTransportError(error)) }
        if let acceptedStatuses, !acceptedStatuses.contains(response.status) {
            throw Error.unexpectedStatus(response.status)
        }
        return response
    }

    /// Sends a pre-built authenticated Matrix `URLRequest` (re-validating HTTPS,
    /// Matrix path prefix, and bearer header) over the shared ephemeral transport.
    public static func send(
        _ request: URLRequest, resourceTimeout: TimeInterval? = nil,
        maximumBodyBytes: Int = defaultMaximumBodyBytes, acceptedStatuses: Set<Int>? = nil,
        protocolClasses: [URLProtocol.Type]? = nil,
        onSendProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Response {
        guard let url = request.url, validatedMatrixComponents(for: url) != nil else {
            throw Error.invalidEndpoint
        }
        guard let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Bearer "),
              AtumHTTPTransport.isValidBearerToken(String(auth.dropFirst("Bearer ".count)), maxUTF8Bytes: 16_384) else {
            throw Error.invalidToken
        }
        let reqTimeout = request.timeoutInterval > 0 ? request.timeoutInterval : defaultTimeout
        let policy = AtumHTTPRequestPolicy(
            requestTimeout: reqTimeout, resourceTimeout: resourceTimeout ?? max(reqTimeout * 2, 60),
            maximumBodyBytes: maximumBodyBytes, protocolClasses: protocolClasses, onSendProgress: onSendProgress
        )
        let response: AtumHTTPResponse
        do { response = try await AtumHTTPTransport.send(request, policy: policy) }
        catch let error as AtumHTTPTransportError { throw mapError(error) }
        catch { throw mapError(AtumHTTPTransport.mapTransportError(error)) }
        if let acceptedStatuses, !acceptedStatuses.contains(response.status) {
            throw Error.unexpectedStatus(response.status)
        }
        return response
    }

    private static func validatedMatrixComponents(for url: URL) -> URLComponents? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host?.isEmpty == false,
              components.user == nil, components.password == nil, components.fragment == nil,
              isSafePath(components.percentEncodedPath),
              (allowedExactPaths.contains(where: { components.percentEncodedPath.hasSuffix($0) })
                || allowedPrefixes.contains(where: { components.percentEncodedPath.contains($0) })) else {
            return nil
        }
        return components
    }

    private static func isAllowedMatrixPath(_ path: String) -> Bool {
        // The percentEncodedPath setter traps on invalid escapes or path characters.
        (allowedExactPaths.contains(path) || allowedPrefixes.contains(where: path.hasPrefix))
            && URLComponents(string: path)?.percentEncodedPath == path
            && isSafePath(path)
    }

    private static func isSafePath(_ path: String) -> Bool {
        guard let decoded = path.removingPercentEncoding else { return false }
        // A proxy may decode separators before normalizing the request path.
        return !decoded.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains {
            $0 == "." || $0 == ".."
        }
    }

    private static func mapError(_ error: AtumHTTPTransportError) -> Error {
        switch error {
        case .invalidRequest: return .invalidEndpoint
        case .invalidResponse, .transportUnavailable: return .transportUnavailable
        case .responseTooLarge: return .responseTooLarge
        case .redirectRefused: return .redirectRefused
        case .authenticationRefused: return .invalidToken
        case .offline: return .offline
        case .timedOut: return .timedOut
        case .secureConnectionFailed: return .secureConnectionFailed
        case .cancelled, .dispatchBlocked: return .cancelled
        }
    }
}
