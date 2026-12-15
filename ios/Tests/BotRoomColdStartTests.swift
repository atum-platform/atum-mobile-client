import AtumChat
@testable import AtumNativeAPI
import XCTest

/// Plug-and-Play A5 `I-a5` (P0-6): a bot's one-to-one room is never left or
/// forgotten by Delete chat on a cold start. Every scenario drives the real
/// `MobileRoomExitCoordinator` against a spy session and asserts that no
/// leave or forget call is made for a bot direct room.
@MainActor
final class BotRoomColdStartTests: XCTestCase {
    private final class SpySession: MobileRoomExitSession {
        private(set) var calls: [(roomID: String, forget: Bool)] = []
        func exit(roomID: String, forget: Bool) async -> Bool {
            calls.append((roomID, forget))
            return true
        }
    }

    /// What the phone knows at one moment, assembled the way
    /// `LiveAppModel.botRoomExitEvidence` assembles it.
    private struct World {
        struct Room {
            var memberCount: UInt64 = 2
            var others: [String]?
            var heroes: [String] = []
            var marker: MobileBotRoomExitPolicy.MarkerState = .loading
        }

        var rooms: [String: Room] = [:]
        /// Nil while the catalog has not loaded.
        var catalogBotUserIDs: Set<String>?
        var cache: BotIdentityCache
        var pointers: MobileBotRoomExitPolicy.PointersState = .loading

        func evidence(_ roomID: String) -> MobileBotRoomExitPolicy.Evidence? {
            guard let room = rooms[roomID] else { return nil }
            let other = MobileBotRoomExitPolicy.Evidence.peer(room.others, memberCount: room.memberCount)
            return .init(roomID: roomID, memberCount: room.memberCount, otherMember: other,
                         hintedUserIDs: Set(room.heroes).union(room.others ?? []),
                         liveCatalogBotUserIDs: catalogBotUserIDs ?? [],
                         cachedBotUserIDs: cache.members, marker: room.marker, pointers: pointers)
        }
    }

    private let moon = "@app-moon:chat.atumplatform.com"
    private let andy = "@app-andy:chat.atumplatform.com"
    private let skinexa = "@app-skinexa:chat.atumplatform.com"
    private let other = "@app-other:chat.atumplatform.com"
    private let lan = "@lan:chat.atumplatform.com"
    private let scopeA = BotIdentityCacheScope(accountUserID: "@a:chat.atumplatform.com",
                                               homeserver: "https://chat.atumplatform.com/")
    private let scopeB = BotIdentityCacheScope(accountUserID: "@b:chat.atumplatform.com",
                                               homeserver: "https://chat.atumplatform.com/")

    private var defaults: UserDefaults!
    private var suiteName = ""
    private var store: BotIdentityCacheStore { BotIdentityCacheStore(defaults: defaults) }

    override func setUp() async throws {
        suiteName = "BotRoomColdStartTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    /// Taps Delete chat (or Leave group) now; returns what happened and what was hidden.
    private func tap(_ roomID: String, _ action: ChatExitAction = .deleteChat, in world: World,
                     session: SpySession) async -> (MobileRoomExitOutcome, [String]) {
        var hidden = [String]()
        let outcome = await MobileRoomExitCoordinator.perform(
            roomID: roomID, action: action, evidence: { world.evidence(roomID) },
            session: session, hide: { hidden.append($0) }
        )
        return (outcome, hidden)
    }

    private func assertHiddenOnly(_ roomID: String, in world: World, session: SpySession,
                                  file: StaticString = #filePath, line: UInt = #line) async {
        if let evidence = world.evidence(roomID) {
            XCTAssertEqual(MobileBotRoomExitPolicy.resolve(evidence), .hideOnly,
                           "menu must not offer a leave/forget", file: file, line: line)
        }
        let (outcome, hidden) = await tap(roomID, in: world, session: session)
        XCTAssertEqual(outcome, .hidden, file: file, line: line)
        XCTAssertEqual(hidden, [roomID], file: file, line: line)
        XCTAssertTrue(session.calls.isEmpty, "no leave/forget for a bot direct room", file: file, line: line)
    }

    // MARK: Frozen protections

    func testBootstrapIsFrozenAtItsTwoValues() {
        XCTAssertEqual(MobileAppBotRoomPolicy.officialBotLocalparts, ["app-moon", "app-andy"])
    }

    func testCacheIsAdditiveAndBoundedAt256() {
        var cache = BotIdentityCache(scope: scopeA)
        cache.absorb((0..<300).map { "@app-\($0):chat.atumplatform.com" })
        XCTAssertEqual(cache.botUserIDs.count, BotIdentityCache.capacity)
        XCTAssertEqual(BotIdentityCache.capacity, 256)
        XCTAssertTrue(cache.contains("@app-0:chat.atumplatform.com"))
        XCTAssertFalse(cache.absorb(["@app-999:chat.atumplatform.com"]), "full: nothing evicted, nothing added")
        XCTAssertFalse(cache.absorb(["not-a-user-id", "@:x", "@nohost"]))

        let held = store.absorb(catalogBotUserIDs: [moon, skinexa], scope: scopeA)
        XCTAssertEqual(held.members, [moon, skinexa])
        XCTAssertEqual(store.absorb(catalogBotUserIDs: [], scope: scopeA).members, [moon, skinexa],
                       "an empty catalog never reduces the cache")
        XCTAssertEqual(store.absorb(catalogBotUserIDs: [andy], scope: scopeA).botUserIDs, [moon, skinexa, andy])
    }

    func testPositivelyResolvedPersonRoomIsStillDeleted() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        world.rooms["!lan"] = .init(others: [lan])
        let (outcome, hidden) = await tap("!lan", in: world, session: session)
        XCTAssertEqual(outcome, .exited(succeeded: true))
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(session.calls.map(\.roomID), ["!lan"])
        XCTAssertEqual(session.calls.map(\.forget), [true])
    }

