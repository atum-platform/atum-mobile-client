import CryptoKit
import Foundation

/// Identifies the bearer sent on a request that returned 401 without keeping
/// a second copy of the credential in recovery state.
public struct MatrixBearerRejection: Sendable {
    private let digest: SHA256.Digest

    public init(accessToken: String) {
        digest = SHA256.hash(data: Data(accessToken.utf8))
    }

    package func matches(_ accessToken: String) -> Bool {
        digest == Self(accessToken: accessToken).digest
    }
}

/// Status recovery gets one refresh for a rejected bearer. Once the request
/// has already retried, only a newer bearer committed by another caller is usable.
public enum MatrixBearerRecovery: Sendable {
    case refresh(MatrixBearerRejection)
    case reuseSuccessor(MatrixBearerRejection)
}

public enum OIDCGrantFailure: Error, Equatable {
    case storageUnavailable, reauthenticationRequired, refreshInterrupted, invalidResponse, invalidIdentity
}

/// Only closed OAuth codes and bounded timing leave the token transport.
public struct OIDCRefreshFailure: Error, Equatable, Sendable {
    public enum Dispatch: String, Sendable { case notSent, uncertain, responded }
    public enum Stage: String, Sendable { case token, jwks, retryWindow }
    public enum OAuthCode: String, Sendable {
        case invalidGrant = "invalid_grant"
        case invalidClient = "invalid_client"
        case invalidRequest = "invalid_request"
        case unauthorizedClient = "unauthorized_client"
        case unsupportedGrantType = "unsupported_grant_type"
        case invalidScope = "invalid_scope"
        case serverError = "server_error"
        case temporarilyUnavailable = "temporarily_unavailable"
    }

    public let dispatch: Dispatch
    public let stage: Stage
    public let status: Int?
    public let oauthCode: OAuthCode?
    public let retryAfterSeconds: Int?

    package init(_ dispatch: Dispatch, stage: Stage = .token, status: Int? = nil,
         oauthCode: OAuthCode? = nil, retryAfterSeconds: Int? = nil) {
        self.dispatch = dispatch
        self.stage = stage
        self.status = status.flatMap { (100...599).contains($0) ? $0 : nil }
        self.oauthCode = oauthCode
        self.retryAfterSeconds = retryAfterSeconds.map { min(600, max(0, $0)) }
    }

    public var refusesGrant: Bool { stage == .token && status == 400 && oauthCode == .invalidGrant }
    package var canRecoverLostResponse: Bool {
        stage == .jwks || dispatch == .uncertain || (status.map { (400...599).contains($0) } == true && !refusesGrant)
    }
}

/// Secret-bearing token endpoint response. Decode errors carry no raw data.
public struct OIDCTokenResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let accessToken: String
    public let refreshToken: String?
    public let idToken: String?
    public let expiresIn: Int64
    public let scope: String?
    public var description: String { "OIDCTokenResponse(<secrets redacted>)" }
    public var debugDescription: String { description }
    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 262_144 else { throw OIDCGrantFailure.invalidResponse }
        do {
            let value = try NativeAPI.decode(Payload.self, from: data, forbidden: [])
            return Self(accessToken: value.access, refreshToken: value.refresh, idToken: value.id,
                        expiresIn: value.expires, scope: value.scope)
        } catch { throw OIDCGrantFailure.invalidResponse }
    }
    private struct Payload: Decodable {
        let access: String
        let refresh, id, scope: String?
        let expires: Int64
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            guard try c.string("token_type", minimum: 1, maximum: 32).lowercased() == "bearer" else { throw OIDCGrantFailure.invalidResponse }
            access = try c.string("access_token", minimum: 1, maximum: 8192)
            refresh = try c.contains(Field("refresh_token")) ?
                c.string("refresh_token", minimum: 1, maximum: 8192) : nil
            guard [access, refresh].compactMap({ $0 }).allSatisfy({ !$0.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) }) else { throw OIDCGrantFailure.invalidResponse }
            expires = try c.integer("expires_in", minimum: 1)
            id = try c.optional("id_token"); scope = try c.optional("scope")
            guard id.map({ (1...98_304).contains($0.utf8.count) }) ?? true,
                  scope.map({ $0.utf8.count <= 4096 }) ?? true else { throw OIDCGrantFailure.invalidResponse }
        }
    }
}

