import AtumNativeAPI
import Foundation
import Security

/// The main app is the sole OAuth exchange owner. The extensions continue to
/// consume only admitted Matrix custody from their existing shared access group.
@MainActor final class MatrixSDKExchangeStore {
    static let service = "com.atum.mobile.matrix.oauth-exchange.v1"

    struct Pending: Codable, CustomDebugStringConvertible {
        let installationID: UUID
        let generation: UUID
        let attemptID: UUID
        let authorizationCode, pkceVerifier, redirectURI, clientID, tokenEndpoint, deviceID: String
        let authorizationStartedAtMs, lastPreparedAtMs: UInt64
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

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: "pending", kSecAttrAccessGroup as String: OIDCDomainKeychain.accessGroup,
         kSecAttrSynchronizable as String: false, kSecUseDataProtectionKeychain as String: true]
    }

    func pending() throws -> Pending? {
        guard let data = try read() else { return nil }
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
        guard status == errSecSuccess, try read() == data else { throw MatrixCustodyFailure.storageUnavailable }
    }

    func clear(attemptID: UUID, installation: OIDCInstallation) throws {
        guard let pending = try pending() else { return }
        guard pending.attemptID == attemptID, pending.belongs(to: installation) else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        try discard()
    }

    /// Explicit local sign-out can leave even an unreadable or corrupt attempt.
    func discard() throws {
        let status = operations.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound, try read() == nil else {
            throw MatrixCustodyFailure.storageUnavailable
        }
    }

    private func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, value) = operations.copy(request)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw MatrixCustodyFailure.storageUnavailable }
        return data
    }
}
