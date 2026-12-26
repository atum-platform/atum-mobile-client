import Foundation
import Security

public enum MatrixCustodyFailure: Error, Equatable {
    case storageUnavailable, recoveryRequired, invalidIdentity, interruptedPreparation, refreshRequired, expired
}

/// Minted only by the bounded authenticated HTTP adapter. It retains the exact
/// verified grant response, so callers cannot substitute a different token pair.
public struct MatrixAuthenticatedDevice: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public static let homeserver = "https://chat.atumplatform.com/"
    package static let whoamiURL = URL(string: homeserver + "_matrix/client/v3/account/whoami")!
    package let grant: OIDCVerifiedGrant
    public let userID, deviceID: String
    package static func delivered(_ data: Data, grant: OIDCVerifiedGrant, requested: String) throws -> Self {
        do {
            let payload = try NativeAPI.decode(Whoami.self, from: data)
            guard payload.device == requested, grant.requestedDeviceID == requested else { throw OIDCFailure.deviceMismatch }
            return Self(grant: grant, userID: payload.user, deviceID: payload.device)
        } catch let error as OIDCFailure { throw error }
        catch { throw MatrixCustodyFailure.invalidIdentity }
    }
    package static func verifySDKWhoami(_ data: Data, session: MatrixStoredSession) throws {
        let payload = try NativeAPI.decode(Whoami.self, from: data)
        guard payload.user == session.userID, payload.device == session.deviceID else {
            throw MatrixSDKBindingFailure.mismatch
        }
    }
    private struct Whoami: Decodable {
        let user, device: String
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            user = try c.string("user_id", minimum: 4, maximum: 1024)
            device = try c.string("device_id", minimum: 1, maximum: 255)
            guard user.hasPrefix("@"), user.dropFirst().contains(":"),
                  !user.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
                  device.range(of: "\\A[A-Za-z0-9._-]{1,255}\\z", options: .regularExpression) != nil,
                  (try c.optional("is_guest", as: Bool.self)) != true else { throw OIDCFailure.deviceMismatch }
        }
    }
    public var description: String { "MatrixAuthenticatedDevice(<account and grant redacted>)" }
    public var debugDescription: String { description }
}

/// Storage data is not a new authenticated identity. SDK adapters consume it
/// only through the prepared/ready tickets and recheck the local device keys.
public struct MatrixStoredSession: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let userID, deviceID, homeserver, clientID: String
    public let accessToken, refreshToken: String
    public let expiresAt: Date
    package init(userID: String, deviceID: String, homeserver: String, clientID: String,
                 accessToken: String, refreshToken: String, expiresAt: Date) {
        self.userID = userID
        self.deviceID = deviceID
        self.homeserver = homeserver
        self.clientID = clientID
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }
    public var description: String { "MatrixStoredSession(<secrets and identity redacted>)" }
    public var debugDescription: String { description }
}

/// Matrix-only custody writer (app and controlled notification refresh).
/// The shared group holds the Matrix grant and store passphrase, including
/// the pilot's multi-service bearer. Independent account, recovery and
/// deletion credentials do not enter this envelope.
/// Refresh journaling preserves the same identity, store and device keys.
@MainActor public final class MatrixSessionKeychain {
    public static let accessGroup = MatrixCustodyRecord.accessGroup
    private let generation: UUID
    private let clients: MASPublicClients
    private let metadata: MASMetadata
    private let operations: any OIDCKeychainOperations
    private let refreshLockURL: URL?
    public convenience init(generation: UUID, clients: MASPublicClients, metadata: MASMetadata) {
        self.init(generation: generation, clients: clients, metadata: metadata, operations: SystemOIDCKeychain())
    }
    package init(generation: UUID, clients: MASPublicClients, metadata: MASMetadata, operations: any OIDCKeychainOperations, refreshLockURL: URL? = nil) {
        self.refreshLockURL = refreshLockURL
        self.generation = generation; self.clients = clients; self.metadata = metadata; self.operations = operations
    }

