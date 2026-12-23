import AtumChat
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
    /// The Mac's enrollment and route this session was opened for. A change
    /// in either ends the session.
    let targetEnrollmentEpoch: Int64
    let targetRouteEpoch: Int64
    let sessionCookies: WorkMobileSyncCookies

    public func makeCookies() -> [HTTPCookie] { sessionCookies.cookies }

    public var description: String {
        "WorkMobileSyncBrowserSession(hostID: \(hostID), originHost: \(originURL.host ?? ""), sessionNonce: \(sessionNonce), cookies: <redacted>)"
    }
    public var debugDescription: String { description }
}

/// Only transfer live, host-only Work cookies. Foundation handles folded fields,
/// including commas inside Expires. Desktop may suffix the name by port or instance.
public struct WorkMobileSyncCookies: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let cookies: [HTTPCookie]

    public init(headers: [String: String], originURL: URL) throws {
        let host = originURL.host?.lowercased()
        cookies = headers.flatMap { key, value -> [HTTPCookie] in
            guard key.caseInsensitiveCompare("Set-Cookie") == .orderedSame else { return [] }
            return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": value], for: originURL)
        }.filter { cookie in
            (cookie.name == "t3_session" || cookie.name.hasPrefix("t3_session_"))
                && !cookie.value.isEmpty && cookie.domain.lowercased() == host
                && cookie.path == "/" && cookie.isSecure && cookie.isHTTPOnly
                && cookie.sameSitePolicy?.rawValue.lowercased() == "lax"
                && (cookie.expiresDate.map { $0 > Date() } ?? true)
        }
        guard !cookies.isEmpty else { throw WorkMobileSyncError.missingSessionCookie }
    }

    public var description: String { "WorkMobileSyncCookies(<redacted>)" }
    public var debugDescription: String { description }
}

// MARK: - Errors

public enum WorkMobileSyncServerErrorCode: String, Codable, Equatable, Sendable {
    case invalid
    case unauthenticated
    case capabilityOff = "capability_off"
    case callerDenied = "caller_denied"
    case companyHostRestricted = "company_host_restricted"
    /// The access this phone was given to that Mac was withdrawn.
    case bindingRevoked = "binding_revoked"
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
    /// The Mac answered, but its Atum has no secure sign-in for this phone.
    case peerUpdateRequired
    case server(WorkMobileSyncServerErrorCode)

