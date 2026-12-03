import Foundation
import Security
import XCTest
@testable import AtumNativeAPI

final class OIDCRevocationTests: XCTestCase {
    @MainActor final class Keychain: OIDCKeychainOperations {
        var items: [[String: Any]] = []
        var failJournalAdd = false
        var onUpdate: (() -> Void)?

        var grants: [OIDCRevocationGrant] {
            items.compactMap {
                guard $0[kSecAttrService as String] as? String == OIDCRevocationJournal.service,
                      let data = $0[kSecValueData as String] as? Data else { return nil }
                return try? JSONDecoder().decode(OIDCRevocationGrant.self, from: data)
            }
        }

        private func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
            [kSecAttrAccount, kSecAttrService, kSecAttrAccessGroup].allSatisfy { key in
                let expected = query[key as String] as? String
                return expected == nil || item[key as String] as? String == expected
            }
        }

        func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
            let results = items.filter { matches($0, query) }
            guard let first = results.first else { return (errSecItemNotFound, nil) }
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                return (errSecSuccess, results as CFArray)
            }
            if query[kSecReturnAttributes as String] as? Bool == true {
                return (errSecSuccess, first as CFDictionary)
            }
            return (errSecSuccess, first[kSecValueData as String] as? Data as CFTypeRef?)
        }

        func add(_ attributes: [String: Any]) -> OSStatus {
            if failJournalAdd && attributes[kSecAttrService as String] as? String == OIDCRevocationJournal.service {
                return errSecInteractionNotAllowed
            }
            items.append(attributes)
            return errSecSuccess
        }

        func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
            guard let index = items.firstIndex(where: { matches($0, query) }) else { return errSecItemNotFound }
            items[index].merge(attributes) { _, new in new }
            onUpdate?()
            return errSecSuccess
        }

        func delete(_ query: [String: Any]) -> OSStatus {
            items.removeAll { matches($0, query) }
            return errSecSuccess
        }
    }

    private let transport = MASHTTP(protocols: [MASProtocol.self])
    private func metadata() throws -> MASMetadata {
        let url = "https://auth.atum.test/"
        return try MASMetadata.decode(JSONSerialization.data(withJSONObject: [
            "issuer": MASProduction.issuer, "authorization_endpoint": url + "authorize",
            "token_endpoint": url + "token", "jwks_uri": url + "keys", "revocation_endpoint": url + "revoke",
            "id_token_signing_alg_values_supported": ["ES256"], "code_challenge_methods_supported": ["S256"],
        ]), expectedIssuer: MASProduction.issuer)
    }

    override func tearDown() { MASProtocol.state.reset(); super.tearDown() }

    private func sdkMetadata() throws -> MASMetadata {
        let issuer = try XCTUnwrap(URL(string: MASProduction.issuer))
        let endpoint = issuer.appendingPathComponent("fixture-revoke")
        return MASMetadata(issuer: issuer.absoluteString, authorizationEndpoint: issuer.appendingPathComponent("authorize"),
            tokenEndpoint: issuer.appendingPathComponent("token"), jwksURI: issuer.appendingPathComponent("keys"),
            revocationEndpoint: endpoint, signingAlgorithms: ["ES256"])
    }

    @MainActor func testSDKCleanupSurvivesRelaunchAndRefusesChangedRevocationEndpoint() async throws {
        let metadata = try sdkMetadata(), endpoint = metadata.revocationEndpoint
        let clients = try MASProduction.clients()
        let storage = Keychain()
        let original = OIDCRevocationJournal(operations: storage)
        try original.stageSDKGrant(attempt: UUID(), installation: OIDCInstallation(id: UUID(), generation: UUID()),
                                   accessToken: "fixture-access", refreshToken: "fixture-refresh", clients: clients, metadata: metadata)
        MASProtocol.state.handler = { _ in .init(headers: [:]) }
        await original.drain(using: transport, metadata: metadata)
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        XCTAssertEqual(storage.grants.count, 1)

        let reopened = OIDCRevocationJournal(operations: storage)
        try reopened.reconcileSDKGrants()
        let changedMetadata = try self.metadata()
        await reopened.drain(using: transport, metadata: changedMetadata)
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        XCTAssertTrue(try reopened.hasPendingRevocations())
        await reopened.drain(using: transport, metadata: metadata)
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [endpoint, endpoint])
        XCTAssertFalse(try reopened.hasPendingRevocations())
    }

    @MainActor func testOldGrantCanDrainWhileReplacementAdmissionAndPendingExchangeStayFenced() throws {
        let journal = OIDCRevocationJournal(operations: Keychain())
        let clients = try MASProduction.clients(), metadata = try sdkMetadata()
        let replacement = UUID(), unresolved = UUID()
        let old = UUID(), active = UUID(), otherGeneration = UUID()
        for (attempt, generation) in [(old, UUID()), (active, replacement), (unresolved, otherGeneration)] {
            try journal.stageSDKGrant(attempt: attempt, generation: generation, accessToken: "fixture-access",
                                      refreshToken: "fixture-refresh", clients: clients, metadata: metadata)
        }
        try journal.reconcileSDKGrants(excluding: [unresolved], admittingGeneration: replacement)
        XCTAssertTrue(try journal.hasPendingRevocations())
        XCTAssertTrue(try journal.hasStagedSDKGrant(attempt: active, generation: replacement, clientID: clients.matrix))
        XCTAssertTrue(try journal.hasStagedSDKGrant(attempt: unresolved, generation: otherGeneration, clientID: clients.matrix))
    }

    @MainActor func testOnlineRevokesBothGrantsAndClearsJournal() async throws {
        let metadata = try metadata(), clients = try MASProduction.clients()
        let storage = Keychain(), journal = OIDCRevocationJournal(operations: storage)
        for client in [clients.matrix, clients.domain] {
            let grant = OIDCRevocationGrant(issuer: metadata.issuer, clientID: client,
                                           refreshToken: "fixture-refresh", accessToken: "fixture-access")
            try journal.enqueue(grant)
            try journal.enqueue(grant)
        }
        XCTAssertEqual(storage.grants.count, 2)
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.url, metadata.revocationEndpoint)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return .init(headers: [:])
        }
        await journal.drain(using: transport, metadata: metadata)
        XCTAssertEqual(MASProtocol.state.requests.count, 4)
        XCTAssertTrue(storage.grants.isEmpty)
    }

    @MainActor func testOfflineAndPartialFailureOnlyReplayUnacknowledgedToken() async throws {
        let metadata = try metadata(), client = try MASProduction.clients().domain
        let storage = Keychain(), journal = OIDCRevocationJournal(operations: storage)
        let grant = OIDCRevocationGrant(issuer: metadata.issuer, clientID: client,
                                       refreshToken: "fixture-refresh", accessToken: "fixture-access")
        try journal.enqueue(grant)
        MASProtocol.state.handler = { _ in .init(error: URLError(.notConnectedToInternet)) }
        await journal.drain(using: transport, metadata: metadata)
        XCTAssertEqual(storage.grants, [grant])

        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in
            .init(status: MASProtocol.state.requests.count == 1 ? 503 : 200, headers: [:])
        }
        await OIDCRevocationJournal(operations: storage).drain(using: transport, metadata: metadata)
        XCTAssertEqual(MASProtocol.state.requests.count, 2)
        XCTAssertEqual(storage.grants.first?.refreshToken, grant.refreshToken)
        XCTAssertNil(storage.grants.first?.accessToken)

        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in .init(headers: [:]) }
        await OIDCRevocationJournal(operations: storage).drain(using: transport, metadata: metadata)
        XCTAssertEqual(MASProtocol.state.requests.count, 1)
        XCTAssertTrue(storage.grants.isEmpty)
    }

    @MainActor func testDrainTakesAnotherSnapshotWhenSignOutQueuesWorkMidPass() async throws {
        let metadata = try metadata(), client = try MASProduction.clients().matrix
        let storage = Keychain(), journal = OIDCRevocationJournal(operations: storage)
        let signOutJournal = OIDCRevocationJournal(operations: storage)
        let first = OIDCRevocationGrant(issuer: metadata.issuer, clientID: client,
                                       refreshToken: "fixture-first-refresh", accessToken: "fixture-first-access")
        let later = OIDCRevocationGrant(issuer: metadata.issuer, clientID: client,
                                       refreshToken: "fixture-later-refresh", accessToken: "fixture-later-access")
        try journal.enqueue(first)
        storage.onUpdate = {
            storage.onUpdate = nil
            do { try signOutJournal.enqueue(later) }
            catch { return XCTFail("Sign-out could not queue the grant") }
            XCTAssertTrue(journal.requestFollowUpDrain())
        }
        MASProtocol.state.handler = { _ in .init(headers: [:]) }

        await journal.drain(using: transport, metadata: metadata)

        XCTAssertEqual(MASProtocol.state.requests.count, 4)
        XCTAssertTrue(storage.grants.isEmpty)
    }

    @MainActor func testAmbiguousRotationRecoversSuccessorOnlyForRevocation() async throws {
        let metadata = try metadata(), client = try MASProduction.clients().matrix
        let storage = Keychain(), journal = OIDCRevocationJournal(operations: storage)
        try journal.enqueue(OIDCRevocationGrant(OIDCStoredGrant(
            generation: UUID(), issuer: metadata.issuer, clientID: client, subject: "fixture-subject",
            accessToken: "old-access", refreshToken: "old-refresh", expiresAt: Date(),
            phase: .spending, attempt: UUID(), retryAt: Date().addingTimeInterval(-1)
        )))
        let response = Data(#"{"access_token":"new-access","refresh_token":"new-refresh","token_type":"Bearer","expires_in":120}"#.utf8)
        MASProtocol.state.handler = { request in
            request.url == metadata.tokenEndpoint ? .json(response) : .init(status: 503, headers: [:])
        }
        await journal.drain(using: transport, metadata: metadata)
        XCTAssertEqual(MASProtocol.state.requests.map(\.url),
                       [metadata.tokenEndpoint, metadata.revocationEndpoint, metadata.revocationEndpoint])
        XCTAssertEqual(storage.grants.first?.refreshToken, "new-refresh")
        XCTAssertEqual(storage.grants.first?.accessToken, "new-access")
        XCTAssertEqual(storage.grants.first?.uncertainRotation, false)
        XCTAssertNil(storage.grants.first?.recoverAt)
    }

    @MainActor func testLocalSignOutCommitsOfflineAndRetainsExactGrantsUntilRelaunch() async throws {
        let metadata = try metadata(), clients = try MASProduction.clients()
        let storage = Keychain(), journal = OIDCRevocationJournal(operations: storage)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = OIDCInstallationMarker(directory: directory.appendingPathComponent("marker"))
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let directories = MatrixStoreDirectory(root: directory.appendingPathComponent("stores"))
        let paths = try directories.createPrepared(generation: installation.generation)
        for name in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
            try Data([1]).write(to: paths.data.appendingPathComponent(name))
        }

        let expiresAt = Date().addingTimeInterval(-1)
        let matrix = MatrixStoredSession(userID: "@synthetic:example.invalid", deviceID: "FIXTURE",
            homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clients.matrix,
            accessToken: "fixture-matrix-access", refreshToken: "fixture-matrix-refresh", expiresAt: expiresAt)
        let keys = String(Data(repeating: 7, count: 32).base64EncodedString().dropLast())
        var envelope = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id,
            generation: installation.generation, issuer: metadata.issuer, subject: "synthetic-subject",
            session: matrix, passphrase: Data(repeating: 3, count: 32).base64EncodedString(),
            phase: .ready, deviceKeys: .init(curve: keys, ed: keys))
        let runtimeTicket = MatrixCustodyTicket(envelope: envelope)
        envelope.refreshAttempt = UUID()
        envelope.refreshRetryAt = Date().addingTimeInterval(60)
        storage.items = [MatrixCustodyRecord.match.merging([
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(envelope),
        ]) { _, new in new }]
        let sessionStore = MatrixSessionKeychain(generation: installation.generation, clients: clients, metadata: metadata,
            operations: storage, refreshLockURL: directory.appendingPathComponent("refresh.lock"))
        let domainStore = OIDCDomainKeychain(generation: installation.generation, clients: clients,
                                            metadata: metadata, operations: storage)
        try domainStore.save(OIDCStoredGrant(generation: installation.generation, issuer: metadata.issuer,
            clientID: clients.domain, subject: "synthetic-subject", accessToken: "fixture-domain-access",
            refreshToken: "fixture-domain-refresh", expiresAt: expiresAt, phase: .ready, attempt: nil))
        XCTAssertEqual(try sessionStore.renewalExpiry(marker: marker), .distantPast)
        XCTAssertThrowsError(try sessionStore.resume(marker: marker))
        let coordinator = LocalSignOutCoordinator(marker: marker, directories: directories, keychain: storage,
            journalDirectory: directory.appendingPathComponent("signout"), revocations: journal)

        storage.failJournalAdd = true
        let first = try coordinator.signOut(installation: installation, session: runtimeTicket, sessionStore: sessionStore,
            domainStore: domainStore, recoveryStore: MatrixRecoveryKeychain(operations: storage), confirmedRecoverySaved: false)
        XCTAssertTrue(first.purgePending)
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        XCTAssertNil(try marker.load())
        XCTAssertNil(try domainStore.load())
        XCTAssertTrue(storage.grants.isEmpty)

        storage.failJournalAdd = false
        XCTAssertEqual(try coordinator.resumePending()?.purgePending, false)
        XCTAssertEqual(Set(storage.grants.compactMap(\.refreshToken)), [matrix.refreshToken, "fixture-domain-refresh"])
        let matrixCleanup = try XCTUnwrap(storage.grants.first { $0.clientID == clients.matrix })
        XCTAssertEqual(matrixCleanup.recoverAt, envelope.refreshRetryAt)
        XCTAssertTrue(matrixCleanup.uncertainRotation)
    }

    @MainActor func testArchiveFlagSurvivesFailureToTransferGrant() throws {
        let metadata = try metadata(), clients = try MASProduction.clients()
        let storage = Keychain(), journal = OIDCRevocationJournal(operations: storage)
        let generation = UUID()
        let domain = OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata, operations: storage)
        let grant = OIDCStoredGrant(generation: generation, issuer: metadata.issuer, clientID: clients.domain,
            subject: "synthetic-subject", accessToken: "fixture-access", refreshToken: "fixture-refresh",
            expiresAt: Date(), phase: .ready, attempt: nil)
        try domain.save(grant)
        let archive = StrandedSessionArchive(marker: OIDCInstallationMarker(), operations: storage)
        storage.failJournalAdd = true
        XCTAssertEqual(try archive.archiveDomain(revocations: journal), 1)
        XCTAssertNil(try domain.load())
        XCTAssertTrue(storage.grants.isEmpty)

        storage.failJournalAdd = false
        try archive.collectRevocations(using: journal)
        try archive.collectRevocations(using: journal)
        XCTAssertEqual(storage.grants, [OIDCRevocationGrant(grant)])
        XCTAssertEqual(storage.items.filter {
            $0[kSecAttrService as String] as? String == StrandedSessionArchive.domainArchiveService
        }.count, 1)
    }
}
