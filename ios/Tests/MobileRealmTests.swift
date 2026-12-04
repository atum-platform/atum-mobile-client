@testable import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

enum MobileRealmFixture {
    static let proofInfo = [
        "AtumRealmProof": "YES",
        "AtumRealmMASHost": "auth.atum.test",
        "AtumRealmMatrixHost": "matrix.example.test",
        "AtumRealmShellHost": "shell.example.test",
        "AtumRealmDriveHost": "drive.example.test",
    ]
}

final class MobileRealmTests: XCTestCase {
    private let info = MobileRealmFixture.proofInfo

    func testProductionIgnoresProofHostSettingsWhenDisabled() throws {
        var disabled = info
        disabled["AtumRealmProof"] = "NO"
        for settings in [[:], disabled] {
            let realm = try MobileRealm(info: settings)
            XCTAssertFalse(realm.isProof)
            XCTAssertEqual(realm.issuer, "https://auth.atumplatform.com/")
            XCTAssertEqual(realm.discoveryURL, MASProduction.discoveryURL)
            XCTAssertEqual(realm.homeserver, "https://chat.atumplatform.com/")
            XCTAssertEqual(realm.shellURL(MASHTTP.domainMeURL), MASHTTP.domainMeURL)
            XCTAssertTrue(realm.acceptsDriveHost("drive.atumplatform.com", permitsTestHost: false))
            XCTAssertFalse(realm.acceptsDriveHost("drive.example.test", permitsTestHost: false))
            XCTAssertEqual(realm.custodyName("active"), "active")
        }
    }

    func testProofSelectsAllFourServicesAndSeparatesCustody() throws {
        let realm = try MobileRealm(info: info)
        XCTAssertTrue(realm.isProof)
        XCTAssertEqual(realm.discoveryURL.absoluteString, "https://auth.atum.test/.well-known/openid-configuration")
        XCTAssertEqual(realm.homeserver, "https://matrix.example.test/")
        XCTAssertEqual(realm.shellURL(MASHTTP.domainMeURL).absoluteString, "https://shell.example.test/api/matrix/v1/me")
        XCTAssertEqual(realm.shellURL(MASHTTP.matrixBindingURL).host, "shell.example.test")
        let driveRoute = realm.shellURL(DriveContract.accountURL)
        XCTAssertEqual(driveRoute.absoluteString, "https://shell.example.test/api/matrix/v1/drive/account")
        XCTAssertTrue(realm.acceptsDriveHost("drive.example.test", permitsTestHost: false))
        XCTAssertFalse(realm.acceptsDriveHost("drive.atumplatform.com", permitsTestHost: false))
        XCTAssertFalse(realm.acceptsDriveHost("drive.atum.test", permitsTestHost: true))
        XCTAssertEqual(MASPublicClients.callback.absoluteString, "https://api.atumplatform.com/oauth/ios/callback")
        XCTAssertNotEqual(realm.custodyName("active"), "active")
        XCTAssertEqual(realm.custodyName("active"), try MobileRealm(info: info).custodyName("active"))
        var another = info
        another["AtumRealmDriveHost"] = "drive-two.example.test"
        XCTAssertNotEqual(realm.custodyName("active"), try MobileRealm(info: another).custodyName("active"))
    }