    public var description: String {
        switch self {
        case .invalidEndpoint: return "WorkMobileSyncError.invalidEndpoint"
        case .redirectRefused: return "WorkMobileSyncError.redirectRefused"
        case .transportUnavailable: return "WorkMobileSyncError.transportUnavailable"
        case .invalidResponse: return "WorkMobileSyncError.invalidResponse"
        case .missingSessionCookie: return "WorkMobileSyncError.missingSessionCookie"
        case .cancelled: return "WorkMobileSyncError.cancelled"
        case .peerUpdateRequired: return "WorkMobileSyncError.peerUpdateRequired"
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
        let canonical = raw.lowercased()
        let host = canonical.dropFirst("https://".count).dropLast(canonical.hasSuffix("/") ? 1 : 0)
        guard canonical.hasPrefix("https://"), host.hasSuffix(allowedHostSuffix),
              raw.utf8.allSatisfy({ $0 < 128 }), host.count <= 253,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                      && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }),
              let normalized = URL(string: "https://" + host) else {
            throw WorkMobileSyncError.invalidEndpoint
        }
        return normalized
    }

    public static func isSameOrigin(_ url: URL, origin: URL) -> Bool {
        guard origin.scheme == "https", let host = origin.host, origin.port == nil,
              url.scheme?.lowercased() == "https", url.host?.lowercased() == host,
              url.user == nil, url.password == nil, url.port == nil else { return false }
        // URL.port also returns nil for an empty port. Compare the original authority
        // to reject it and encoded host spellings before handing the request to WebKit.
        let authority = url.absoluteString.dropFirst("https://".count).prefix { !"/?#".contains($0) }
        return authority.lowercased() == host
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
    ) async throws -> WorkMobileSyncCookies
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
            return .server(.invalid)
        case 401:
            return .server(.unauthenticated)
        case 403:
            if let envelopeCode,
               [.capabilityOff, .callerDenied, .companyHostRestricted, .bindingRevoked].contains(envelopeCode) {
                return .server(envelopeCode)
            }
            return .server(.capabilityOff)
        case 404:
            // Only the platform's own word removes a Mac, never a bare 404 on the way.
            return envelopeCode == .targetUnknown ? .server(.targetUnknown) : .invalidResponse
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
            // A Mac this phone may reach but whose Atum predates the exchange.
            if [404, 405, 426].contains(response.status) { throw WorkMobileSyncError.peerUpdateRequired }
            throw Self.mapTunnelError(status: response.status, body: response.body)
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
    ) async throws -> WorkMobileSyncCookies {
        let validatedOrigin = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: originURL.absoluteString)
        guard !bootstrapToken.isEmpty,
              let url = URL(string: Self.browserSessionPath, relativeTo: validatedOrigin)?.absoluteURL else {
            throw WorkMobileSyncError.invalidEndpoint
        }
        let body = try JSONEncoder().encode(["credential": bootstrapToken])
        let response = try await send(url: url, body: body, dispatchGate: dispatchGate)
        guard response.status == 200 || response.status == 204 else {
            throw Self.mapTunnelError(status: response.status, body: response.body)
        }
        return try WorkMobileSyncCookies(headers: response.headers, originURL: validatedOrigin)
    }

    /// A refusal on the Mac ends the session. It is a removal or a company
    /// restriction only when the Mac says exactly that.
    private static func mapTunnelError(status: Int, body: Data) -> WorkMobileSyncError {
        switch status {
        case 401, 403:
            let code = (try? JSONDecoder().decode(WorkMobileSyncErrorEnvelope.self, from: body))
                .flatMap { WorkMobileSyncServerErrorCode(rawValue: $0.error) }
            if let code, [.bindingRevoked, .companyHostRestricted].contains(code) { return .server(code) }
            return .server(.unauthenticated)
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

        do {
            return try await Self.sendTunnelRequest(
                request, protocolClasses: protocolClasses, maximumBodyBytes: Self.maxResponseBytes,
                dispatchGate: dispatchGate
            )
        } catch NativeDomainClientFailure.cancelled {
            throw WorkMobileSyncError.cancelled
        } catch NativeDomainClientFailure.redirectRefused {
            throw WorkMobileSyncError.redirectRefused
        } catch NativeDomainClientFailure.authenticationRefused {
            throw WorkMobileSyncError.server(.unauthenticated)
        } catch NativeDomainClientFailure.transportUnavailable {
            throw WorkMobileSyncError.transportUnavailable
        } catch {
            throw WorkMobileSyncError.invalidResponse
        }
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
    /// The owner's saved Mac order, joined onto `hosts` by device ID.
    public private(set) var ranks = WorkMacRanks(nil)
    /// Whether the handshake under way renews a Mac this store already opened.
    public private(set) var isReconnecting = false
    /// The Mac a removed or ended session was on, once `hosts` no longer has it.
    public private(set) var endedHostName: String?
    public var activeSession: WorkMobileSyncBrowserSession? {
        if case let .ready(session) = phase { return session }
        return nil
    }

    public var selectedHost: WorkMobileSyncHost? {
        guard let selectedHostID else { return nil }
        return hosts.first { $0.deviceServiceId == selectedHostID }
    }

    /// The Macs in the owner's order, the unranked ones after them.
    public var orderedHosts: [WorkMobileSyncHost] { ranks.sorted(hosts, id: \.deviceServiceId) }

    /// The access state the lock has words for, if this is one.
    public var controlState: WorkPeerControlState? {
        switch phase {
        case .connecting: isReconnecting ? .reconnecting : .pairing
        case let .failed(error): WorkPeerControlState(error)
        default: nil
        }
    }

    /// The Mac `controlState` is about, by name, when one is known.
    public var controlHostName: String? {
        MacDisplayName.sanitized(selectedHost?.displayName ?? endedHostName)
    }

    @ObservationIgnored private var platform: (any WorkMobileSyncPlatformAPI)?
    @ObservationIgnored private let tunnel: any WorkMobileSyncTunnelAPI
    @ObservationIgnored private var inFlightTask: Task<Void, Never>?
    @ObservationIgnored private var requestSequence: UInt64 = 0
    @ObservationIgnored private var sessionNonce: UInt64 = 0
    @ObservationIgnored private var autoRebootstrapCount: Int = 0
    @ObservationIgnored private var openedHostIDs: Set<String> = []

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
        ranks = WorkMacRanks(nil)
        isReconnecting = false
        endedHostName = nil
        openedHostIDs = []
        autoRebootstrapCount = 0
        phase = .idle
    }

    /// The saved Mac order changed, or is not known (nil). Only the order of
    /// the Macs follows it: the selected Mac and its session stay.
    public func applyPriority(_ order: [NativeID]?) {
        let next = WorkMacRanks(order)
        if next != ranks { ranks = next }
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
        guard platform != nil else { return }
        guard !isOffline else {
            if activeSession == nil { phase = .offline }
            return
        }
        phase = .loadingHosts
        await runTracked { [weak self] gen, seq in
            guard let self else { return }
            self.autoRebootstrapCount = 0
            guard let platform = self.platform else { return }
            do {
                let response = try await platform.fetchWorkMobileSyncHosts(
                    dispatchGate: self.gate(generation: gen, sequence: seq)
                )
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                let previous = self.selectedHost
                self.hostsRevision = response.revision
                self.hosts = response.hosts
                // The Mac in use left the owner's own list: say so rather than
                // quietly open another one. The next load picks a Mac again.
                if let previous, self.selectedHost == nil {
                    self.selectedHostID = nil
                    self.endedHostName = previous.displayName
                    self.phase = .failed(.server(.targetUnknown))
                    return
                }
                self.endedHostName = nil
                guard !response.hosts.isEmpty else {
                    self.selectedHostID = nil
                    self.phase = .noHosts
                    return
                }
                let chosen = Self.pickHost(
                    from: self.orderedHosts,
                    explicitPreferredID: preferredHostID,
                    currentSelectedID: self.selectedHostID
                )
                self.selectedHostID = chosen.deviceServiceId
                await self.connect(host: chosen, generation: gen, sequence: seq)
            } catch let error as WorkMobileSyncError {
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                self.phase = .failed(error)
            } catch {
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                self.phase = .failed(.transportUnavailable)
            }
        }
    }

    /// Manually switches to a different Mac, cancelling any stale in-flight handshake.
    public func selectHost(_ hostID: String) async {
        guard let host = hosts.first(where: { $0.deviceServiceId == hostID }) else { return }
        isReconnecting = openedHostIDs.contains(hostID)
        endedHostName = nil
        phase = .connecting(hostID: hostID)
        await runTracked { [weak self] gen, seq in
            guard let self else { return }
            self.autoRebootstrapCount = 0
            self.selectedHostID = host.deviceServiceId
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
            phase = .failed(.server(.unauthenticated))
            return
        }
        // Retire the nonce synchronously, before runTracked can yield to another callback.
        isReconnecting = true
        phase = .connecting(hostID: host.deviceServiceId)
        autoRebootstrapCount += 1
        await runTracked { [weak self] gen, seq in
            guard let self else { return }
            guard !self.isOffline else {
                self.phase = .offline
                return
            }
            await self.connect(host: host, generation: gen, sequence: seq)
        }
    }

    /// Asks the platform whether this phone may still control the open Mac:
    /// when the app or the tab comes back. The page's cookie outlives such a
    /// change, so the phone checks rather than wait for the Mac to refuse it.
    ///
    /// Leaving `.ready` removes the page, and its web view erases its cookies
    /// and storage with it. A confirmed removal, restriction or replaced
    /// enrollment ends the session as what it is. An authority nobody can
    /// reach pauses it without calling it a removal. A Mac that only went to
    /// sleep, a rate limit and an unchanged answer leave the page alone.
    public func revalidateActivePeer() async {
        guard let session = activeSession, platform != nil, !isOffline else { return }
        await runTracked { [weak self] gen, seq in
            guard let self, let platform = self.platform else { return }
            let gate = self.gate(generation: gen, sequence: seq)
            var outcome: WorkMobileSyncError?
            // The first request after a wake often fails before the network is
            // back, so a transport failure alone is asked once more.
            for attempt in 0..<2 {
                do {
                    let verdict = try await platform.mintWorkMobileSyncAssertion(
                        targetDeviceServiceId: session.hostID, dispatchGate: gate)
                    let origin = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: verdict.endpoint)
                    let unchanged = verdict.targetDeviceServiceId == session.hostID
                        && verdict.targetEnrollmentEpoch == session.targetEnrollmentEpoch
                        && verdict.targetRouteEpoch == session.targetRouteEpoch
                        && verdict.environmentId == session.environmentId && origin == session.originURL
                    outcome = unchanged ? nil : .server(.unauthenticated)
                } catch {
                    outcome = (error as? WorkMobileSyncError) ?? .transportUnavailable
                }
                guard self.isCurrent(generation: gen, sequence: seq) else { return }
                if attempt > 0 || outcome != .transportUnavailable { break }
            }
            switch outcome {
            case nil, .cancelled, .server(.targetOffline), .server(.targetUnavailable), .server(.rateLimited):
                return
            case let failure?:
                self.endedHostName = session.hostName
                self.phase = .failed(failure)
            }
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
            phase = .hostUnavailable(host)
            return
        }
        guard let platform else { return }
        isReconnecting = openedHostIDs.contains(host.deviceServiceId)
        phase = .connecting(hostID: host.deviceServiceId)
        let gate = self.gate(generation: generation, sequence: sequence)
        do {
            let assertion = try await platform.mintWorkMobileSyncAssertion(
                targetDeviceServiceId: host.deviceServiceId,
                dispatchGate: gate
            )
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            guard assertion.targetDeviceServiceId == host.deviceServiceId else {
                throw WorkMobileSyncError.invalidResponse
            }
            // Enrolled again since the list was read: reconnecting reads it anew.
            guard assertion.targetEnrollmentEpoch == host.enrollmentEpoch else {
                throw WorkMobileSyncError.server(.unauthenticated)
            }
            let originURL = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: assertion.endpoint)
            let exchange = try await tunnel.exchangeDesktopPeer(
                originURL: originURL,
                assertion: assertion.assertion,
                dispatchGate: gate
            )
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            guard exchange.environmentId == assertion.environmentId else {
                throw WorkMobileSyncError.invalidResponse
            }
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
                targetEnrollmentEpoch: assertion.targetEnrollmentEpoch,
                targetRouteEpoch: assertion.targetRouteEpoch,
                sessionCookies: cookies
            )
            openedHostIDs.insert(host.deviceServiceId)
            phase = .ready(session)
        } catch let error as WorkMobileSyncError {
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            if case .server(.targetOffline) = error {
                phase = .hostUnavailable(host)
            } else {
                phase = .failed(error)
            }
        } catch {
            guard isCurrent(generation: generation, sequence: sequence) else { return }
            phase = .failed(.transportUnavailable)
        }
    }

    private func runTracked(_ work: @escaping @MainActor (UInt64, UInt64) async -> Void) async {
        inFlightTask?.cancel()
        requestSequence &+= 1
        let gen = accountGeneration
        let seq = requestSequence
        let task = Task { @MainActor in
            guard isCurrent(generation: gen, sequence: seq) else { return }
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
