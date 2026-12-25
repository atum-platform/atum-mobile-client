import Foundation
import XCTest
@testable import AtumNativeAPI

@available(macOS 14.0, *)
@MainActor
final class NativeDisplaySnapshotsTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let scope = NativeDisplaySnapshots.Scope(matrixUserID: "@owner:example.invalid", installationID: UUID())
    private let profile = NativeDisplayProfile(displayName: "Owner", avatarURL: "mxc://example.invalid/asset")

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func testProfileAndRosterRoundTripAsDisplayFieldsOnly() throws {
        let store = NativeDisplaySnapshots(root: root)
        let generation = store.activate(scope)
        let date = Date()
        let profileEntry = NativeDisplayValue(value: profile, observedAt: date)
        let rows = try agents().compactMap(NativeDisplayAssistant.init)
        let rosterEntry = NativeDisplayValue(value: rows, observedAt: date)
        store.saveProfile(profileEntry, in: generation)
        store.saveRoster(rosterEntry, in: generation)

        let reopened = NativeDisplaySnapshots(root: root)
        let restored = reopened.activate(scope)
        XCTAssertEqual(reopened.profile(in: restored), profileEntry)
        XCTAssertEqual(reopened.roster(in: restored), rosterEntry)
        XCTAssertTrue(rows.contains { $0.title == "Research partner" && $0.avatarURL != nil && $0.mark != nil })
        let record = try JSONSerialization.jsonObject(with: Data(contentsOf: file("roster"))) as? [String: Any]
        let projected = try XCTUnwrap((record?["value"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(projected.keys).subtracting(["identity", "displayName", "title", "avatar", "avatarURL", "mark", "isDefault"]), [])
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testMissAndConfirmedEmptySurviveAsDifferentStates() {
        let store = NativeDisplaySnapshots(root: root)
        let generation = store.activate(scope)
        XCTAssertNil(store.profile(in: generation))
        XCTAssertNil(store.roster(in: generation))
        let date = Date()
        let emptyProfile = NativeDisplayProfile(displayName: nil, avatarURL: nil)
        store.saveProfile(.init(value: emptyProfile, observedAt: date), in: generation)
        store.saveRoster(.init(value: [], observedAt: date), in: generation)
        let reopened = NativeDisplaySnapshots(root: root)
        let reopenedGeneration = reopened.activate(scope)
        XCTAssertEqual(reopened.profile(in: reopenedGeneration)?.value, emptyProfile)
        XCTAssertEqual(reopened.roster(in: reopenedGeneration)?.value, [])

        reopened.clearRoster(in: reopenedGeneration)
        XCTAssertNil(reopened.roster(in: reopenedGeneration))
        XCTAssertNotNil(reopened.profile(in: reopenedGeneration))
    }

    func testRuntimeReplacementKeepsDiskSeedButRetiresTheOldWriter() {
        let store = NativeDisplaySnapshots(root: root)
        let first = store.activate(scope)
        let original = NativeDisplayValue(value: profile, observedAt: Date())
        store.saveProfile(original, in: first)

        store.retire(clear: false)
        let replacement = store.activate(scope)
        XCTAssertNotEqual(first, replacement)
        store.saveProfile(.init(value: .init(displayName: "Late", avatarURL: nil), observedAt: Date()), in: first)
        XCTAssertEqual(store.profile(in: replacement), original)
    }

    func testVersionMismatchCorruptionAndOversizedFilesAreDiscarded() throws {
        let store = NativeDisplaySnapshots(root: root)
        let generation = store.activate(scope)
        let entry = NativeDisplayValue(value: profile, observedAt: Date())
        store.saveProfile(entry, in: generation)
        let path = try file("profile")
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        envelope["version"] = 9_999
        let badVersion = try JSONSerialization.data(withJSONObject: envelope)
        for data in [badVersion, Data("truncated {".utf8), Data(repeating: 32, count: 8_193)] {
            try data.write(to: path)
            XCTAssertNil(store.profile(in: generation))
            XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        }
        store.saveProfile(entry, in: generation)
        XCTAssertEqual(store.profile(in: generation), entry)
    }

    func testExpiryAndFutureTimestamps() throws {
        let date = Date(timeIntervalSinceReferenceDate: 600_000)
        var now = date
        let store = NativeDisplaySnapshots(root: root, now: { now })
        let generation = store.activate(scope)
        store.saveProfile(.init(value: profile, observedAt: date), in: generation)
        let path = try file("profile")
        now = date.addingTimeInterval(7 * 24 * 60 * 60 - 1)
        XCTAssertNotNil(store.profile(in: generation))
        now.addTimeInterval(1)
        XCTAssertNil(store.profile(in: generation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))

        store.saveProfile(.init(value: profile, observedAt: now), in: generation)
        now.addTimeInterval(-1)
        XCTAssertNil(store.profile(in: generation))
    }

    func testSignOutRetiresInFlightWriteBeforeNextAccountAndSameScopeReuse() async throws {
        let store = NativeDisplaySnapshots(root: root)
        let first = store.activate(scope)
        let original = NativeDisplayValue(value: profile, observedAt: Date())
        store.saveProfile(original, in: first)
        var resume: CheckedContinuation<Void, Never>?
        let read = Task { @MainActor in
            await withCheckedContinuation { resume = $0 }
            store.saveProfile(original, in: first)
            return store.profile(in: first)
        }
        while resume == nil { await Task.yield() }
        store.retire()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let other = store.activate(.init(matrixUserID: "@other:example.invalid", installationID: scope.installationID))
        XCTAssertNil(store.profile(in: other))
        let replacement = NativeDisplayValue(value: NativeDisplayProfile(displayName: "Other", avatarURL: nil),
                                             observedAt: Date())
        store.saveProfile(replacement, in: other)
        resume?.resume()
        let oldRead = await read.value
        XCTAssertNil(oldRead)
        XCTAssertEqual(store.profile(in: other), replacement)
        let reactivated = store.activate(scope)
        store.saveProfile(original, in: first)
        XCTAssertFalse(store.isCurrent(first))
        XCTAssertNil(store.profile(in: reactivated))
    }

    func testSameUserNewInstallationCannotReadAnOldEnvelope() throws {
        let first = NativeDisplaySnapshots(root: root)
        first.saveProfile(.init(value: profile, observedAt: Date()), in: first.activate(scope))
        let oldBlob = try Data(contentsOf: file("profile"))
        let second = NativeDisplaySnapshots(root: root)
        let generation = second.activate(.init(matrixUserID: scope.matrixUserID, installationID: UUID()))
        XCTAssertNil(second.profile(in: generation))
        second.saveProfile(.init(value: profile, observedAt: Date()), in: generation)
        let path = try file("profile")
        try oldBlob.write(to: path)
        XCTAssertNil(second.profile(in: generation))
    }

    func testRetiredAssistantDropsPlacePurgesLegacyPetCacheAndDisallowsLateWrites() throws {
        let store = NativeDisplaySnapshots(root: root)
        let generation = store.activate(scope)
        let row = try XCTUnwrap(agents().compactMap(NativeDisplayAssistant.init).first)
        let date = Date()
        store.saveRoster(.init(value: [row], observedAt: date), in: generation)
        let place = NativeDisplayValue(value: NativeDisplayPlace.mac, observedAt: date)
        store.setPlace(place, for: row.identity, in: generation)
        XCTAssertEqual(store.place(for: row.identity, in: generation), place)

        // Legacy per-assistant pet cache left by earlier builds is purged on reconcile.
        let legacyPetDir = try file("pet")
        try FileManager.default.createDirectory(at: legacyPetDir, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: legacyPetDir.appendingPathComponent("old-pet"))

        store.saveRoster(.init(value: [], observedAt: date), in: generation)
        store.setPlace(place, for: row.identity, in: generation)
        XCTAssertNil(store.place(for: row.identity, in: generation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyPetDir.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file("place").path), [])
    }

    func testLookManifestRoundTripRetainsAssetIDsAndAppearance() throws {
        let store = NativeDisplaySnapshots(root: root)
        let pack = try LookFixtures.decode(LookPack.self, LookFixtures.object())
        let entry = NativeDisplayValue(value: [pack], observedAt: Date())
        store.saveLookGallery(entry, in: store.activate(scope))
        let relaunched = NativeDisplaySnapshots(root: root)
        XCTAssertEqual(relaunched.lookGallery(in: relaunched.activate(scope)), entry)
    }

    func testLegacyAppLookSeedsOnlyForMatchingCatalogAndClearsOnWithdrawal() async throws {
        let store = NativeDisplaySnapshots(root: root)
        let reads = AppWorkspaceReads()
        let catalog = try appCatalog()
        let app = try XCTUnwrap(catalog.apps.first)
        var raw = try LookFixtures.object()
        raw["publisher"] = ["kind": "app", "app_id": app.appID.rawValue]
        let look = try LookFixtures.decode(LookPack.self, raw)
        let workspace = try LookFixtures.decode(AppWorkspaceSnapshot.self, [
            "profile": "atum.app-workspace/1",
            "descriptor": ["app": app.app, "app_version_id": app.appVersionID.rawValue, "look": raw],
            "manifest": ["profile": "atum.remote-app-manifest/1",
                         "app": ["slug": app.app, "app_version_id": app.appVersionID.rawValue],
                         "routes": [], "launch": NSNull()],
        ])
        reads.bindDisplayCache(store, generation: store.activate(scope))
        reads.updateCatalog(catalog)
        let succeeded = await reads.refresh(app) { _ in workspace }
        XCTAssertTrue(succeeded)

        let reopened = NativeDisplaySnapshots(root: root)
        let cold = AppWorkspaceReads()
        cold.bindDisplayCache(reopened, generation: reopened.activate(scope))
        XCTAssertNil(cold.look(for: app))
        cold.updateCatalog(catalog)
        XCTAssertEqual(cold.look(for: app), look)
        XCTAssertNil(cold.workspace(for: app))
        let versionChange = try appCatalog(version: "00000000-0000-4000-8000-00000000a003")
        XCTAssertNil(cold.look(for: try XCTUnwrap(versionChange.apps.first)))
        cold.updateCatalog(nil, withdrawDisplay: true)
        cold.updateCatalog(catalog)
        XCTAssertNil(cold.look(for: app))
    }

    func testAvatarDescriptorsDropEmbeddedAuthorizationAndTextIsBounded() throws {
        let untrusted = NativeDisplayProfile(displayName: String(repeating: "a", count: 129),
                                             avatarURL: "mxc://example.invalid/id?private=1")
        XCTAssertNil(untrusted.displayName)
        XCTAssertNil(untrusted.avatarURL)
        let rows = try agents(avatarURL: "https://example.invalid/avatar.png?private=1")
        XCTAssertNil(NativeDisplayAssistant(try XCTUnwrap(rows.first))?.avatarURL)
    }

    func testNativeDisplayPlacePreservesMacBookKindDecodesLegacyMacAndRetainsForSevenDays() throws {
        var now = Date(timeIntervalSince1970: 1_750_000_000)
        let store = NativeDisplaySnapshots(root: root, now: { now })
        let generation = store.activate(scope)
        let row = try XCTUnwrap(agents().compactMap(NativeDisplayAssistant.init).first)
        store.saveRoster(.init(value: [row], observedAt: now), in: generation)

        // MacBook projection encodes without device name/ID and restores `.laptop`.
        let macBook = NativeDisplayPlace(.mac(name: "Owner's MacBook Pro", machine: .laptop, online: true))
        XCTAssertEqual(macBook, .macLaptop)
        XCTAssertEqual(macBook.displayProjection, .mac(name: nil, machine: .laptop, online: nil))
        XCTAssertEqual(NativeDisplayPlace(.mac(name: nil, machine: .laptop, online: false)), macBook)
        store.setPlace(.init(value: macBook, observedAt: now), for: row.identity, in: generation)

        // Serialized disk payload contains no device name or PII.
        let diskFile = try file("place").appendingPathComponent(row.identity.id.rawValue + "-" + row.identity.principal.rawValue)
        let rawText = try String(contentsOf: diskFile, encoding: .utf8)
        XCTAssertFalse(rawText.contains("Owner"))
        XCTAssertFalse(rawText.contains("MacBook"))

        // Still readable after 2 days (well past legacy 15-minute expiry), expires past 7 days.
        now = now.addingTimeInterval(2 * 24 * 60 * 60)
        let relaunched = NativeDisplaySnapshots(root: root, now: { now })
        let relaunchedGen = relaunched.activate(scope)
        let restored = relaunched.place(for: row.identity, in: relaunchedGen)
        XCTAssertEqual(restored?.value, .macLaptop)
        XCTAssertEqual(restored?.value.displayProjection, .mac(name: nil, machine: .laptop, online: nil))

        // Legacy `"mac"` raw value still decodes cleanly to `.mac` (`.desktop`).
        let legacyDecoded = try JSONDecoder().decode(NativeDisplayPlace.self, from: Data(#""mac""#.utf8))
        XCTAssertEqual(legacyDecoded, .mac)
        XCTAssertEqual(legacyDecoded.displayProjection, .mac(name: nil, machine: .desktop, online: nil))

        now = now.addingTimeInterval(6 * 24 * 60 * 60)
        XCTAssertNil(relaunched.place(for: row.identity, in: relaunchedGen))
    }

    func testDirectoryPreparationIsCachedAcrossWritesAndSelfHealsAfterRemoval() throws {
        let store = NativeDisplaySnapshots(root: root)
        let generation = store.activate(scope)
        let date = Date()
        let rows = try agents().compactMap(NativeDisplayAssistant.init)
        let row = try XCTUnwrap(rows.first)

        // First write prepares root (with isExcludedFromBackup) + scope directory = 2 preps.
        store.saveProfile(.init(value: profile, observedAt: date), in: generation)
        XCTAssertEqual(store.directoryPreparationCount, 2)
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // Repeated writes in the same scope directory do zero redundant directory preps.
        store.saveProfile(.init(value: profile, observedAt: date), in: generation)
        store.saveRoster(.init(value: rows, observedAt: date), in: generation)
        XCTAssertEqual(store.directoryPreparationCount, 2)

        // Writing a place prepares the `place/` subdirectory once, then caches it.
        store.setPlace(.init(value: .cloud, observedAt: date), for: row.identity, in: generation)
        XCTAssertEqual(store.directoryPreparationCount, 3)
        store.setPlace(.init(value: .mac, observedAt: date), for: row.identity, in: generation)
        XCTAssertEqual(store.directoryPreparationCount, 3)

        // External removal of root self-heals on next write and restores isExcludedFromBackup.
        try FileManager.default.removeItem(at: root)
        store.saveProfile(.init(value: profile, observedAt: date), in: generation)
        XCTAssertEqual(store.profile(in: generation), NativeDisplayValue(value: profile, observedAt: date))
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(store.directoryPreparationCount, 5)

        // A previously uncached child can recreate all its parents without a write error.
        try FileManager.default.removeItem(at: root)
        store.setPlace(.init(value: .cloud, observedAt: date), for: row.identity, in: generation)
        XCTAssertEqual(store.place(for: row.identity, in: generation)?.value, .cloud)
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // retire(clear: true) invalidates the cache so the next scope recreates root cleanly.
        store.retire(clear: true)
        let next = store.activate(scope)
        store.saveProfile(.init(value: profile, observedAt: date), in: next)
        XCTAssertEqual(store.profile(in: next), NativeDisplayValue(value: profile, observedAt: date))
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    private func file(_ name: String) throws -> URL {
        let directory = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        return directory.appendingPathComponent(name)
    }

    private func agents(avatarURL: String? = nil) throws -> [AgentsResponse.Agent] {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "live-platform-2026-10-28", withExtension: nil))
        let data = try Data(contentsOf: fixture.appendingPathComponent("server-shapes.json"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try XCTUnwrap(object["agents"] as? [[String: Any]])
        if let avatarURL { rows[0]["avatar_url"] = avatarURL }
        return try NativeAPI.decode(AgentsResponse.self, from: JSONSerialization.data(withJSONObject: rows)).agents
    }

    private func appCatalog(version: String = "00000000-0000-4000-8000-00000000a002") throws -> AppCatalogResponse {
        try NativeAPI.decode(AppCatalogResponse.self, from: Data("""
        {"profile":"atum.app-catalog/1","apps":[{
          "app":"sunrise","app_id":"00000000-0000-4000-8000-00000000a001","app_version_id":"\(version)",
          "name":{"vi":"Sunrise","en":"Sunrise"},"subtitle":null,"description":null,
          "icon":null,"accent":null,"affiliation":null,"verified":true,"availability":"available",
          "roster_default":false,"roster_order":0,"supported_modes":["direct"],"has_surface":true,
          "link":{"mode":"none","state":"never_linked"},"bot":null
        }]}
        """.utf8))
    }
}
