import Foundation
import Security
import os

/// A cleanup-only snapshot. It cannot mint a session or authorize API reads.
public struct OIDCRevocationGrant: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let issuer, clientID: String
    var refreshToken, accessToken: String?
    var uncertainRotation: Bool
    var recoverAt: Date?
    var sdkRevocationEndpoint: URL?
    // A staged pair is fenced from the ordinary revocation drain until the
    // app has reconciled its installation's Matrix custody.
    var sdkAdmissionGeneration: UUID?

    init(issuer: String, clientID: String, refreshToken: String?, accessToken: String?) {
        self.issuer = issuer
        self.clientID = clientID
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        uncertainRotation = false
    }

    public init(delivery: MASCodeDelivery) {
        self.init(issuer: delivery.grant.identity.issuer, clientID: delivery.grant.identity.audience,
                  refreshToken: delivery.grant.refreshToken, accessToken: delivery.grant.response.accessToken)
    }

    init(sdkMatrixAccessToken: String, refreshToken: String?, clients: MASPublicClients, metadata: MASMetadata) {
        self.init(issuer: metadata.issuer, clientID: clients.matrix,
                  refreshToken: refreshToken, accessToken: sdkMatrixAccessToken)
        sdkRevocationEndpoint = metadata.revocationEndpoint
    }

    init(_ record: OIDCStoredGrant) {
        self.init(issuer: record.issuer, clientID: record.clientID,
                  refreshToken: record.refreshToken, accessToken: record.accessToken)
        uncertainRotation = record.phase == .spending
        recoverAt = record.retryAt
    }

    init(matrix envelope: MatrixCustodyRecord.Envelope) {
        self.init(issuer: envelope.issuer, clientID: envelope.session.clientID,
                  refreshToken: envelope.session.refreshToken, accessToken: envelope.session.accessToken)
        uncertainRotation = envelope.refreshAttempt != nil
        recoverAt = envelope.refreshRetryAt
        sdkRevocationEndpoint = envelope.sdkRevocationEndpoint
    }

    public var description: String { "OIDCRevocationGrant(<secrets redacted>)" }
    public var debugDescription: String { description }

    func validate() throws {
        guard clientID.range(of: "\\A[0-9A-HJKMNP-TV-Z]{26}\\z", options: .regularExpression) != nil,
              [accessToken, refreshToken].compactMap({ $0 }).allSatisfy({
                  (1...8192).contains($0.utf8.count) && !$0.unicodeScalars.contains {
                      CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
                  }
              }),
              recoverAt.map({ uncertainRotation && refreshToken != nil && $0.timeIntervalSince1970.isFinite }) ?? true,
              sdkRevocationEndpoint.map({ MASMetadata.isHTTPS($0) && $0.query == nil &&
                  $0.host == URL(string: issuer)?.host && $0.port == nil }) ?? true,
              sdkAdmissionGeneration == nil || (accessToken != nil && sdkRevocationEndpoint != nil) else {
            throw OIDCGrantFailure.invalidResponse
        }
    }

    /// Reads a grant from exact local custody only. The caller controls the
    /// service/account being read, and only production grants go to MAS.
    static func fromCustody(_ data: Data, matrix: Bool, generation: UUID? = nil) throws -> Self {
        let clients = try MASProduction.clients()
        guard data.count <= 65_536 else { throw OIDCGrantFailure.storageUnavailable }
        let result: Self
        if matrix {
            let envelope = try JSONDecoder().decode(MatrixCustodyRecord.Envelope.self, from: data)
            try MatrixCustodyRecord.validate(envelope, issuer: MASProduction.issuer, clientID: clients.matrix)
            guard generation == nil || generation == envelope.generation else { throw OIDCGrantFailure.invalidIdentity }
            result = Self(matrix: envelope)
        } else {
            let envelope = try JSONDecoder().decode(OIDCDomainKeychain.Envelope.self, from: data)
            guard envelope.version == 1, envelope.grant.issuer == MASProduction.issuer,
                  envelope.grant.clientID == clients.domain,
                  generation == nil || generation == envelope.grant.generation else {
                throw OIDCGrantFailure.invalidIdentity
            }
            result = Self(envelope.grant)
        }
        try result.validate()
        return result
    }
}

/// Offline revocation uses a main-private, ThisDeviceOnly Keychain journal.
/// Each acknowledgement is checkpointed so failure of one POST doesn't
/// prevent the other, and relaunch only replays unfinished work.
@MainActor public final class OIDCRevocationJournal {
    static let service = "com.atum.mobile.oidc.revocation.v1"
    private let operations: any OIDCKeychainOperations
    private var drainingIssuer: String?
    private var drainAgain = false
    private static let log = Logger(subsystem: "com.atum.mobile", category: "session")

    public convenience init() { self.init(operations: SystemOIDCKeychain()) }
    init(operations: any OIDCKeychainOperations) { self.operations = operations }

    func recordUnknownCustody() {
        Self.log.notice("atum.auth revocation=archived_grant_unconfirmed")
    }

