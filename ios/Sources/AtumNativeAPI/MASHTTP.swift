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

    static let protocolContextKey = "AtumNativeAPI.MASHTTP.protocolContext"
    private let protocols: [URLProtocol.Type]?
    private let protocolContext: (NSObject & Sendable)?
    private let observe: (@Sendable (Phase, (any Error)?) -> Void)?
    public init(observe: (@Sendable (Phase, (any Error)?) -> Void)? = nil) {
        protocols = nil
        protocolContext = nil
        self.observe = observe
    }
    init(protocols: [URLProtocol.Type], protocolContext: (NSObject & Sendable)? = nil) {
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
        guard metadata.issuer == MobileRealm.current.issuer,
              MASMetadata.isHTTPS(metadata.jwksURI), metadata.jwksURI.host == MobileRealm.current.masHost,
              metadata.jwksURI.port == nil, metadata.jwksURI.query == nil else {
            throw OIDCFailure.invalidConfiguration
        }
        let keys = try await jwks(for: metadata)
        try Task.checkCancellation()
        return try OIDCVerifier.verifyCombined(token, jwks: keys, expectedNonce: expectedNonce,
            authorizationCode: authorizationCode, accessToken: accessToken, metadata: metadata, now: Date())
    }
    @MainActor public func exchange(_ callback: OIDCAcceptedCallback, metadata: MASMetadata) async throws -> MASCodeDelivery {
        try await exchange(callback, metadata: metadata, onIssued: nil)
    }
    @MainActor func exchange(_ callback: OIDCAcceptedCallback, metadata: MASMetadata,
                             onIssued: ((OIDCRevocationGrant) -> Void)?) async throws -> MASCodeDelivery {
        guard callback.flow.issuer == metadata.issuer, callback.flow.tokenEndpoint == metadata.tokenEndpoint else { throw MASHTTPFailure.invalidRequest }
        let started = Date()
        let response = try await observed(.token) {
            try OIDCTokenResponse.decode(await json(callback.tokenRequest(), tokenRequest: .authorizationCode))
        }
        let received = Date()
        onIssued?(OIDCRevocationGrant(issuer: metadata.issuer, clientID: callback.flow.clientID,
                                     refreshToken: response.refreshToken, accessToken: response.accessToken))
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
    func refreshForRevocation(_ request: URLRequest, metadata: MASMetadata) async throws -> OIDCTokenResponse {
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
    /// The app is pinned to the build's homeserver. A raw caller URL or
    /// decoded whoami JSON cannot mint this authenticated device receipt.
    public func matrixWhoami(grant: OIDCVerifiedGrant) async throws -> MatrixAuthenticatedDevice {
        guard let requested = grant.requestedDeviceID, grant.identity.isAuthorizationCode else {
            throw OIDCFailure.deviceMismatch
        }
        var request = get(MatrixAuthenticatedDevice.whoamiURL)
        let authorization = "Bearer " + grant.response.accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return try await observed(.whoami) {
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

    func verifySDKDevice(_ session: MatrixStoredSession) async throws {
        var request = get(MatrixAuthenticatedDevice.whoamiURL)
        let authorization = "Bearer " + session.accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        try await observed(.whoami) {
            let bytes = try await json(request, matrixAuthorization: authorization)
            try MatrixAuthenticatedDevice.verifySDKWhoami(bytes, session: session)
        }
    }

    static let matrixBindingURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/auth/matrix-binding")!

    func matrixBinding(domainAccessToken: String, matrixAccessToken: String? = nil) async throws -> MatrixSDKBinding {
        let domainBearer = "Bearer " + domainAccessToken
        let matrixBearer = matrixAccessToken.map { "Bearer " + $0 }
        var request = URLRequest(url: MobileRealm.current.shellURL(Self.matrixBindingURL))
        request.httpMethod = "POST"
        request.setValue(domainBearer, forHTTPHeaderField: "Authorization")
        request.setValue(matrixBearer, forHTTPHeaderField: "X-Atum-Matrix-Authorization")
        return try await observed(.matrixBinding) {
            try MatrixSDKBinding.decode(await json(request, matrixAuthorization: matrixBearer,
                                                   bearer: domainBearer, tokenRequest: .matrixBinding))
        }
    }
    /// The sole domain read allowed before account binding. Shell admits the
    /// domain grant or the pilot's combined bearer at this fixed endpoint.
    static let domainMeURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/me")!
    func domainMe(accessToken: String, combinedRestore: Bool = false) async throws -> OIDCMe {
        var request = get(MobileRealm.current.shellURL(Self.domainMeURL))
        let authorization = "Bearer " + accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return try await observed(.me) {
            try NativeAPI.decode(OIDCMe.self, from: await json(request, bearer: authorization,
                tokenRequest: combinedRestore ? .combinedRestore : .other))
        }
    }
    /// RFC7009 acknowledges an unknown/already-revoked token with HTTP200 and
    /// does not require a JSON response. Each token POST is sent once.
    func revokeDomain(_ record: OIDCStoredGrant, metadata: MASMetadata) async throws {
        try await observed(.revoke) {
            for request in try Self.domainRevocationRequests(record, metadata: metadata) {
                _ = try await json(request, acknowledgementOnly: true)
            }
        }
    }
    enum RevocationKind: String, CaseIterable {
        case refresh = "refresh_token"
        case access = "access_token"
    }
    func revoke(_ grant: OIDCRevocationGrant, metadata: MASMetadata) async throws {
        var failure: (any Error)?
        for kind in RevocationKind.allCases {
            guard let token = kind == .refresh ? grant.refreshToken : grant.accessToken else { continue }
            do { try await revoke(token, kind: kind, grant: grant, metadata: metadata) }
            catch { failure = error }
        }
        if let failure { throw failure }
    }
    func revoke(_ token: String, kind: RevocationKind, grant: OIDCRevocationGrant, metadata: MASMetadata) async throws {
        try grant.validate()
        guard grant.issuer == metadata.issuer,
              grant.sdkRevocationEndpoint.map({ $0.absoluteString == metadata.revocationEndpoint.absoluteString }) ?? true else {
            throw MASHTTPFailure.invalidRequest
        }
        let request = Self.revocationRequest(token, hint: kind.rawValue, clientID: grant.clientID, metadata: metadata)
        _ = try await json(request, acknowledgementOnly: true)
    }
    public func revokeDrive(_ record: OIDCStoredGrant, metadata: MASMetadata) async throws {
        guard record.clientID == MASPublicClients.drive else {
            throw MASHTTPFailure.invalidRequest
        }
        try await revokeDomain(record, metadata: metadata)
    }
    static func domainRevocationRequests(_ record: OIDCStoredGrant, metadata: MASMetadata) throws -> [URLRequest] {
        guard record.issuer == metadata.issuer else { throw MASHTTPFailure.invalidRequest }
        return [(record.refreshToken, "refresh_token"), (record.accessToken, "access_token")].map { token, hint in
            revocationRequest(token, hint: hint, clientID: record.clientID, metadata: metadata)
        }
    }
    private func observed<T>(_ phase: Phase, operation: () async throws -> T) async throws -> T {
        do {
            let value = try await operation()
            observe?(phase, nil)
            return value
        } catch {
            observe?(phase, error)
            throw error
        }
    }

    static func retryAfterSeconds(_ value: String?, now: Date = Date()) -> Int {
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

    private static func revocationRequest(_ token: String, hint: String, clientID: String,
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
        let request: URLRequest
        if let protocolContext {
            // A URLProtocol fixture can own its script across concurrent sessions.
            let fixtureRequest = (input as NSURLRequest).mutableCopy() as! NSMutableURLRequest
            URLProtocol.setProperty(protocolContext, forKey: Self.protocolContextKey, in: fixtureRequest)
            request = fixtureRequest as URLRequest
        } else {
            request = input
        }
        let operation = MASJSONOperation(request: request, protocols: protocols,
                                         acknowledgementOnly: acknowledgementOnly, kind: tokenRequest)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { operation.start($0) }
        } onCancel: { operation.cancel() }
    }
}

/// A streamed upload may ask for its initial body and later a replay. Only the
/// first stream is supplied; ambiguity is resolved by the grant coordinator.
final class MASOneShotBody: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    init(_ data: Data?) { self.data = data }
    func consume() -> InputStream? {
        lock.withLock {
            guard let data else { return nil }
            self.data = nil
            return InputStream(data: data)
        }
    }
    func clear() { lock.withLock { data = nil } }
}

// Delegate callbacks use a serial operation queue; cancellation/start can run
// elsewhere, so every mutable shared field is protected by this lock.
private final class MASJSONOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let maximum = 262_144
    private static let maximumOAuthError = 4_096
    private let lock = NSLock()
    private let request: URLRequest
    private let protocols: [URLProtocol.Type]?
    private let body: MASOneShotBody
    private let acknowledgementOnly: Bool
    private let kind: MASRequestKind
    private var session: URLSession?
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<Data, any Error>?
    private var bytes = Data()
    private var acceptedResponse = false
    private var tokenFailure: MASResponseFailure?
    private var finished = false

    init(request: URLRequest, protocols: [URLProtocol.Type]?, acknowledgementOnly: Bool, kind: MASRequestKind) {
        self.request = request; self.protocols = protocols; self.acknowledgementOnly = acknowledgementOnly
        self.kind = kind
        body = MASOneShotBody(request.httpBody)
    }
    func start(_ continuation: CheckedContinuation<Data, any Error>) {
        let task: URLSessionTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil; config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil; config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = acknowledgementOnly ? 5 : 15
            config.timeoutIntervalForResource = acknowledgementOnly ? 8 : 30
            config.waitsForConnectivity = false
            if let protocols { config.protocolClasses = protocols }
            let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            self.session = session
            var input = request
            input.httpShouldHandleCookies = false
            input.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            input.setValue("application/json", forHTTPHeaderField: "Accept")
            let task: URLSessionTask
            if input.httpMethod == "POST", let body = input.httpBody {
                input.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
                input.httpBody = nil
                task = session.uploadTask(withStreamedRequest: input)
            } else { task = session.dataTask(with: input) }
            self.task = task
            return task
        }
        guard let task else { continuation.resume(throwing: MASHTTPFailure.cancelled); return }
        task.resume()
    }
    func cancel() { finish(.failure(MASHTTPFailure.cancelled)) }
    private func finish(_ result: Result<Data, any Error>) {
        let completion: (CheckedContinuation<Data, any Error>?, URLSession?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let values = (continuation, session)
            continuation = nil; session = nil; task = nil; bytes.removeAll(keepingCapacity: false)
            return values
        }
        guard let completion else { return }
        body.clear()
        completion.1?.invalidateAndCancel()
        completion.0?.resume(with: result)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        let stream = body.consume()
        completionHandler(stream)
        if stream == nil { finish(.failure(MASHTTPFailure.bodyReplayRefused)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        if kind == .refresh { finish(.failure(OIDCRefreshFailure(.responded, status: response.statusCode))) }
        else { finish(.failure(MASHTTPFailure.redirectRefused)) }
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }
    private func handle(_ challenge: URLAuthenticationChallenge, _ completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completion(.performDefaultHandling, nil)
        } else {
            completion(.cancelAuthenticationChallenge, nil)
            finish(.failure(MASHTTPFailure.authenticationRefused))
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            completionHandler(.cancel); finish(.failure(MASHTTPFailure.invalidResponse)); return
        }
        guard response.statusCode == 200 else {
            let failure = MASResponseFailure(status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
            let readOAuthBody = kind == .refresh || kind == .matrixBinding || (kind == .authorizationCode && response.statusCode == 400)
            if readOAuthBody, response.mimeType?.lowercased() == "application/json",
               response.expectedContentLength <= Self.maximumOAuthError {
                lock.withLock { tokenFailure = failure }
                completionHandler(.allow)
            } else {
                finish(.failure(failure.error(for: kind)))
                completionHandler(.cancel)
            }
            return
        }
        guard acknowledgementOnly || response.mimeType?.lowercased() == "application/json" else {
            completionHandler(.cancel); finish(.failure(MASHTTPFailure.invalidResponse)); return
        }
        if let value = response.value(forHTTPHeaderField: "Content-Length") {
            guard let count = Int64(value), count >= 0 else {
                completionHandler(.cancel); finish(.failure(MASHTTPFailure.invalidResponse)); return
            }
            guard count <= Self.maximum else {
                completionHandler(.cancel)
                finish(.failure(MASHTTPFailure.responseTooLarge))
                return
            }
        }
        lock.withLock { acceptedResponse = true }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let overflow: (any Error)? = lock.withLock {
            guard !finished else { return nil }
            let limit = tokenFailure == nil ? Self.maximum : Self.maximumOAuthError
            guard bytes.count <= limit - data.count else {
                if let tokenFailure { return tokenFailure.error(for: kind) }
                return MASHTTPFailure.responseTooLarge
            }
            bytes.append(data)
            return nil
        }
        if let overflow { finish(.failure(overflow)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let result: Result<Data, any Error> = lock.withLock {
            if let failure = tokenFailure {
                return .failure(failure.error(for: kind, body: error == nil ? bytes : nil))
            }
            if let error {
                let urlError = error as? URLError
                guard kind == .refresh else {
                    return .failure(urlError?.code == .cancelled ? MASHTTPFailure.cancelled : MASHTTPFailure.transportUnavailable)
                }
                let preDispatch: Set<URLError.Code> = [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost]
                let noDispatch = !acceptedResponse && task.countOfBytesSent == 0 &&
                    urlError.map { preDispatch.contains($0.code) } == true
                return .failure(OIDCRefreshFailure(noDispatch ? .notSent : .uncertain))
            }
            return acceptedResponse ? .success(bytes) : .failure(MASHTTPFailure.invalidResponse)
        }
        finish(result)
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
