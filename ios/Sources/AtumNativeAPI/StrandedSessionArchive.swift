import Foundation
import Security

/// W4 E3, coordinator decision 11 (2026-10-11): the way out of a stranded
/// session. A refresh-token spend that never finished, an unfinished
/// preparation, a record from another installation, or records that survived
/// without their installation marker (a reinstall) leave custody refusing for
/// good, and every sign-in preflight refuses while any of it exists. "Đăng nhập
/// lại" moves those records aside, then signs in as a new installation beside
/// them.
///
/// Recovery material is preserved:
/// - each Matrix custody and account-service Keychain item keeps its bytes,
///   access group and protection class; only its service and account change,
///   in one `SecItemUpdate` per item, to an archive service no custody read,
///   sign-in preflight or the notification extension ever queries. An archive
///   label is new each time (the archive's own ID), and a label already taken
///   fails with `errSecDuplicateItem`, changing nothing. The combined grant's
///   tokens leave the archive after durable transfer to the revocation journal;
/// - the installation marker file is renamed into `archived/` in its own
///   folder (not backed up, same file protection);
/// - the Matrix store folder of the old installation is not touched (a new
///   installation gets a new generation and folder). The recovery root moves
///   under its own archive service, with its original bytes and binding.
///
/// The order is Matrix custody, account service, then the marker, so an
/// archive cut short still reads as stranded at the next launch (the marker
/// is there, custody refuses) and "Đăng nhập lại" finishes it: every step
/// moves whatever is still there. Old encrypted history may stay unreadable
/// on the new installation (placeholders; the recovery row in Account).
@MainActor public final class StrandedSessionArchive {
    static let matrixArchiveService = "com.atum.mobile.matrix.custody.archive.v1"
    static let domainArchiveService = "com.atum.mobile.oidc.domain.archive.v1"
    static let recoveryArchiveService = "com.atum.mobile.recovery.root.archive.v1"

    /// What still blocks a fresh sign-in, counted from attributes only (no
    /// secret is read).
    public struct Survivors: Equatable, Sendable {
        public let matrixRecords: Int
        public let domainRecords: Int
        public var isEmpty: Bool { matrixRecords == 0 && domainRecords == 0 }
        public var logCode: String { "m\(matrixRecords)_d\(domainRecords)" }
    }

    /// What one archive moved.
    public struct Receipt: Equatable, Sendable {
        public let matrixRecords: Int
        public let domainRecords: Int
        public let installationMarkers: Int
        public var logCode: String { "m\(matrixRecords)_d\(domainRecords)_i\(installationMarkers)" }
    }

    /// Moves only account/domain records aside so the current Matrix
    /// installation can run a fresh domain authorization. The installation
    /// marker, Matrix custody and encrypted SDK stores are never addressed.
    /// This is the recovery for an unresolved domain refresh spend.
    static func quarantineDomain(generation: UUID?, id: UUID = UUID(),
                                 operations: any OIDCKeychainOperations, pendingRevocation: Bool = false) throws -> [String] {
        let account = generation?.uuidString
        let labels = try relabel(domain, to: domainArchiveService, id: id, account: account,
                                 operations: operations, pendingRevocation: pendingRevocation)
        guard try inventory(domain, account: account, operations: operations).isEmpty else {
            throw OIDCGrantFailure.storageUnavailable
        }
        return labels
    }

    public func archiveDomain(id: UUID = UUID(), revocations: OIDCRevocationJournal? = nil) throws -> Int {
        let labels = try Self.quarantineDomain(generation: nil, id: id, operations: operations,
                                               pendingRevocation: revocations != nil)
        if let revocations { try? collectRevocations(using: revocations) }
        return labels.count
    }

    private let marker: OIDCInstallationMarker
    private let operations: any OIDCKeychainOperations
    private let refreshLockURL: URL?

    public convenience init(marker: OIDCInstallationMarker) {
        self.init(marker: marker, operations: SystemOIDCKeychain())
    }
    init(marker: OIDCInstallationMarker, operations: any OIDCKeychainOperations, refreshLockURL: URL? = nil) {
        self.marker = marker; self.operations = operations
        self.refreshLockURL = refreshLockURL
    }

    /// The Matrix custody and account-service records a sign-in preflight
    /// would refuse (`MatrixSessionReader.requireAbsent`,
    /// `OIDCDomainKeychain.requireAbsentForExplicitSignIn`). Throws
    /// `storageUnavailable` when the Keychain cannot be read just now.
    public func survivors() throws -> Survivors {
        Survivors(matrixRecords: try Self.inventory(Self.matrix, operations: operations).count,
                  domainRecords: try Self.inventory(Self.domain, operations: operations).count)
    }

    /// A validated recovery root can survive independently of sign-in. The
    /// default still inventories orphaned keys for an explicit recovery audit.
    public func requiresRecovery(allowRetainedRecovery: Bool = false) throws -> Bool {
        if marker.hasActiveInstallationFile() { return true }
        if try !survivors().isEmpty { return true }
        if allowRetainedRecovery,
           (try? MatrixRecoveryKeychain(operations: operations).hasRetainedInput(excluding: nil)) == true {
            return false
        }
        return try !Self.inventory(Self.recovery, operations: operations).isEmpty
    }