    public func enqueue(_ grant: OIDCRevocationGrant) throws {
        try grant.validate()
        let statuses = try entries()
        if statuses.contains(where: { $0.grant == grant }) { return }
        _ = try insert(grant, id: UUID())
        if drainingIssuer == grant.issuer { drainAgain = true }
    }

    /// Called by the SDK before it installs the pair. Save in the main app's
    /// private Keychain and require an exact read of the bytes just written.
    public func stageSDKGrant(attempt: UUID, installation: OIDCInstallation, accessToken: String, refreshToken: String?,
                              clients: MASPublicClients, metadata: MASMetadata) throws {
        try stageSDKGrant(attempt: attempt, generation: installation.generation, accessToken: accessToken,
                          refreshToken: refreshToken, clients: clients, metadata: metadata)
    }

    /// Archived exchange recovery stages against the original generation.
    public func stageSDKGrant(attempt: UUID, generation: UUID, accessToken: String, refreshToken: String?,
                              clients: MASPublicClients, metadata: MASMetadata) throws {
        var grant = OIDCRevocationGrant(sdkMatrixAccessToken: accessToken, refreshToken: refreshToken,
                                        clients: clients, metadata: metadata)
        grant.sdkAdmissionGeneration = generation
        try grant.validate()
        let data = try insert(grant, id: attempt)
        let read = exact(attempt).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) {
            _, value in value
        }
        let (status, result) = operations.copy(read)
        guard status == errSecSuccess, result as? Data == data else { throw OIDCGrantFailure.storageUnavailable }
    }

    /// A known pair must take precedence over replay, including after a
    /// crash between a successful stage write and clearing its exchange.
    public func containsSDKAttempt(_ attempt: UUID) throws -> Bool {
        let query = exact(attempt).merging([kSecReturnAttributes as String: true]) { _, new in new }
        let (status, _) = operations.copy(query)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw OIDCGrantFailure.storageUnavailable }
        return true
    }

    public func hasStagedSDKGrant(attempt: UUID, generation: UUID, clientID: String) throws -> Bool {
        let request = exact(attempt).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) {
            _, new in new
        }
        let (status, result) = operations.copy(request)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess, let data = result as? Data, data.count <= 65_536,
              let grant = try? JSONDecoder().decode(OIDCRevocationGrant.self, from: data),
              (try? grant.validate()) != nil, grant.issuer == MASProduction.issuer,
              grant.clientID == clientID, grant.sdkAdmissionGeneration == generation else {
            throw OIDCGrantFailure.storageUnavailable
        }
        return true
    }

    /// Keep unresolved exchanges and the installation currently admitting a
    /// session fenced. A ready envelope must hold the exact pair to retire it.
    public func reconcileSDKGrants(excluding unresolvedAttempts: Set<UUID> = [], admittingGeneration: UUID? = nil) throws {
        for (id, grant) in try entries() where !unresolvedAttempts.contains(id) {
            guard let generation = grant.sdkAdmissionGeneration, generation != admittingGeneration else { continue }
            let combined = grant.issuer == MASProduction.issuer && grant.clientID == MASProduction.combinedMatrixClientID
            let envelope = try MatrixCustodyRecord.load(issuer: grant.issuer,
                clientID: combined ? MASProduction.matrixClientID : grant.clientID, copy: operations.copy)
            if let envelope, envelope.generation == generation, envelope.phase == .ready {
                guard envelope.session.clientID == grant.clientID, envelope.sdkOAuth == true,
                      envelope.sdkRevocationEndpoint == grant.sdkRevocationEndpoint,
                      envelope.session.accessToken == grant.accessToken,
                      envelope.session.refreshToken == grant.refreshToken else { continue }
                let status = operations.delete(exact(id))
                guard status == errSecSuccess || status == errSecItemNotFound else {
                    throw OIDCGrantFailure.storageUnavailable
                }
            } else {
                var pending = grant
                pending.sdkAdmissionGeneration = nil
                try checkpoint(id, pending)
                if drainingIssuer == pending.issuer { drainAgain = true }
            }
        }
    }

    private func insert(_ grant: OIDCRevocationGrant, id: UUID) throws -> Data {
        let data = try JSONEncoder().encode(grant)
        let record = query.merging([kSecAttrAccount as String: id.uuidString,
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                    kSecValueData as String: data]) { _, value in value }
        guard operations.add(record) == errSecSuccess else { throw OIDCGrantFailure.storageUnavailable }
        return data
    }

    /// Sign-in failures can send directly if the cleanup journal itself is
    /// unavailable. Use an independent task so caller cancellation can't skip cleanup.
    public func cleanUp(_ grant: OIDCRevocationGrant, metadata: MASMetadata, using transport: MASHTTP) async {
        do {
            try enqueue(grant)
            Self.log.notice("atum.auth revocation=queued")
        } catch {
            await Task {
                do {
                    try await transport.revoke(grant, metadata: metadata)
                    Self.log.notice("atum.auth revocation=acknowledged")
                } catch {
                    Self.log.error("atum.auth revocation=undelivered")
                }
            }.value
            return
        }
        Task { await drain(using: transport, metadata: metadata) }
    }

    public func hasPendingRevocations() throws -> Bool {
        try entries().contains { $0.grant.sdkAdmissionGeneration == nil }
    }

    /// Local sign-out can write through another instance of this journal.
    /// The running drain must take a new snapshot after such a write.
    @discardableResult
    public func requestFollowUpDrain() -> Bool {
        guard drainingIssuer != nil else { return false }
        drainAgain = true
        return true
    }

    public func drain(using transport: MASHTTP, metadata: MASMetadata) async {
        guard drainingIssuer == nil else { return }
        drainingIssuer = metadata.issuer
        defer { drainingIssuer = nil }
        repeat {
            drainAgain = false
            do {
                for (id, grant) in try entries() where grant.issuer == metadata.issuer && grant.sdkAdmissionGeneration == nil {
                    do { try await deliver(id, grant: grant, metadata: metadata, using: transport) }
                    catch { Self.log.notice("atum.auth revocation=pending") }
                }
            } catch {
                Self.log.error("atum.auth revocation=journal_unavailable")
            }
        } while drainAgain
    }

    private func deliver(_ id: UUID, grant: OIDCRevocationGrant, metadata: MASMetadata, using transport: MASHTTP) async throws {
        var remaining = grant
        if let recoverAt = grant.recoverAt, let token = grant.refreshToken, metadata.issuer == MASProduction.issuer {
            guard recoverAt <= Date() else { throw OIDCGrantFailure.refreshInterrupted }
            let request = OIDCGrantRefresh.request(metadata: metadata, clientID: grant.clientID, token: token)
            do {
                // The response is used only at the same issuer's revoke endpoint.
                let successor = try await transport.refreshForRevocation(request, metadata: metadata)
                remaining.refreshToken = successor.refreshToken ?? token
                remaining.accessToken = successor.accessToken
                remaining.uncertainRotation = false
            } catch let failure as OIDCRefreshFailure where failure.refusesGrant {
                // Old tokens may now acknowledge as unknown. Keep that
                // separate from confirmation of a known successor.
            } catch let failure as OIDCRefreshFailure {
                remaining.recoverAt = Date().addingTimeInterval(Double(max(30, failure.retryAfterSeconds ?? 0)))
                try checkpoint(id, remaining)
                throw failure
            }
            remaining.recoverAt = nil
            try checkpoint(id, remaining)
        }
        for kind in MASHTTP.RevocationKind.allCases {
            guard let token = kind == .refresh ? remaining.refreshToken : remaining.accessToken else { continue }
            do { try await transport.revoke(token, kind: kind, grant: remaining, metadata: metadata) }
            catch { continue }
            if kind == .refresh { remaining.refreshToken = nil }
            else { remaining.accessToken = nil }
            try checkpoint(id, remaining)
        }
        guard remaining.refreshToken == nil, remaining.accessToken == nil else {
            throw OIDCGrantFailure.refreshInterrupted
        }
        let status = operations.delete(exact(id))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw OIDCGrantFailure.storageUnavailable
        }
        if remaining.uncertainRotation {
            Self.log.notice("atum.auth revocation=known_tokens_acknowledged_rotation_unconfirmed")
        } else {
            Self.log.notice("atum.auth revocation=acknowledged")
        }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccessGroup as String: OIDCDomainKeychain.accessGroup, kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    private func exact(_ id: UUID) -> [String: Any] {
        query.merging([kSecAttrAccount as String: id.uuidString]) { _, value in value }
    }

    private func checkpoint(_ id: UUID, _ grant: OIDCRevocationGrant) throws {
        guard try operations.update(exact(id), attributes: [kSecValueData as String: JSONEncoder().encode(grant)])
                == errSecSuccess else { throw OIDCGrantFailure.storageUnavailable }
    }

    private func entries() throws -> [(id: UUID, grant: OIDCRevocationGrant)] {
        let all = query.merging([kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true,
                                 kSecReturnData as String: true]) { _, value in value }
        let (status, value) = operations.copy(all)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = value as? [[String: Any]] else {
            throw OIDCGrantFailure.storageUnavailable
        }
        return items.compactMap { item in
            guard let account = item[kSecAttrAccount as String] as? String, let id = UUID(uuidString: account),
                  item[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
                  let data = item[kSecValueData as String] as? Data, data.count <= 65_536,
                  let grant = try? JSONDecoder().decode(OIDCRevocationGrant.self, from: data),
                  (try? grant.validate()) != nil else {
                Self.log.error("atum.auth revocation=journal_record_unreadable")
                return nil
            }
            return (id, grant)
        }
    }
}

extension MASHTTP {
    @MainActor func exchange(_ callback: OIDCAcceptedCallback, metadata: MASMetadata,
                             onIssued: ((OIDCRevocationGrant) -> Void)?) async throws -> MASCodeDelivery {
        try await exchangeCore(callback, metadata: metadata) { response in
            onIssued?(OIDCRevocationGrant(issuer: metadata.issuer, clientID: callback.flow.clientID,
                                         refreshToken: response.refreshToken, accessToken: response.accessToken))
        }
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
        _ = try await sendAcknowledgement(request)
    }
}
