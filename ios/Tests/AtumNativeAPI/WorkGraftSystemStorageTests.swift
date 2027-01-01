import Foundation
import XCTest
@testable import AtumNativeAPI

// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the platform storage adapter keeps
// every removal inside the container, host-only for cookies, and fails closed.

private final class FakeKeychain: WorkGraftKeychain, @unchecked Sendable {
    var items: Set<WorkGraftKeychainItem> = []
    var locked = false

    func delete(_ item: WorkGraftKeychainItem) throws {
        if locked { throw WorkGraftStorageError.keychain(-25308) }
        items.remove(item)
    }

    func exists(_ item: WorkGraftKeychainItem) throws -> Bool {
        if locked { throw WorkGraftStorageError.keychain(-25308) }
        return items.contains(item)
    }
}

@MainActor
private final class FakeCookies: WorkGraftCookieStore {
    var hosts: [String]

    init(_ hosts: [String]) { self.hosts = hosts }

    func removeCookies(forHost host: String) async throws {
        hosts.removeAll { WorkGraftSystemStorage.cookie(domain: $0, matchesHost: host) }
    }

    func hasCookies(forHost host: String) async throws -> Bool {
        hosts.contains { WorkGraftSystemStorage.cookie(domain: $0, matchesHost: host) }
    }
}

@MainActor
final class WorkGraftSystemStorageTests: XCTestCase {
    private var root: URL!
    private var outside: URL!
    private let files = FileManager.default

