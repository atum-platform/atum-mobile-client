import Foundation
import Security

/// Copy-only and synchronous: usable from SDK callbacks and a fresh notification
/// process. No write/delete/refresh operation or private credential group exists
/// on this interface. Never chooses an identity from a push payload or a scan.
public struct MatrixSessionReader: Sendable {
    private let issuer, clientID: String
    private let operations: any MatrixKeychainReading
    public init(clients: MASPublicClients, metadata: MASMetadata) {
        self.init(clients: clients, metadata: metadata, operations: SystemMatrixKeychainReader())
    }
    package init(clients: MASPublicClients, metadata: MASMetadata, operations: any MatrixKeychainReading) {
        self.init(issuer: metadata.issuer, clientID: clients.matrix, operations: operations)
    }
    /// Notification processes need only the deployed public issuer/client ID,
    /// not OIDC discovery or any domain credential. Uses the same record validation.
    public static func notificationReader() throws -> Self {
        Self(issuer: MASProduction.issuer, clientID: try MASProduction.clients().matrix,
             operations: SystemMatrixKeychainReader())
    }
    private init(issuer: String, clientID: String, operations: any MatrixKeychainReading) {
        self.issuer = issuer; self.clientID = clientID; self.operations = operations
    }
    /// Preflight for an explicit first sign-in. Absence is the only accepted
    /// state; a ready, prepared, malformed, legacy or coexisting record is a
    /// recovery decision and is never overwritten by a new browser grant.
    public func requireAbsent() throws {
        guard try MatrixCustodyRecord.load(issuer: issuer, clientID: clientID, copy: operations.copy) == nil else {
            throw MatrixCustodyFailure.recoveryRequired
        }
    }
    public func loadCurrent(now: Date = Date()) throws -> MatrixCustodyTicket {
        let ticket: MatrixCustodyTicket
        do { ticket = try loadForRefresh() }
        catch OIDCGrantFailure.refreshInterrupted { throw MatrixCustodyFailure.refreshRequired }
        let envelope = ticket.envelope
        guard now.timeIntervalSince1970.isFinite, now.timeIntervalSince1970 >= 0 else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        guard now < envelope.session.expiresAt else { throw MatrixCustodyFailure.expired }
        return MatrixCustodyTicket(envelope: envelope)
    }
    package func loadForRefresh() throws -> MatrixCustodyTicket {
        guard let envelope = try MatrixCustodyRecord.load(issuer: issuer, clientID: clientID, copy: operations.copy) else {
            throw MatrixCustodyFailure.recoveryRequired
        }
        guard envelope.phase == .ready else { throw MatrixCustodyFailure.interruptedPreparation }
        guard envelope.refreshAttempt == nil else { throw OIDCGrantFailure.refreshInterrupted }
        return MatrixCustodyTicket(envelope: envelope)
    }
    public func recheck(_ ticket: MatrixCustodyTicket, now: Date = Date()) throws {
        guard try loadCurrent(now: now).envelope == ticket.envelope else { throw MatrixRefreshFailure.recordChanged }
    }
}

package protocol MatrixKeychainReading: Sendable {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
}
private struct SystemMatrixKeychainReader: MatrixKeychainReading {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) { AtumKeychainStore.copyMatching(query) }
}

