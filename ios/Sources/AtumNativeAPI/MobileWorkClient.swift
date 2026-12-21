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
        // Plan §10 / P2: resource deadline never outlives the request timeout (e.g. `wait + 10 s`).
        AtumHTTPTransport.ephemeralConfiguration(
            requestTimeout: timeout,
            resourceTimeout: timeout,
            waitsForConnectivity: false,
            protocolClasses: protocolClasses
        )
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
        guard AtumHTTPTransport.isValidBearerToken(assertion, maxUTF8Bytes: 13_314) else {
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

        let policy = AtumHTTPRequestPolicy(
            requestTimeout: timeout,
            resourceTimeout: timeout,
            maximumBodyBytes: MobileWorkContract.doorResponseMaxBytes,
            expectedMediaType: "application/json",
            requireMatchingResponseURL: true,
            refuseNonServerTrustChallenge: true,
            waitsForConnectivity: false,
            protocolClasses: protocolClasses
        )
        let response: AtumHTTPResponse
        do {
            response = try await AtumHTTPTransport.send(request, policy: policy, dispatchGate: dispatchGate)
        } catch AtumHTTPTransportError.dispatchBlocked {
            throw NativeDispatchBlocked()
        } catch let error as AtumHTTPTransportError {
            throw Self.mapTransportError(error)
        } catch is CancellationError {
            throw MobileWorkClientFailure.cancelled
        } catch {
            throw MobileWorkClientFailure.transportUnavailable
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

    private static func mapTransportError(_ error: AtumHTTPTransportError) -> MobileWorkClientFailure {
        switch error {
        case .cancelled:
            return .cancelled
        case .redirectRefused:
            return .redirectRefused
        case .responseTooLarge:
            return .responseTooLarge
        case .authenticationRefused:
            return .authenticationRefused
        case .invalidRequest, .invalidResponse:
            return .invalidResponse
        case .offline, .timedOut, .secureConnectionFailed, .transportUnavailable, .dispatchBlocked:
            return .transportUnavailable
        }
    }
}
