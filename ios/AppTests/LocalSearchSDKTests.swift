import Foundation
import MatrixRustSDK
import XCTest
@testable import AtumMobile

@MainActor
final class LocalSearchSDKTests: XCTestCase {
    func testResultsExcludeRedactionsIgnoredSendersAndRemovedRooms() {
        let body = "Private hit"
        let text = MsgLikeKind.message(content: MessageContent(
            msgType: .text(content: TextMessageContent(body: body, formatted: nil)),
            body: body, isEdited: false, mentions: nil))
        func result(room: String = "!joined:test", id: String, sender: String = "@sender:test",
                    kind: MsgLikeKind, threadRoot: String? = nil) -> SearchServiceResult {
            let content = MsgLikeContent(kind: kind, inReplyTo: nil, threadRoot: threadRoot, threadSummary: nil)
            return .message(roomId: room, result: MessageSearchResult(
                eventId: id, sender: sender, senderProfile: .unavailable,
                content: .msgLike(content: content), timestamp: 1))
        }
        let hit = result(id: "$hit", kind: text, threadRoot: "$root")
        let snapshots = [hit, hit, result(id: "$redacted", kind: .redacted),
                         result(id: "$ignored", sender: "@ignored:test", kind: text),
                         result(room: "!removed:test", id: "$left", kind: text)]
        let admitted = LocalSearchSource.admitted(snapshots, rooms: ["!joined:test": nil],
                                                   ignored: ["@ignored:test"], query: "Private")
        XCTAssertEqual(admitted.map(\.id.eventID), ["$hit"])
        XCTAssertEqual(admitted.first?.id.threadRootID, "$root")
        XCTAssertTrue(LocalSearchSource.admitted(snapshots, rooms: [:], ignored: [], query: "Private").isEmpty)
    }

    func testResultsExcludeOwnFirstRunGreetingSeedsButKeepPeerText() {
        func textKind(_ body: String) -> MsgLikeKind {
            .message(content: MessageContent(
                msgType: .text(content: TextMessageContent(body: body, formatted: nil)),
                body: body, isEdited: false, mentions: nil))
        }
        func result(id: String, sender: String, body: String) -> SearchServiceResult {
            let content = MsgLikeContent(kind: textKind(body), inReplyTo: nil, threadRoot: nil, threadSummary: nil)
            return .message(roomId: "!joined:test", result: MessageSearchResult(
                eventId: id, sender: sender, senderProfile: .unavailable,
                content: .msgLike(content: content), timestamp: 1))
        }
        let snapshots = [
            result(id: "$own-en", sender: "@me:test", body: "io.atum.first-run.greeting/1 en Minh"),
            result(id: "$own-vi", sender: "@me:test", body: "io.atum.first-run.greeting/1 vi Nguyễn Minh"),
            result(id: "$peer-seed", sender: "@peer:test", body: "io.atum.first-run.greeting/1 en Minh"),
            result(id: "$own-ordinary", sender: "@me:test", body: "Hello Minh"),
        ]
        let admitted = LocalSearchSource.admitted(snapshots, rooms: ["!joined:test": nil],
                                                  ignored: [], ownUserID: "@me:test", query: "Minh")
        XCTAssertEqual(admitted.map(\.id.eventID), ["$peer-seed", "$own-ordinary"])
    }

    /// Exercise the linked producer's builder, query, pagination, result
    /// subscription and backfill handle with a synthetic offline session.
    func testPinnedSearchBinaryWithEmptyStore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = "http://127.0.0.1:9"
        let client = try await MatrixLocalSearchStore.configure(
            ClientBuilder(), cacheDirectory: root, sessionSecret: UUID().uuidString)
            .homeserverUrl(url: local)
            .disableWellKnownLookup(disableWellKnownLookup: true)
            .disableAutomaticTokenRefresh()
            .autoEnableCrossSigning(autoEnableCrossSigning: false)
            .autoEnableBackups(autoEnableBackups: false)
            .slidingSyncVersionBuilder(versionBuilder: .unstable)
            .build()
        try await client.restoreSession(session: Session(accessToken: "fixture", refreshToken: nil,
                                                         userId: "@search:localhost", deviceId: "FIXTURE",
                                                         homeserverUrl: local, oauthData: nil,
                                                         slidingSyncVersion: .unstable))
        let backfill = client.runSearchBackfill(strategy: .foreground)
        defer { backfill.cancel() }
        let search = client.searchService()
        try await search.setQuery(query: "private scope canary")
        try await search.paginate()
        let hits = await LocalSearchSource.snapshot(of: search)
        XCTAssertTrue(hits.isEmpty)
        XCTAssertEqual(search.paginationState(), .idle(endReached: true))
    }

    func testIndexDirectoryCollisionDoesNotPreventFirstRestoreOrResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let collision = root.appendingPathComponent("search-index-v1")
        let contents = Data("fixture collision".utf8)
        try contents.write(to: collision)
        let local = "http://127.0.0.1:9/"
        let secret = UUID().uuidString
        let session = Session(accessToken: "fixture", refreshToken: nil, userId: "@search:localhost",
                              deviceId: "FIXTURE", homeserverUrl: local, oauthData: nil, slidingSyncVersion: .unstable)
        func builder() -> ClientBuilder {
            ClientBuilder()
                .homeserverUrl(url: local)
                .disableWellKnownLookup(disableWellKnownLookup: true)
                .disableAutomaticTokenRefresh()
                .autoEnableCrossSigning(autoEnableCrossSigning: false)
                .autoEnableBackups(autoEnableBackups: false)
                .slidingSyncVersionBuilder(versionBuilder: .unstable)
                .sqliteStore(config: SqliteStoreBuilder(dataPath: root.path, cachePath: root.path)
                    .passphrase(passphrase: secret))
        }

        do {
            _ = try await MatrixLocalSearchStore.configure(builder(), cacheDirectory: root, sessionSecret: secret)
                .build()
            XCTFail("the SDK should reject a file at its index directory")
        } catch ClientBuildError.Generic {}

        func restore() async throws -> String {
            let built = try await MatrixLocalSearchStore.build(builder(), cacheDirectory: root, sessionSecret: secret)
            XCTAssertFalse(built.searchAvailable)
            try await built.client.restoreSession(session: session)
            XCTAssertEqual(try built.client.session(), session)
            let key = await built.client.encryption().ed25519Key()
            try await built.client.pause()
            return try XCTUnwrap(key)
        }

        let first = try await restore()
        let resumed = try await restore()
        XCTAssertEqual(first, resumed, "resume kept the same encrypted session store")
        XCTAssertEqual(try Data(contentsOf: collision), contents)
    }
}