    /// A ready Matrix envelope binds local approval keys to the installation
    /// even when the server is offline, a bearer was refused, or refresh is
    /// journaled. An orphan or unfinished grant cannot name a cleanup owner.
    public func phoneApprovalIdentity(installation: OIDCInstallation) throws -> (owner: String, deviceID: String)? {
        guard try marker.load() == installation else { throw MatrixCustodyFailure.recoveryRequired }
        guard let envelope = try MatrixCustodyRecord.loadExactForCleanup(copy: operations.copy), envelope.phase == .ready,
            envelope.installationID == installation.id, envelope.generation == installation.generation else { return nil }
        return (envelope.session.userID, envelope.session.deviceID)
    }

    /// Moves every Matrix custody and account-service record and the
    /// installation marker aside (see the type's notes), then checks that
    /// nothing is left to block a fresh sign-in. Throws `storageUnavailable`
    /// on any Keychain or file failure; what already moved stays moved, and
    /// nothing is ever lost.
    public func archive(id: UUID = UUID(), revocations: OIDCRevocationJournal? = nil,
                        expectedInstallation: OIDCInstallation? = nil) throws -> Receipt {
        let hasMatrix = try !Self.inventory(Self.matrix, operations: operations).isEmpty
        let lease = try hasMatrix && revocations != nil ? MatrixRefreshLease.acquire(at: refreshLockURL) : nil
        defer { withExtendedLifetime(lease) {} }
        let installation = try? marker.load()
        if let expectedInstallation, installation != expectedInstallation {
            throw MatrixCustodyFailure.recoveryRequired
        }
        let retainRecovery = (try? MatrixRecoveryKeychain(operations: operations)
            .hasRetainedInput(excluding: installation)) == true
        let matrix = try hasMatrix ? Self.relabel(Self.matrix, to: Self.matrixArchiveService, id: id,
                                                 operations: operations, pendingRevocation: revocations != nil).count : 0
        let domain = try Self.quarantineDomain(generation: nil, id: id, operations: operations,
                                               pendingRevocation: revocations != nil).count
        if !retainRecovery {
            _ = try Self.relabel(Self.recovery, to: Self.recoveryArchiveService, id: id,
                                 operations: operations)
        }
        let markers = try marker.archiveForSignInAgain(id: id) ? 1 : 0
        guard try !requiresRecovery(allowRetainedRecovery: retainRecovery) else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        if let revocations { try? collectRevocations(using: revocations) }
        return Receipt(matrixRecords: matrix, domainRecords: domain, installationMarkers: markers)
    }

    static let pendingPrefix = "pending-revocation."
    static let transferredPrefix = "revocation-transferred."

    /// The label survives a process exit between the local move and journal
    /// transfer. Historical archives have no cleanup authorization flag.
    public func collectRevocations(using journal: OIDCRevocationJournal) throws {
        try Self.collectRevocations(using: journal, operations: operations)
    }

    static func collectRevocations(using journal: OIDCRevocationJournal, operations: any OIDCKeychainOperations,
                                   domainGeneration: UUID? = nil) throws {
        for (location, isMatrix) in [
            (Location(service: Self.matrixArchiveService, accessGroup: Self.matrix.accessGroup), true),
            (Location(service: Self.domainArchiveService, accessGroup: Self.domain.accessGroup), false)
        ] {
            if isMatrix, domainGeneration != nil { continue }
            for item in try Self.inventory(location, operations: operations) {
                guard let account = item[kSecAttrAccount as String] as? String,
                      account.hasPrefix(Self.pendingPrefix) else { continue }
                let newAccount = String(account.dropFirst(Self.pendingPrefix.count))
                if let domainGeneration, !newAccount.hasSuffix("." + domainGeneration.uuidString) { continue }
                let exact = Self.exactQuery(location, account: account, attributes: item)
                let scrubbed = try collectGrant(exact, from: item, archivedAccount: newAccount, matrix: isMatrix,
                                               using: journal, operations: operations)
                var attributes: [String: Any] = [kSecAttrAccount as String: transferredPrefix + newAccount]
                attributes[kSecValueData as String] = scrubbed
                guard operations.update(exact, attributes: attributes) == errSecSuccess else {
                    throw MatrixCustodyFailure.storageUnavailable
                }
            }
        }
    }