/// One atomic, secret-bearing Keychain record. No transient OIDC flow values.
/// Decoding it is storage input; it cannot produce VerifiedOIDCIdentity.
public struct OIDCStoredGrant: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Phase: String, Codable, Sendable { case ready, spending }
    public let generation: UUID
    public let issuer, clientID, subject: String
    public let accessToken, refreshToken: String
    public let expiresAt: Date
    public let phase: Phase
    public let attempt: UUID?
    /// Present only when a lost MAS response can be recovered. Older spending
    /// records and a proven refusal have no replay authority.
    package var retryAt: Date? = nil
    package var canResumeRefresh: Bool { phase == .ready || retryAt != nil }
    package init(generation: UUID, issuer: String, clientID: String, subject: String,
                 accessToken: String, refreshToken: String, expiresAt: Date,
                 phase: Phase, attempt: UUID?, retryAt: Date? = nil) {
        self.generation = generation
        self.issuer = issuer
        self.clientID = clientID
        self.subject = subject
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.phase = phase
        self.attempt = attempt
        self.retryAt = retryAt
    }
    public var description: String { "OIDCStoredGrant(<secrets redacted>)" }
    public var debugDescription: String { description }
}

/// The real adapter must replace one record atomically in its approved
/// ThisDeviceOnly Keychain class. This interface permits failure injection.
@MainActor public protocol OIDCGrantStore: AnyObject {
    func load() throws -> OIDCStoredGrant?
    func save(_ record: OIDCStoredGrant) throws
    func acquireRefreshLease() throws -> MatrixRefreshLease?
}

extension OIDCGrantStore {
    public func acquireRefreshLease() throws -> MatrixRefreshLease? { nil }
}

public struct OIDCRefreshReply: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let response: OIDCTokenResponse
    public let jwks: Data
    // Concrete HTTP uses the clock after response/JWKS delivery. Injected
    // fixtures keep the coordinator's explicit test clock.
    let verificationTime: Date?
    public init(response: OIDCTokenResponse, jwks: Data) {
        self.response = response; self.jwks = jwks; verificationTime = nil
    }
    init(response: OIDCTokenResponse, jwks: Data, verificationTime: Date) {
        self.response = response; self.jwks = jwks; self.verificationTime = verificationTime
    }
    public var description: String { "OIDCRefreshReply(<secrets redacted>)" }
    public var debugDescription: String { description }
}

/// Each instance owns exactly one grant/generation and its
/// own flight; it has no operation capable of closing the other grant.
@MainActor public final class OIDCGrantRefresh {
    public typealias Exchange = @MainActor @Sendable (URLRequest) async throws -> OIDCRefreshReply
    public typealias Preflight = @MainActor @Sendable () async throws -> Void
    private let store: any OIDCGrantStore
    private let metadata: MASMetadata
    private let generation: UUID
    private let clientID, subject, expectedScope: String
    private let initialResponse: OIDCTokenResponse?
    private var flight: (id: UUID, task: Task<String, any Error>)?
    package var onVerifiedRefusal: (@MainActor (UUID) -> Void)?
    private var cancelOnCallerCancellation = false

    public init(store: any OIDCGrantStore, metadata: MASMetadata, grant: OIDCVerifiedGrant,
                generation: UUID, kind: OIDCFlow.Kind, clients: MASPublicClients) throws {
        let identity = grant.identity
        let client: String, scope: String
        switch kind {
        case .domain: client = clients.domain; scope = "openid"
        case .drive: client = MASPublicClients.drive; scope = "openid"
        // Deletion's fresh sign-in is never kept or refreshed.
        case .reauthentication: throw OIDCGrantFailure.invalidIdentity
        case let .matrix(deviceID):
            guard deviceID.range(of: "\\A[A-Za-z0-9._-]{1,255}\\z", options: .regularExpression) != nil else { throw OIDCGrantFailure.invalidIdentity }
            client = clients.matrix
            scope = "openid urn:matrix:org.matrix.msc2967.client:api:* urn:matrix:org.matrix.msc2967.client:device:" + deviceID
        }
        guard identity.isAuthorizationCode, identity.issuer == metadata.issuer, identity.audience == client else { throw OIDCGrantFailure.invalidIdentity }
        self.store = store; self.metadata = metadata; self.generation = generation
        clientID = client; subject = identity.subject; expectedScope = scope
        initialResponse = grant.response
    }

    package init(store: any OIDCGrantStore, metadata: MASMetadata, record: OIDCStoredGrant, expectedScope: String) throws {
        guard try store.load() == record, record.canResumeRefresh else {
            throw OIDCGrantFailure.reauthenticationRequired
        }
        self.store = store; self.metadata = metadata; generation = record.generation
        clientID = record.clientID; subject = record.subject; self.expectedScope = expectedScope
        initialResponse = nil
    }