    /// Persist/readback before any SDK store creation. Never overwrites a
    /// surviving record, even one with an interrupted or malformed envelope.
    public func prepare(device: MatrixAuthenticatedDevice, marker: OIDCInstallationMarker, requestStartedAt: Date) throws -> MatrixCustodyTicket {
        let grant = device.grant
        guard let installation = try marker.load() else { throw MatrixCustodyFailure.recoveryRequired }
        guard grant.identity.issuer == metadata.issuer, installation.generation == generation, grant.identity.isAuthorizationCode,
              grant.identity.audience == clients.matrix, grant.requestedDeviceID == device.deviceID else {
            throw MatrixCustodyFailure.invalidIdentity
        }
        let expectedScope = "openid urn:matrix:org.matrix.msc2967.client:api:* urn:matrix:org.matrix.msc2967.client:device:" + device.deviceID
        if let scope = grant.response.scope {
            let parts = scope.split(separator: " ").map(String.init)
            guard Set(parts) == Set(expectedScope.split(separator: " ").map(String.init)), Set(parts).count == parts.count else {
                throw MatrixCustodyFailure.invalidIdentity
            }
        }
        let expiry = requestStartedAt.addingTimeInterval(Double(grant.response.expiresIn))
        guard requestStartedAt.timeIntervalSince1970.isFinite, requestStartedAt.timeIntervalSince1970 >= 0,
              expiry.timeIntervalSince1970.isFinite, expiry.timeIntervalSince1970 < Double(NativeAPI.maximumInteger),
              try load() == nil else { throw MatrixCustodyFailure.storageUnavailable }
        let passphrase = try Self.newPassphrase()
        let session = MatrixStoredSession(userID: device.userID, deviceID: device.deviceID,
            homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clients.matrix,
            accessToken: grant.response.accessToken, refreshToken: grant.refreshToken, expiresAt: expiry)
        let envelope = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id, generation: generation,
            issuer: grant.identity.issuer, subject: grant.identity.subject, session: session,
            passphrase: passphrase, phase: .prepared, deviceKeys: nil,
            refreshAttempt: nil, cachedMASMetadata: .init(validating: metadata))
        try persist(envelope, replacing: false)
        return MatrixCustodyTicket(envelope: envelope)
    }

    public func reserveSDKStore(marker: OIDCInstallationMarker) throws -> String {
        guard try marker.load()?.generation == generation, try load() == nil else {
            throw MatrixCustodyFailure.recoveryRequired
        }
        return try Self.newPassphrase()
    }

    private static func newPassphrase() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        return Data(bytes).base64EncodedString()
    }

    /// Stage the exact pair before its next network use. Epoch zero marks a
    /// pending proof and cannot be promoted to a usable Matrix session.
    public func stageSDKGrant(_ grant: MatrixSDKGrant, account: OIDCVerifiedGrant, deviceID: String,
                              passphrase: String, marker: OIDCInstallationMarker) throws -> MatrixCustodyTicket {
        guard account.identity.isAuthorizationCode, account.identity.issuer == metadata.issuer,
              account.identity.audience == clients.domain, account.requestedDeviceID == nil,
              grant.clientID != MASProduction.combinedMatrixClientID else {
            throw MatrixSDKBindingFailure.mismatch
        }
        return try stageSDKGrant(grant, subject: account.identity.subject, deviceID: deviceID,
                                 passphrase: passphrase, marker: marker)
    }

    private func stageSDKGrant(_ grant: MatrixSDKGrant, subject: String, deviceID: String,
                               passphrase: String, marker: OIDCInstallationMarker) throws -> MatrixCustodyTicket {
        guard let installation = try marker.load(), installation.generation == generation,
              try load() == nil else { throw MatrixCustodyFailure.recoveryRequired }
        try requireSDKGrant(grant, deviceID: deviceID)
        let session = MatrixStoredSession(userID: grant.userID, deviceID: grant.deviceID, homeserver: grant.homeserver,
            clientID: grant.clientID, accessToken: grant.accessToken, refreshToken: grant.refreshToken,
            expiresAt: Date(timeIntervalSince1970: 0))
        let envelope = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id, generation: generation,
            issuer: metadata.issuer, subject: subject, session: session, passphrase: passphrase,
            phase: .prepared, deviceKeys: nil, sdkOAuth: true, sdkRevocationEndpoint: metadata.revocationEndpoint,
            cachedMASMetadata: .init(validating: metadata))
        try persist(envelope, replacing: false)
        return MatrixCustodyTicket(envelope: envelope)
    }

    private func requireSDKGrant(_ grant: MatrixSDKGrant, deviceID: String) throws {
        guard grant.clientID == clients.matrix, grant.deviceID == deviceID,
              grant.homeserver == MatrixAuthenticatedDevice.homeserver else {
            throw MatrixSDKBindingFailure.mismatch
        }
    }

    /// The issued-pair journal owns cleanup until the ready write. Match the
    /// verified ID token to Shell's account and binding for this SDK device.
    public func prepareCombinedSDKGrant(_ grant: MatrixSDKGrant, verified: VerifiedCombinedSDKIdentity,
                                        deviceID: String, passphrase: String,
                                        marker: OIDCInstallationMarker, using transport: MASHTTP) async throws
        -> (ticket: MatrixCustodyTicket, account: OIDCRestoredAccount, betaFeatures: Bool) {
        let identity = verified.identity
        guard grant.clientID == MASProduction.combinedMatrixClientID,
              identity.audience == grant.clientID, identity.issuer == metadata.issuer,
              verified.matches(accessToken: grant.accessToken) else {
            throw MatrixSDKBindingFailure.mismatch
        }
        try requireSDKGrant(grant, deviceID: deviceID)
        let installation = try marker.load()
        guard installation?.generation == generation, try load() == nil else {
            throw MatrixCustodyFailure.recoveryRequired
        }
        let me = try await transport.domainMe(accessToken: grant.accessToken)
        try Task.checkCancellation()
        guard me.issuer == identity.issuer, me.subject.utf8.elementsEqual(identity.subject.utf8) else {
            throw MatrixSDKBindingFailure.mismatch
        }
        guard try marker.load() == installation else { throw MatrixCustodyFailure.recoveryRequired }
        let pending = try stageSDKGrant(grant, subject: identity.subject, deviceID: deviceID, passphrase: passphrase, marker: marker)
        let proven = try await proveSDKGrant(pending, domainAccessToken: grant.accessToken,
                                            marker: marker, using: transport)
        return (proven, Self.account(from: me), me.betaFeatures)
    }

    /// Re-establishes account identity from the current Matrix custody without
    /// retaining account credentials or requiring another authorization.
    public func restoreCombinedAccount(matrix: MatrixCustodyTicket, marker: OIDCInstallationMarker,
                                       using transport: MASHTTP) async throws
        -> (account: OIDCRestoredAccount, betaFeatures: Bool) {
        guard matrix.usesCombinedGrant, !matrix.isPrepared, matrix.session.expiresAt > Date() else {
            throw MatrixSDKBindingFailure.mismatch
        }
        try recheck(matrix, marker: marker)
        let me = try await transport.domainMe(accessToken: matrix.session.accessToken, combinedRestore: true)
        let account = Self.account(from: me)
        try account.reconcile(matrix: matrix)
        try Task.checkCancellation()
        try recheck(matrix, marker: marker)
        return (account, me.betaFeatures)
    }

    private static func account(from me: OIDCMe) -> OIDCRestoredAccount {
        OIDCRestoredAccount(issuer: me.issuer, subject: me.subject, principal: me.principal)
    }

    public func proveSDKGrant(_ pending: MatrixCustodyTicket, account: OIDCVerifiedGrant,
                              marker: OIDCInstallationMarker, using transport: MASHTTP) async throws -> MatrixCustodyTicket {
        guard !pending.usesCombinedGrant, account.identity.isAuthorizationCode,
              account.identity.subject == pending.envelope.subject,
              account.identity.issuer == pending.envelope.issuer, account.identity.audience == clients.domain else {
            throw MatrixSDKBindingFailure.mismatch
        }
        return try await proveSDKGrant(pending, domainAccessToken: account.response.accessToken,
                                       marker: marker, using: transport)
    }

    private func proveSDKGrant(_ pending: MatrixCustodyTicket, domainAccessToken: String,
                               marker: OIDCInstallationMarker, using transport: MASHTTP) async throws -> MatrixCustodyTicket {
        try recheck(pending, marker: marker)
        let old = pending.envelope
        guard old.sdkOAuth == true, old.phase == .prepared, old.session.expiresAt.timeIntervalSince1970 == 0 else {
            throw MatrixSDKBindingFailure.mismatch
        }
        let session = old.session
        let proof = try await transport.matrixBinding(domainAccessToken: domainAccessToken,
                                                      matrixAccessToken: pending.usesCombinedGrant ? nil : session.accessToken)
        let expiry = try proof.expiry(issuer: old.issuer, subject: old.subject, clientID: session.clientID,
                                     deviceID: session.deviceID, now: Date())
        try recheck(pending, marker: marker)
        try await transport.verifySDKDevice(session)
        try Task.checkCancellation()
        try recheck(pending, marker: marker)
        let verified = MatrixStoredSession(userID: session.userID, deviceID: session.deviceID, homeserver: session.homeserver,
            clientID: session.clientID, accessToken: session.accessToken, refreshToken: session.refreshToken, expiresAt: expiry)
        let envelope = MatrixCustodyRecord.Envelope(version: old.version, installationID: old.installationID,
            generation: old.generation, issuer: old.issuer, subject: old.subject, session: verified,
            passphrase: old.passphrase, phase: .prepared, deviceKeys: nil, sdkOAuth: true,
            sdkRevocationEndpoint: old.sdkRevocationEndpoint,
            cachedMASMetadata: old.cachedMASMetadata ?? .init(validating: metadata))
        try persist(envelope, replacing: true)
        return MatrixCustodyTicket(envelope: envelope)
    }

    /// A prepared envelope does not permit automatic relaunch. The explicit
    /// sign-in/recovery coordinator must reconcile its original SDK identity.
    public func resume(marker: OIDCInstallationMarker) throws -> MatrixCustodyTicket {
        guard let installation = try marker.load(), installation.generation == generation, let envelope = try load(),
              envelope.installationID == installation.id else { throw MatrixCustodyFailure.recoveryRequired }
        guard envelope.phase == .ready else { throw MatrixCustodyFailure.interruptedPreparation }
        if envelope.refreshAttempt != nil {
            // A live owner is transient, not an abandoned spend/sign-out signal.
            let lease = try MatrixRefreshLease.acquire(at: refreshLockURL)
            defer { withExtendedLifetime(lease) {} }
            guard try marker.load() == installation, let current = try load(),
                  current.installationID == installation.id, current.phase == .ready else {
                throw MatrixCustodyFailure.recoveryRequired
            }
            guard current.refreshAttempt == nil else { throw MatrixCustodyFailure.refreshRequired }
            return MatrixCustodyTicket(envelope: current)
        }
        return MatrixCustodyTicket(envelope: envelope)
    }

    /// Resumes only the original ready Matrix grant. Expiry is intentionally
    /// allowed so controlled refresh can complete before SDK construction.
    public func resumeGrantForRefresh(marker: OIDCInstallationMarker) throws -> OIDCMatrixResume {
        let lease = try MatrixRefreshLease.acquire(at: refreshLockURL)
        defer { withExtendedLifetime(lease) {} }
        guard let installation = try marker.load(), installation.generation == generation,
              let envelope = try load(), envelope.installationID == installation.id,
              envelope.phase == .ready, envelope.deviceKeys != nil else {
            throw OIDCGrantFailure.reauthenticationRequired
        }
        guard envelope.refreshAttempt == nil || envelope.refreshRetryAt != nil else { throw OIDCGrantFailure.refreshInterrupted }
        let store = RefreshStore(keychain: self, marker: marker, installation: installation, identity: envelope)
        return OIDCMatrixResume(store: store, metadata: metadata,
                                record: Self.grantRecord(envelope),
                                expectedScope: Self.scope(envelope))
    }

    /// Renewal may recover a journaled spend. Only a ready access token can
    /// satisfy a caller's minimum lifetime without a token request.
    public func renewalExpiry(marker: OIDCInstallationMarker) throws -> Date {
        let record = try resumeGrantForRefresh(marker: marker).record
        return record.phase == .ready ? record.expiresAt : .distantPast
    }

    /// Shell and Drive share Matrix's journal and cross-process lease. A 401
    /// only rotates the bearer that actually failed. If another caller (or
    /// the notification extension) wins the lease, read its successor first.
    public func refreshAccessToken(marker: OIDCInstallationMarker, minimumValidity: TimeInterval = 0,
                                   rejecting: MatrixBearerRejection? = nil, using transport: MASHTTP,
                                   preflight: @escaping OIDCGrantRefresh.Preflight = {}) async throws -> String {
        try await pull(marker: marker, bound: nil, combinedOnly: true, minimumValidity: minimumValidity,
                       rejecting: rejecting, using: transport, preflight: preflight)
    }

    /// Bootstrap has no runtime yet and can only renew an expired grant.
    public func refreshForRestore(marker: OIDCInstallationMarker, using transport: MASHTTP) async throws {
        _ = try await pull(marker: marker, bound: nil, combinedOnly: false, minimumValidity: 0,
                           rejecting: nil, using: transport, preflight: {})
    }

    package func pull(marker: OIDCInstallationMarker, bound: MatrixCustodyTicket?, combinedOnly: Bool,
                      minimumValidity: TimeInterval, rejecting: MatrixBearerRejection?, using transport: MASHTTP,
                      validate: @MainActor () throws -> Void = {},
                      refused: (@MainActor (UUID) -> Void)? = nil,
                      preflight: @escaping OIDCGrantRefresh.Preflight) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while true {
            try Task.checkCancellation()
            try validate()
            do {
                let resume = try resumeGrantForRefresh(marker: marker)
                guard !combinedOnly || resume.record.clientID == MASProduction.combinedMatrixClientID else {
                    throw OIDCGrantFailure.reauthenticationRequired
                }
                if let bound {
                    let current = try localTeardownTicket(matching: bound, marker: marker)
                    guard Self.grantRecord(current.envelope) == resume.record else {
                        throw MatrixRefreshFailure.recordChanged
                    }
                }
                let refresh = try OIDCGrantRefresh(resuming: resume)
                refresh.onVerifiedRefusal = refused
                let token = try await refresh.accessToken(now: Date(), minimumValidity: minimumValidity,
                                                          rejecting: rejecting, preflight: preflight) { request in
                    try await transport.refresh(request, metadata: self.metadata)
                }
                try Task.checkCancellation()
                return token
            } catch let failure as MatrixRefreshFailure where
                (failure == .busy || failure == .recordChanged) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    public func readyTicket(matching ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker) throws -> MatrixCustodyTicket {
        let current = try resume(marker: marker)
        try ticket.requireSameIdentity(as: current)
        return current
    }

    /// Returns nil when the retry bearer has already been refused and the
    /// installation needs a fresh sign-in. A usable successor can be reused.
    public func resumeAfterBearerRejection(_ recovery: MatrixBearerRecovery, marker: OIDCInstallationMarker,
                                           using transport: MASHTTP) async throws -> MatrixCustodyTicket? {
        switch recovery {
        case let .refresh(rejected):
            _ = try await refreshAccessToken(marker: marker, rejecting: rejected, using: transport)
            return try resume(marker: marker)
        case let .reuseSuccessor(rejected):
            let ticket = try resume(marker: marker)
            guard ticket.usesCombinedGrant, ticket.session.expiresAt > Date(),
                  !rejected.matches(ticket.session.accessToken) else { return nil }
            return ticket
        }
    }

    public func hasReadyCombinedSuccessor(to previous: MatrixCustodyTicket, marker: OIDCInstallationMarker,
                                          now: Date = Date()) -> Bool {
        guard previous.usesCombinedGrant, let successor = try? resume(marker: marker), successor.usesCombinedGrant else {
            return false
        }
        return successor.session.expiresAt > now && successor.envelope != previous.envelope
    }

    /// Classify a stranded combined envelope even when a journaled refresh
    /// prevents opening a ready session.
    public func containsCombinedGrant(marker: OIDCInstallationMarker) throws -> Bool {
        guard let installation = try marker.load(), let envelope = try load(),
              envelope.installationID == installation.id, envelope.generation == installation.generation else { return false }
        return envelope.session.clientID == MASProduction.combinedMatrixClientID
    }

    package func acquireLocalTeardownLease() throws -> MatrixRefreshLease {
        try MatrixRefreshLease.acquire(at: refreshLockURL)
    }

    /// Local teardown authenticates the installation and device, independent
    /// of token expiry, rotation or a spending journal.
    public func validateLocalTeardown(_ ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker) throws {
        _ = try localTeardownTicket(matching: ticket, marker: marker)
    }

    package func localTeardownTicket(matching ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker) throws -> MatrixCustodyTicket {
        let previous = ticket.envelope
        guard let installation = try marker.load(), installation.id == previous.installationID,
              installation.generation == generation, let current = try load(),
              current.installationID == installation.id else { throw MatrixCustodyFailure.recoveryRequired }
        let result = MatrixCustodyTicket(envelope: current)
        try ticket.requireSameIdentity(as: result)
        return result
    }

    /// Extension authority is restricted to this exact shared Matrix envelope.
    /// No private installation marker or domain/recovery Keychain group is read.
    package func resumeGrantForNotificationRefresh(ticket: MatrixCustodyTicket) throws -> OIDCMatrixResume {
        let lease = try MatrixRefreshLease.acquire(at: refreshLockURL)
        defer { withExtendedLifetime(lease) {} }
        guard let envelope = try load(), envelope == ticket.envelope,
              envelope.phase == .ready, envelope.deviceKeys != nil else { throw MatrixRefreshFailure.recordChanged }
        guard envelope.refreshAttempt == nil else { throw OIDCGrantFailure.refreshInterrupted }
        let installation = OIDCInstallation(id: envelope.installationID, generation: envelope.generation)
        return OIDCMatrixResume(store: RefreshStore(keychain: self, marker: nil, installation: installation, identity: envelope, strictSnapshot: true),
                               metadata: metadata, record: Self.grantRecord(envelope),
                               expectedScope: Self.scope(envelope),
                               cancelOnCallerCancellation: true)
    }

    /// Called only after the SDK has restored the exact session and read actual
    /// local public keys. The caller relinquishes cleanup ownership on the
    /// successful Keychain write, before verifying readback.
    public func commitPrepared(_ ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker,
                               curve25519: String, ed25519: String,
                               onReadyWrite: () -> Void = {}) throws -> MatrixCustodyTicket {
        try recheck(ticket, marker: marker)
        guard ticket.envelope.phase == .prepared,
              ticket.envelope.sdkOAuth != true || ticket.session.expiresAt > Date(),
              MatrixCustodyRecord.validKey(curve25519), MatrixCustodyRecord.validKey(ed25519) else { throw MatrixCustodyFailure.recoveryRequired }
        let old = ticket.envelope
        let ready = MatrixCustodyRecord.Envelope(version: old.version, installationID: old.installationID, generation: old.generation,
            issuer: old.issuer, subject: old.subject, session: old.session, passphrase: old.passphrase,
            phase: .ready, deviceKeys: .init(curve: curve25519, ed: ed25519),
            refreshAttempt: nil, sdkOAuth: old.sdkOAuth, sdkRevocationEndpoint: old.sdkRevocationEndpoint,
            cachedMASMetadata: old.cachedMASMetadata ?? .init(validating: metadata))
        try persist(ready, replacing: true, onWrite: onReadyWrite)
        return MatrixCustodyTicket(envelope: ready)
    }

    /// Revoke a failed preparation only when a fresh read still proves the
    /// exact prepared record. A ready or unreadable record may own the grant.
    public func stillOwnsUncommittedGrant(_ ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker) -> Bool {
        guard ticket.envelope.phase == .prepared else { return false }
        return (try? recheck(ticket, marker: marker)) != nil
    }

    /// Every SDK opening must check the current record, not an old cached ticket.
    /// File-presence and actual-key validation are separate SDK adapter steps.
    public func recheck(_ ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker) throws {
        guard let installation = try marker.load(), installation.id == ticket.envelope.installationID, installation.generation == generation,
              try load() == ticket.envelope else { throw MatrixCustodyFailure.recoveryRequired }
    }

    private func load() throws -> MatrixCustodyRecord.Envelope? {
        let envelope = try MatrixCustodyRecord.load(issuer: metadata.issuer, clientID: clients.matrix, copy: operations.copy)
        guard envelope == nil || envelope?.generation == generation else { throw MatrixCustodyFailure.recoveryRequired }
        return envelope
    }
    private static func scope(_ envelope: MatrixCustodyRecord.Envelope) -> String {
        if envelope.session.clientID == MASProduction.combinedMatrixClientID {
            return MASProduction.combinedScopes(deviceID: envelope.session.deviceID)
        }
        let prefix = envelope.sdkOAuth == true ? "urn:matrix:client:" : "urn:matrix:org.matrix.msc2967.client:"
        return "openid " + prefix + "api:* " + prefix + "device:" + envelope.session.deviceID
    }
    private static func grantRecord(_ envelope: MatrixCustodyRecord.Envelope) -> OIDCStoredGrant {
        OIDCStoredGrant(generation: envelope.generation, issuer: envelope.issuer,
                        clientID: envelope.session.clientID, subject: envelope.subject,
                        accessToken: envelope.session.accessToken,
                        refreshToken: envelope.session.refreshToken,
                        expiresAt: envelope.session.expiresAt,
                        phase: envelope.refreshAttempt == nil ? .ready : .spending,
                        attempt: envelope.refreshAttempt, retryAt: envelope.refreshRetryAt)
    }
    private func saveRefresh(_ record: OIDCStoredGrant,
                             marker: OIDCInstallationMarker?,
                             installation: OIDCInstallation) throws {
        guard try marker.map({ try $0.load() == installation }) ?? true,
              let current = try load(), current.installationID == installation.id,
              current.phase == .ready, current.deviceKeys != nil else {
            throw OIDCGrantFailure.reauthenticationRequired
        }
        let previous = Self.grantRecord(current)
        guard record.generation == previous.generation,
              record.issuer == previous.issuer,
              record.clientID == previous.clientID,
              record.subject == previous.subject else {
            throw OIDCGrantFailure.storageUnavailable
        }
        switch (previous.phase, record.phase) {
        case (.ready, .spending), (.spending, .spending):
            guard record.attempt != nil,
                  record.accessToken == previous.accessToken,
                  record.refreshToken == previous.refreshToken,
                  record.expiresAt == previous.expiresAt else {
                throw OIDCGrantFailure.storageUnavailable
            }
        case (.spending, .ready):
            guard previous.attempt != nil, record.attempt == nil else {
                throw OIDCGrantFailure.storageUnavailable
            }
        default:
            throw OIDCGrantFailure.storageUnavailable
        }
        let session = MatrixStoredSession(userID: current.session.userID,
            deviceID: current.session.deviceID, homeserver: current.session.homeserver,
            clientID: current.session.clientID, accessToken: record.accessToken,
            refreshToken: record.refreshToken, expiresAt: record.expiresAt)
        let updated = MatrixCustodyRecord.Envelope(version: current.version,
            installationID: current.installationID, generation: current.generation,
            issuer: current.issuer, subject: current.subject, session: session,
            passphrase: current.passphrase, phase: current.phase,
            deviceKeys: current.deviceKeys, refreshAttempt: record.attempt, refreshRetryAt: record.retryAt,
            sdkOAuth: current.sdkOAuth, sdkRevocationEndpoint: current.sdkRevocationEndpoint,
            cachedMASMetadata: .init(validating: metadata) ?? current.cachedMASMetadata)
        try persist(updated, replacing: true)
    }
    private func persist(_ envelope: MatrixCustodyRecord.Envelope, replacing: Bool,
                         onWrite: () -> Void = {}) throws {
        try MatrixCustodyRecord.validate(envelope, issuer: metadata.issuer, clientID: clients.matrix)
        guard envelope.generation == generation else { throw MatrixCustodyFailure.recoveryRequired }
        let data: Data
        do { data = try JSONEncoder().encode(envelope) } catch { throw MatrixCustodyFailure.storageUnavailable }
        guard data.count <= 65_536 else { throw MatrixCustodyFailure.storageUnavailable }
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = replacing ? operations.update(match, attributes: attributes)
            : operations.add(match.merging(attributes) { _, new in new })
        guard status == errSecSuccess else { throw MatrixCustodyFailure.storageUnavailable }
        onWrite()
        guard try load() == envelope else { throw MatrixCustodyFailure.storageUnavailable }
    }
    private var match: [String: Any] {
        MatrixCustodyRecord.match
    }
    @MainActor private final class RefreshStore: OIDCGrantStore {
        let keychain: MatrixSessionKeychain
        let marker: OIDCInstallationMarker?
        let installation: OIDCInstallation
        let identity: MatrixCustodyRecord.Envelope
        var expectedEnvelope: MatrixCustodyRecord.Envelope?
        init(keychain: MatrixSessionKeychain, marker: OIDCInstallationMarker?,
             installation: OIDCInstallation, identity: MatrixCustodyRecord.Envelope, strictSnapshot: Bool = false) {
            self.keychain = keychain; self.marker = marker; self.installation = installation
            self.identity = identity
            expectedEnvelope = strictSnapshot ? identity : nil
        }
        func load() throws -> OIDCStoredGrant? {
            guard try marker.map({ try $0.load() == installation }) ?? true,
                  let envelope = try keychain.load(),
                  envelope.installationID == installation.id,
                  envelope.phase == .ready, envelope.deviceKeys != nil else {
                throw OIDCGrantFailure.reauthenticationRequired
            }
            if let expectedEnvelope, envelope != expectedEnvelope { throw MatrixRefreshFailure.recordChanged }
            try MatrixCustodyTicket(envelope: identity).requireSameIdentity(as: .init(envelope: envelope))
            return MatrixSessionKeychain.grantRecord(envelope)
        }
        func acquireRefreshLease() throws -> MatrixRefreshLease? {
            try MatrixRefreshLease.acquire(at: keychain.refreshLockURL)
        }
        func save(_ record: OIDCStoredGrant) throws {
            try keychain.saveRefresh(record, marker: marker, installation: installation)
            if expectedEnvelope != nil {
                guard let updated = try keychain.load() else { throw MatrixRefreshFailure.recordChanged }
                expectedEnvelope = updated
            }
        }
    }
}

