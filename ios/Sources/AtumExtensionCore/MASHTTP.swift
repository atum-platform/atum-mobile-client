import Foundation

public enum MASHTTPFailure: Error, Equatable {
    case invalidRequest, invalidResponse, responseTooLarge, redirectRefused
    case bodyReplayRefused, authenticationRefused, transportUnavailable, cancelled
    case httpStatus(Int)
    case rateLimited(retryAfterSeconds: Int)
    case oauthRefused(MASOAuthRefusal)
}

public enum MASOAuthRefusal: String, Sendable, Decodable {
    case invalidGrant = "invalid_grant"
    case invalidClient = "invalid_client"
    case unauthorizedClient = "unauthorized_client"
    case accessDenied = "access_denied"
}

/// Token delivery timing is separate from JWT verification time. Installation
/// uses requestStartedAt for conservative response-derived expiry.
public struct MASCodeDelivery: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let grant: OIDCVerifiedGrant
    public let requestStartedAt, responseReceivedAt: Date
    public var description: String { "MASCodeDelivery(<secrets redacted>)" }
    public var debugDescription: String { description }
}

/// One bounded HTTPS request per operation. No cookies, ambient credentials,
/// redirects, caches, automatic application retries or raw error propagation.
public final class MASHTTP: Sendable {
    public enum Phase: String, Sendable {
        case discovery, token, jwks, whoami, me, refresh, revoke, matrixBinding
    }

    package static let protocolContextKey = "AtumNativeAPI.MASHTTP.protocolContext"
    private let protocols: [URLProtocol.Type]?
    private let protocolContext: (NSObject & Sendable)?
    private let observe: (@Sendable (Phase, (any Error)?) -> Void)?
    public init(observe: (@Sendable (Phase, (any Error)?) -> Void)? = nil) {
        protocols = nil
        protocolContext = nil
        self.observe = observe
    }
    package init(protocols: [URLProtocol.Type], protocolContext: (NSObject & Sendable)? = nil) {
        self.protocols = protocols
        self.protocolContext = protocolContext
        observe = nil
    }

    public func discovery(at url: URL, expectedIssuer: String) async throws -> MASMetadata {
        try await observed(.discovery) {
            try MASMetadata.decode(await json(get(url)), expectedIssuer: expectedIssuer)
        }
    }
    public func jwks(for metadata: MASMetadata) async throws -> Data {
        try await observed(.jwks) { try await json(get(metadata.jwksURI)) }
    }