    public init(resuming resume: OIDCMatrixResume) throws {
        cancelOnCallerCancellation = resume.cancelOnCallerCancellation
        guard let record = try resume.store.load() else { throw OIDCGrantFailure.reauthenticationRequired }
        guard record == resume.record else { throw MatrixRefreshFailure.recordChanged }
        guard record.canResumeRefresh else { throw OIDCGrantFailure.reauthenticationRequired }
        store = resume.store; metadata = resume.metadata; generation = record.generation
        clientID = record.clientID; subject = record.subject
        expectedScope = resume.expectedScope
        initialResponse = nil // Relaunch can never reinstall the original token.
    }

    public func install(now: Date) throws {
        guard flight == nil else { throw OIDCGrantFailure.storageUnavailable }
        let record = try initialRecord(now: now)
        do {
            if let existing = try store.load() {
                // Repeated initial installation cannot undo a rotated/spent token.
                guard existing == record else { throw OIDCGrantFailure.invalidIdentity }
                return
            }
            try persist(record)
        } catch let error as OIDCGrantFailure { throw error }
        catch { throw OIDCGrantFailure.storageUnavailable }
    }

    package func initialRecord(now: Date) throws -> OIDCStoredGrant {
        guard let response = initialResponse, let refreshToken = response.refreshToken else {
            throw OIDCGrantFailure.invalidIdentity
        }
        try checkScope(response)
        return OIDCStoredGrant(generation: generation, issuer: metadata.issuer, clientID: clientID, subject: subject,
            accessToken: response.accessToken, refreshToken: refreshToken,
            expiresAt: try expiry(response, now: now), phase: .ready, attempt: nil)
    }

    public func accessToken(now: Date, minimumValidity: TimeInterval = 0, rejecting: MatrixBearerRejection? = nil,
                            preflight: @escaping Preflight = {},
                            exchange: @escaping Exchange) async throws -> String {
        try Task.checkCancellation()
        if let flight { return try await flight.task.value }
        let current = try load()
        guard current.canResumeRefresh else { throw OIDCGrantFailure.reauthenticationRequired }
        if current.phase == .ready, current.expiresAt > now.addingTimeInterval(minimumValidity),
           rejecting?.matches(current.accessToken) != true { return current.accessToken }
        return try await startRefresh(expected: current, now: now, preflight: preflight, exchange: exchange)
    }

    /// The stored access token while it stays valid for `minimumValidity`,
    /// and never a refresh: nil while a refresh is in flight, when the token
    /// is due, or when the record is not ready. A read that may run as the app
    /// goes to the background (a poll) uses this, so it can never start the
    /// one-time spend; the next foreground read renews the token.
    public func storedAccessTokenWithoutRefresh(now: Date, minimumValidity: TimeInterval) -> String? {
        guard flight == nil, let current = try? load(), current.phase == .ready,
              current.expiresAt > now.addingTimeInterval(minimumValidity) else { return nil }
        return current.accessToken
    }

    public func stopRefreshForLocalTeardown() async {
        guard let task = flight?.task else { return }
        task.cancel()
        _ = try? await task.value
    }

    /// Explicit 401 retry uses this even before the response-derived expiry.
    public func refresh(now: Date, preflight: @escaping Preflight = {},
                        exchange: @escaping Exchange) async throws -> String {
        try Task.checkCancellation()
        if let flight { return try await flight.task.value }
        return try await startRefresh(expected: load(), now: now, preflight: preflight, exchange: exchange)
    }

    private func startRefresh(expected: OIDCStoredGrant, now: Date, preflight: @escaping Preflight,
                              exchange: @escaping Exchange) async throws -> String {
        let id = UUID()
        let task = Task { try await rotate(expected: expected, now: now, preflight: preflight, exchange: exchange) }
        flight = (id, task)
        defer { if flight?.id == id { flight = nil } }
        // App/domain flights retain the established behavior of finishing a
        // one-time spend even if a UI caller goes away. Only the NSE's bounded
        // authority forwards cancellation to the transport.
        if cancelOnCallerCancellation {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        }
        return try await task.value
    }

