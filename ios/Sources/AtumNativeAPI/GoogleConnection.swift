import Foundation
import Observation

/// Locked Platform contract constants and strict validators for Mobile Google
/// OAuth (`atum.google-connection/1`, `/api/matrix/v1/google/*`).
public enum GoogleConnectionContract {
    public static let profile = "atum.google-connection/1"
    public static let returnToMobile = "mobile"

    public static let callbackScheme = "atum"
    public static let callbackHost = "connections"
    public static let callbackPath = "/google"

    public static let statusURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/google/status")!
    public static let connectURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/google/connect")!
    public static let disconnectURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/google/disconnect")!

    public static let maximumRequestBodyBytes = 4 * 1024
    public static let maximumResponseBytes = 64 * 1024

    static let allowedPaths: Set<String> = [
        statusURL.path,
        connectURL.path,
        disconnectURL.path,
    ]

    public static func isApprovedPath(_ path: String) -> Bool {
        allowedPaths.contains(path)
    }

    static func admitsMethod(path: String, method: String, body: Data?) -> Bool {
        switch path {
        case statusURL.path:
            return method == "GET" && body == nil
        case connectURL.path, disconnectURL.path:
            return method == "POST" && body?.isEmpty == false
        default:
            return false
        }
    }

    /// Platform returns exactly the Google OAuth v2 endpoint with a nonempty query.
    public static func isValidAuthorizeURL(_ url: URL) -> Bool {
        let raw = url.absoluteString
        return raw.utf8.count <= 4_096
            && raw.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?")
            && url.query?.isEmpty == false && url.fragment == nil
    }

    public static func isValidCallbackURL(_ url: URL) -> Bool {
        url.absoluteString == "\(callbackScheme)://\(callbackHost)\(callbackPath)"
    }

    /// Strips query parameters, fragments, and any userinfo so OAuth state,
    /// nonces, or tokens are never exposed in logs or debug descriptions.
    public static func redactedURLDescription(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "<redacted-url>"
        }
        let hadQueryOrFragment = components.percentEncodedQuery != nil || components.fragment != nil
        components.user = nil
        components.password = nil
        components.percentEncodedQuery = nil
        components.fragment = nil
        let base = components.string ?? "<redacted-url>"
        return hadQueryOrFragment ? base + "?<redacted>" : base
    }
}