/// Shared codec, not authority: only the authenticated main writer can prepare
/// or promote a record. Fixed account selection is deployed before first use;
/// UUID-account survivors from earlier development are refused, never migrated.
package enum MatrixCustodyRecord {
    package static let accessGroup = "7D5FC62RXD.com.atum.mobile.matrix"
    package static let service = "com.atum.mobile.matrix.custody.v1"
    package static let account = "active-v1"
    package static var match: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrAccessGroup as String: accessGroup,
         kSecAttrSynchronizable as String: false, kSecUseDataProtectionKeychain as String: true]
    }
    package static func load(issuer: String, clientID: String, copy: ([String: Any]) -> (OSStatus, CFTypeRef?)) throws -> Envelope? {
        // Attributes-only presence check refuses legacy/coexisting survivors.
        // This inventory never selects an account or reads a legacy secret.
        var inventory = match
        inventory.removeValue(forKey: kSecAttrAccount as String)
        inventory[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        inventory[kSecMatchLimit as String] = kSecMatchLimitAll
        inventory[kSecReturnAttributes as String] = true
        inventory[kSecReturnData as String] = false
        let (presence, items) = copy(inventory)
        if presence == errSecItemNotFound { return nil }
        if presence == errSecInteractionNotAllowed { throw MatrixRefreshFailure.keychainLocked }
        guard presence == errSecSuccess, let attributes = items as? [[String: Any]] else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        guard attributes.count == 1, (try? validateAttributes(attributes[0])) != nil else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        guard let envelope = try loadExact(issuer: issuer, clientID: clientID, forCleanup: false, copy: copy) else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        return envelope
    }

    /// Reads only the fixed, device-only account for local teardown. Legacy
    /// neighbors cannot hide its cleanup identity or provide one themselves.
    package static func loadExactForCleanup(copy: ([String: Any]) -> (OSStatus, CFTypeRef?)) throws -> Envelope? {
        try loadExact(issuer: MASProduction.issuer, clientID: MASProduction.matrixClientID,
                      forCleanup: true, copy: copy)
    }

    private static func loadExact(issuer: String, clientID: String, forCleanup: Bool,
                                  copy: ([String: Any]) -> (OSStatus, CFTypeRef?)) throws -> Envelope? {
        var query = match
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true; query[kSecReturnData as String] = true
        let (status, value) = copy(query)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed { throw MatrixRefreshFailure.keychainLocked }
        guard status == errSecSuccess else { throw MatrixCustodyFailure.storageUnavailable }
        do {
            guard let item = value as? [String: Any],
                  let data = item[kSecValueData as String] as? Data, data.count <= 65_536 else {
                throw MatrixCustodyFailure.storageUnavailable
            }
            try validateAttributes(item)
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            try validate(envelope, issuer: issuer, clientID: clientID)
            return envelope
        } catch {
            if forCleanup { return nil }
            throw MatrixCustodyFailure.storageUnavailable
        }
    }
    private static func validateAttributes(_ attributes: [String: Any]) throws {
        let synchronizable = attributes[kSecAttrSynchronizable as String]
        guard attributes[kSecAttrAccessGroup as String] as? String == accessGroup,
              attributes[kSecAttrService as String] as? String == service,
              attributes[kSecAttrAccount as String] as? String == account,
              attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
              synchronizable == nil || (synchronizable as? Bool == false) else {
            throw MatrixCustodyFailure.storageUnavailable
        }
    }
    package static func validate(_ e: Envelope, issuer: String, clientID: String) throws {
        func safe(_ value: String, _ max: Int) -> Bool {
            !value.isEmpty && value.utf8.count <= max && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        let combined = e.session.clientID == MASProduction.combinedMatrixClientID
        // An archive may turn off new combined sign-ins while a valid
        // combined installation still needs to refresh, resume and sign out.
        let permittedClient = e.session.clientID == clientID || (clientID == MASProduction.matrixClientID && combined)
        guard e.version == 1, e.issuer == issuer, permittedClient, safe(e.subject, 1024),
              !combined || (issuer == MASProduction.issuer && e.sdkOAuth == true && e.sdkRevocationEndpoint != nil),
              e.session.homeserver == MatrixAuthenticatedDevice.homeserver,
              e.session.userID.hasPrefix("@"), e.session.userID.dropFirst().contains(":"), safe(e.session.userID, 1024),
              !e.session.userID.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
              e.session.deviceID.range(of: "\\A[A-Za-z0-9._-]{1,255}\\z", options: .regularExpression) != nil,
              e.session.clientID.range(of: "\\A[0-9A-HJKMNP-TV-Z]{26}\\z", options: .regularExpression) != nil,
              [e.session.accessToken, e.session.refreshToken].allSatisfy({ safe($0, 8192) && !$0.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains) }),
              e.session.expiresAt.timeIntervalSince1970.isFinite, e.session.expiresAt.timeIntervalSince1970 >= 0,
              e.session.expiresAt.timeIntervalSince1970 < Double(NativeAPI.maximumInteger),
              Data(base64Encoded: e.passphrase)?.count == 32,
              (e.phase == .prepared) == (e.deviceKeys == nil),
              e.phase == .ready || e.refreshAttempt == nil,
              e.refreshRetryAt.map({ e.refreshAttempt != nil && $0.timeIntervalSince1970.isFinite }) ?? true,
              e.sdkRevocationEndpoint.map({ e.sdkOAuth == true && MASMetadata.isHTTPS($0) && $0.query == nil &&
                  $0.host == URL(string: issuer)?.host && $0.port == nil }) ?? true,
              e.cachedMASMetadata.map({ $0.isValid(expectedIssuer: issuer) }) ?? true,
              e.deviceKeys.map({ validKey($0.curve) && validKey($0.ed) }) ?? true else {
            throw MatrixCustodyFailure.storageUnavailable
        }
    }
    package static func validKey(_ key: String) -> Bool {
        key.utf8.count == 43 && Data(base64Encoded: key + "=")?.count == 32
    }
    package enum Phase: String, Codable, Sendable { case prepared, ready }
    package struct DeviceKeys: Codable, Equatable, Sendable {
        package let curve, ed: String
        package init(curve: String, ed: String) { self.curve = curve; self.ed = ed }
    }
    package struct CachedMASMetadata: Codable, Equatable, Sendable {
        package let issuer: String
        package let authorizationEndpoint: URL
        package let tokenEndpoint: URL
        package let jwksURI: URL
        package let revocationEndpoint: URL
        package let signingAlgorithms: [String]

        package init(issuer: String, authorizationEndpoint: URL, tokenEndpoint: URL,
                     jwksURI: URL, revocationEndpoint: URL, signingAlgorithms: [String]) {
            self.issuer = issuer
            self.authorizationEndpoint = authorizationEndpoint
            self.tokenEndpoint = tokenEndpoint
            self.jwksURI = jwksURI
            self.revocationEndpoint = revocationEndpoint
            self.signingAlgorithms = signingAlgorithms
        }

        package init?(validating metadata: MASMetadata) {
            let candidate = Self(
                issuer: metadata.issuer,
                authorizationEndpoint: metadata.authorizationEndpoint,
                tokenEndpoint: metadata.tokenEndpoint,
                jwksURI: metadata.jwksURI,
                revocationEndpoint: metadata.revocationEndpoint,
                signingAlgorithms: metadata.signingAlgorithms.sorted()
            )
            guard candidate.isValid(expectedIssuer: metadata.issuer) else { return nil }
            self = candidate
        }

        package func isValid(expectedIssuer: String) -> Bool {
            guard issuer == expectedIssuer,
                  let issuerURL = URL(string: issuer),
                  MASMetadata.isHTTPS(issuerURL), issuerURL.query == nil, issuerURL.port == nil,
                  !signingAlgorithms.isEmpty, signingAlgorithms.count <= 32,
                  signingAlgorithms.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 64 }) else {
                return false
            }
            return [authorizationEndpoint, tokenEndpoint, jwksURI, revocationEndpoint].allSatisfy {
                MASMetadata.isHTTPS($0) && $0.query == nil && $0.host == issuerURL.host && $0.port == nil
            }
        }

        package func masMetadata(expectedIssuer: String) -> MASMetadata? {
            guard isValid(expectedIssuer: expectedIssuer) else { return nil }
            return MASMetadata(
                issuer: issuer,
                authorizationEndpoint: authorizationEndpoint,
                tokenEndpoint: tokenEndpoint,
                jwksURI: jwksURI,
                revocationEndpoint: revocationEndpoint,
                signingAlgorithms: Set(signingAlgorithms)
            )
        }
    }
    package struct Envelope: Codable, Equatable, Sendable {
        package let version: Int
        package let installationID, generation: UUID
        package let issuer, subject: String
        package let session: MatrixStoredSession
        package let passphrase: String
        package let phase: Phase
        package let deviceKeys: DeviceKeys?
        package var refreshAttempt: UUID? = nil
        package var refreshRetryAt: Date? = nil
        package var sdkOAuth: Bool? = nil
        package var sdkRevocationEndpoint: URL? = nil
        package var cachedMASMetadata: CachedMASMetadata? = nil
        package init(version: Int, installationID: UUID, generation: UUID, issuer: String, subject: String,
                     session: MatrixStoredSession, passphrase: String, phase: Phase, deviceKeys: DeviceKeys?,
                     refreshAttempt: UUID? = nil, refreshRetryAt: Date? = nil, sdkOAuth: Bool? = nil,
                     sdkRevocationEndpoint: URL? = nil, cachedMASMetadata: CachedMASMetadata? = nil) {
            self.version = version
            self.installationID = installationID
            self.generation = generation
            self.issuer = issuer
            self.subject = subject
            self.session = session
            self.passphrase = passphrase
            self.phase = phase
            self.deviceKeys = deviceKeys
            self.refreshAttempt = refreshAttempt
            self.refreshRetryAt = refreshRetryAt
            self.sdkOAuth = sdkOAuth
            self.sdkRevocationEndpoint = sdkRevocationEndpoint
            self.cachedMASMetadata = cachedMASMetadata
        }
    }
}
