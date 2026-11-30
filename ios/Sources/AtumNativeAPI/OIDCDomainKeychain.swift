import Foundation
import Security

/// Concrete main-private storage, not identity verification. Only the main app
/// has this access group. No recovery/Matrix record is addressed by this type.
@MainActor public final class OIDCDomainKeychain: OIDCGrantStore {
    public static let accessGroup = "7D5FC62RXD.com.atum.mobile"
    static let service = "com.atum.mobile.oidc.domain.v1"
    private let generation: UUID
    private let issuer, clientID, matrixClientID: String
    private let operations: any OIDCKeychainOperations

    public convenience init(generation: UUID, clients: MASPublicClients, metadata: MASMetadata) {
        self.init(generation: generation, clients: clients, metadata: metadata, operations: SystemOIDCKeychain())
    }
    init(generation: UUID, clients: MASPublicClients, metadata: MASMetadata, operations: any OIDCKeychainOperations) {
        self.generation = generation; issuer = metadata.issuer; clientID = clients.domain
        matrixClientID = clients.matrix; self.metadata = metadata; self.operations = operations
    }
    private let metadata: MASMetadata

    /// Fresh-install preflight. A domain grant from any prior installation is
    /// an explicit recovery/sign-out decision; a new browser flow must not be
    /// the first operation that discovers or overwrites it.
    public func requireAbsentForExplicitSignIn() throws {
        var query = match
        query.removeValue(forKey: kSecAttrAccount as String)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        let (status, _) = operations.copy(query)
        guard status == errSecItemNotFound else {
            throw OIDCGrantFailure.reauthenticationRequired
        }
    }

    func requireEmptyForSignIn(installation: OIDCInstallation, clients: MASPublicClients, metadata: MASMetadata) throws {
        guard generation == installation.generation, issuer == metadata.issuer,
              clientID == clients.domain, matrixClientID == clients.matrix,
              try loadEnvelope() == nil else { throw OIDCGrantFailure.reauthenticationRequired }
    }

    public func load() throws -> OIDCStoredGrant? {
        let envelope = try loadEnvelope()
        guard envelope?.revoking != true else { throw OIDCGrantFailure.reauthenticationRequired }
        return envelope?.grant
    }

    /// Sign-out inventories local custody without reading credentials.
    func hasRecordForLocalSignOut() throws -> Bool {
        try !activeItems().isEmpty
    }

    private func activeItems() throws -> [[String: Any]] {
        try StrandedSessionArchive.inventory(.init(service: Self.service, accessGroup: Self.accessGroup),
                                             account: generation.uuidString, operations: operations)
    }

    /// A bound grant in the ordinary storage format belongs to the normal
    /// sign-out transaction. Move everything else out of that transaction's
    /// ready-grant path without decoding or deleting the stored bytes.
    func quarantineUnusableForSignOut(generation expected: UUID) throws {
        guard generation == expected else { throw OIDCGrantFailure.invalidIdentity }
        let items = try activeItems()
        guard !items.isEmpty else { return }
        if items.count == 1, let envelope = try? loadEnvelope(), envelope.binding != nil { return }
        try quarantineActiveGeneration()
    }

    public func quarantineActiveGeneration() throws {
        _ = try StrandedSessionArchive.quarantineDomain(generation: generation, operations: operations)
    }

