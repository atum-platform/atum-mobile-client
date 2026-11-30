import AtumNativeAPI
import Foundation
import MatrixRustSDK
import Security

/// The main app is the sole OAuth exchange owner. The extensions continue to
/// consume only admitted Matrix custody from their existing shared access group.
@MainActor final class MatrixSDKExchangeStore {
    static let service = "com.atum.mobile.matrix.oauth-exchange.v1"

    struct Pending: Codable, CustomDebugStringConvertible {
        let installationID: UUID
        let generation: UUID
        let attemptID: UUID
        private let authorizationCode, pkceVerifier, redirectURI, clientID, tokenEndpoint, deviceID: String
        private let authorizationStartedAtMs, lastPreparedAtMs: UInt64

        init(_ exchange: OAuthPendingExchange, installation: OIDCInstallation, attemptID: UUID) {
            installationID = installation.id
            generation = installation.generation
            self.attemptID = attemptID
            authorizationCode = exchange.authorizationCode
            pkceVerifier = exchange.pkceVerifier
            redirectURI = exchange.redirectUri
            clientID = exchange.clientId
            tokenEndpoint = exchange.tokenEndpoint
            deviceID = exchange.deviceId
            authorizationStartedAtMs = exchange.authorizationStartedAtMs
            lastPreparedAtMs = exchange.lastPreparedAtMs
        }

        var exchange: OAuthPendingExchange {
            OAuthPendingExchange(attemptId: attemptID.uuidString, authorizationCode: authorizationCode,
                pkceVerifier: pkceVerifier, redirectUri: redirectURI, clientId: clientID,
                tokenEndpoint: tokenEndpoint, deviceId: deviceID, authorizationStartedAtMs: authorizationStartedAtMs,
                lastPreparedAtMs: lastPreparedAtMs)
        }

        func belongs(to installation: OIDCInstallation) -> Bool {
            installationID == installation.id && generation == installation.generation
        }

        var debugDescription: String { "MatrixSDKExchangeStore.Pending(<credentials redacted>)" }
    }

    private let operations: any OIDCKeychainOperations

    init(operations: any OIDCKeychainOperations = SystemOIDCKeychain()) {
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
            throw OAuthError.CustodyFailed
        }
        return pending
    }

    func save(_ exchange: OAuthPendingExchange, attemptID: UUID, installation: OIDCInstallation) throws {
        let current = try pending()
        if let current {
            guard current.attemptID == attemptID, current.belongs(to: installation) else {
                throw OAuthError.CustodyFailed
            }
        }
        let data = try JSONEncoder().encode(Pending(exchange, installation: installation, attemptID: attemptID))
        guard data.count <= 65_536 else { throw OAuthError.CustodyFailed }
        let value = [kSecValueData as String: data]
        let status: OSStatus
        if current == nil {
            var item = query.merging(value) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = operations.add(item)
        } else {
            status = operations.update(query, attributes: value)
        }
        guard status == errSecSuccess, try read() == data else { throw OAuthError.CustodyFailed }
    }

    func clear(attemptID: UUID, installation: OIDCInstallation) throws {
        guard let pending = try pending() else { return }
        guard pending.attemptID == attemptID, pending.belongs(to: installation) else {
            throw OAuthError.CustodyFailed
        }
        try discard()
    }

    /// Explicit local sign-out can leave even an unreadable or corrupt attempt.
    func discard() throws {
        let status = operations.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound, try read() == nil else {
            throw OAuthError.CustodyFailed
        }
    }

    private func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, value) = operations.copy(request)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw OAuthError.CustodyFailed }
        return data
    }
}