    /// The caller has reconciled MAS discovery with Matrix auth metadata.
    /// Fetch the key set from that pinned MAS origin, independently of the JWT.
    public func verifyCombinedSDKIdentity(_ token: String, expectedNonce: String, authorizationCode: String,
                                          accessToken: String, metadata: MASMetadata) async throws -> VerifiedCombinedSDKIdentity {
        guard metadata.issuer == MASProduction.issuer,
              MASMetadata.isHTTPS(metadata.jwksURI), metadata.jwksURI.host == MASProduction.discoveryURL.host,
              metadata.jwksURI.port == nil, metadata.jwksURI.query == nil else {
            throw OIDCFailure.invalidConfiguration
        }
        let keys = try await jwks(for: metadata)
        try Task.checkCancellation()
        return try OIDCVerifier.verifyCombined(token, jwks: keys, expectedNonce: expectedNonce,
            authorizationCode: authorizationCode, accessToken: accessToken, metadata: metadata, now: Date())
    }
    @MainActor public func exchange(_ callback: OIDCAcceptedCallback, metadata: MASMetadata) async throws -> MASCodeDelivery {
        try await exchangeCore(callback, metadata: metadata, onIssuedResponse: nil)
    }
    @MainActor package func exchangeCore(_ callback: OIDCAcceptedCallback, metadata: MASMetadata,
                                         onIssuedResponse: ((OIDCTokenResponse) -> Void)?) async throws -> MASCodeDelivery {
        guard callback.flow.issuer == metadata.issuer, callback.flow.tokenEndpoint == metadata.tokenEndpoint else { throw MASHTTPFailure.invalidRequest }
        let started = Date()
        let response = try await observed(.token) {
            try OIDCTokenResponse.decode(await json(callback.tokenRequest(), tokenRequest: .authorizationCode))
        }
        let received = Date()
        onIssuedResponse?(response)
        let keys = try await jwks(for: metadata)
        return MASCodeDelivery(grant: try callback.verifyGrant(response, jwks: keys, metadata: metadata, now: Date()),
                               requestStartedAt: started, responseReceivedAt: received)
    }
    public func refresh(_ request: URLRequest, metadata: MASMetadata) async throws -> OIDCRefreshReply {
        try await observed(.refresh) {
            let response = try await refreshForRevocation(request, metadata: metadata)
            // No ID token means there is no signature input requiring a key fetch.
            let keys: Data
            do { keys = response.idToken == nil ? Data() : try await jwks(for: metadata) }
            catch MASHTTPFailure.httpStatus(let status) {
                throw OIDCRefreshFailure(.responded, stage: .jwks, status: status)
            } catch MASHTTPFailure.rateLimited(let seconds) {
                throw OIDCRefreshFailure(.responded, stage: .jwks, status: 429, retryAfterSeconds: seconds)
            } catch {
                throw OIDCRefreshFailure(.responded, stage: .jwks)
            }
            return OIDCRefreshReply(response: response, jwks: keys, verificationTime: Date())
        }
    }
    package func refreshForRevocation(_ request: URLRequest, metadata: MASMetadata) async throws -> OIDCTokenResponse {
        guard request.url == metadata.tokenEndpoint, request.httpMethod == "POST", !Task.isCancelled else {
            throw OIDCRefreshFailure(.notSent)
        }
        do {
            return try OIDCTokenResponse.decode(await json(request, tokenRequest: .refresh))
        } catch MASHTTPFailure.invalidRequest {
            throw OIDCRefreshFailure(.notSent)
        } catch MASHTTPFailure.cancelled {
            throw OIDCRefreshFailure(.uncertain)
        } catch OIDCGrantFailure.invalidResponse {
            throw OIDCRefreshFailure(.responded, status: 200)
        } catch let failure as OIDCRefreshFailure {
            throw failure
        } catch MASHTTPFailure.invalidResponse, MASHTTPFailure.responseTooLarge {
            throw OIDCRefreshFailure(.responded)
        } catch {
            throw OIDCRefreshFailure(.uncertain)
        }
    }
    /// The app is pinned to Atum's production homeserver. A raw caller URL or
    /// decoded whoami JSON cannot mint this authenticated device receipt.
    public func matrixWhoami(grant: OIDCVerifiedGrant) async throws -> MatrixAuthenticatedDevice {
        guard let requested = grant.requestedDeviceID, grant.identity.isAuthorizationCode else {
            throw OIDCFailure.deviceMismatch
        }
        var request = get(MatrixAuthenticatedDevice.whoamiURL)
        let authorization = "Bearer " + grant.response.accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return try await observed(.whoami) { [request] in
            let bytes = try await json(request, matrixAuthorization: authorization)
            return try MatrixAuthenticatedDevice.delivered(bytes, grant: grant, requested: requested)
        }
    }
    public func requireMatrixOAuthMetadata(_ expected: MASMetadata) async throws {
        let url = URL(string: MatrixAuthenticatedDevice.homeserver + "_matrix/client/v1/auth_metadata")!
        let actual = try MASMetadata.decode(await json(get(url)), expectedIssuer: expected.issuer)
        guard let issuer = URL(string: expected.issuer), issuer.port == nil,
              actual.authorizationEndpoint == expected.authorizationEndpoint,
              actual.tokenEndpoint == expected.tokenEndpoint,
              actual.jwksURI == expected.jwksURI,
              actual.revocationEndpoint == expected.revocationEndpoint,
              [actual.authorizationEndpoint, actual.tokenEndpoint, actual.jwksURI, actual.revocationEndpoint]
                .allSatisfy({ $0.host == issuer.host && $0.port == nil }) else {
            throw OIDCFailure.invalidConfiguration
        }
    }

    package func verifySDKDevice(_ session: MatrixStoredSession) async throws {
        var request = get(MatrixAuthenticatedDevice.whoamiURL)
        let authorization = "Bearer " + session.accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        try await observed(.whoami) { [request] in
            let bytes = try await json(request, matrixAuthorization: authorization)
            try MatrixAuthenticatedDevice.verifySDKWhoami(bytes, session: session)
        }
    }

    package static let matrixBindingURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/auth/matrix-binding")!