    private func loadEnvelope() throws -> Envelope? {
        var query = match
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        let (status, result) = operations.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let attributes = result as? [String: Any],
              attributes[kSecAttrService as String] as? String == Self.service,
              attributes[kSecAttrAccount as String] as? String == generation.uuidString,
              attributes[kSecAttrAccessGroup as String] as? String == Self.accessGroup,
              attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              (attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false,
              let data = attributes[kSecValueData as String] as? Data, data.count <= 65_536 else {
            throw OIDCGrantFailure.storageUnavailable
        }
        do {
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.version == 1, envelope.revoking != true || envelope.binding == nil else { throw OIDCGrantFailure.storageUnavailable }
            try validate(envelope.grant)
            if let binding = envelope.binding {
                guard binding.generation == generation, binding.issuer == issuer,
                      binding.subject == envelope.grant.subject, binding.domainClientID == clientID,
                      binding.matrixClientID == matrixClientID else { throw OIDCGrantFailure.storageUnavailable }
            }
            return envelope
        } catch { throw OIDCGrantFailure.storageUnavailable }
    }

    public func save(_ record: OIDCStoredGrant) throws {
        try validate(record)
        let existing = try loadEnvelope()
        guard existing?.revoking != true else { throw OIDCGrantFailure.reauthenticationRequired }
        // Rotation preserves the verified binding; raw storage cannot create,
        // erase or switch its subject/principal/installation provenance.
        guard existing?.binding.map({ $0.subject == record.subject }) ?? true else { throw OIDCGrantFailure.storageUnavailable }
        try persist(Envelope(version: 1, grant: record, binding: existing?.binding), replacing: existing != nil)
    }

    public func bind(_ verified: OIDCAccountBinding, domainGrant: OIDCVerifiedGrant, installation: OIDCInstallation) throws {
        guard let existing = try loadEnvelope(), existing.revoking != true, existing.grant.phase == .ready,
              installation.generation == generation, verified.issuer == issuer,
              verified.matrixClientID == matrixClientID, verified.domainClientID == clientID,
              domainGrant.identity.issuer == issuer, domainGrant.identity.subject == verified.subject,
              domainGrant.identity.audience == clientID,
              domainGrant.response.accessToken == existing.grant.accessToken,
              domainGrant.response.refreshToken == existing.grant.refreshToken,
              verified.subject == existing.grant.subject else { throw OIDCGrantFailure.invalidIdentity }
        let binding = BoundAccount(installationID: installation.id, generation: generation, issuer: verified.issuer,
            subject: verified.subject, principal: verified.principal, matrixClientID: matrixClientID, domainClientID: clientID)
        guard existing.binding == nil || existing.binding == binding else { throw OIDCGrantFailure.invalidIdentity }
        if existing.binding == binding { return }
        try persist(Envelope(version: 1, grant: existing.grant, binding: binding), replacing: true)
    }

    /// Returns local provenance, never a new VerifiedOIDCIdentity. A fresh
    /// install, unbound fixture record or interrupted spend cannot resume.
    public func resume(installation marker: OIDCInstallationMarker) throws -> OIDCDomainResume {
        guard let installation = try marker.load(), installation.generation == generation,
              let envelope = try loadEnvelope(), envelope.revoking != true else {
            throw OIDCGrantFailure.reauthenticationRequired
        }
        guard envelope.grant.phase == .ready else {
            throw OIDCGrantFailure.refreshInterrupted
        }
        guard
              let binding = envelope.binding, binding.installationID == installation.id else {
            throw OIDCGrantFailure.reauthenticationRequired
        }
        let store = ResumeStore(keychain: self, marker: marker, installation: installation, binding: binding)
        return OIDCDomainResume(store: store, metadata: metadata, record: envelope.grant,
            account: OIDCRestoredAccount(issuer: binding.issuer, subject: binding.subject, principal: binding.principal))
    }

    private func persist(_ envelope: Envelope, replacing: Bool) throws {
        let data: Data
        do { data = try JSONEncoder().encode(envelope) }
        catch { throw OIDCGrantFailure.storageUnavailable }
        guard data.count <= 65_536 else { throw OIDCGrantFailure.storageUnavailable }
        // First inspect any existing item. A weak/foreign/malformed record is
        // preserved for recovery, never silently upgraded or overwritten.
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status: OSStatus
        if replacing {
            status = operations.update(match, attributes: attributes)
        } else {
            status = operations.add(match.merging(attributes) { _, value in value })
        }
        // Duplicate/add races or unavailable/locked storage are not retried.
        // No delete-before-replace and no new token released on failed readback.
        guard status == errSecSuccess, try loadEnvelope() == envelope else { throw OIDCGrantFailure.storageUnavailable }
    }

    /// Local removal of this exact domain generation only. Callers own remote
    /// revocation and the separate recovery-key sign-out decision.
    public func remove() throws {
        guard try loadEnvelope()?.revoking != true else { throw OIDCGrantFailure.reauthenticationRequired }
        try deleteRecord()
    }

    /// Move a legacy unbound record before dispatch. A failed acknowledgement
    /// leaves any replayable tokens in the private quarantine namespace.
    public func revokeUnbound(using transport: MASHTTP) async throws {
        if let current = try loadEnvelope() {
            guard current.binding == nil else { throw OIDCGrantFailure.invalidIdentity }
            try quarantineActiveGeneration()
        }
        try await Self.replayQuarantine(using: transport, clients: clientID, metadata: metadata,
                                        generation: generation, operations: operations)
    }

    /// Failed initial installation may observe another attempt's record. Move
    /// an active envelope only when both tokens and the verified subject match.
    func quarantineFailedGrant(_ grant: OIDCStoredGrant) throws -> [String] {
        try validate(grant)
        if let envelope = try? loadEnvelope(), envelope.grant.subject == grant.subject,
           envelope.grant.accessToken == grant.accessToken,
           envelope.grant.refreshToken == grant.refreshToken {
            guard envelope.binding == nil else { return [] }
            return try StrandedSessionArchive.quarantineDomain(generation: generation, operations: operations)
        }
        let account = "\(UUID().uuidString).0.\(generation.uuidString)"
        let envelope = Envelope(version: 1, grant: grant, binding: nil, revoking: true)
        let data = try JSONEncoder().encode(envelope)
        var query = Self.quarantineMatch(account)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = data
        guard operations.add(query) == errSecSuccess else { throw OIDCGrantFailure.storageUnavailable }
        return [account]
    }

    public static func replayQuarantine(using transport: MASHTTP, clients: MASPublicClients,
                                        metadata: MASMetadata) async throws {
        try await replayQuarantine(using: transport, clients: clients.domain, metadata: metadata,
                                   operations: SystemOIDCKeychain())
    }

    func replayFailedGrant(_ labels: [String], using transport: MASHTTP) async throws {
        try await Self.replayQuarantine(using: transport, clients: clientID, metadata: metadata,
                                        generation: generation, labels: labels, operations: operations)
    }

    private static var replaying: Set<String> = []

    private static func replayQuarantine(using transport: MASHTTP, clients: String, metadata: MASMetadata,
                                         generation: UUID? = nil, labels: [String]? = nil,
                                         operations: any OIDCKeychainOperations) async throws {
        let accounts: [String]
        if let labels {
            accounts = labels
        } else {
            accounts = try StrandedSessionArchive.inventory(
                .init(service: StrandedSessionArchive.domainArchiveService, accessGroup: accessGroup),
                operations: operations
            ).compactMap { $0[kSecAttrAccount as String] as? String }
        }
        var firstFailure: (any Error)?
        for account in accounts {
            guard let original = account.split(separator: ".").last,
                  let originalGeneration = UUID(uuidString: String(original)),
                  generation == nil || generation == originalGeneration else { continue }
            do {
                try await replay(account, generation: originalGeneration, clientID: clients, metadata: metadata,
                                 transport: transport, operations: operations)
            } catch MASHTTPFailure.transportUnavailable {
                throw MASHTTPFailure.transportUnavailable
            } catch let failure as MASHTTPFailure {
                if case .rateLimited = failure { throw failure }
                if failure == .cancelled { throw failure }
                if firstFailure == nil { firstFailure = failure }
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        if let firstFailure { throw firstFailure }
    }

    private static func replay(_ account: String, generation: UUID, clientID: String, metadata: MASMetadata,
                               transport: MASHTTP, operations: any OIDCKeychainOperations) async throws {
        guard replaying.insert(account).inserted else { return }
        defer { replaying.remove(account) }
        let match = quarantineMatch(account)
        guard let bytes = try quarantineBytes(match, operations: operations),
              let value = try? JSONDecoder().decode(Envelope.self, from: bytes),
              value.version == 1, value.binding == nil, value.grant.phase == .ready,
              (try? validate(value.grant, generation: generation, issuer: metadata.issuer, clientID: clientID)) != nil else {
            // Bound, malformed or foreign custody stays archived. Never send a
            // handle whose generation, client or provenance cannot be checked.
            return
        }
        try await transport.revokeDomain(value.grant, metadata: metadata)
        guard try quarantineBytes(match, operations: operations) == bytes else {
            throw OIDCGrantFailure.storageUnavailable
        }
        let status = operations.delete(match)
        guard status == errSecSuccess || status == errSecItemNotFound,
              try quarantineBytes(match, operations: operations) == nil else {
            throw OIDCGrantFailure.storageUnavailable
        }
    }

    private static func quarantineBytes(_ match: [String: Any],
                                        operations: any OIDCKeychainOperations) throws -> Data? {
        var query = match
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        let (status, result) = operations.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw OIDCGrantFailure.storageUnavailable }
        guard let attributes = result as? [String: Any],
              attributes[kSecAttrService as String] as? String == StrandedSessionArchive.domainArchiveService,
              attributes[kSecAttrAccount as String] as? String == match[kSecAttrAccount as String] as? String,
              attributes[kSecAttrAccessGroup as String] as? String == accessGroup,
              attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              (attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false,
              let data = attributes[kSecValueData as String] as? Data, data.count <= 65_536 else { return nil }
        return data
    }

    private static func quarantineMatch(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: StrandedSessionArchive.domainArchiveService,
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: accessGroup,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    private func deleteRecord() throws {
        let status = operations.delete(match)
        guard status == errSecSuccess || status == errSecItemNotFound,
              try load() == nil else { throw OIDCGrantFailure.storageUnavailable }
    }

    private var match: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: generation.uuidString,
         kSecAttrAccessGroup as String: Self.accessGroup,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }
    private func validate(_ record: OIDCStoredGrant) throws {
        try Self.validate(record, generation: generation, issuer: issuer, clientID: clientID)
    }

    private static func validate(_ record: OIDCStoredGrant, generation: UUID, issuer: String, clientID: String) throws {
        let safe: (String, Int) -> Bool = { value, maximum in
            (1...maximum).contains(value.utf8.count) && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        guard record.generation == generation, record.issuer == issuer, record.clientID == clientID,
              safe(record.subject, 1024), safe(record.accessToken, 8192), safe(record.refreshToken, 8192),
              !record.accessToken.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
              !record.refreshToken.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains),
              record.expiresAt.timeIntervalSince1970.isFinite, record.expiresAt.timeIntervalSince1970 >= 0,
              record.expiresAt.timeIntervalSince1970 < Double(NativeAPI.maximumInteger),
              (record.phase == .ready) == (record.attempt == nil) else { throw OIDCGrantFailure.storageUnavailable }
    }
    private struct Envelope: Codable, Equatable {
        let version: Int
        let grant: OIDCStoredGrant
        let binding: BoundAccount?
        var revoking: Bool? = nil // Absent in previous v1 records; no migration/write on read.
    }
    private struct BoundAccount: Codable, Equatable {
        let installationID, generation: UUID
        let issuer, subject: String
        let principal: NativeID
        let matrixClientID, domainClientID: String
    }
    @MainActor private final class ResumeStore: OIDCGrantStore {
        let keychain: OIDCDomainKeychain
        let marker: OIDCInstallationMarker
        let installation: OIDCInstallation
        let binding: BoundAccount
        init(keychain: OIDCDomainKeychain, marker: OIDCInstallationMarker, installation: OIDCInstallation, binding: BoundAccount) {
            self.keychain = keychain; self.marker = marker; self.installation = installation; self.binding = binding
        }
        func load() throws -> OIDCStoredGrant? {
            guard try marker.load() == installation, let envelope = try keychain.loadEnvelope(),
                  envelope.revoking != true, envelope.binding == binding else { throw OIDCGrantFailure.reauthenticationRequired }
            return envelope.grant
        }
        func save(_ record: OIDCStoredGrant) throws {
            _ = try load() // Recheck installation/binding for every mutation.
            try keychain.save(record)
        }
    }
}

public struct OIDCRestoredAccount: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let issuer, subject: String
    public let principal: NativeID
    fileprivate init(issuer: String, subject: String, principal: NativeID) { self.issuer = issuer; self.subject = subject; self.principal = principal }
    public var description: String { "OIDCRestoredAccount(<identity redacted>)" }
    public var debugDescription: String { description }
    public func reconcile(_ me: OIDCMe) throws {
        guard me.issuer == issuer, me.subject == subject, me.principal == principal else { throw OIDCFailure.subjectMismatch }
    }
    public func reconcile(matrix: MatrixCustodyTicket) throws {
        guard matrix.envelope.issuer == issuer,
              matrix.envelope.subject == subject else { throw OIDCFailure.subjectMismatch }
    }
}

/// Opaque ticket minted only by the concrete private Keychain after checking
/// verified binding and current sandbox marker. It is not Decodable.
@MainActor public struct OIDCDomainResume: CustomStringConvertible, CustomDebugStringConvertible {
    let store: any OIDCGrantStore
    let metadata: MASMetadata
    let record: OIDCStoredGrant
    public let account: OIDCRestoredAccount
    fileprivate init(store: any OIDCGrantStore, metadata: MASMetadata, record: OIDCStoredGrant, account: OIDCRestoredAccount) {
        self.store = store; self.metadata = metadata; self.record = record; self.account = account
    }
    public nonisolated var description: String { "OIDCDomainResume(<secrets redacted>)" }
    public nonisolated var debugDescription: String { description }
}

// Shared by the native credential stores and the app's recovery receipt store.
// Production uses Apple's APIs. Tests inject operations to exercise queries and failures.
@MainActor public protocol OIDCKeychainOperations {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}
@MainActor public final class SystemOIDCKeychain: OIDCKeychainOperations {
    public init() {}

    public func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    public func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    public func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}
