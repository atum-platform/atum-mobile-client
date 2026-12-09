import XCTest
@testable import AtumChat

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
        let row = ChatListSnapshot.Room(id: "!agent:example.test", roomID: "!agent:example.test",
                                        kind: .assistant, name: "A",
                                        preview: .init(prefix: .none, value: .text("Private"), sendState: .sent))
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
    func testAccountSwitchAndRevocationFenceTheSameCachedAssistant() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let session = ChatListSnapshotSession(store: store)
        let row = ChatListSnapshot.Room(id: "!a:example.test", roomID: "!a:example.test", kind: .assistant,
                                       name: "A", preview: .init(prefix: .none, value: .text("A only"), sendState: .sent))
        let first = session.begin(accountID: "a", installationID: UUID())
        try session.save([row], for: first)
        let second = session.begin(accountID: "b", installationID: UUID())
        XCTAssertNil(session.load(second))
        XCTAssertThrowsError(try session.save([row], for: first))

        try session.save([row], for: second)
        session.retire() // Authorization withdrawn.
        let restored = session.begin(accountID: second.accountID, installationID: second.installationID)
        XCTAssertNil(session.load(restored))
        XCTAssertThrowsError(try session.save([row], for: second))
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

    // MARK: S2a background writer

    /// A burst of roster publications is one encode and one file write, of
    /// the newest rows, and nothing touches the disk before the delay ends.
    @MainActor
    func testBurstBecomesOneBackgroundWriteOfTheNewestRows() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: makeQueue())
        let scope = session.begin(accountID: "account-a", installationID: installation)

        for index in 0..<50 { try session.schedule([row("burst \(index)")], for: scope) }
        XCTAssertEqual(session.diskWriteCount, 0)
        XCTAssertFalse(fileExists(store))

        session.writeTimerFired()
        session.waitForQueuedWrites()
        XCTAssertEqual(session.diskWriteCount, 1)
        XCTAssertEqual(store.load(accountID: "account-a", installationID: installation)?.rooms, [row("burst 49")])

        // Nothing is waiting, so a second firing writes nothing.
        session.writeTimerFired()
        session.waitForQueuedWrites()
        XCTAssertEqual(session.diskWriteCount, 1)
    }

    /// The real timer: the write leaves the main actor after the delay.
    @MainActor
    func testTrailingTimerWritesABurstOnce() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let session = ChatListSnapshotSession(store: store, writeDelay: 0.02)
        let scope = session.begin(accountID: "account-a", installationID: installation)

        for index in 0..<20 { try session.schedule([row("timed \(index)")], for: scope) }
        XCTAssertEqual(session.diskWriteCount, 0)
        let deadline = Date().addingTimeInterval(10)
        while session.diskWriteCount == 0, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        session.waitForQueuedWrites()

        XCTAssertEqual(session.diskWriteCount, 1)
        XCTAssertEqual(store.load(accountID: "account-a", installationID: installation)?.rooms, [row("timed 19")])
    }

    /// Sign-out while a write is already queued on the background lane: the
    /// write finds its scope retired and never reaches the disk.
    @MainActor
    func testQueuedWriteNeverLandsAfterSignOut() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let queue = makeQueue()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: queue)
        let scope = session.begin(accountID: "account-a", installationID: installation)
        try session.save([row("on disk")], for: scope)

        queue.suspend()
        try session.schedule([row("queued")], for: scope)
        session.writeTimerFired()
        session.retire()
        queue.resume()
        session.waitForQueuedWrites()

        XCTAssertFalse(fileExists(store))
        XCTAssertEqual(session.diskWriteCount, 1, "only the save before sign-out wrote")
        XCTAssertThrowsError(try session.schedule([row("late")], for: scope))
        let next = session.begin(accountID: "account-a", installationID: installation)
        XCTAssertNil(session.load(next))
    }

    /// Rows still waiting for the delay are dropped by sign-out too.
    @MainActor
    func testWaitingRowsAreDroppedBySignOut() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: makeQueue())
        let scope = session.begin(accountID: "account-a", installationID: UUID())

        try session.schedule([row("waiting")], for: scope)
        session.retire()
        session.writeTimerFired()
        session.flush()
        session.waitForQueuedWrites()

        XCTAssertFalse(fileExists(store))
        XCTAssertEqual(session.diskWriteCount, 0)
    }

    /// An account switch fences both a queued write and waiting rows of the
    /// account that left; the file only ever holds the new account's rows.
    @MainActor
    func testAccountSwitchFencesQueuedAndWaitingWrites() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let queue = makeQueue()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: queue)
        let first = session.begin(accountID: "account-a", installationID: UUID())

        queue.suspend()
        try session.schedule([row("A queued")], for: first)
        session.writeTimerFired()
        try session.schedule([row("A waiting")], for: first)
        let installation = UUID()
        let second = session.begin(accountID: "account-b", installationID: installation)
        queue.resume()
        session.waitForQueuedWrites()
        session.writeTimerFired()
        session.waitForQueuedWrites()

        XCTAssertFalse(fileExists(store))
        XCTAssertEqual(session.diskWriteCount, 0)
        XCTAssertThrowsError(try session.schedule([row("A late")], for: first))

        try session.schedule([row("B")], for: second)
        session.writeTimerFired()
        session.waitForQueuedWrites()
        XCTAssertEqual(store.load(accountID: "account-b", installationID: installation)?.rooms, [row("B")])
        XCTAssertFalse(try String(contentsOf: store.fileURL, encoding: .utf8).contains("account-a"))
    }

    /// Entering the background writes waiting rows before the call returns,
    /// and an older write still queued behind it cannot replace them.
    @MainActor
    func testBackgroundFlushWritesNowAndOutranksAnOlderQueuedWrite() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let queue = makeQueue()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: queue)
        let scope = session.begin(accountID: "account-a", installationID: installation)

        queue.suspend()
        try session.schedule([row("older")], for: scope)
        session.writeTimerFired()
        try session.schedule([row("newest")], for: scope)
        session.flush()
        XCTAssertEqual(session.diskWriteCount, 1)
        XCTAssertEqual(store.load(accountID: "account-a", installationID: installation)?.rooms, [row("newest")])

        queue.resume()
        session.waitForQueuedWrites()
        XCTAssertEqual(session.diskWriteCount, 1)
        XCTAssertEqual(store.load(accountID: "account-a", installationID: installation)?.rooms, [row("newest")])

        // Nothing waiting: a second background costs no write.
        session.flush()
        XCTAssertEqual(session.diskWriteCount, 1)
    }

    /// A session replacement for the same account keeps the file, so rows
    /// still waiting are written before the scope goes.
    @MainActor
    func testSessionReplacementKeepsTheNewestRows() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: makeQueue())
        let scope = session.begin(accountID: "account-a", installationID: installation)

        try session.schedule([row("renewal")], for: scope)
        session.retire(clear: false)
        XCTAssertEqual(session.diskWriteCount, 1)

        let renewed = session.begin(accountID: "account-a", installationID: installation)
        XCTAssertNotEqual(renewed, scope)
        XCTAssertEqual(session.load(renewed)?.rooms, [row("renewal")])
    }

    /// If the debounce timer already moved the newest rows onto the background
    /// queue and that block has not run yet, same-account replacement still
    /// commits those rows before clearing the scope (Sol R1 P1 #2).
    @MainActor
    func testSessionReplacementCommitsInFlightQueuedWriteBeforeScopeClears() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let queue = makeQueue()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: queue)
        let scope = session.begin(accountID: "account-a", installationID: installation)
        try session.save([row("before")], for: scope)
        XCTAssertEqual(session.diskWriteCount, 1)

        queue.suspend()
        try session.schedule([row("after")], for: scope)
        session.writeTimerFired()
        session.retire(clear: false)
        XCTAssertEqual(session.diskWriteCount, 2)
        XCTAssertEqual(store.load(accountID: "account-a", installationID: installation)?.rooms, [row("after")])

        queue.resume()
        session.waitForQueuedWrites()
        XCTAssertEqual(session.diskWriteCount, 2, "queued duplicate must not rewrite")

        let renewed = session.begin(accountID: "account-a", installationID: installation)
        XCTAssertNotEqual(renewed, scope)
        XCTAssertEqual(session.load(renewed)?.rooms, [row("after")])
    }

    /// Backgrounding after the timer already handed a write to the background
    /// queue commits it synchronously rather than returning before disk I/O runs.
    @MainActor
    func testBackgroundFlushCommitsInFlightQueuedWrite() async throws {
        let store = makeStore()
        defer { removeStore(store) }
        let installation = UUID()
        let queue = makeQueue()
        let session = ChatListSnapshotSession(store: store, writeDelay: 3_600, queue: queue)
        let scope = session.begin(accountID: "account-a", installationID: installation)

        queue.suspend()
        try session.schedule([row("in-flight")], for: scope)
        session.writeTimerFired()
        session.flush()
        XCTAssertEqual(session.diskWriteCount, 1)
        XCTAssertEqual(store.load(accountID: "account-a", installationID: installation)?.rooms, [row("in-flight")])

        queue.resume()
        session.waitForQueuedWrites()
        XCTAssertEqual(session.diskWriteCount, 1)
    }

    private func row(_ name: String) -> ChatListSnapshot.Room {
        .init(id: "room-a", roomID: "room-a", kind: .person, name: name)
    }

    private func makeQueue() -> DispatchQueue { DispatchQueue(label: "chat-list-snapshot-tests") }

    private func fileExists(_ store: ChatListSnapshotStore) -> Bool {
        FileManager.default.fileExists(atPath: store.fileURL.path)
    }

    private func makeStore() -> ChatListSnapshotStore {
        ChatListSnapshotStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("r16-chat-list-\(UUID())", isDirectory: true))
    }

    private func removeStore(_ store: ChatListSnapshotStore) {
        try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent().deletingLastPathComponent())
    }
}