    @MainActor
    func testChatSnapshotActivationMismatchAndSignOutAreIsolatedInBothDirections() async throws {
        let base = makeCacheBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let proof = try MobileRealm(info: info)
        let releaseStore = ChatListSnapshotStore(directory: MobileRealm.production.chatCacheDirectory(base: base))
        let proofStore = ChatListSnapshotStore(directory: proof.chatCacheDirectory(base: base))
        XCTAssertEqual(releaseStore.fileURL.path, base.path + "/atum-chat-list/snapshot.v1.json")

        let release = ChatListSnapshotSession(store: releaseStore)
        let proofSession = ChatListSnapshotSession(store: proofStore)
        let releaseInstallation = UUID()
        let releaseScope = release.begin(accountID: "release-account", installationID: releaseInstallation)
        let releaseRow = ChatListSnapshot.Room(id: "release-room", roomID: "release-room", kind: .person, name: "Release")
        try release.save([releaseRow], for: releaseScope)
        let releaseBytes = try Data(contentsOf: releaseStore.fileURL)

        // An exact account and installation match must still miss before
        // proof has written its own snapshot.
        let foreign = proofSession.begin(accountID: releaseScope.accountID, installationID: releaseInstallation)
        XCTAssertNil(proofSession.load(foreign))
        let proofScope = proofSession.begin(accountID: "proof-account", installationID: UUID())
        let proofRow = ChatListSnapshot.Room(id: "proof-room", roomID: "proof-room", kind: .person, name: "Proof")
        try proofSession.save([proofRow], for: proofScope)
        XCTAssertEqual(try Data(contentsOf: releaseStore.fileURL), releaseBytes)
        XCTAssertEqual(proofSession.load(proofScope)?.rooms, [proofRow])

        for (local, localStore, scope, row, peerStore, peerScope) in [
            (proofSession, proofStore, proofScope, proofRow, releaseStore, releaseScope),
            (release, releaseStore, releaseScope, releaseRow, proofStore, proofScope)
        ] {
            let peerBytes = try Data(contentsOf: peerStore.fileURL)
            let mismatched = local.begin(accountID: peerScope.accountID, installationID: peerScope.installationID)
            XCTAssertNil(local.load(mismatched))
            XCTAssertFalse(FileManager.default.fileExists(atPath: localStore.fileURL.path))
            XCTAssertEqual(try Data(contentsOf: peerStore.fileURL), peerBytes)

            let active = local.begin(accountID: scope.accountID, installationID: scope.installationID)
            try local.save([row], for: active)
            local.retire(clear: false)
            let restored = local.begin(accountID: scope.accountID, installationID: scope.installationID)
            XCTAssertEqual(local.load(restored)?.rooms, [row])
            local.retire()
            XCTAssertThrowsError(try local.save([row], for: restored))
            XCTAssertFalse(FileManager.default.fileExists(atPath: localStore.fileURL.path))
            XCTAssertEqual(try Data(contentsOf: peerStore.fileURL), peerBytes)
            // Restore this realm for the inverse check.
            let ready = local.begin(accountID: scope.accountID, installationID: scope.installationID)
            try local.save([row], for: ready)
        }
    }

