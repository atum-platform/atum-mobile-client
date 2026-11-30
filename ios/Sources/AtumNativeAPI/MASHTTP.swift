import Foundation

public enum MASHTTPFailure: Error, Equatable {
    case invalidRequest, invalidResponse, responseTooLarge, redirectRefused
    case bodyReplayRefused, authenticationRefused, transportUnavailable, cancelled
    case httpStatus(Int)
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
    private let protocols: [URLProtocol.Type]?
    public init() { protocols = nil }
    init(protocols: [URLProtocol.Type]) { self.protocols = protocols }

    public func discovery(at url: URL, expectedIssuer: String) async throws -> MASMetadata {
        let bytes = try await json(get(url))
        return try MASMetadata.decode(bytes, expectedIssuer: expectedIssuer)
    }
    public func jwks(for metadata: MASMetadata) async throws -> Data {
        try await json(get(metadata.jwksURI))
    }
    @MainActor public func exchange(_ callback: OIDCAcceptedCallback, metadata: MASMetadata) async throws -> MASCodeDelivery {
        try await exchange(callback, metadata: metadata, onIssued: nil)
    }
    @MainActor func exchange(_ callback: OIDCAcceptedCallback, metadata: MASMetadata,
                             onIssued: ((OIDCRevocationGrant) -> Void)?) async throws -> MASCodeDelivery {
        guard callback.flow.issuer == metadata.issuer, callback.flow.tokenEndpoint == metadata.tokenEndpoint else { throw MASHTTPFailure.invalidRequest }
        let started = Date()
        let response = try OIDCTokenResponse.decode(await json(callback.tokenRequest()))
        let received = Date()
        onIssued?(OIDCRevocationGrant(issuer: metadata.issuer, clientID: callback.flow.clientID,
                                     refreshToken: response.refreshToken, accessToken: response.accessToken))
        let keys = try await jwks(for: metadata)
        return MASCodeDelivery(grant: try callback.verifyGrant(response, jwks: keys, metadata: metadata, now: Date()),
                               requestStartedAt: started, responseReceivedAt: received)
    }
    public func refresh(_ request: URLRequest, metadata: MASMetadata) async throws -> OIDCRefreshReply {
        let response = try await refreshForRevocation(request, metadata: metadata)
        // No ID token means there is no signature input requiring a key fetch.
        let keys: Data
        do { keys = response.idToken == nil ? Data() : try await jwks(for: metadata) }
        catch MASHTTPFailure.httpStatus(let status) {
            throw OIDCRefreshFailure(.responded, stage: .jwks, status: status)
        } catch {
            throw OIDCRefreshFailure(.responded, stage: .jwks)
        }
        return OIDCRefreshReply(response: response, jwks: keys, verificationTime: Date())
    }
    func refreshForRevocation(_ request: URLRequest, metadata: MASMetadata) async throws -> OIDCTokenResponse {
        guard request.url == metadata.tokenEndpoint, request.httpMethod == "POST", !Task.isCancelled else {
            throw OIDCRefreshFailure(.notSent)
        }
        do {
            return try OIDCTokenResponse.decode(await json(request, refreshFailureDetails: true))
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
        let bytes = try await json(request, matrixAuthorization: authorization)
        return try MatrixAuthenticatedDevice.delivered(bytes, grant: grant, requested: requested)
    }
    /// The sole domain read allowed before three-way account binding. A Matrix
    /// grant cannot authorize it, and no caller-supplied URL is accepted.
    static let domainMeURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/me")!
    public func domainMe(grant: OIDCVerifiedGrant) async throws -> OIDCMe {
        guard grant.requestedDeviceID == nil, grant.identity.isAuthorizationCode,
              grant.response.scope == nil || grant.response.scope == "openid" else { throw OIDCGrantFailure.invalidIdentity }
        return try await domainMe(accessToken: grant.response.accessToken)
    }
    func domainMe(accessToken: String) async throws -> OIDCMe {
        var request = get(Self.domainMeURL)
        let authorization = "Bearer " + accessToken
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return try NativeAPI.decode(OIDCMe.self, from: await json(request, bearer: authorization))
    }
    /// RFC7009 acknowledges an unknown/already-revoked token with HTTP200 and
    /// does not require a JSON response. Each token POST is sent once.
    func revokeDomain(_ record: OIDCStoredGrant, metadata: MASMetadata) async throws {
        for request in try Self.domainRevocationRequests(record, metadata: metadata) {
            _ = try await json(request, acknowledgementOnly: true)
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
        guard grant.issuer == metadata.issuer else { throw MASHTTPFailure.invalidRequest }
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
                      acknowledgementOnly: Bool = false, refreshFailureDetails: Bool = false) async throws -> Data {
        let authorization = matrixAuthorization ?? bearer
        guard let url = input.url, MASMetadata.isHTTPS(url), url.query == nil,
              ["GET", "POST"].contains(input.httpMethod),
              input.value(forHTTPHeaderField: "Authorization") == authorization,
              authorization == nil || (input.httpMethod == "GET" &&
                  (matrixAuthorization != nil ? url == MatrixAuthenticatedDevice.whoamiURL : url == Self.domainMeURL)),
              input.value(forHTTPHeaderField: "Cookie") == nil,
              input.value(forHTTPHeaderField: "Origin") == nil,
              input.httpBodyStream == nil else { throw MASHTTPFailure.invalidRequest }
        if input.httpMethod == "POST" {
            guard input.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
                  let body = input.httpBody, !body.isEmpty, body.count <= 65_536 else { throw MASHTTPFailure.invalidRequest }
        } else if input.httpBody != nil { throw MASHTTPFailure.invalidRequest }
        let operation = MASJSONOperation(request: input, protocols: protocols, acknowledgementOnly: acknowledgementOnly,
                                         refreshFailureDetails: refreshFailureDetails)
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
    private let refreshFailureDetails: Bool
    private var session: URLSession?
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<Data, any Error>?
    private var bytes = Data()
    private var acceptedResponse = false
    private var tokenFailure: OIDCRefreshFailure?
    private var finished = false

    init(request: URLRequest, protocols: [URLProtocol.Type]?, acknowledgementOnly: Bool, refreshFailureDetails: Bool) {
        self.request = request; self.protocols = protocols; self.acknowledgementOnly = acknowledgementOnly
        self.refreshFailureDetails = refreshFailureDetails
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
            if input.httpMethod == "POST" {
                input.setValue(String(input.httpBody!.count), forHTTPHeaderField: "Content-Length")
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
        if refreshFailureDetails { finish(.failure(OIDCRefreshFailure(.responded, status: response.statusCode))) }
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
            if refreshFailureDetails {
                let failure = OIDCRefreshFailure(.responded, status: response.statusCode,
                    retryAfterSeconds: Self.retryAfter(response.value(forHTTPHeaderField: "Retry-After")))
                let length = response.expectedContentLength
                if response.mimeType?.lowercased() == "application/json", length <= Self.maximumOAuthError {
                    lock.withLock { tokenFailure = failure }
                    completionHandler(.allow)
                } else {
                    completionHandler(.cancel)
                    finish(.failure(failure))
                }
                return
            }
            completionHandler(.cancel); finish(.failure(MASHTTPFailure.httpStatus(response.statusCode))); return
        }
        guard acknowledgementOnly || response.mimeType?.lowercased() == "application/json" else {
            completionHandler(.cancel); finish(.failure(MASHTTPFailure.invalidResponse)); return
        }
        if let value = response.value(forHTTPHeaderField: "Content-Length") {
            guard let count = Int64(value), count >= 0 else {
                completionHandler(.cancel); finish(.failure(MASHTTPFailure.invalidResponse)); return
            }
            guard count <= Self.maximum else {
                completionHandler(.cancel); finish(.failure(MASHTTPFailure.responseTooLarge)); return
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
                if let tokenFailure { return tokenFailure }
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
                let payload = error == nil ? try? JSONDecoder().decode(OAuthErrorBody.self, from: bytes) : nil
                return .failure(OIDCRefreshFailure(.responded, status: failure.status,
                    oauthCode: payload.flatMap { OIDCRefreshFailure.OAuthCode(rawValue: $0.error) },
                    retryAfterSeconds: failure.retryAfterSeconds))
            }
            if let error {
                guard refreshFailureDetails else { return .failure(MASHTTPFailure.transportUnavailable) }
                let urlError = error as? URLError
                let preDispatch: Set<URLError.Code> = [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost]
                let noDispatch = !acceptedResponse && task.countOfBytesSent == 0 &&
                    urlError.map { preDispatch.contains($0.code) } == true
                return .failure(OIDCRefreshFailure(noDispatch ? .notSent : .uncertain))
            }
            return acceptedResponse ? .success(bytes) : .failure(MASHTTPFailure.invalidResponse)
        }
        finish(result)
    }

    private struct OAuthErrorBody: Decodable { let error: String }

    private static func retryAfter(_ value: String?) -> Int? {
        guard let value, value.utf8.count <= 64 else { return nil }
        if let seconds = Int(value), seconds >= 0 { return min(seconds, 600) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: value).map { Int(min(600, max(0, $0.timeIntervalSinceNow)).rounded(.up)) }
    }
}
