import AtumNativeAPI
import Foundation
import Security

/// The main app is the sole OAuth exchange owner. The extensions continue to
/// consume only admitted Matrix custody from their existing shared access group.
@MainActor final class MatrixSDKExchangeStore {
    static let service = MobileRealm.current.custodyName("com.atum.mobile.matrix.oauth-exchange.v1")
    static let archiveService = MobileRealm.current.custodyName("com.atum.mobile.matrix.oauth-exchange.archive.v1")

    struct Pending: Codable, CustomDebugStringConvertible {
        let installationID: UUID
        let generation: UUID
        let attemptID: UUID
        let authorizationCode, pkceVerifier, redirectURI, clientID, tokenEndpoint, deviceID: String
        let authorizationStartedAtMs: UInt64
        var lastPreparedAtMs: UInt64
        private let cleanupOnly: Bool?

        init(installation: OIDCInstallation, attemptID: UUID, authorizationCode: String, pkceVerifier: String,
             redirectURI: String, clientID: String, tokenEndpoint: String, deviceID: String,
             authorizationStartedAtMs: UInt64, lastPreparedAtMs: UInt64, cleanupOnly: Bool) {
            installationID = installation.id
            generation = installation.generation
            self.attemptID = attemptID
            self.authorizationCode = authorizationCode
            self.pkceVerifier = pkceVerifier
            self.redirectURI = redirectURI
            self.clientID = clientID
            self.tokenEndpoint = tokenEndpoint
            self.deviceID = deviceID
            self.authorizationStartedAtMs = authorizationStartedAtMs
            self.lastPreparedAtMs = lastPreparedAtMs
            self.cleanupOnly = cleanupOnly
        }

        /// Older combined records contain no nonce and can only recover cleanup custody.
        var requiresCleanupOnly: Bool {
            cleanupOnly == true || clientID == MASProduction.combinedMatrixClientID
        }

        func belongs(to installation: OIDCInstallation) -> Bool {
            installationID == installation.id && generation == installation.generation
        }

        var debugDescription: String { "MatrixSDKExchangeStore.Pending(<credentials redacted>)" }
    }

    private let operations: any OIDCKeychainOperations

    convenience init() {
        self.init(operations: SystemOIDCKeychain())
    }

    init(operations: any OIDCKeychainOperations) {
        self.operations = operations
    }

    private var query: [String: Any] { query(service: Self.service, account: "pending") }

    private func query(service: String, account: String? = nil) -> [String: Any] {
        var attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccessGroup as String: OIDCDomainKeychain.accessGroup,
            kSecAttrSynchronizable as String: false, kSecUseDataProtectionKeychain as String: true
        ]
        attributes[kSecAttrAccount as String] = account
        return attributes
    }

    private func archiveQuery(_ attemptID: UUID) -> [String: Any] {
        query(service: Self.archiveService, account: attemptID.uuidString)
    }

    func pending() throws -> Pending? {
        try pending(in: query)
    }

    private func pending(in query: [String: Any]) throws -> Pending? {
        guard let data = try read(query) else { return nil }
        guard data.count <= 65_536, let pending = try? JSONDecoder().decode(Pending.self, from: data) else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        return pending
    }

    func save(_ exchange: Pending, installation: OIDCInstallation) throws {
        guard exchange.belongs(to: installation) else { throw MatrixCustodyFailure.storageUnavailable }
        let current = try pending()
        if let current {
            guard current.attemptID == exchange.attemptID, current.belongs(to: installation),
                  current.clientID == exchange.clientID,
                  !current.requiresCleanupOnly || exchange.requiresCleanupOnly else {
                throw MatrixCustodyFailure.storageUnavailable
            }
        }
        let data = try JSONEncoder().encode(exchange)
        guard data.count <= 65_536 else { throw MatrixCustodyFailure.storageUnavailable }
        let value = [kSecValueData as String: data]
        let status: OSStatus
        if current == nil {
            var item = query.merging(value) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = operations.add(item)
        } else {
            status = operations.update(query, attributes: value)
        }
        guard status == errSecSuccess, try read(query) == data else { throw MatrixCustodyFailure.storageUnavailable }
    }

    func clear(attemptID: UUID, installation: OIDCInstallation) throws {
        guard let pending = try pending() else { return }
        guard pending.attemptID == attemptID, pending.belongs(to: installation) else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        try delete(query)
    }

    /// Called after the active installation has been archived. Relabel the
    /// unresolved combined record in one update, preserving its original
    /// provenance and protection. The active slot is then free for sign-in.
    func finishSignOut(revocations: OIDCRevocationJournal?) throws {
        guard let data = try read(query) else { return }
        guard data.count <= 65_536, let exchange = try? JSONDecoder().decode(Pending.self, from: data),
              exchange.clientID == MASProduction.combinedMatrixClientID else {
            try delete(query)
            return
        }
        if (try? hasStagedPair(for: exchange, in: revocations)) == true {
            try delete(query)
            return
        }
        let attributes = [kSecAttrService as String: Self.archiveService,
                          kSecAttrAccount as String: exchange.attemptID.uuidString]
        guard operations.update(query, attributes: attributes) == errSecSuccess,
              try read(archiveQuery(exchange.attemptID)) == data, try read(query) == nil else {
            throw MatrixCustodyFailure.storageUnavailable
        }
    }

    func archivedAttempts() throws -> Set<UUID> {
        let request = query(service: Self.archiveService).merging([
            kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true
        ]) { _, new in new }
        let (status, value) = operations.copy(request)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = value as? [[String: Any]] else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        return Set(items.compactMap { ($0[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:)) })
    }

    func archived(_ attemptID: UUID) throws -> Pending? {
        guard let record = try pending(in: archiveQuery(attemptID)) else { return nil }
        guard record.attemptID == attemptID, record.clientID == MASProduction.combinedMatrixClientID else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        return record
    }

    func rearmArchived(_ record: Pending, lastPreparedAtMs: UInt64) throws {
        var updated = record
        updated.lastPreparedAtMs = lastPreparedAtMs
        let data = try JSONEncoder().encode(updated)
        let query = archiveQuery(record.attemptID)
        guard operations.update(query, attributes: [kSecValueData as String: data]) == errSecSuccess,
              try read(query) == data else { throw MatrixCustodyFailure.storageUnavailable }
    }

    /// A nil SDK journal callback is insufficient evidence on its own.
    func clearArchivedIfStaged(_ record: Pending, journal: OIDCRevocationJournal) throws -> Bool {
        guard try hasStagedPair(for: record, in: journal) else { return false }
        try delete(archiveQuery(record.attemptID))
        return true
    }

    func hasStagedPair(for record: Pending, in journal: OIDCRevocationJournal?) throws -> Bool {
        try journal?.hasStagedSDKGrant(attempt: record.attemptID, generation: record.generation,
                                      clientID: record.clientID) == true
    }

    private func delete(_ query: [String: Any]) throws {
        let status = operations.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound, try read(query) == nil else {
            throw MatrixCustodyFailure.storageUnavailable
        }
    }

    private func read(_ query: [String: Any]) throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, value) = operations.copy(request)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw MatrixCustodyFailure.storageUnavailable }
        return data
    }
}