    func testAvatarWritesEvictionAndSignOutAreIsolatedInBothDirections() async throws {
        let base = makeCacheBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let proof = try MobileRealm(info: info)
        let releaseRoot = MobileRealm.production.chatCacheDirectory(base: base)
        let proofRoot = proof.chatCacheDirectory(base: base)
        let release = AvatarDiskCache(directory: releaseRoot)
        let proofCache = AvatarDiskCache(directory: proofRoot)
        let releaseDirectory = await release.directory
        XCTAssertEqual(releaseDirectory.path, base.path + "/atum-avatar-bytes")

        let sharedKey = "https://avatars.example.test/profile.png#"
        let legacyKey = "v1|mxc|mxc://matrix.example.test/profile|156"
        let releaseBytes = Data([1, 2, 3])
        let proofBytes = Data([4, 5, 6])

        func seed(_ cache: AvatarDiskCache, bytes: Data) async {
            let catalog = await cache.store(bytes, for: sharedKey)
            let legacy = await cache.store(bytes, for: legacyKey)
            XCTAssertTrue(catalog)
            XCTAssertTrue(legacy)
        }
        func assertBytes(_ cache: AvatarDiskCache, _ key: String, _ expected: Data?,
                         file: StaticString = #filePath, line: UInt = #line) async {
            let bytes = await cache.data(for: key)
            XCTAssertEqual(bytes, expected, file: file, line: line)
        }

        await seed(release, bytes: releaseBytes)
        await assertBytes(proofCache, sharedKey, nil)
        await seed(proofCache, bytes: proofBytes)
        await assertBytes(release, sharedKey, releaseBytes)
        await assertBytes(proofCache, sharedKey, proofBytes)

        for (root, local, localBytes, peer, peerBytes) in [
            (proofRoot, proofCache, proofBytes, release, releaseBytes),
            (releaseRoot, release, releaseBytes, proofCache, proofBytes)
        ] {
            let bounded = AvatarDiskCache(directory: root, limits: .init(maximumEntries: 2))
            let directory = await bounded.directory
            let oldest = directory.appendingPathComponent(AvatarDiskCache.fileName(for: sharedKey))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                  ofItemAtPath: oldest.path)
            let stored = await bounded.store(localBytes, for: "new-avatar")
            XCTAssertTrue(stored)
            await assertBytes(local, sharedKey, nil)
            await assertBytes(local, legacyKey, localBytes)
            await assertBytes(local, "new-avatar", localBytes)
            await assertBytes(peer, sharedKey, peerBytes)
            await assertBytes(peer, legacyKey, peerBytes)

            await local.removeAll()
            await assertBytes(local, legacyKey, nil)
            await assertBytes(local, "new-avatar", nil)
            await assertBytes(peer, sharedKey, peerBytes)
            await assertBytes(peer, legacyKey, peerBytes)
            await seed(local, bytes: localBytes)
        }
    }

    func testContextlessModelNameCleanupIsIsolatedInBothDirections() throws {
        let suite = "atum.model-name-realm-test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let proof = try MobileRealm(info: info)
        let release = ModelPickerPreferencesStore(defaults: defaults,
                                                   resolvedModelKeyPrefix: MobileRealm.production.modelNameCachePrefix)
        let proofStore = ModelPickerPreferencesStore(defaults: defaults, resolvedModelKeyPrefix: proof.modelNameCachePrefix)
        let scope = ModelPickerPreferencesStore.AgentScope(accountID: "@owner:example.test", roomID: "room", principal: "agent")
        let releaseModel = ModelPickerPreferencesStore.ResolvedModel(model: "release-model", name: "Release")
        let proofModel = ModelPickerPreferencesStore.ResolvedModel(model: "proof-model", name: "Proof")
        release.remember(releaseModel, for: scope)
        XCTAssertNil(proofStore.resolvedModel(for: scope))
        proofStore.remember(proofModel, for: scope)

        proofStore.clearResolvedModels(accountID: nil)
        XCTAssertNil(proofStore.resolvedModel(for: scope))
        XCTAssertEqual(release.resolvedModel(for: scope), releaseModel)
        proofStore.remember(proofModel, for: scope)

        release.clearResolvedModels(accountID: nil)
        XCTAssertNil(release.resolvedModel(for: scope))
        XCTAssertEqual(proofStore.resolvedModel(for: scope), proofModel)
    }

    private func makeCacheBase() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mobile-realm-cache-\(UUID())", isDirectory: true)
    }

    func testProofRejectsMissingMalformedAndProductionHosts() {
        for value in [nil, "", "https://matrix.example.test", "matrix.example.test:443", "matrix.example.test/path",
                      "matrix.example.test?flag", "matrix.example.test.", "chat.atumplatform.com", "api.atumplatform.com"] {
            var invalid = info
            invalid["AtumRealmMatrixHost"] = value
            XCTAssertThrowsError(try MobileRealm(info: invalid)) { error in
                XCTAssertEqual(error as? OIDCFailure, .invalidConfiguration)
            }
        }
    }

    func testProofMetadataRejectsEndpointsOutsideItsIssuer() async throws {
        let realm = try MobileRealm(info: info)
        let transport = MASHTTP(protocols: [MASProtocol.self])
        defer { MASProtocol.state.reset() }
        func reply(jwksHost: String) -> MASProtocol.Reply {
            .json(Data("""
            {"issuer":"\(realm.issuer)","authorization_endpoint":"\(realm.issuer)authorize",
             "token_endpoint":"\(realm.issuer)token","jwks_uri":"https://\(jwksHost)/keys",
             "revocation_endpoint":"\(realm.issuer)revoke","id_token_signing_alg_values_supported":["RS256"],
             "code_challenge_methods_supported":["S256"]}
            """.utf8))
        }
        MASProtocol.state.handler = { _ in reply(jwksHost: "auth.atum.test") }
        let metadata = try await realm.metadata(using: transport)
        XCTAssertEqual(metadata.issuer, realm.issuer)
        MASProtocol.state.handler = { _ in reply(jwksHost: "foreign.test") }
        do {
            _ = try await realm.metadata(using: transport)
            XCTFail("Expected foreign MAS endpoint to be refused")
        } catch OIDCFailure.invalidConfiguration {}
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [realm.discoveryURL, realm.discoveryURL])
    }
}