    package func matrixBinding(domainAccessToken: String, matrixAccessToken: String? = nil) async throws -> MatrixSDKBinding {
        let domainBearer = "Bearer " + domainAccessToken
        let matrixBearer = matrixAccessToken.map { "Bearer " + $0 }
        var request = URLRequest(url: Self.matrixBindingURL)
        request.httpMethod = "POST"
        request.setValue(domainBearer, forHTTPHeaderField: "Authorization")
        request.setValue(matrixBearer, forHTTPHeaderField: "X-Atum-Matrix-Authorization")
        return try await observed(.matrixBinding) { [request] in
            try MatrixSDKBinding.decode(await json(request, matrixAuthorization: matrixBearer,
                                                   bearer: domainBearer, tokenRequest: .matrixBinding))
        }
    }
    /// The sole domain read allowed before account binding. Shell admits the
    /// domain grant or the pilot's combined bearer at this fixed endpoint.
    package static let domainMeURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/me")!
    package func domainMe(accessToken: String, combinedRestore: Bool = false) async throws -> OIDCMe {
        var request = get(Self.domainMeURL)
        let authorization = "Bearer " + accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return try await observed(.me) { [request] in
            try NativeAPI.decode(OIDCMe.self, from: await json(request, bearer: authorization,
                tokenRequest: combinedRestore ? .combinedRestore : .other))
        }
    }
    /// RFC7009 acknowledges an unknown/already-revoked token with HTTP200 and
    /// does not require a JSON response. Each token POST is sent once.
    package func revokeDomain(_ record: OIDCStoredGrant, metadata: MASMetadata) async throws {
        try await observed(.revoke) {
            for request in try Self.domainRevocationRequests(record, metadata: metadata) {
                _ = try await json(request, acknowledgementOnly: true)
            }
        }
    }
    package enum RevocationKind: String, CaseIterable {
        case refresh = "refresh_token"
        case access = "access_token"
    }
    package func sendAcknowledgement(_ request: URLRequest) async throws {
        _ = try await json(request, acknowledgementOnly: true)
    }
    public func revokeDrive(_ record: OIDCStoredGrant, metadata: MASMetadata) async throws {
        guard record.clientID == MASPublicClients.drive else {
            throw MASHTTPFailure.invalidRequest
        }
        try await revokeDomain(record, metadata: metadata)
    }
    package static func domainRevocationRequests(_ record: OIDCStoredGrant, metadata: MASMetadata) throws -> [URLRequest] {
        guard record.issuer == metadata.issuer else { throw MASHTTPFailure.invalidRequest }
        return [(record.refreshToken, "refresh_token"), (record.accessToken, "access_token")].map { token, hint in
            revocationRequest(token, hint: hint, clientID: record.clientID, metadata: metadata)
        }
    }
    private func observed<T>(_ phase: Phase, operation: @Sendable () async throws -> T) async throws -> T {
        do {
            let value = try await operation()
            observe?(phase, nil)
            return value
        } catch {
            observe?(phase, error)
            throw error
        }
    }