    func testPersonWhoseIDStartsWithAppFallsBackToMarkerAndPointers() {
        let person = "@app-lover:chat.atumplatform.com"
        var evidence = MobileBotRoomExitPolicy.Evidence(roomID: "!p", memberCount: 2, otherMember: .user(person))
        XCTAssertEqual(MobileBotRoomExitPolicy.resolve(evidence), .hideOnly)
        evidence.marker = .absent
        XCTAssertEqual(MobileBotRoomExitPolicy.resolve(evidence), .hideOnly, "pointers still loading")
        evidence.pointers = .loaded(roomIDs: ["!elsewhere"])
        XCTAssertEqual(MobileBotRoomExitPolicy.resolve(evidence), .mayExit)
    }

    func testUnloadedMembershipNeverExits() {
        let evidence = MobileBotRoomExitPolicy.Evidence(roomID: "!r", memberCount: 2, otherMember: .unknown,
                                                        marker: .absent, pointers: .loaded(roomIDs: []))
        XCTAssertEqual(MobileBotRoomExitPolicy.resolve(evidence), .hideOnly)
    }

    func testNoPeerOrMalformedPeerCannotEstablishAHuman() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        world.pointers = .loaded(roomIDs: [])
        for peers in [[], [""], ["not-an-id"], [" @app-moon:chat.atumplatform.com "]] {
            world.rooms["!r"] = .init(others: peers, marker: .absent)
            await assertHiddenOnly("!r", in: world, session: session)
        }
    }

    func testCacheValidatesBeforeCapacityAndProtectsNormalizedHints() async {
        var world = World(cache: store.absorb(catalogBotUserIDs: [
            "  \(skinexa.uppercased())\n", skinexa, "@bad name:server", "@:x", "missing", "@a: "
        ], scope: scopeA))
        XCTAssertEqual(world.cache.botUserIDs, [skinexa])
        XCTAssertEqual(store.load(scopeA), world.cache)
        world.pointers = .loaded(roomIDs: [])
        world.rooms["!r"] = .init(others: [lan], heroes: [" \(skinexa) "], marker: .absent)
        await assertHiddenOnly("!r", in: world, session: SpySession())
    }

    func testConcurrentTapOnlyIssuesOneExit() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        world.rooms["!lan"] = .init(others: [lan], marker: .absent)
        let result = await MobileRoomExitCoordinator.perform(roomID: "!lan", action: .deleteChat, evidence: {
            _ = await self.tap("!lan", in: world, session: session)
            return world.evidence("!lan")
        }, session: session, hide: { _ in XCTFail("duplicate must not hide") })
        XCTAssertEqual(result, .exited(succeeded: true))
        XCTAssertEqual(session.calls.map(\.forget), [true])
    }

    func testMarkerFailuresVetoEvenAnOrdinaryPeerAndOnly404ProvesAbsence() async {
        typealias Marker = MobileBotRoomExitPolicy.MarkerState
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        world.pointers = .loaded(roomIDs: [])
        var requests = 0
        let cached = await Marker.probe(cached: { true }, request: { requests += 1; return 404 })
        XCTAssertEqual(cached, .present)
        XCTAssertEqual(requests, 0)
        for status in [200, 204, 301, 401, 403, 408, 429, 500, 503, 0] {
            requests = 0
            let marker = await Marker.probe(cached: { false }, request: { requests += 1; return status })
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(marker, status == 200 ? .present : .failed)
            world.rooms["!r"] = .init(others: [lan], marker: marker)
            await assertHiddenOnly("!r", in: world, session: session)
        }
        for error in [URLError(.timedOut), URLError(.notConnectedToInternet)] {
            let marker = await Marker.probe(cached: { false }, request: { throw error })
            XCTAssertEqual(marker, .failed)
            world.rooms["!r"] = .init(others: [lan], marker: marker)
            await assertHiddenOnly("!r", in: world, session: session)
        }
        let absent = await Marker.probe(cached: { false }, request: { 404 })
        XCTAssertEqual(absent, .absent)
        world.rooms["!r"] = .init(others: [lan], marker: absent)
        _ = await tap("!r", in: world, session: session)
        XCTAssertEqual(session.calls.map(\.forget), [true])
    }

    func testFailedPartialOrDuplicateMembershipCannotUseStaleGroupCount() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        for peers: [String]? in [nil, [moon], [moon, moon]] {
            world.rooms["!r"] = .init(memberCount: 3, others: peers, marker: .present)
            await assertHiddenOnly("!r", in: world, session: session)
        }
        world.rooms["!r"] = .init(memberCount: 3, others: [moon, lan], marker: .failed)
        let (result, hidden) = await tap("!r", .leaveGroup, in: world, session: session)
        XCTAssertEqual(result, .exited(succeeded: true))
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(session.calls.map(\.forget), [false])
    }

    func testChangedSessionOrMismatchedRoomNeverExits() async {
        let session = SpySession()
        let person = MobileBotRoomExitPolicy.Evidence(roomID: "!a", memberCount: 2,
                                                     otherMember: .user(lan), marker: .absent)
        var current = true
        let result = await MobileRoomExitCoordinator.perform(
            roomID: "!a", action: .deleteChat, evidence: { current = false; return person },
            session: session, hide: { _ in XCTFail("must not hide on another account") },
            isCurrent: { current }, willExit: { XCTFail("stale exit") })
        XCTAssertEqual(result, .ignored)
        var hidden = [String]()
        _ = await MobileRoomExitCoordinator.perform(
            roomID: "!b", action: .leaveGroup, evidence: { person },
            session: session, hide: { hidden.append($0) })
        XCTAssertEqual(hidden, ["!b"])
        XCTAssertTrue(session.calls.isEmpty)
    }

    func testCatalogPointerScanRequiresSyncAndCannotExcludeAnOmittedBot() async throws {
        typealias Pointers = MobileBotRoomExitPolicy.PointersState
        var current = false
        var reads = [String]()
        func scan() async -> Pointers? {
            await Pointers.scanCatalog(appIDs: ["known"], seen: ["!previous"], canRead: { current },
                                       read: { reads.append($0); return "!named" })
        }
        let pending = await scan()
        XCTAssertEqual(pending, .loading(seen: ["!previous"]))
        XCTAssertTrue(reads.isEmpty)
        current = true
        let scanned = await scan()
        XCTAssertEqual(reads, ["known"])
        var world = World(catalogBotUserIDs: [moon], cache: store.load(scopeB))
        world.pointers = try XCTUnwrap(scanned)
        world.rooms["!named"] = .init(others: [lan], marker: .absent)
        world.rooms["!omitted"] = .init(others: [other], marker: .absent)
        let session = SpySession()
        await assertHiddenOnly("!named", in: world, session: session)
        await assertHiddenOnly("!omitted", in: world, session: session)
        let stale = await Pointers.scanCatalog(appIDs: ["first", "second"], seen: [],
            canRead: { current }, read: { _ in current = false; return nil })
        XCTAssertNil(stale)
        let failed = await Pointers.scanCatalog(appIDs: ["first"], seen: [],
            canRead: { true }, read: { _ in throw URLError(.timedOut) })
        XCTAssertNil(failed)
    }

    func testPointerAbsenceIsDistinctFromMalformedOrUnsupportedData() throws {
        XCTAssertNil(try MobileAppBotRoomPolicy.pointerNamedRoomID(contentJSON: nil))
        for invalid in ["{", "{}", #"{"v":2,"room_id":"!r"}"#, #"{"v":1,"room_id":"! "}"#] {
            XCTAssertThrowsError(try MobileAppBotRoomPolicy.pointerNamedRoomID(contentJSON: invalid))
        }
        let pointer = MobileAppBotRoomPolicy.pointerContentJSON(roomID: "!r", botUserID: other)
        XCTAssertEqual(try MobileAppBotRoomPolicy.pointerNamedRoomID(contentJSON: pointer), "!r")
    }

    // MARK: The eight scenarios

    /// (1) Upgrade from a build with no cache, with existing Moon and Andy
    /// rooms, before and after the catalog loads; even old rooms with no
    /// marker and no pointer.
    func test1UpgradeWithNoCacheKeepsMoonAndAndyRooms() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        XCTAssertTrue(world.cache.botUserIDs.isEmpty)
        world.rooms["!moon"] = .init(others: [moon], marker: .absent)
        world.rooms["!andy"] = .init(others: nil, heroes: [andy])
        world.pointers = .loaded(roomIDs: [])
        await assertHiddenOnly("!moon", in: world, session: session)
        await assertHiddenOnly("!andy", in: world, session: session)

        world.catalogBotUserIDs = [moon, andy]
        world.cache = store.absorb(catalogBotUserIDs: [moon, andy], scope: scopeA)
        await assertHiddenOnly("!moon", in: world, session: session)
        await assertHiddenOnly("!andy", in: world, session: session)
    }

    /// (2) First install: the cache is empty and nothing has loaded.
    func test2FirstInstallWithEmptyCache() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeA))
        world.rooms["!moon"] = .init(others: nil, heroes: [moon])
        world.rooms["!skinexa"] = .init(others: [skinexa])
        await assertHiddenOnly("!moon", in: world, session: session)
        await assertHiddenOnly("!skinexa", in: world, session: session)

        world.catalogBotUserIDs = [moon, skinexa]
        world.cache = store.absorb(catalogBotUserIDs: [moon, skinexa], scope: scopeA)
        XCTAssertEqual(world.cache.members, [moon, skinexa])
        await assertHiddenOnly("!skinexa", in: world, session: session)
    }

    /// (3) Offline launch: no catalog, the persisted cache protects a
    /// non-bootstrap bot; a person's room is still deletable by peer evidence.
    func test3OfflineLaunchUsesPersistedCache() async {
        store.absorb(catalogBotUserIDs: [moon, skinexa], scope: scopeA)
        let session = SpySession()
        var world = World(catalogBotUserIDs: nil, cache: store.load(scopeA))
        world.rooms["!skinexa"] = .init(others: [skinexa], marker: .loading)
        await assertHiddenOnly("!skinexa", in: world, session: session)

        world.rooms["!lan"] = .init(others: [lan])
        let (outcome, _) = await tap("!lan", in: world, session: session)
        XCTAssertEqual(outcome, .exited(succeeded: true))
        XCTAssertEqual(session.calls.map(\.roomID), ["!lan"])
        XCTAssertEqual(session.calls.map(\.forget), [true])
    }

    /// (4) A partial catalog that omits a bot never removes it.
    func test4PartialCatalogOmittingABot() async {
        store.absorb(catalogBotUserIDs: [moon, skinexa], scope: scopeA)
        let session = SpySession()
        var world = World(catalogBotUserIDs: [moon], cache: store.absorb(catalogBotUserIDs: [moon], scope: scopeA))
        XCTAssertTrue(world.cache.contains(skinexa), "a partial response never reduces the cache")
        world.rooms["!skinexa"] = .init(others: [skinexa], marker: .absent)
        world.pointers = .loaded(roomIDs: [])
        await assertHiddenOnly("!skinexa", in: world, session: session)
    }

    /// (5) Account change on the same device: each `(account, homeserver)`
    /// has its own cache, and sign-out clears only that account's.
    func test5AccountChangeIsolatesAndSignOutClears() async {
        store.absorb(catalogBotUserIDs: [skinexa], scope: scopeA)
        XCTAssertTrue(store.load(scopeB).botUserIDs.isEmpty)
        let otherHomeserver = BotIdentityCacheScope(accountUserID: scopeA.accountUserID,
                                                    homeserver: "https://other.example/")
        XCTAssertTrue(store.load(otherHomeserver).botUserIDs.isEmpty)
        XCTAssertNotEqual(BotIdentityCacheStore.key(scopeA), BotIdentityCacheStore.key(scopeB))

        // Account B, fresh cache: its own bot room is still protected by its marker.
        let session = SpySession()
        var world = World(catalogBotUserIDs: [moon], cache: store.load(scopeB))
        world.rooms["!b-skinexa"] = .init(others: [skinexa], marker: .present)
        await assertHiddenOnly("!b-skinexa", in: world, session: session)

        store.absorb(catalogBotUserIDs: [andy], scope: scopeB)
        store.clear(scopeA)
        XCTAssertTrue(store.load(scopeA).botUserIDs.isEmpty, "sign-out clears that account")
        XCTAssertEqual(store.load(scopeB).members, [andy], "another account's cache is untouched")
    }

    /// (6) A stale cached ID whose bot has left the catalog still protects.
    func test6StaleCachedIDStillProtects() async {
        store.absorb(catalogBotUserIDs: [other], scope: scopeA)
        let session = SpySession()
        var world = World(catalogBotUserIDs: [moon, andy], cache: store.absorb(catalogBotUserIDs: [moon, andy],
                                                                               scope: scopeA))
        world.rooms["!old"] = .init(others: [other], marker: .absent)
        world.pointers = .loaded(roomIDs: [])
        await assertHiddenOnly("!old", in: world, session: session)
    }

    /// (7) A group containing a bot is still a group: leaving it works.
    func test7GroupContainingABotCanBeLeft() async {
        let session = SpySession()
        var world = World(catalogBotUserIDs: [moon], cache: store.load(scopeA))
        world.rooms["!group"] = .init(memberCount: 3, others: [moon, lan], marker: .present)
        let (outcome, hidden) = await tap("!group", .leaveGroup, in: world, session: session)
        XCTAssertEqual(outcome, .exited(succeeded: true))
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(session.calls.map(\.roomID), ["!group"])
        XCTAssertEqual(session.calls.map(\.forget), [false])
        // The bot direct room beside it is still only hidden.
        world.rooms["!moon"] = .init(others: [moon])
        let (botOutcome, botHidden) = await tap("!moon", in: world, session: session)
        XCTAssertEqual(botHidden, ["!moon"])
        XCTAssertEqual(botOutcome, .hidden)
        XCTAssertEqual(session.calls.count, 1)
    }

    /// (8) Fresh cache, non-bootstrap bot: the catalog loads first and omits
    /// it, the pointers are still loading, the room's marker arrives later.
    /// At every point, including a tap between the catalog load and the
    /// marker's arrival, the exit is a hide and nothing is left or forgotten.
    func test8FreshCacheNonBootstrapBotMarkerArrivesLater() async {
        let session = SpySession()
        var world = World(cache: store.load(scopeB))
        world.rooms["!other"] = .init(others: [other], marker: .loading)
        await assertHiddenOnly("!other", in: world, session: session)          // nothing loaded

        world.catalogBotUserIDs = [moon, andy]                                    // catalog omits it
        world.cache = store.absorb(catalogBotUserIDs: [moon, andy], scope: scopeB)
        await assertHiddenOnly("!other", in: world, session: session)          // pointers loading

        world.rooms["!other"]?.marker = .absent                                   // read before the desktop wrote it
        await assertHiddenOnly("!other", in: world, session: session)          // tap before the marker arrives

        world.rooms["!other"]?.marker = .present                                  // the marker arrives
        await assertHiddenOnly("!other", in: world, session: session)

        world.pointers = .loaded(roomIDs: ["!other"])                             // pointers finish
        await assertHiddenOnly("!other", in: world, session: session)
        XCTAssertTrue(session.calls.isEmpty)
    }

    /// The decision is made at the tap: a menu built while the room looked
    /// resolved still hides once a marker arrives before the action runs.
    func testDecisionIsReEvaluatedAtExecution() async {
        let session = SpySession()
        var world = World(catalogBotUserIDs: [moon], cache: store.load(scopeB))
        world.rooms["!late"] = .init(others: [other], marker: .absent)
        world.pointers = .loaded(roomIDs: [])
        XCTAssertEqual(MobileBotRoomExitPolicy.resolve(world.evidence("!late")!), .mayExit, "menu time")

        world.rooms["!late"]?.marker = .present
        await assertHiddenOnly("!late", in: world, session: session)

        world.rooms["!late"]?.marker = .absent
        world.pointers = .loaded(roomIDs: ["!late"])
        await assertHiddenOnly("!late", in: world, session: session)
    }
}
