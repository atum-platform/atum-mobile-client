import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Bot API 1.3 chips, instant render and signal (2026-12-11): the per-account
/// disk cache, the room evidence that gates cached chips, the
/// `io.atum.chat_chips` signal rule, and the controller's cache, revision and
/// signal behaviour. Every fixture uses a neutral, made-up app.
final class AppBotChatChipsCacheTests: XCTestCase {
    static let room = AppBotChatChipsTests.room
    static let bot = "@sample-bot:example.test"
    static let me = "@me:example.test"
    static let account = "6F1C2B3A-0000-4000-8000-000000000001"
    static let otherAccount = "6F1C2B3A-0000-4000-8000-000000000002"
    static let now = AppBotChatChipsTests.now

    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chips-cache-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    static func entry(room: String = room, slug: String = "sample-app", bot: String = bot, savedAt: Int64 = now,
                      revision: Int64 = 3, chips: [AppBotChatChip]) -> AppBotChatChipsCacheEntry {
        AppBotChatChipsCacheEntry(slug: slug, roomID: room, botUserID: bot, savedAtMs: savedAt,
                                  response: AppBotChatChipsResponse(revision: revision, cleared: false, chips: chips))
    }

    // MARK: Disk cache

    func testCacheRoundTripsThroughTheWireChecksAndDropsURLAndExpiredChips() throws {
        let cache = AppBotChatChipsDiskCache(directory: directory)
        let reply = AppBotChatChipsTests.chip("a", kind: .reply(text: "Hello"))
        let route = AppBotChatChipsTests.chip("b", kind: .route(routeID: "inbox", startParam: "unread"))
        let url = AppBotChatChipsTests.chip("c", kind: .url)
        let expired = AppBotChatChipsTests.chip("d", kind: .reply(text: "old"), expiresAt: Self.now - 1)
        cache.save(accountKey: Self.account, entries: [Self.entry(chips: [reply, route, url, expired])], nowMs: Self.now)
        let loaded = cache.load(accountKey: Self.account, nowMs: Self.now)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].response.chips, [reply, route])
        XCTAssertEqual(loaded[0].response.revision, 3)
        XCTAssertEqual(loaded[0].botUserID, Self.bot)
        XCTAssertTrue(loaded[0].roomWasUnencrypted)
        // Later, the remaining chips expire on read too.
        XCTAssertEqual(cache.load(accountKey: Self.account, nowMs: AppBotChatChipsTests.later)[0].response.chips, [])
        // No secret and no URL is written.
        let text = try String(contentsOf: cache.fileURL(accountKey: Self.account), encoding: .utf8)
        XCTAssertFalse(text.contains("http"))
    }

    func testCacheIsPerAccountAndPurgedOnAccountChangeOrSignOut() {
        let cache = AppBotChatChipsDiskCache(directory: directory)
        let chip = AppBotChatChipsTests.chip("a", kind: .reply(text: "a"))
        cache.save(accountKey: Self.account, entries: [Self.entry(chips: [chip])], nowMs: Self.now)
        cache.save(accountKey: Self.otherAccount, entries: [Self.entry(chips: [chip])], nowMs: Self.now)
        XCTAssertEqual(cache.load(accountKey: Self.otherAccount, nowMs: Self.now).count, 1)
        cache.retainOnly(accountKey: Self.account)
        XCTAssertEqual(cache.load(accountKey: Self.account, nowMs: Self.now).count, 1)
        XCTAssertEqual(cache.load(accountKey: Self.otherAccount, nowMs: Self.now).count, 0)
        cache.retainOnly(accountKey: nil)
        XCTAssertEqual(cache.load(accountKey: Self.account, nowMs: Self.now).count, 0)
        // A key that is not an opaque local ID is never a file name.
        cache.save(accountKey: "../escape", entries: [Self.entry(chips: [chip])], nowMs: Self.now)
        XCTAssertEqual(cache.load(accountKey: "../escape", nowMs: Self.now).count, 0)
    }

    func testCacheIsBoundedAndKeepsTheNewestRooms() {
        let cache = AppBotChatChipsDiskCache(directory: directory)
        let chip = AppBotChatChipsTests.chip("a", kind: .reply(text: "a"))
        let entries = (0..<40).map { index in
            Self.entry(room: "!room\(index):example.test", savedAt: Self.now - Int64(index) * 1_000, chips: [chip])
        }
        cache.save(accountKey: Self.account, entries: entries, nowMs: Self.now)
        let loaded = cache.load(accountKey: Self.account, nowMs: Self.now)
        XCTAssertEqual(loaded.count, AppBotChatChipsDiskCache.maximumRooms)
        XCTAssertEqual(loaded.first?.roomID, "!room0:example.test")
        XCTAssertFalse(loaded.contains { $0.roomID == "!room39:example.test" })
        // Too old a room is forgotten; a malformed one is never kept.
        let stale = Self.entry(room: "!stale:example.test", savedAt: Self.now - AppBotChatChipsDiskCache.maximumAgeMs - 1,
                               chips: [chip])
        let malformed = Self.entry(room: "not-a-room", chips: [chip])
        XCTAssertEqual(AppBotChatChipsDiskCache.trimmed([stale, malformed], nowMs: Self.now), [])
    }

    func testCorruptOrForeignFileReadsAsEmptyAndIsCleared() throws {
        let cache = AppBotChatChipsDiskCache(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = cache.fileURL(accountKey: Self.account)
        try Data("{not json".utf8).write(to: url)
        XCTAssertEqual(cache.load(accountKey: Self.account, nowMs: Self.now), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        // A file written for another account under this name is rejected.
        let chip = AppBotChatChipsTests.chip("a", kind: .reply(text: "a"))
        cache.save(accountKey: Self.otherAccount, entries: [Self.entry(chips: [chip])], nowMs: Self.now)
        try FileManager.default.copyItem(at: cache.fileURL(accountKey: Self.otherAccount), to: url)
        XCTAssertEqual(cache.load(accountKey: Self.account, nowMs: Self.now), [])
    }

    // MARK: Signal (`io.atum.chat_chips`)

    func testSignalAcceptsOnlyTheRoomsBotWithAPositiveRevision() {
        func revision(_ json: String, sender: String = AppBotChatChipsCacheTests.bot,
                      botUserID: String? = AppBotChatChipsCacheTests.bot, eventIsEncrypted: Bool = false,
                      roomIsEncrypted: Bool? = false) -> Int64? {
            AppBotChatChipsSignal.revision(sender: sender, botUserID: botUserID, eventIsEncrypted: eventIsEncrypted,
                                           roomIsEncrypted: roomIsEncrypted, contentJSON: json)
        }
        XCTAssertEqual(AppBotChatChipsSignal.eventType, "io.atum.chat_chips")
        XCTAssertEqual(revision(#"{"revision":7}"#), 7)
        XCTAssertEqual(revision(#"{"revision":7,"future":true}"#), 7)
        XCTAssertEqual(revision(#"{"revision":7}"#, roomIsEncrypted: nil), 7)
        // Matched by the room's bot user ID only.
        XCTAssertNil(revision(#"{"revision":7}"#, sender: "@someone:example.test"))
        XCTAssertNil(revision(#"{"revision":7}"#, sender: Self.me))
        XCTAssertNil(revision(#"{"revision":7}"#, botUserID: nil))
        // Only ever plain.
        XCTAssertNil(revision(#"{"revision":7}"#, eventIsEncrypted: true))
        XCTAssertNil(revision(#"{"revision":7}"#, roomIsEncrypted: true))
        // A message is not a signal.
        XCTAssertNil(revision(#"{"revision":7,"body":"hi"}"#))
        XCTAssertNil(revision(#"{"revision":7,"msgtype":"m.text"}"#))
        for bad in [#"{"revision":0}"#, #"{"revision":-1}"#, #"{"revision":1.5}"#, #"{"revision":"2"}"#,
                    #"{"revision":true}"#, #"{"revision":null}"#, #"{}"#, #"[]"#, "nope",
                    #"{"revision":9007199254740992}"#] {
            XCTAssertNil(revision(bad), bad)
        }
        let oversize = #"{"revision":7,"pad":""# + String(repeating: "x", count: 2_000) + #""}"#
        XCTAssertNil(revision(oversize))
    }

    /// Review round 1, fix 1: the store holds every sender's highest signal
    /// from before the room is verified; the lifecycle later reads the app
    /// bot's (by user ID) and replays it.
    func testSignalLedgerHoldsTheBotsHighestRevisionUntilConsumed() {
        var ledger = AppBotChatChipsSignalLedger()
        func record(_ json: String, sender: String = AppBotChatChipsCacheTests.bot, encrypted: Bool = false,
                    room: Bool? = nil) -> Bool {
            ledger.record(sender: sender, ownUserID: Self.me, eventIsEncrypted: encrypted, roomIsEncrypted: room,
                          contentJSON: json)
        }
        XCTAssertNil(ledger.revision(from: Self.bot))
        // Encryption still unknown (not yet verified): held.
        XCTAssertTrue(record(#"{"revision":3}"#))
        XCTAssertFalse(record(#"{"revision":2}"#))
        XCTAssertFalse(record(#"{"revision":3}"#))
        XCTAssertTrue(record(#"{"revision":5}"#))
        XCTAssertEqual(ledger.revision(from: Self.bot), 5)
        // Never mine, never encrypted, never a message.
        XCTAssertFalse(record(#"{"revision":9}"#, sender: Self.me))
        XCTAssertFalse(record(#"{"revision":9}"#, encrypted: true))
        XCTAssertFalse(record(#"{"revision":9}"#, room: true))
        XCTAssertFalse(record(#"{"revision":9,"body":"x"}"#))
        // Another sender is kept apart and never read as the app bot's.
        XCTAssertTrue(record(#"{"revision":9}"#, sender: "@impostor:example.test"))
        XCTAssertEqual(ledger.revision(from: Self.bot), 5)
        XCTAssertNil(ledger.revision(from: ""))
        // Bounded senders.
        for index in 0..<20 { _ = record(#"{"revision":1}"#, sender: "@s\(index):example.test") }
        XCTAssertEqual(ledger.revisions.count, AppBotChatChipsSignalLedger.maximumSenders)
        XCTAssertEqual(ledger.revision(from: Self.bot), 5)
    }

    // MARK: Room evidence

    func testRoomEvidenceNeedsPositiveProofEitherWay() {
        func evidence(open: Bool = true, members: Set<String>? = nil, live: String? = nil,
                      encrypted: Bool? = nil) -> AppBotChatChipsPolicy.RoomEvidence {
            AppBotChatChipsPolicy.roomEvidence(isOpen: open, ownUserID: Self.me, expectedBotUserID: Self.bot,
                                               confirmedMemberUserIDs: members, liveBotUserID: live,
                                               roomIsEncrypted: encrypted)
        }
        XCTAssertEqual(evidence(), .unknown)
        XCTAssertEqual(evidence(encrypted: false), .unknown)
        XCTAssertEqual(evidence(members: [Self.me, Self.bot], live: Self.bot, encrypted: nil), .unknown)
        XCTAssertEqual(evidence(members: [Self.me, Self.bot], live: Self.bot, encrypted: false), .verified)
        XCTAssertEqual(evidence(members: [Self.me, Self.bot], live: Self.bot, encrypted: true), .disproven)
        XCTAssertEqual(evidence(encrypted: true), .disproven)
        XCTAssertEqual(evidence(members: [Self.me, "@other-bot:example.test"]), .disproven)
        XCTAssertEqual(evidence(members: [Self.me, Self.bot, "@friend:example.test"]), .disproven)
        // Confirmed members but the store has not named the bot yet: unknown, not disproven.
        XCTAssertEqual(evidence(members: [Self.me, Self.bot], live: nil, encrypted: false), .unknown)
        XCTAssertEqual(evidence(open: false, encrypted: true), .unavailable)
    }

    func testCachedChipsRenderOnlyWhileUnknownAndForTheSameBot() {
        XCTAssertTrue(AppBotChatChipsPolicy.rendersCached(.unknown, cachedBotUserID: Self.bot, expectedBotUserID: Self.bot))
        XCTAssertFalse(AppBotChatChipsPolicy.rendersCached(.unknown, cachedBotUserID: nil, expectedBotUserID: Self.bot))
        XCTAssertFalse(AppBotChatChipsPolicy.rendersCached(.unknown, cachedBotUserID: "@x:example.test",
                                                           expectedBotUserID: Self.bot))
        XCTAssertFalse(AppBotChatChipsPolicy.rendersCached(.disproven, cachedBotUserID: Self.bot,
                                                           expectedBotUserID: Self.bot))
        XCTAssertFalse(AppBotChatChipsPolicy.rendersCached(.unavailable, cachedBotUserID: Self.bot,
                                                           expectedBotUserID: Self.bot))

        let cached = AppBotChatChipsPolicy.StripFacts(verifiedOneToOneAppBot: false, roomIsEncrypted: nil,
                                                      composerReady: true, replyOrEditActive: false,
                                                      voiceActive: false, draftIsEmpty: true, hasAttachments: false,
                                                      cachedRoomEligible: true)
        XCTAssertTrue(AppBotChatChipsPolicy.stripVisible(cached))
        var facts = cached
        facts.roomIsEncrypted = true
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = cached; facts.draftIsEmpty = false
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = cached; facts.cachedRoomEligible = false
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        // A cached room is never fetched on cache facts alone.
        XCTAssertFalse(AppBotChatChipsPolicy.fetchEligible(verifiedOneToOneAppBot: false, roomIsEncrypted: nil))
    }
}

// MARK: - Controller with cache and signal

@available(macOS 14.0, *)
@MainActor
final class AppBotChatChipsCachedControllerTests: XCTestCase {
    typealias Scope = AppBotChatChipsController.Scope
    typealias Shell = AppBotChatChipsControllerTests.Shell

    let a = AppBotChatChipsTests.chip("a", kind: .reply(text: "a"))
    let b = AppBotChatChipsTests.chip("b", kind: .reply(text: "b"))
    let bot = AppBotChatChipsCacheTests.bot
    let account = AppBotChatChipsCacheTests.account
    var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chips-controller-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func scope(_ generation: UInt64) -> Scope {
        Scope(accountGeneration: generation, slug: "sample-app", roomID: AppBotChatChipsTests.room)
    }

    func response(_ revision: Int64, _ chips: [AppBotChatChip]) -> AppBotChatChipsResponse {
        AppBotChatChipsResponse(revision: revision, cleared: false, chips: chips)
    }

    func controller(_ shell: Shell, generation: UInt64 = 1, delay: Duration = .milliseconds(20))
        -> AppBotChatChipsController {
        let controller = AppBotChatChipsController(
            accountGeneration: 0, transport: shell.transport(), coalesceDelay: delay,
            cache: AppBotChatChipsDiskCache(directory: directory), nowMs: { AppBotChatChipsTests.now })
        controller.beginAccount(generation, accountKey: account)
        return controller
    }

    /// A first run reads and caches; a second run (a relaunch) has the same
    /// chips the moment the account begins, before any read.
    func testAVerifiedReadIsCachedAndSeedsTheNextRun() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a, b]))]
        let first = controller(shell)
        first.confirmRoom(scope(1), botUserID: bot)
        await first.refresh(scope(1))

        let relaunch = controller(Shell(), generation: 7)
        XCTAssertEqual(relaunch.state(for: scope(7))?.response.revision, 4)
        XCTAssertEqual(relaunch.state(for: scope(7))?.response.chips, [a, b])
        XCTAssertEqual(relaunch.verifiedBots[scope(7)], bot)
    }

    func testAnUnverifiedRoomIsNeverCached() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a]))]
        let first = controller(shell)
        await first.refresh(scope(1))
        XCTAssertNotNil(first.state(for: scope(1)))
        XCTAssertNil(controller(Shell(), generation: 2).state(for: scope(2)))
    }

    func testCachedChipsStayWhileReadingAndAFailedReadKeepsThem() async {
        let seed = Shell()
        seed.reads = [.success(response(4, [a]))]
        let first = controller(seed)
        first.confirmRoom(scope(1), botUserID: bot)
        await first.refresh(scope(1))

        let shell = Shell()
        let (release, gate) = AsyncStream<Void>.makeStream()
        shell.reads = [.failure(NativeDomainClientFailure.transportUnavailable)]
        shell.readGate = release
        let chips = controller(shell, generation: 2)
        let read = Task { await chips.refresh(scope(2)) }
        while shell.readScopes.isEmpty { await Task.yield() }
        // Never blanked while the read is in flight.
        XCTAssertEqual(chips.state(for: scope(2))?.response.chips, [a])
        gate.finish()
        await read.value
        XCTAssertEqual(chips.state(for: scope(2))?.response.chips, [a])
    }

    /// Review round 1, fix 2: a served chip set that differs replaces the
    /// one on screen even at the same revision; an identical one is a no-op.
    func testAServedChipSetThatDiffersReplacesItAtAnyRevision() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a])), .success(response(4, [a])), .success(response(4, [a, b])),
                       .success(response(5, [b]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        await chips.refresh(scope(1))
        XCTAssertEqual(chips.state(for: scope(1))?.response.chips, [a])
        await chips.refresh(scope(1))
        XCTAssertEqual(chips.state(for: scope(1))?.response.chips, [a, b])
        await chips.refresh(scope(1))
        XCTAssertEqual(chips.state(for: scope(1))?.response.chips, [b])
        XCTAssertEqual(controller(Shell(), generation: 2).state(for: scope(2))?.response.revision, 5)
    }

    // MARK: Review round 1, fix 2: dismissal revisions

    /// Platform answers a duplicate dismissal `dismissed: true` with the
    /// current revision. That revision must not be stamped onto the old chip
    /// set: the matching signal and the GET at that revision still apply.
    func testADuplicateDismissAnswerNeverStrandsTheOldSet() async throws {
        let c = AppBotChatChipsTests.chip("c", kind: .reply(text: "c"))
        let shell = Shell()
        shell.reads = [.success(response(4, [a, b]))]
        shell.dismissals = [.success(.dismissed(revision: 5))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        await chips.dismiss(scope(1), instanceID: a.instanceID)
        XCTAssertEqual(chips.state(for: scope(1))?.response.revision, 4)
        XCTAssertEqual(chips.state(for: scope(1))?.dismissalRevision, 5)

        // The bot published revision 5 = [c]: its signal is not swallowed.
        shell.reads = [.success(response(5, [c]))]
        XCTAssertTrue(chips.noteSignal(scope(1), revision: 5))
        for _ in 0..<200 where chips.state(for: scope(1))?.response.revision != 5 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(chips.state(for: scope(1))?.visibleChips, [c])
        XCTAssertEqual(chips.state(for: scope(1))?.dismissedAt, [:])
        XCTAssertEqual(chips.state(for: scope(1))?.hidden, [])
    }

    /// A dismissal answer that arrives while a GET for a newer publish is in
    /// flight never cancels or overrides that GET.
    func testALateDismissAnswerNeverCancelsANewerGet() async {
        let c = AppBotChatChipsTests.chip("c", kind: .reply(text: "c"))
        let shell = Shell()
        shell.reads = [.success(response(1, [a, b]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))

        let (release, gate) = AsyncStream<Void>.makeStream()
        shell.reads = [.success(response(3, [c]))]
        shell.readGate = release
        let newer = Task { await chips.refresh(scope(1)) }
        while shell.readScopes.count < 2 { await Task.yield() }
        shell.dismissals = [.success(.dismissed(revision: 2))]
        await chips.dismiss(scope(1), instanceID: a.instanceID)
        gate.finish()
        await newer.value
        XCTAssertEqual(chips.state(for: scope(1))?.response.revision, 3)
        XCTAssertEqual(chips.state(for: scope(1))?.visibleChips, [c])
        XCTAssertEqual(chips.state(for: scope(1))?.dismissedAt, [:])
    }

    /// A GET at or after the answer's revision is the Shell's word, and the
    /// cache never keeps a chip whose dismissal the Shell accepted.
    func testAGetAtTheAnswersRevisionDecidesAndTheCacheDropsAcceptedDismissals() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a, b]))]
        shell.dismissals = [.success(.dismissed(revision: 5))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        await chips.dismiss(scope(1), instanceID: a.instanceID)
        XCTAssertEqual(controller(Shell(), generation: 2).state(for: scope(2))?.response.chips, [b])

        shell.reads = [.success(response(5, [b]))]
        await chips.refresh(scope(1))
        XCTAssertEqual(chips.state(for: scope(1))?.visibleChips, [b])
        XCTAssertEqual(chips.state(for: scope(1))?.dismissedAt, [:])
    }

    // MARK: Review round 1, fix 1: a signal during the open

    /// A signal that lands while the first read is in flight (or before the
    /// room was verified and replayed) still produces a read of the newer
    /// revision after that first read returns an older one.
    func testASignalDuringTheFirstReadStillReadsTheNewerRevision() async throws {
        let shell = Shell()
        let (release, gate) = AsyncStream<Void>.makeStream()
        shell.reads = [.success(response(1, [a])), .success(response(2, [b]))]
        shell.readGate = release
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        let first = Task { await chips.refresh(scope(1)) }
        while shell.readScopes.isEmpty { await Task.yield() }
        XCTAssertTrue(chips.noteSignal(scope(1), revision: 2))
        gate.finish()
        await first.value
        for _ in 0..<200 where chips.state(for: scope(1))?.response.revision != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(chips.state(for: scope(1))?.visibleChips, [b])
        // The replay after verification is the same call; a stale one is a no-op.
        XCTAssertFalse(chips.noteSignal(scope(1), revision: 2))
    }

    /// Review round 2: replaying a signal whose read is already scheduled or
    /// in flight starts no second read that could supersede it.
    func testReplayingAnInFlightSignalDoesNotStartASecondRead() async throws {
        let shell = Shell()
        let (release, gate) = AsyncStream<Void>.makeStream()
        shell.reads = [.success(response(2, [b])), .success(response(2, [b]))]
        shell.readGate = release
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        XCTAssertTrue(chips.noteSignal(scope(1), revision: 2))
        while shell.readScopes.isEmpty { await Task.yield() }
        XCTAssertFalse(chips.noteSignal(scope(1), revision: 2), "the same revision is already being read")
        gate.finish()
        for _ in 0..<200 where chips.state(for: scope(1))?.response.revision != 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(shell.readScopes.count, 1)
        XCTAssertEqual(chips.state(for: scope(1))?.visibleChips, [b])
    }

    // MARK: Review round 1, fix 5: room facts by room ID

    func testRoomFactsPurgeTheRoomUnderEveryScope() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a])), .success(response(4, [a])), .success(response(4, [a]))]
        let chips = controller(shell)
        let other = Scope(accountGeneration: 1, slug: "other-app", roomID: AppBotChatChipsTests.room)
        let elsewhere = Scope(accountGeneration: 1, slug: "sample-app", roomID: "!elsewhere:example.test")
        for each in [scope(1), other, elsewhere] {
            chips.confirmRoom(each, botUserID: bot)
            await chips.refresh(each)
        }
        let me = AppBotChatChipsCacheTests.me
        // Unknown facts, and exactly me plus the verified bot, change nothing.
        chips.reconcileRoomFacts(roomID: AppBotChatChipsTests.room, ownUserID: me, confirmedMemberUserIDs: nil,
                                 roomIsEncrypted: nil)
        chips.reconcileRoomFacts(roomID: AppBotChatChipsTests.room, ownUserID: me,
                                 confirmedMemberUserIDs: [me, bot], roomIsEncrypted: false)
        XCTAssertNotNil(chips.state(for: scope(1)))
        XCTAssertNotNil(chips.state(for: other))

        // A third member joins: both scopes of that room go, here and on disk.
        chips.reconcileRoomFacts(roomID: AppBotChatChipsTests.room, ownUserID: me,
                                 confirmedMemberUserIDs: [me, bot, "@friend:example.test"], roomIsEncrypted: false)
        XCTAssertNil(chips.state(for: scope(1)))
        XCTAssertNil(chips.state(for: other))
        XCTAssertNotNil(chips.state(for: elsewhere))
        let relaunch = controller(Shell(), generation: 2)
        XCTAssertNil(relaunch.state(for: scope(2)))
        XCTAssertNotNil(relaunch.state(for: Scope(accountGeneration: 2, slug: "sample-app",
                                                  roomID: "!elsewhere:example.test")))
    }

    func testKnownEncryptionOrAnotherBotPurgesTheRoom() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a])), .success(response(4, [a]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        let me = AppBotChatChipsCacheTests.me
        chips.reconcileRoomFacts(roomID: AppBotChatChipsTests.room, ownUserID: me, confirmedMemberUserIDs: nil,
                                 roomIsEncrypted: true)
        XCTAssertNil(chips.state(for: scope(1)))

        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        chips.reconcileRoomFacts(roomID: AppBotChatChipsTests.room, ownUserID: me,
                                 confirmedMemberUserIDs: [me, "@other-bot:example.test"], roomIsEncrypted: false)
        XCTAssertNil(chips.state(for: scope(1)))
        XCTAssertNil(chips.verifiedBots[scope(1)])
    }

    func testForgettingADisprovenRoomDropsItHereAndOnDisk() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        chips.forgetRoom(scope(1))
        XCTAssertNil(chips.state(for: scope(1)))
        XCTAssertNil(chips.verifiedBots[scope(1)])
        XCTAssertNil(controller(Shell(), generation: 2).state(for: scope(2)))
    }

    func testAnotherBotForTheRoomReplacesTheCachedFacts() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        chips.confirmRoom(scope(1), botUserID: "@new-bot:example.test")
        XCTAssertNil(chips.state(for: scope(1)))
        XCTAssertEqual(chips.verifiedBots[scope(1)], "@new-bot:example.test")
    }

    func testAccountChangeAndSignOutPurgeTheDiskCache() async {
        let shell = Shell()
        shell.reads = [.success(response(4, [a]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        chips.beginAccount(2, accountKey: AppBotChatChipsCacheTests.otherAccount)
        XCTAssertTrue(chips.states.isEmpty)
        XCTAssertTrue(chips.verifiedBots.isEmpty)
        chips.beginAccount(3, accountKey: account)
        XCTAssertNil(chips.state(for: scope(3)), "switching away deleted the previous account's file")

        shell.reads = [.success(response(4, [a]))]
        chips.confirmRoom(scope(3), botUserID: bot)
        await chips.refresh(scope(3))
        chips.beginAccount(4)
        XCTAssertNil(controller(Shell(), generation: 5).state(for: scope(5)), "sign-out removed every file")
    }

    // MARK: Signal

    func testASignalReadsOnceOnlyForANewerRevision() async throws {
        let shell = Shell()
        shell.reads = [.success(response(4, [a]))]
        let chips = controller(shell)
        chips.confirmRoom(scope(1), botUserID: bot)
        await chips.refresh(scope(1))
        XCTAssertEqual(shell.readScopes.count, 1)

        XCTAssertFalse(chips.noteSignal(scope(1), revision: 3))
        XCTAssertFalse(chips.noteSignal(scope(1), revision: 4))
        XCTAssertFalse(chips.noteSignal(scope(2), revision: 9), "another account's scope never reads")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(shell.readScopes.count, 1)

        shell.reads = [.success(response(6, [b]))]
        XCTAssertTrue(chips.noteSignal(scope(1), revision: 5))
        XCTAssertTrue(chips.noteSignal(scope(1), revision: 6))
        for _ in 0..<200 where chips.state(for: scope(1))?.response.revision != 6 {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(shell.readScopes.count, 2, "a burst of signals makes one read")
        XCTAssertEqual(chips.state(for: scope(1))?.response.chips, [b])
    }

    func testASignalBeforeAnyReadAsksForOne() async throws {
        let shell = Shell()
        shell.reads = [.success(response(1, [a]))]
        let chips = AppBotChatChipsController(accountGeneration: 1, transport: shell.transport(),
                                              coalesceDelay: .milliseconds(20))
        XCTAssertTrue(chips.noteSignal(scope(1), revision: 1))
        XCTAssertFalse(chips.noteSignal(scope(1), revision: 0))
        for _ in 0..<200 where chips.state(for: scope(1)) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(chips.state(for: scope(1))?.response.revision, 1)
    }
}