    package static func retryAfterSeconds(_ value: String?, now: Date = Date()) -> Int {
        let minimum = 1, maximum = 300, fallback = 30
        guard let value, value.utf8.count <= 64 else { return fallback }
        let text = value.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) {
            return min(max(Int(text) ?? maximum, minimum), maximum)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: text) else { return fallback }
        return Int(min(max(ceil(date.timeIntervalSince(now)), Double(minimum)), Double(maximum)))
    }

    package static func revocationRequest(_ token: String, hint: String, clientID: String,
                                          metadata: MASMetadata) -> URLRequest {
        var request = URLRequest(url: metadata.revocationEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = OIDCForm.encode([("client_id", clientID), ("token", token), ("token_type_hint", hint)])
        return request
    }
    private func get(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"; request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
    private func json(_ input: URLRequest, matrixAuthorization: String? = nil, bearer: String? = nil,
                      acknowledgementOnly: Bool = false, tokenRequest: MASRequestKind = .other) async throws -> Data {
        let binding = tokenRequest == .matrixBinding
        let authorization = binding ? bearer : matrixAuthorization ?? bearer
        guard let url = input.url, MASMetadata.isHTTPS(url), url.query == nil,
              ["GET", "POST"].contains(input.httpMethod),
              input.value(forHTTPHeaderField: "Authorization") == authorization,
              input.value(forHTTPHeaderField: "X-Atum-Matrix-Authorization") == (binding ? matrixAuthorization : nil),
              binding || authorization == nil || (input.httpMethod == "GET" &&
                  (matrixAuthorization != nil ? url == MatrixAuthenticatedDevice.whoamiURL : url == Self.domainMeURL)),
              input.value(forHTTPHeaderField: "Cookie") == nil,
              input.value(forHTTPHeaderField: "Origin") == nil,
              input.httpBodyStream == nil else { throw MASHTTPFailure.invalidRequest }
        if binding {
            guard url == Self.matrixBindingURL, input.httpMethod == "POST", input.httpBody == nil,
                  input.value(forHTTPHeaderField: "Content-Type") == nil,
                  bearer != nil else { throw MASHTTPFailure.invalidRequest }
        } else if input.httpMethod == "POST" {
            guard input.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
                  let body = input.httpBody, !body.isEmpty, body.count <= 65_536 else { throw MASHTTPFailure.invalidRequest }
        } else if input.httpBody != nil { throw MASHTTPFailure.invalidRequest }
        var prepared: URLRequest
        if let protocolContext {
            // A URLProtocol fixture can own its script across concurrent sessions.
            let fixtureRequest = (input as NSURLRequest).mutableCopy() as! NSMutableURLRequest
            URLProtocol.setProperty(protocolContext, forKey: Self.protocolContextKey, in: fixtureRequest)
            prepared = fixtureRequest as URLRequest
        } else {
            prepared = input
        }
        prepared.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await Self.executeMASRequest(prepared, protocols: protocols,
                                                acknowledgementOnly: acknowledgementOnly, kind: tokenRequest)
    }

    private static func executeMASRequest(
        _ request: URLRequest, protocols: [URLProtocol.Type]?,
        acknowledgementOnly: Bool, kind: MASRequestKind
    ) async throws -> Data {
        let maximum = 262_144
        let maximumOAuthError = 4_096
        let oneShot = request.httpMethod == "POST" && request.httpBody != nil
            ? MASOneShotBody(request.httpBody) : nil
        let state = MASStreamState()
        defer { oneShot?.clear() }

        let policy = AtumHTTPRequestPolicy(
            requestTimeout: acknowledgementOnly ? 5 : 15,
            resourceTimeout: acknowledgementOnly ? 8 : 30,
            maximumBodyBytes: maximum,
            refuseNonServerTrustChallenge: true,
            protocolClasses: protocols,
            onResponseHeaders: { status, headers in
                let contentType = headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value
                let mediaType = contentType?
                    .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first?
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isJSON = mediaType == "application/json"
                if status != 200 {
                    let retryAfter = headers.first { $0.key.caseInsensitiveCompare("Retry-After") == .orderedSame }?.value
                    let failure = MASResponseFailure(status: status, retryAfter: retryAfter)
                    let readOAuthBody = kind == .refresh || kind == .matrixBinding
                        || (kind == .authorizationCode && status == 400)
                    let rawLength = headers.first { $0.key.caseInsensitiveCompare("Content-Length") == .orderedSame }?.value
                    let declaredLength = rawLength.flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    if readOAuthBody, isJSON, (declaredLength ?? -1) <= Int64(maximumOAuthError) {
                        state.setTokenFailure(failure)
                        return
                    }
                    throw failure.error(for: kind)
                }
                guard acknowledgementOnly || isJSON else { throw MASHTTPFailure.invalidResponse }
            },
            onRedirect: kind == .refresh
                ? { @Sendable status in OIDCRefreshFailure(.responded, status: status) }
                : { @Sendable _ in MASHTTPFailure.redirectRefused },
            oneShotBody: oneShot.map { body in
                { @Sendable in
                    guard let stream = body.consume() else { throw MASHTTPFailure.bodyReplayRefused }
                    return stream
                }
            },
            onTaskError: { error, bytesSent, acceptedResponse in
                if let failure = state.tokenFailure {
                    return failure.error(for: kind, body: nil)
                }
                let urlError = error as? URLError
                if urlError?.code == .userCancelledAuthentication {
                    return MASHTTPFailure.authenticationRefused
                }
                guard kind == .refresh else {
                    return urlError?.code == .cancelled ? MASHTTPFailure.cancelled : MASHTTPFailure.transportUnavailable
                }
                let preDispatch: Set<URLError.Code> = [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost]
                let noDispatch = !acceptedResponse && bytesSent == 0 &&
                    urlError.map { preDispatch.contains($0.code) } == true
                return OIDCRefreshFailure(noDispatch ? .notSent : .uncertain)
            }
        )

        do {
            _ = try await AtumHTTPTransport.stream(
                request, policy: policy,
                onResponse: { _, _ in },
                onChunk: { chunk in
                    try state.append(chunk, maximum: maximum, maximumOAuthError: maximumOAuthError, kind: kind)
                },
                onComplete: {
                    if let failure = state.tokenFailure {
                        throw failure.error(for: kind, body: state.data)
                    }
                }
            )
            return state.data
        } catch let error as AtumHTTPTransportError {
            if let failure = state.tokenFailure {
                throw failure.error(for: kind, body: nil)
            }
            switch error {
            case .invalidRequest: throw MASHTTPFailure.invalidRequest
            case .invalidResponse: throw MASHTTPFailure.invalidResponse
            case .responseTooLarge: throw MASHTTPFailure.responseTooLarge
            case .redirectRefused: throw MASHTTPFailure.redirectRefused
            case .authenticationRefused: throw MASHTTPFailure.authenticationRefused
            case .cancelled, .dispatchBlocked: throw MASHTTPFailure.cancelled
            case .offline, .timedOut, .secureConnectionFailed, .transportUnavailable:
                throw MASHTTPFailure.transportUnavailable
            }
        }
    }
}

/// A streamed upload may ask for its initial body and later a replay. Only the
/// first stream is supplied; ambiguity is resolved by the grant coordinator.
package final class MASOneShotBody: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    package init(_ data: Data?) { self.data = data }
    package func consume() -> InputStream? {
        lock.withLock {
            guard let data else { return nil }
            self.data = nil
            return InputStream(data: data)
        }
    }
    package func clear() { lock.withLock { data = nil } }
}