    override func setUp() async throws {
        let base = files.temporaryDirectory.appendingPathComponent("graft-\(UUID().uuidString)")
        root = base.appendingPathComponent("container")
        outside = base.appendingPathComponent("outside")
        for directory in ["tmp", "Library/Caches", "Documents"] {
            try files.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? files.removeItem(at: root.deletingLastPathComponent())
    }

    private func touch(_ path: String, in base: URL? = nil) throws {
        let url = (base ?? root).appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func present(_ path: String, in base: URL? = nil) -> Bool {
        files.fileExists(atPath: (base ?? root).appendingPathComponent(path).path)
    }

    private func storage(_ keychain: FakeKeychain = FakeKeychain(),
                         cookies: [any WorkGraftCookieStore]? = nil) -> WorkGraftSystemStorage {
        WorkGraftSystemStorage(root: root, keychain: keychain, cookieStores: cookies ?? [FakeCookies([])],
                               urlCache: URLCache(memoryCapacity: 0, diskCapacity: 0))
    }

    func testTemporaryPrefixesRemoveOnlyTheirOwnEntries() async throws {
        for path in ["tmp/t3-upload-1.jpg", "tmp/t3-save-2", "tmp/t3-preview-3.png", "Library/Caches/t3-upload-4",
                     "tmp/atum-upload-1.jpg", "tmp/t3-other", "Library/Caches/images.db"] { try touch(path) }
        let storage = storage()
        for prefix in WorkGraftStorageManifest.verifiedTemporaryPrefixes {
            try await storage.remove(.temporaryPrefix(prefix))
            let empty = try await storage.isEmpty(.temporaryPrefix(prefix))
            XCTAssertTrue(empty, prefix)
        }
        XCTAssertFalse(present("tmp/t3-upload-1.jpg"))
        XCTAssertFalse(present("tmp/t3-save-2"))
        XCTAssertFalse(present("tmp/t3-preview-3.png"))
        XCTAssertFalse(present("Library/Caches/t3-upload-4"))
        XCTAssertTrue(present("tmp/atum-upload-1.jpg"), "Atum's own files survive")
        XCTAssertTrue(present("tmp/t3-other"))
        XCTAssertTrue(present("Library/Caches/images.db"))
        for unscoped in ["tmp/", "tmp/t3-", "tmp/*", "t3-upload-", "tmp/t3-up*"] {
            do {
                try await storage.remove(.temporaryPrefix(unscoped))
                XCTFail("accepted \(unscoped)")
            } catch {}
        }
    }

    func testSymlinksNeverLeadOutOfTheContainer() async throws {
        try touch("secret", in: outside)
        try touch("t3-upload-victim", in: outside)
        try files.createSymbolicLink(at: root.appendingPathComponent("Documents/escape"), withDestinationURL: outside)
        let storage = storage()
        do {
            try await storage.remove(.file("Documents/escape/secret"))
            XCTFail("followed a symlinked parent")
        } catch WorkGraftStorageError.outsideContainer {}
        XCTAssertTrue(present("secret", in: outside))

        // Removing the link removes the link, not its target.
        try await storage.remove(.directory("Documents/escape"))
        XCTAssertFalse(present("Documents/escape"))
        XCTAssertTrue(present("secret", in: outside))

        try touch("Documents/private/data")
        try files.createSymbolicLink(at: root.appendingPathComponent("Documents/redirect"),
                                     withDestinationURL: root.appendingPathComponent("Documents/private"))
        do {
            try await storage.remove(.file("Documents/redirect/data"))
            XCTFail("redirected cleanup to unrelated app data")
        } catch WorkGraftStorageError.outsideContainer {}
        XCTAssertTrue(present("Documents/private/data"))

        // A symlinked root directory is not listed.
        try files.removeItem(at: root.appendingPathComponent("tmp"))
        try files.createSymbolicLink(at: root.appendingPathComponent("tmp"), withDestinationURL: outside)
        do {
            try await storage.remove(.temporaryPrefix("tmp/t3-upload-"))
            XCTFail("listed a symlinked root")
        } catch WorkGraftStorageError.outsideContainer {}
        XCTAssertTrue(present("t3-upload-victim", in: outside))

        for traversal in ["../outside/secret", "/etc/hosts", "Documents/../../outside/secret", "", "Documents//x"] {
            do {
                try await storage.remove(.file(traversal))
                XCTFail("accepted \(traversal)")
            } catch WorkGraftStorageError.outsideContainer {}
        }
    }

    func testFilesAndDirectoriesAreRemovedAndVerified() async throws {
        try touch("Documents/SQLite/t3code-client.db-wal")
        try touch("Documents/thread-outbox/1.json")
        let storage = storage()
        try await storage.remove(.file("Documents/SQLite/t3code-client.db-wal"))
        try await storage.remove(.directory("Documents/thread-outbox"))
        try await storage.remove(.directory("Documents/never-created"))
        let wal = try await storage.isEmpty(.file("Documents/SQLite/t3code-client.db-wal"))
        let outbox = try await storage.isEmpty(.directory("Documents/thread-outbox"))
        XCTAssertTrue(wal)
        XCTAssertTrue(outbox)
        XCTAssertTrue(present("Documents/SQLite"), "only the named file goes")
    }

    func testCookiesAreRemovedForTheTunnelHostOnly() async throws {
        let cookies = FakeCookies(["mac-a.atumplatform.com", ".mac-a.atumplatform.com", ".atumplatform.com",
                                   "atumplatform.com", "mac-b.atumplatform.com"])
        let storage = storage(cookies: [cookies])
        let origin = try XCTUnwrap(URL(string: "https://mac-a.atumplatform.com"))
        let before = try await storage.isEmpty(.tunnelCookies(origin))
        XCTAssertFalse(before)
        try await storage.remove(.tunnelCookies(origin))
        let after = try await storage.isEmpty(.tunnelCookies(origin))
        XCTAssertTrue(after)
        XCTAssertEqual(cookies.hosts, [".atumplatform.com", "atumplatform.com", "mac-b.atumplatform.com"],
                       "the parent domain's cookies belong to Atum")
    }

    func testSharedHTTPCookieStoreDeletesHostOnlyCookies() async throws {
        let jar = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "graft-\(UUID().uuidString)")
        for (domain, name) in [("mac-a.atumplatform.com", "t3"), (".atumplatform.com", "atum")] {
            jar.setCookie(try XCTUnwrap(HTTPCookie(properties: [.domain: domain, .path: "/", .name: name,
                                                                 .value: "v", .secure: "TRUE"])))
        }
        let store = WorkGraftSharedHTTPCookies(storage: jar)
        let had = try await store.hasCookies(forHost: "mac-a.atumplatform.com")
        XCTAssertTrue(had)
        try await store.removeCookies(forHost: "mac-a.atumplatform.com")
        let has = try await store.hasCookies(forHost: "mac-a.atumplatform.com")
        XCTAssertFalse(has)
        XCTAssertEqual(jar.cookies?.map(\.name), ["atum"])
    }

    func testKeychainScopeAndLockedKeychainFailClosed() async throws {
        let keychain = FakeKeychain()
        keychain.items = [.account("t3code.connections"), .service("work.securestore"), .keyTag("T3DpopKeys")]
        let storage = storage(keychain)
        for location: WorkGraftStorageLocation in [.keychainKey("t3code.connections"),
                                                   .keychainService("work.securestore"), .keychainTag("T3DpopKeys")] {
            try await storage.remove(location)
            let empty = try await storage.isEmpty(location)
            XCTAssertTrue(empty)
        }
        keychain.locked = true
        do {
            _ = try await storage.isEmpty(.keychainService("work.securestore"))
            XCTFail("a locked Keychain is never empty")
        } catch {}
        XCTAssertThrowsError(try WorkGraftSecurityKeychain().delete(.account("com.atum.session")),
                             "only T3's own keys") { error in
            XCTAssertEqual(error as? WorkGraftStorageError, .unscopedKey)
        }
    }
}