    private static func collectGrant(_ exact: [String: Any], from attributes: [String: Any], archivedAccount: String,
                              matrix: Bool, using journal: OIDCRevocationJournal,
                              operations: any OIDCKeychainOperations) throws -> Data? {
        let expectedProtection = matrix ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let source = archivedAccount.split(separator: ".", maxSplits: 2).last.map(String.init)
        let generation = source.flatMap(UUID.init(uuidString:))
        guard (attributes[kSecAttrSynchronizable as String] as? Bool ?? false) == false,
              attributes[kSecAttrAccessible as String] as? String == expectedProtection as String,
              matrix ? source == MatrixCustodyRecord.account : generation != nil else {
            journal.recordUnknownCustody()
            return nil
        }
        var read = exact
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        read[kSecReturnData as String] = true
        let (status, result) = operations.copy(read)
        guard status == errSecSuccess, let data = result as? Data else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        guard let grant = try? OIDCRevocationGrant.fromCustody(data, matrix: matrix, generation: generation) else {
            journal.recordUnknownCustody()
            return nil
        }
        try journal.enqueue(grant)
        guard matrix, grant.clientID == MASProduction.combinedMatrixClientID else { return nil }
        // Retain the encrypted store's passphrase and identity information
        // while removing the broad bearer and its refresh credential.
        guard var archive = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var session = archive["session"] as? [String: Any] else {
            throw MatrixCustodyFailure.storageUnavailable
        }
        session.removeValue(forKey: "accessToken")
        session.removeValue(forKey: "refreshToken")
        archive["session"] = session
        return try JSONSerialization.data(withJSONObject: archive)
    }

    struct Location { let service, accessGroup: String }
    private static let matrix = Location(service: MatrixCustodyRecord.service,
                                         accessGroup: MatrixCustodyRecord.accessGroup)
    private static let domain = Location(service: OIDCDomainKeychain.service,
                                         accessGroup: OIDCDomainKeychain.accessGroup)
    private static let recovery = Location(service: MatrixRecoveryKeychain.service,
                                           accessGroup: MatrixRecoveryKeychain.accessGroup)

    /// Shared base generic-password query preserving exact service, access
    /// group, account, synchronizable and Data Protection Keychain attributes.
    private static func baseQuery(_ location: Location, account: String?, synchronizable: Any) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: location.service,
            kSecAttrAccessGroup as String: location.accessGroup,
            kSecAttrSynchronizable as String: synchronizable,
            kSecUseDataProtectionKeychain as String: true,
        ]
        query[kSecAttrAccount as String] = account
        return query
    }

    /// Every item under the service, whatever its account (legacy UUID
    /// accounts included) and synchronization: the same breadth as the
    /// custody inventories.
    static func inventory(_ location: Location, account: String? = nil,
                          operations: any OIDCKeychainOperations) throws -> [[String: Any]] {
        var query = baseQuery(location, account: account, synchronizable: kSecAttrSynchronizableAny)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        let (status, result) = operations.copy(query)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw MatrixCustodyFailure.storageUnavailable }
        if let items = result as? [[String: Any]] { return items }
        if let item = result as? [String: Any] { return [item] }
        throw MatrixCustodyFailure.storageUnavailable
    }

    /// One `SecItemUpdate` per item, addressed exactly (its account and
    /// synchronization), changing only its service and account.
    private static func exactQuery(_ location: Location, account: String, attributes: [String: Any]) -> [String: Any] {
        baseQuery(location, account: account,
                  synchronizable: attributes[kSecAttrSynchronizable as String] as? Bool ?? false)
    }

    private static func relabel(_ location: Location, to archiveService: String, id: UUID,
                                account: String? = nil,
                                operations: any OIDCKeychainOperations,
                                pendingRevocation: Bool = false) throws -> [String] {
        let items = try inventory(location, account: account, operations: operations)
        var labels = [String]()
        for (index, item) in items.enumerated() {
            guard let account = item[kSecAttrAccount as String] as? String else {
                throw MatrixCustodyFailure.storageUnavailable
            }
            let exact = exactQuery(location, account: account, attributes: item)
            let prefix = pendingRevocation ? pendingPrefix : ""
            let label = "\(prefix)\(id.uuidString).\(index).\(account)"
            let status = operations.update(exact, attributes: [kSecAttrService as String: archiveService,
                                                               kSecAttrAccount as String: label])
            guard status == errSecSuccess else { throw MatrixCustodyFailure.storageUnavailable }
            labels.append(label)
        }
        return labels
    }
}

#if DEBUG
extension StrandedSessionArchive {
    /// An isolated status fixture for the real AppRoot sign-out action.
    /// The marker moves on disk. No product Keychain item is accessible here.
    public static func makeStatusFixture() throws -> (OIDCInstallationMarker, MatrixRecoveryKeychain, StrandedSessionArchive) {
        let directory = URL.temporaryDirectory.appendingPathComponent("atum-status-" + UUID().uuidString)
        let marker = OIDCInstallationMarker(testDirectory: directory)
        _ = try marker.createForExplicitSignIn(generation: UUID())
        let keychain = EmptyStatusKeychain()
        return (marker, MatrixRecoveryKeychain(operations: keychain),
                StrandedSessionArchive(marker: marker, operations: keychain))
    }
}

@MainActor private final class EmptyStatusKeychain: OIDCKeychainOperations {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) { (errSecItemNotFound, nil) }
    func add(_ attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
    func delete(_ query: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
}
#endif