private final class MASStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var failure: MASResponseFailure?

    var tokenFailure: MASResponseFailure? { lock.withLock { failure } }
    var data: Data { lock.withLock { bytes } }

    func setTokenFailure(_ failure: MASResponseFailure) {
        lock.withLock { self.failure = failure }
    }

    func append(_ chunk: Data, maximum: Int, maximumOAuthError: Int, kind: MASRequestKind) throws {
        try lock.withLock {
            let limit = failure == nil ? maximum : maximumOAuthError
            guard bytes.count <= limit - chunk.count else {
                if let failure { throw failure.error(for: kind) }
                throw MASHTTPFailure.responseTooLarge
            }
            bytes.append(chunk)
        }
    }
}

private enum MASRequestKind: Sendable {
    case other, authorizationCode, refresh, matrixBinding, combinedRestore
}

private struct MASResponseFailure {
    private struct OAuthErrorBody: Decodable { let error: String }
    let status: Int
    let retryAfter: String?

    func error(for kind: MASRequestKind, body: Data? = nil) -> any Error {
        if kind == .matrixBinding { return MatrixSDKBinding.refusal(status: status, body: body) }
        let code = body.flatMap { try? JSONDecoder().decode(OAuthErrorBody.self, from: $0).error }
        if kind == .refresh {
            let delay = (status == 429 || retryAfter != nil) ? MASHTTP.retryAfterSeconds(retryAfter) : nil
            return OIDCRefreshFailure(.responded, status: status,
                oauthCode: code.flatMap(OIDCRefreshFailure.OAuthCode.init(rawValue:)),
                retryAfterSeconds: delay)
        }
        if let refusal = code.flatMap(MASOAuthRefusal.init(rawValue:)) {
            return MASHTTPFailure.oauthRefused(refusal)
        }
        switch status {
        case 401: return MASHTTPFailure.authenticationRefused
        case 403 where kind != .combinedRestore: return MASHTTPFailure.authenticationRefused
        case 429: return MASHTTPFailure.rateLimited(retryAfterSeconds: MASHTTP.retryAfterSeconds(retryAfter))
        case 100...599: return MASHTTPFailure.httpStatus(status)
        default: return MASHTTPFailure.invalidResponse
        }
    }
}
