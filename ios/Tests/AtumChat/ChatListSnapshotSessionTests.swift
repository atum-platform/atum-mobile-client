import XCTest
import AtumChat

final class ChatListSnapshotSessionTests: XCTestCase {
    @MainActor
    func testConfirmedEmptyReplacesRowsAndSurvivesRelaunch() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let session = ChatListSnapshotSession(store: store)
        let scope = session.begin(accountID: "account-a", installationID: installation)

        XCTAssertNil(session.load(scope))
        try session.save([.init(id: "room-a", roomID: "room-a", kind: .person, name: "A")], for: scope)
        try session.save([], for: scope)

        let restored = ChatListSnapshotSession(store: store)
        let restoredScope = restored.begin(accountID: "account-a", installationID: installation)
        XCTAssertEqual(restored.load(restoredScope)?.rooms, [])
    }

    @MainActor
    func testRetiredCallbackCannotResurrectRowsAcrossSignOutAndReplacement() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let session = ChatListSnapshotSession(store: store)
        let first = session.begin(accountID: "account-a", installationID: installation)
        let row = ChatListSnapshot.Room(id: "room-a", roomID: "room-a", kind: .person, name: "A")
        try session.save([row], for: first)
        session.retire()

        XCTAssertNil(session.load(first))
        XCTAssertThrowsError(try session.save([row], for: first))
        let second = session.begin(accountID: "account-b", installationID: UUID())
        try session.save([], for: second)
        XCTAssertThrowsError(try session.save([row], for: first))
        XCTAssertEqual(session.load(second)?.rooms, [])
    }

    @MainActor
    func testUnscopedAndPreviousInstallationFilesCannotSeedCurrentAccount() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let row = ChatListSnapshot.Room(id: "room-a", roomID: "room-a", kind: .person, name: "A")
        try store.save(accountID: "account-a", rooms: [row])
        let session = ChatListSnapshotSession(store: store)
        let first = session.begin(accountID: "account-a", installationID: UUID())
        XCTAssertNil(session.load(first))
        try session.save([row], for: first)

        let second = session.begin(accountID: "account-a", installationID: UUID())
        XCTAssertNil(session.load(second))
        XCTAssertThrowsError(try session.save([row], for: first))
    }

    private func makeStore() -> ChatListSnapshotStore {
        ChatListSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("r16-chat-list-\(UUID())", isDirectory: true))
    }

    private func removeStore(_ store: ChatListSnapshotStore) {
        try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent().deletingLastPathComponent())
    }
}