/// Forward-compatible, Sendable JSON value used for additive or polymorphic
/// metadata fields (`latchState`, `modelPolicy`, `refusal`, draft fallbacks).
public enum GoogleJSONValue: Equatable, Hashable, Sendable, Decodable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case array([GoogleJSONValue])
    case object([String: GoogleJSONValue])
    case null

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: Field.self) {
            var dict: [String: GoogleJSONValue] = [:]
            for key in container.allKeys {
                dict[key.stringValue] = try container.decode(GoogleJSONValue.self, forKey: key)
            }
            self = .object(dict)
            return
        }
        if var arrayContainer = try? decoder.unkeyedContainer() {
            var items: [GoogleJSONValue] = []
            while !arrayContainer.isAtEnd {
                items.append(try arrayContainer.decode(GoogleJSONValue.self))
            }
            self = .array(items)
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
        } else if let bool = try? single.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? single.decode(Int64.self) {
            self = .int(int)
        } else if let double = try? single.decode(Double.self) {
            self = .double(double)
        } else if let string = try? single.decode(String.self) {
            self = .string(string)
        } else {
            throw ContractViolation.invalidValue
        }
    }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var intValue: Int64? {
        if case let .int(value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var arrayValue: [GoogleJSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    public var objectValue: [String: GoogleJSONValue]? {
        if case let .object(value) = self { return value }
        return nil
    }
}

/// Connection lifecycle state reported by `/api/matrix/v1/google/*`, with a
/// forward-compatible `.unknown` case for additive server states.
public enum GoogleConnectionState: Equatable, Hashable, Sendable, Decodable {
    case disconnected
    case ready
    case attention
    case revoking
    case authorizationRequired
    case unknown(String)

    public var rawValue: String {
        switch self {
        case .disconnected: return "disconnected"
        case .ready: return "ready"
        case .attention: return "attention"
        case .revoking: return "revoking"
        case .authorizationRequired: return "authorization_required"
        case let .unknown(value): return value
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard !raw.isEmpty, raw.utf8.count <= 64,
              raw.range(of: #"\A[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil else {
            throw ContractViolation.invalidValue
        }
        switch raw {
        case "disconnected": self = .disconnected
        case "ready": self = .ready
        case "attention": self = .attention
        case "revoking": self = .revoking
        case "authorization_required": self = .authorizationRequired
        default: self = .unknown(raw)
        }
    }
}

/// `GET /api/matrix/v1/google/status` response (`atum.google-connection/1`).
public struct GoogleConnectionStatus: Equatable, Sendable, Decodable,
                                      CustomStringConvertible, CustomDebugStringConvertible {
    public let profile: String
    public let revision: Int
    public let state: GoogleConnectionState
    public let scopes: [String]
    public let approvedAgents: [String]
    public let latchState: GoogleJSONValue?
    public let modelPolicy: GoogleJSONValue?
    public let connectedAt: Int64?
    public let googleEmail: String?
    public let reason: String?
    public let refusal: GoogleJSONValue?

    public init(profile: String = GoogleConnectionContract.profile,
                revision: Int,
                state: GoogleConnectionState,
                scopes: [String] = [],
                approvedAgents: [String] = [],
                latchState: GoogleJSONValue? = nil,
                modelPolicy: GoogleJSONValue? = nil,
                connectedAt: Int64? = nil,
                googleEmail: String? = nil,
                reason: String? = nil,
                refusal: GoogleJSONValue? = nil) {
        self.profile = profile
        self.revision = revision
        self.state = state
        self.scopes = scopes
        self.approvedAgents = approvedAgents
        self.latchState = latchState
        self.modelPolicy = modelPolicy
        self.connectedAt = connectedAt
        self.googleEmail = googleEmail
        self.reason = reason
        self.refusal = refusal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let wireProfile: String = try c.value("profile")
        guard wireProfile == GoogleConnectionContract.profile else {
            throw ContractViolation.invalidValue
        }
        profile = wireProfile
        revision = try Int(c.integer("revision"))
        state = try c.value("state")
        scopes = try c.value("scopes")
        approvedAgents = try c.value("approvedAgents")
        latchState = try c.nullable("latchState")
        modelPolicy = try c.nullable("modelPolicy")
        connectedAt = c.contains(Field("connectedAt")) ? try c.integer("connectedAt") : nil
        googleEmail = try c.decodeIfPresent(String.self, forKey: Field("googleEmail"))
        reason = try c.decodeIfPresent(String.self, forKey: Field("reason"))
        refusal = try c.decodeIfPresent(GoogleJSONValue.self, forKey: Field("refusal"))
    }

    /// Atum could not confirm that Google closed the grant. The server keeps the
    /// connection until a disconnect is confirmed, so connecting again is refused.
    public var disconnectIncomplete: Bool {
        state == .attention && reason == "revocation_unknown"
    }

    public var connectedAtDate: Date? {
        connectedAt.map { Date(timeIntervalSince1970: Double($0) / 1_000) }
    }

    public var description: String {
        "GoogleConnectionStatus(state: \(state.rawValue), revision: \(revision), scopes: \(scopes.count), approvedAgents: \(approvedAgents.count), hasEmail: \(googleEmail != nil))"
    }

    public var debugDescription: String { description }
}

/// Exact request body for `POST /api/matrix/v1/google/connect`:
/// `{"profile":"atum.google-connection/1","requestId":"<lowercase-uuid>","returnTo":"mobile"}`.
public struct GoogleConnectRequest: Encodable, Equatable, Sendable {
    public let profile: String
    public let requestId: String
    public let returnTo: String

    public init(requestID: NativeID) {
        profile = GoogleConnectionContract.profile
        requestId = requestID.rawValue
        returnTo = GoogleConnectionContract.returnToMobile
    }
}

/// `POST /api/matrix/v1/google/connect` response (`atum.google-connection/1`).
/// Query tokens/state on `authorizeUrl` are strictly redacted in `description`
/// and `debugDescription`.
public struct GoogleConnectAuthorization: Equatable, Sendable, Decodable,
                                          CustomStringConvertible, CustomDebugStringConvertible {
    public let profile: String
    public let state: GoogleConnectionState
    public let operationId: String
    public let authorizeUrl: URL
    public let expiresAt: Int64

    public init(profile: String = GoogleConnectionContract.profile,
                state: GoogleConnectionState = .authorizationRequired,
                operationId: String,
                authorizeUrl: URL,
                expiresAt: Int64) throws {
        guard profile == GoogleConnectionContract.profile,
              state == .authorizationRequired,
              (try? NativeID(operationId)) != nil,
              GoogleConnectionContract.isValidAuthorizeURL(authorizeUrl),
              (0...NativeAPI.maximumInteger).contains(expiresAt) else {
            throw ContractViolation.invalidValue
        }
        self.profile = profile
        self.state = state
        self.operationId = operationId
        self.authorizeUrl = authorizeUrl
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let wireProfile: String = try c.value("profile")
        let wireState: GoogleConnectionState = try c.value("state")
        let wireOperationId: String = try c.value("operationId")
        let rawURL: String = try c.value("authorizeUrl")
        guard let parsedURL = URL(string: rawURL), parsedURL.absoluteString == rawURL else {
            throw ContractViolation.invalidValue
        }
        try self.init(profile: wireProfile,
                      state: wireState,
                      operationId: wireOperationId,
                      authorizeUrl: parsedURL,
                      expiresAt: c.integer("expiresAt"))
    }

    public var expiresAtDate: Date {
        Date(timeIntervalSince1970: Double(expiresAt) / 1_000)
    }

    public var description: String {
        "GoogleConnectAuthorization(state: \(state.rawValue), operationId: \(operationId), authorizeUrl: \(GoogleConnectionContract.redactedURLDescription(authorizeUrl)), expiresAt: \(expiresAt))"
    }

    public var debugDescription: String { description }
}

/// Exact request body for `POST /api/matrix/v1/google/disconnect`:
/// `{"profile":"atum.google-connection/1","requestId":"<lowercase-uuid>","expectedRevision":<int>}`.
public struct GoogleDisconnectRequest: Encodable, Equatable, Sendable {
    public let profile: String
    public let requestId: String
    public let expectedRevision: Int

    public init(requestID: NativeID, expectedRevision: Int) throws {
        guard expectedRevision >= 0, Int64(expectedRevision) <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        profile = GoogleConnectionContract.profile
        requestId = requestID.rawValue
        self.expectedRevision = expectedRevision
    }
}

/// `POST /api/matrix/v1/google/disconnect` response (`atum.google-connection/1`).
public struct GoogleDisconnectResponse: Equatable, Sendable, Decodable {
    public let profile: String
    public let state: GoogleConnectionState
    public let operationId: String
    public let revision: Int

    public init(profile: String = GoogleConnectionContract.profile,
                state: GoogleConnectionState,
                operationId: String,
                revision: Int) {
        self.profile = profile
        self.state = state
        self.operationId = operationId
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let wireProfile: String = try c.value("profile")
        guard wireProfile == GoogleConnectionContract.profile else {
            throw ContractViolation.invalidValue
        }
        profile = wireProfile
        state = try c.value("state")
        guard state == .revoking else { throw ContractViolation.invalidValue }
        operationId = try c.value("operationId", as: NativeID.self).rawValue
        revision = try Int(c.integer("revision", minimum: 1))
    }
}

/// Typed safe failures for Google connection operations. Never embeds tokens,
/// query secrets, or raw server prose.
public enum GoogleConnectionFailure: Error, Equatable, Sendable {
    case invalidRequest
    case invalidResponse
    case invalidCallbackURL
    case missingRevision
    case revisionConflict
    case unauthenticated
    /// The server refuses this account here (403), unlike an outage.
    case accessDenied
    case unavailable
    case cancelled
}

@MainActor public protocol GoogleConnectionAPI: AnyObject {
    func googleConnectionStatus(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectionStatus
    func beginGoogleConnection(requestID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectAuthorization
    func disconnectGoogleConnection(requestID: NativeID,
                                    expectedRevision: Int,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> GoogleDisconnectResponse
}

extension NativeDomainClient: GoogleConnectionAPI {
    public func googleConnectionStatus(
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleConnectionStatus {
        let result = try await googleHTTP(url: GoogleConnectionContract.statusURL, method: "GET",
                                          body: nil, isCurrent: isCurrent)
        return try Self.decodeGoogleConnectionResponse(GoogleConnectionStatus.self, result: result)
    }

    public func beginGoogleConnection(
        requestID: NativeID,
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleConnectAuthorization {
        let body: Data
        do { body = try JSONEncoder().encode(GoogleConnectRequest(requestID: requestID)) }
        catch { throw GoogleConnectionFailure.invalidRequest }
        let result = try await googleHTTP(url: GoogleConnectionContract.connectURL, method: "POST",
                                          body: body, isCurrent: isCurrent)
        return try Self.decodeGoogleConnectionResponse(GoogleConnectAuthorization.self, result: result)
    }

    public func disconnectGoogleConnection(
        requestID: NativeID,
        expectedRevision: Int,
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleDisconnectResponse {
        let body: Data
        do {
            let payload = try GoogleDisconnectRequest(requestID: requestID, expectedRevision: expectedRevision)
            body = try JSONEncoder().encode(payload)
        } catch {
            throw GoogleConnectionFailure.invalidRequest
        }
        let result = try await googleHTTP(url: GoogleConnectionContract.disconnectURL, method: "POST",
                                          body: body, isCurrent: isCurrent)
        return try Self.decodeGoogleConnectionResponse(GoogleDisconnectResponse.self, result: result)
    }

    private static func decodeGoogleConnectionResponse<T: Decodable>(
        _ type: T.Type,
        result: (status: Int, body: Data)
    ) throws -> T {
        switch result.status {
        case 200:
            do { return try NativeAPI.decode(type, from: result.body) }
            catch { throw GoogleConnectionFailure.invalidResponse }
        case 401:
            throw GoogleConnectionFailure.unauthenticated
        case 403:
            throw GoogleConnectionFailure.accessDenied
        case 409:
            throw GoogleConnectionFailure.revisionConflict
        case 400, 422:
            throw GoogleConnectionFailure.invalidRequest
        default:
            throw GoogleConnectionFailure.unavailable
        }
    }
}

/// Account-fenced store for Mobile Google OAuth status, connect initiation,
/// `atum://connections/google` callback verification, and disconnect.
@available(macOS 14.0, *)
@MainActor @Observable
public final class GoogleConnectionStore {
    public private(set) var activeAccountID: String?
    public private(set) var accountGeneration: UInt64 = 0
    public private(set) var status: GoogleConnectionStatus?
    public private(set) var pendingAuthorization: GoogleConnectAuthorization?
    public private(set) var lastDisconnect: GoogleDisconnectResponse?
    public private(set) var isLoading = false
    public private(set) var isConnecting = false
    public private(set) var isDisconnecting = false
    public private(set) var lastError: GoogleConnectionFailure?

    @ObservationIgnored private let client: any GoogleConnectionAPI
    @ObservationIgnored private let requestIDGenerator: @MainActor () -> NativeID
    @ObservationIgnored private var requestSequence: UInt64 = 0

    public init(client: any GoogleConnectionAPI,
                requestIDGenerator: @escaping @MainActor () -> NativeID = {
                    try! NativeID(UUID().uuidString.lowercased())
                }) {
        self.client = client
        self.requestIDGenerator = requestIDGenerator
    }

    /// Switches account scope; any account change performs a full reset and
    /// advances `accountGeneration` so in-flight responses are discarded.
    public func bindAccount(_ accountID: String?) {
        guard let accountID, !accountID.isEmpty else {
            reset()
            return
        }
        guard activeAccountID != accountID else { return }
        reset()
        activeAccountID = accountID
    }

    /// Full wipe on sign-out, account switch, or account deletion.
    public func reset() {
        accountGeneration &+= 1
        requestSequence &+= 1
        activeAccountID = nil
        status = nil
        pendingAuthorization = nil
        lastDisconnect = nil
        isLoading = false
        isConnecting = false
        isDisconnecting = false
        lastError = nil
    }

    /// Fetches authoritative `/api/matrix/v1/google/status`.
    @discardableResult
    public func refresh() async -> GoogleConnectionStatus? {
        guard activeAccountID != nil, !isDisconnecting else { return nil }
        let generation = accountGeneration
        requestSequence &+= 1
        let sequence = requestSequence
        isLoading = true
        lastError = nil
        let gate: NativeDispatchGate = { [weak self] in self?.requestSequence == sequence }
        do {
            let fresh = try await client.googleConnectionStatus(isCurrent: gate)
            guard accountGeneration == generation, requestSequence == sequence else { return nil }
            status = fresh
            isLoading = false
            return fresh
        } catch {
            guard accountGeneration == generation, requestSequence == sequence else { return nil }
            isLoading = false
            let failure = Self.classify(error)
            // A refused read ends any claim about the connection loaded before it.
            if failure == .accessDenied || failure == .unauthenticated { status = nil }
            lastError = failure
            return nil
        }
    }

    /// Initiates Mobile Google OAuth (`returnTo: "mobile"`) and returns the
    /// strictly validated `authorizeUrl` for `ASWebAuthenticationSession(callbackURLScheme: "atum")`.
    public func beginConnect() async throws -> URL {
        guard activeAccountID != nil, !isConnecting, !isDisconnecting else { throw GoogleConnectionFailure.cancelled }
        pendingAuthorization = nil
        let generation = accountGeneration
        isConnecting = true
        lastError = nil
        let requestID = requestIDGenerator()
        let gate = dispatchGate(generation: generation)
        do {
            let authorization = try await client.beginGoogleConnection(requestID: requestID, isCurrent: gate)
            guard accountGeneration == generation else {
                throw GoogleConnectionFailure.cancelled
            }
            pendingAuthorization = authorization
            isConnecting = false
            return authorization.authorizeUrl
        } catch {
            guard accountGeneration == generation else { throw GoogleConnectionFailure.cancelled }
            isConnecting = false
            let failure = Self.classify(error)
            // A conflict invalidates the offered action even if the next read fails.
            if failure == .revisionConflict || failure == .accessDenied || failure == .unauthenticated {
                status = nil
            }
            lastError = failure
            throw failure
        }
    }

    /// Verifies the `ASWebAuthenticationSession` callback URL (`atum://connections/google`)
    /// and re-polls `/api/matrix/v1/google/status` as the source of truth.
    @discardableResult
    public func completeCallbackAndRefresh(url: URL, operationId: String) async throws -> GoogleConnectionStatus? {
        // The callback has no nonce. Match the operation captured when presenting the web session.
        guard pendingAuthorization?.operationId == operationId, !isDisconnecting else {
            throw GoogleConnectionFailure.cancelled
        }
        guard GoogleConnectionContract.isValidCallbackURL(url) else {
            lastError = .invalidCallbackURL
            throw GoogleConnectionFailure.invalidCallbackURL
        }
        pendingAuthorization = nil
        return await refresh()
    }

    /// Requests disconnect using the caller-provided or last-loaded `revision`.
    @discardableResult
    public func disconnect(expectedRevision: Int? = nil) async throws -> GoogleDisconnectResponse {
        guard activeAccountID != nil, !isConnecting, !isDisconnecting else { throw GoogleConnectionFailure.cancelled }
        guard let revision = expectedRevision ?? status?.revision else {
            lastError = .missingRevision
            throw GoogleConnectionFailure.missingRevision
        }
        let generation = accountGeneration
        requestSequence &+= 1
        isLoading = false
        isDisconnecting = true
        lastError = nil
        let requestID = requestIDGenerator()
        let gate = dispatchGate(generation: generation)
        do {
            let response = try await client.disconnectGoogleConnection(requestID: requestID,
                                                                       expectedRevision: revision,
                                                                       isCurrent: gate)
            guard accountGeneration == generation else {
                throw GoogleConnectionFailure.cancelled
            }
            pendingAuthorization = nil
            status = nil
            lastDisconnect = response
            isDisconnecting = false
            return response
        } catch {
            guard accountGeneration == generation else { throw GoogleConnectionFailure.cancelled }
            isDisconnecting = false
            let failure = Self.classify(error)
            if failure == .unauthenticated { status = nil }
            lastError = failure
            throw failure
        }
    }

    /// Sends one disconnect, then reads what the server has now. The request is
    /// never sent again here: trying again is the person's choice, on the
    /// revision this read brings.
    public func disconnectAndSettle(expectedRevision: Int) async {
        do {
            try await disconnect(expectedRevision: expectedRevision)
            await refresh()
        } catch let failure as GoogleConnectionFailure {
            // Nothing was sent, the account changed, or the session ended.
            guard failure != .cancelled, failure != .unauthenticated else { return }
            // The request may have landed, so the loaded revision is spent.
            status = nil
            await settle(failure, sentAt: expectedRevision)
        } catch {}
    }

    /// Reads the server after a change it refused or did not confirm. `failure`
    /// stays only when the revision has not moved; otherwise the fresh status
    /// is the explanation.
    public func settle(_ failure: GoogleConnectionFailure, sentAt revision: Int?) async {
        let generation = accountGeneration
        guard let fresh = await refresh(), accountGeneration == generation else { return }
        if fresh.revision == revision { lastError = failure }
    }

    private func dispatchGate(generation: UInt64) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.accountGeneration == generation
        }
    }

    private static func classify(_ error: any Error) -> GoogleConnectionFailure {
        if let failure = error as? GoogleConnectionFailure { return failure }
        if error is NativeDispatchBlocked || error is CancellationError { return .cancelled }
        if let domain = error as? NativeDomainClientFailure {
            switch domain {
            case .cancelled: return .cancelled
            case .invalidRequest: return .invalidRequest
            case .invalidResponse, .responseTooLarge, .redirectRefused: return .invalidResponse
            case .authenticationRefused: return .unauthenticated
            case .transportUnavailable, .http, .assistantName: return .unavailable
            }
        }
        return .unavailable
    }
}
