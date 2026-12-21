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

    /// Validates that an OAuth authorization URL is strictly HTTPS on
    /// `accounts.google.com` with no userinfo, non-standard port, or control
    /// characters. Rejects `http:`, `javascript:`, `file:`, `data:`, userinfo,
    /// and non-Google hosts.
    public static func isValidAuthorizeURL(_ url: URL) -> Bool {
        let raw = url.absoluteString
        guard !raw.isEmpty, raw.utf8.count <= 4_096,
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == " " }),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "accounts.google.com",
              components.port == nil,
              components.user == nil,
              components.password == nil,
              !components.path.isEmpty,
              components.path.hasPrefix("/") else {
            return false
        }
        return true
    }

    /// Validates the mobile OAuth completion callback URL:
    /// `atum://connections/google` (no userinfo, no port, no path traversal).
    public static func isValidCallbackURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == callbackScheme,
              components.host?.lowercased() == callbackHost,
              components.port == nil,
              components.user == nil,
              components.password == nil,
              components.path == callbackPath else {
            return false
        }
        return true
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

    static func parseISO8601Date(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: raw)
    }

    static func isOperationID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count)
            && value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z"#, options: .regularExpression) != nil
    }

    static func decodeNonNegativeInt64(from container: KeyedDecodingContainer<Field>, key: String) throws -> Int64 {
        let value = try container.decode(Int64.self, forKey: Field(key))
        guard (0...NativeAPI.maximumInteger).contains(value) else {
            throw ContractViolation.invalidValue
        }
        return value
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
    public let connectedAt: String?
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
                connectedAt: String? = nil,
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
        let rev = try GoogleConnectionContract.decodeNonNegativeInt64(from: c, key: "revision")
        guard let intRev = Int(exactly: rev) else { throw ContractViolation.invalidValue }
        revision = intRev
        state = try c.value("state")
        scopes = try c.decodeIfPresent([String].self, forKey: Field("scopes")) ?? []
        approvedAgents = try c.decodeIfPresent([String].self, forKey: Field("approvedAgents")) ?? []
        latchState = Self.nonNull(try c.decodeIfPresent(GoogleJSONValue.self, forKey: Field("latchState")))
        modelPolicy = Self.nonNull(try c.decodeIfPresent(GoogleJSONValue.self, forKey: Field("modelPolicy")))
        if c.contains(Field("connectedAt")), !(try c.decodeNil(forKey: Field("connectedAt"))) {
            if let str = try? c.decode(String.self, forKey: Field("connectedAt")) {
                guard !str.isEmpty, str.utf8.count <= 64 else { throw ContractViolation.invalidValue }
                connectedAt = str
            } else {
                let epoch = try GoogleConnectionContract.decodeNonNegativeInt64(from: c, key: "connectedAt")
                connectedAt = String(epoch)
            }
        } else {
            connectedAt = nil
        }
        googleEmail = try c.decodeIfPresent(String.self, forKey: Field("googleEmail"))
        reason = try c.decodeIfPresent(String.self, forKey: Field("reason"))
        refusal = Self.nonNull(try c.decodeIfPresent(GoogleJSONValue.self, forKey: Field("refusal")))
    }

    public var connectedAtDate: Date? {
        connectedAt.flatMap(GoogleConnectionContract.parseISO8601Date)
    }

    public var description: String {
        "GoogleConnectionStatus(state: \(state.rawValue), revision: \(revision), scopes: \(scopes.count), approvedAgents: \(approvedAgents.count), hasEmail: \(googleEmail != nil))"
    }

    public var debugDescription: String { description }

    private static func nonNull(_ value: GoogleJSONValue?) -> GoogleJSONValue? {
        guard let value, value != .null else { return nil }
        return value
    }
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
    public let expiresAt: String

    public init(profile: String = GoogleConnectionContract.profile,
                state: GoogleConnectionState = .authorizationRequired,
                operationId: String,
                authorizeUrl: URL,
                expiresAt: String) throws {
        guard profile == GoogleConnectionContract.profile,
              state == .authorizationRequired,
              GoogleConnectionContract.isOperationID(operationId),
              GoogleConnectionContract.isValidAuthorizeURL(authorizeUrl),
              !expiresAt.isEmpty else {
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
        guard let parsedURL = URL(string: rawURL) else { throw ContractViolation.invalidValue }
        let wireExpiresAt: String = try c.value("expiresAt")
        guard GoogleConnectionContract.parseISO8601Date(wireExpiresAt) != nil else {
            throw ContractViolation.invalidValue
        }
        try self.init(profile: wireProfile,
                      state: wireState,
                      operationId: wireOperationId,
                      authorizeUrl: parsedURL,
                      expiresAt: wireExpiresAt)
    }

    public var expiresAtDate: Date? {
        GoogleConnectionContract.parseISO8601Date(expiresAt)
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
        let wireOperationId: String = try c.value("operationId")
        guard GoogleConnectionContract.isOperationID(wireOperationId) else {
            throw ContractViolation.invalidValue
        }
        operationId = wireOperationId
        let rev = try GoogleConnectionContract.decodeNonNegativeInt64(from: c, key: "revision")
        guard let intRev = Int(exactly: rev) else { throw ContractViolation.invalidValue }
        revision = intRev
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
        let result = try await googleConnectionHTTP(url: GoogleConnectionContract.statusURL,
                                                    method: "GET",
                                                    body: nil,
                                                    isCurrent: isCurrent)
        return try Self.decodeGoogleConnectionResponse(GoogleConnectionStatus.self, result: result)
    }

    public func beginGoogleConnection(
        requestID: NativeID,
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleConnectAuthorization {
        let body: Data
        do { body = try JSONEncoder().encode(GoogleConnectRequest(requestID: requestID)) }
        catch { throw GoogleConnectionFailure.invalidRequest }
        let result = try await googleConnectionHTTP(url: GoogleConnectionContract.connectURL,
                                                    method: "POST",
                                                    body: body,
                                                    isCurrent: isCurrent)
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
        let result = try await googleConnectionHTTP(url: GoogleConnectionContract.disconnectURL,
                                                    method: "POST",
                                                    body: body,
                                                    isCurrent: isCurrent)
        return try Self.decodeGoogleConnectionResponse(GoogleDisconnectResponse.self, result: result)
    }

    private static func decodeGoogleConnectionResponse<T: Decodable>(
        _ type: T.Type,
        result: (status: Int, headers: [String: String], body: Data)
    ) throws -> T {
        switch result.status {
        case 200:
            do { return try NativeAPI.decode(type, from: result.body) }
            catch { throw GoogleConnectionFailure.invalidResponse }
        case 401:
            throw GoogleConnectionFailure.unauthenticated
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
    @ObservationIgnored private var mutationSequence: UInt64 = 0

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
        mutationSequence &+= 1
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
        let generation = accountGeneration
        requestSequence &+= 1
        let sequence = requestSequence
        isLoading = true
        lastError = nil
        let gate = dispatchGate(generation: generation)
        do {
            let fresh = try await client.googleConnectionStatus(isCurrent: gate)
            guard accountGeneration == generation, requestSequence == sequence else { return nil }
            status = fresh
            isLoading = false
            return fresh
        } catch {
            guard accountGeneration == generation, requestSequence == sequence else { return nil }
            isLoading = false
            lastError = Self.classify(error)
            return nil
        }
    }

    /// Initiates Mobile Google OAuth (`returnTo: "mobile"`) and returns the
    /// strictly validated `authorizeUrl` for `ASWebAuthenticationSession(callbackURLScheme: "atum")`.
    public func beginConnect() async throws -> URL {
        let generation = accountGeneration
        mutationSequence &+= 1
        let sequence = mutationSequence
        isConnecting = true
        lastError = nil
        let requestID = requestIDGenerator()
        let gate = dispatchGate(generation: generation)
        do {
            let authorization = try await client.beginGoogleConnection(requestID: requestID, isCurrent: gate)
            guard accountGeneration == generation, mutationSequence == sequence else {
                throw GoogleConnectionFailure.cancelled
            }
            guard GoogleConnectionContract.isValidAuthorizeURL(authorization.authorizeUrl) else {
                isConnecting = false
                lastError = .invalidResponse
                throw GoogleConnectionFailure.invalidResponse
            }
            pendingAuthorization = authorization
            isConnecting = false
            return authorization.authorizeUrl
        } catch {
            let failure = Self.classify(error)
            if accountGeneration == generation, mutationSequence == sequence {
                isConnecting = false
                lastError = failure
            }
            throw failure
        }
    }

    /// Verifies the `ASWebAuthenticationSession` callback URL (`atum://connections/google`)
    /// and re-polls `/api/matrix/v1/google/status` as the source of truth.
    @discardableResult
    public func completeCallbackAndRefresh(url: URL) async throws -> GoogleConnectionStatus? {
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
        guard let revision = expectedRevision ?? status?.revision else {
            lastError = .missingRevision
            throw GoogleConnectionFailure.missingRevision
        }
        let generation = accountGeneration
        mutationSequence &+= 1
        let sequence = mutationSequence
        isDisconnecting = true
        lastError = nil
        let requestID = requestIDGenerator()
        let gate = dispatchGate(generation: generation)
        do {
            let response = try await client.disconnectGoogleConnection(requestID: requestID,
                                                                       expectedRevision: revision,
                                                                       isCurrent: gate)
            guard accountGeneration == generation, mutationSequence == sequence else {
                throw GoogleConnectionFailure.cancelled
            }
            pendingAuthorization = nil
            lastDisconnect = response
            isDisconnecting = false
            return response
        } catch {
            let failure = Self.classify(error)
            if accountGeneration == generation, mutationSequence == sequence {
                isDisconnecting = false
                lastError = failure
            }
            throw failure
        }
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