/// Not Decodable. A ready ticket proves local Keychain provenance only; the
/// actual SDK must compare its device keys before any encrypted operation.
public struct MatrixCustodyTicket: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    package let envelope: MatrixCustodyRecord.Envelope
    public var session: MatrixStoredSession { envelope.session }
    public var passphrase: String { envelope.passphrase }
    public var generation: UUID { envelope.generation }
    public var isPrepared: Bool { envelope.phase == .prepared }
    public var usesCombinedGrant: Bool { session.clientID == MASProduction.combinedMatrixClientID }
    package init(envelope: MatrixCustodyRecord.Envelope) { self.envelope = envelope }
    package func hasPendingAttempt(_ id: UUID) -> Bool {
        envelope.refreshAttempt == id && envelope.refreshRetryAt == nil
    }

    /// Neither expiry nor a spend journal changes who owns a live client.
    /// This check confers no permission to use a bearer.
    public func requireSameIdentity(as other: Self) throws {
        let a = envelope, b = other.envelope
        guard a.phase == .ready, b.phase == .ready, a.version == b.version,
              a.installationID == b.installationID, a.generation == b.generation,
              a.issuer == b.issuer, a.subject.utf8.elementsEqual(b.subject.utf8),
              session.clientID == other.session.clientID, session.homeserver == other.session.homeserver,
              session.userID == other.session.userID, session.deviceID == other.session.deviceID,
              a.passphrase == b.passphrase, a.deviceKeys != nil, a.deviceKeys == b.deviceKeys,
              a.sdkOAuth == b.sdkOAuth, a.sdkRevocationEndpoint == b.sdkRevocationEndpoint else {
            throw MatrixCustodyFailure.invalidIdentity
        }
    }

    /// Public device keys from this exact ready envelope, before SDK activation.
    /// Prepared first-creation tickets cannot authorize existing-only restore.
    public func requiredDeviceKeys() throws -> (curve25519: String, ed25519: String) {
        guard envelope.phase == .ready, let keys = envelope.deviceKeys else { throw MatrixCustodyFailure.interruptedPreparation }
        return (keys.curve, keys.ed)
    }
    public func verifyDeviceKeys(curve25519: String, ed25519: String) throws {
        guard let keys = envelope.deviceKeys, keys.curve == curve25519, keys.ed == ed25519 else {
            throw MatrixCustodyFailure.recoveryRequired
        }
    }
    public var description: String { "MatrixCustodyTicket(<shared Matrix secrets redacted>)" }
    public var debugDescription: String { description }
}

/// Opaque authority for rotating only the existing Matrix grant.
/// It cannot create or switch the local Matrix identity or SDK store.
@MainActor public struct OIDCMatrixResume: CustomStringConvertible, CustomDebugStringConvertible {
    package let store: any OIDCGrantStore
    package let metadata: MASMetadata
    package let record: OIDCStoredGrant
    package let expectedScope: String
    package let cancelOnCallerCancellation: Bool
    fileprivate init(store: any OIDCGrantStore, metadata: MASMetadata,
                     record: OIDCStoredGrant, expectedScope: String, cancelOnCallerCancellation: Bool = false) {
        self.store = store; self.metadata = metadata; self.record = record
        self.expectedScope = expectedScope
        self.cancelOnCallerCancellation = cancelOnCallerCancellation
    }
    public nonisolated var description: String { "OIDCMatrixResume(<secrets redacted>)" }
    public nonisolated var debugDescription: String { description }
}