    private func rotate(expected: OIDCStoredGrant, now: Date, preflight: Preflight, exchange: Exchange) async throws -> String {
        let lease = try store.acquireRefreshLease()
        defer { withExtendedLifetime(lease) {} }
        let current = try load()
        guard current == expected else { throw MatrixRefreshFailure.recordChanged }
        guard current.canResumeRefresh else { throw OIDCGrantFailure.reauthenticationRequired }
        if let retryAt = current.retryAt, retryAt > now {
            let remaining = min(600, retryAt.timeIntervalSince(now))
            throw OIDCRefreshFailure(.notSent, stage: .retryWindow, retryAfterSeconds: Int(remaining.rounded(.up)))
        }
        try await preflight()
        try Task.checkCancellation()
        guard try load() == current else { throw MatrixRefreshFailure.recordChanged }
        // Clear replay authority while dispatch is in flight. A crash at an
        // unclassified boundary still fails closed, as do legacy journals.
        let pending = OIDCStoredGrant(generation: generation, issuer: current.issuer, clientID: clientID, subject: subject,
            accessToken: current.accessToken, refreshToken: current.refreshToken, expiresAt: current.expiresAt,
            phase: .spending, attempt: UUID())
        // Write/readback must precede spending.
        try persist(pending)
        let reply: OIDCRefreshReply
        let dispatchStarted = Date()
        do {
            reply = try await exchange(Self.request(metadata: metadata, clientID: clientID, token: current.refreshToken))
        } catch let failure as OIDCRefreshFailure {
            if failure.refusesGrant {
                // The lease still covers this exact attempt, including its installation.
                if let onVerifiedRefusal, let attempt = pending.attempt, try load() == pending {
                    onVerifiedRefusal(attempt)
                }
                throw failure
            }
            if failure.dispatch == .notSent {
                try replace(pending, with: current)
            } else if failure.canRecoverLostResponse && metadata.issuer == MASProduction.issuer &&
                        clientID != MASPublicClients.drive {
                // MAS v1.24.0 replaces a lost successor only while neither
                // successor credential has been used. No reply has left here.
                var recovering = pending
                recovering.retryAt = now.addingTimeInterval(
                    max(0, Date().timeIntervalSince(dispatchStarted)) + Double(max(30, failure.retryAfterSeconds ?? 0))
                )
                try replace(pending, with: recovering)
            }
            throw failure
        } catch { throw OIDCGrantFailure.reauthenticationRequired }
        try checkScope(reply.response)
        if let token = reply.response.idToken {
            do {
                try OIDCVerifier.verifyRefresh(token, jwks: reply.jwks, issuer: current.issuer, audience: clientID,
                    subject: subject, metadata: metadata, now: reply.verificationTime ?? now, accessToken: reply.response.accessToken)
            } catch { throw OIDCGrantFailure.invalidResponse }
        }
        let updated = OIDCStoredGrant(generation: generation, issuer: current.issuer, clientID: clientID, subject: subject,
            accessToken: reply.response.accessToken, refreshToken: reply.response.refreshToken ?? current.refreshToken,
            expiresAt: try expiry(reply.response, now: now), phase: .ready, attempt: nil)
        // Sign-out/replacement during the await cannot be undone by this reply.
        try replace(pending, with: updated)
        return updated.accessToken
    }

    package static func request(metadata: MASMetadata, clientID: String, token: String) -> URLRequest {
        var request = URLRequest(url: metadata.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = OIDCForm.encode([("grant_type", "refresh_token"), ("client_id", clientID), ("refresh_token", token)])
        return request
    }

    private func replace(_ pending: OIDCStoredGrant, with updated: OIDCStoredGrant) throws {
        do {
            guard try store.load() == pending else { throw OIDCGrantFailure.reauthenticationRequired }
        } catch let error as OIDCGrantFailure { throw error }
        catch { throw OIDCGrantFailure.storageUnavailable }
        try persist(updated)
    }
    private func load() throws -> OIDCStoredGrant {
        do {
            guard let record = try store.load(), record.generation == generation, record.issuer == metadata.issuer,
                  record.clientID == clientID, record.subject == subject,
                  record.expiresAt.timeIntervalSince1970.isFinite,
                  (record.phase == .ready) == (record.attempt == nil),
                  !record.accessToken.isEmpty, !record.refreshToken.isEmpty else { throw OIDCGrantFailure.reauthenticationRequired }
            return record
        } catch let error as OIDCGrantFailure { throw error }
        catch let error as MatrixRefreshFailure { throw error }
        catch { throw OIDCGrantFailure.storageUnavailable }
    }
    private func persist(_ record: OIDCStoredGrant) throws {
        do {
            try store.save(record)
            guard try store.load() == record else { throw OIDCGrantFailure.storageUnavailable }
        } catch { throw OIDCGrantFailure.storageUnavailable }
    }
    private func expiry(_ response: OIDCTokenResponse, now: Date) throws -> Date {
        let value = now.timeIntervalSince1970 + Double(response.expiresIn)
        guard now.timeIntervalSince1970.isFinite, now.timeIntervalSince1970 >= 0,
              value.isFinite, value < Double(NativeAPI.maximumInteger) else { throw OIDCGrantFailure.invalidResponse }
        return Date(timeIntervalSince1970: value)
    }
    private func checkScope(_ response: OIDCTokenResponse) throws {
        if let scope = response.scope {
            let values = scope.split(separator: " ").map(String.init)
            guard Set(values).count == values.count, Set(values) == Set(expectedScope.split(separator: " ").map(String.init)) else { throw OIDCGrantFailure.invalidResponse }
        }
    }
}
