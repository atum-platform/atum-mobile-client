@testable import AtumMobile
import AtumChat
import Foundation
import MatrixRustSDK
import XCTest

/// P0-iOS-A: room creation outcome classification, single-flight deduplication,
/// and bounded retry gate behavior for direct rooms and groups.
@MainActor
final class RoomCreationRetryTests: XCTestCase {
    private enum StubTransportError: Error {
        case timedOut
        case sessionNotCurrent
        case directAccountDataOffline
    }

    private func makeRoomRow(
        roomID: String,
        displayName: String,
        isDirect: Bool,
        memberUserIDs: [String] = [],
        memberCount: UInt64? = nil,
        sampled: [String] = [],
        isEncrypted: Bool? = false,
        createdBy: String? = nil,
        createdAt: UInt64? = nil
    ) -> LiveMatrixRoomRow {
        var row = LiveMatrixRoomRow(
            roomID: roomID,
            displayName: displayName,
            avatarURL: nil,
            latestText: nil,
            latestPreviewContent: .none,
            latestSenderID: nil,
            latestSenderName: nil,
            latestIsOwn: false,
            latestIsNotice: false,
            latestSendState: .sent,
            latestTimestamp: nil,
            unreadCount: 0,
            notificationCount: 0,
            highlightCount: 0,
            isMarkedUnread: false,
            isFavourite: false,
            isMuted: false,
            isDirect: isDirect,
            memberUserIDs: memberUserIDs,
            sampledMemberUserIDs: sampled,
            memberCount: memberCount ?? UInt64(memberUserIDs.count + 1),
            roomType: nil,
            isEncrypted: isEncrypted
        )
        row.createSenderUserID = createdBy
        row.createdAtMilliseconds = createdAt
        return row
    }

    // MARK: - RoomCreationFailureClassifier

    func testPreDispatchFailuresAreAlwaysDefinite() {
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            LiveMatrixAdapterFailure.unavailable, dispatchedCreateRoom: false
        ))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            StubTransportError.sessionNotCurrent, dispatchedCreateRoom: false
        ))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            StubTransportError.directAccountDataOffline, dispatchedCreateRoom: false
        ))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            CancellationError(), dispatchedCreateRoom: false
        ))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            ClientError.Generic(msg: "offline before dispatch", details: nil),
            dispatchedCreateRoom: false
        ))
        XCTAssertEqual(
            RoomCreationFailureClassifier.outcome(
                for: LiveMatrixAdapterFailure.unavailable,
                dispatchedCreateRoom: false
            ),
            .definiteFailure
        )
    }

    func testPostDispatchMatrixApiAndSecurityRefusalsAreDefinite() {
        let rateLimited = ClientError.MatrixApi(
            kind: .limitExceeded(retryAfterMs: 1_000),
            code: "M_LIMIT_EXCEEDED",
            msg: "Too many requests",
            details: nil
        )
        let forbidden = ClientError.MatrixApi(
            kind: .forbidden,
            code: "M_FORBIDDEN",
            msg: "Forbidden",
            details: nil
        )
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(rateLimited, dispatchedCreateRoom: true))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(forbidden, dispatchedCreateRoom: true))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            MatrixSecurityFailure.sessionUnavailable, dispatchedCreateRoom: true
        ))
        XCTAssertTrue(RoomCreationFailureClassifier.isDefinite(
            LiveMatrixAdapterFailure.unavailable, dispatchedCreateRoom: true
        ))
        XCTAssertEqual(
            RoomCreationFailureClassifier.outcome(for: rateLimited, dispatchedCreateRoom: true),
            .definiteFailure
        )
    }

    func testPostDispatchGenericAndUnknownErrorsAreAmbiguous() {
        let generic = ClientError.Generic(msg: "connection reset", details: nil)
        XCTAssertFalse(RoomCreationFailureClassifier.isDefinite(generic, dispatchedCreateRoom: true))
        XCTAssertFalse(RoomCreationFailureClassifier.isDefinite(
            StubTransportError.timedOut, dispatchedCreateRoom: true
        ))
        XCTAssertEqual(
            RoomCreationFailureClassifier.outcome(for: generic, dispatchedCreateRoom: true),
            .ambiguousFailure
        )
    }

    // MARK: - Single-Flight Deduplication

    func testConcurrentDoubleTapDeduplicatesInFlightAndClearsOnFailure() async {
        let singleFlight = RoomCreationSingleFlight<String>()
        var invocations = 0
        var releaseFirst: CheckedContinuation<RoomCreationOutcome, Never>?

        let first = Task { @MainActor in
            await singleFlight.run(key: "@lan:atum.test") {
                invocations += 1
                return await withCheckedContinuation { continuation in
                    releaseFirst = continuation
                }
            }
        }
        await Task.yield()

        let second = Task { @MainActor in
            await singleFlight.run(key: "@lan:atum.test") {
                invocations += 1
                return .created("!unexpected:atum.test")
            }
        }
        await Task.yield()

        XCTAssertEqual(singleFlight.activeCount, 1)
        XCTAssertEqual(invocations, 1)

        releaseFirst?.resume(returning: .definiteFailure)
        let outcome1 = await first.value
        let outcome2 = await second.value

        XCTAssertEqual(outcome1, .definiteFailure)
        XCTAssertEqual(outcome2, .definiteFailure)
        XCTAssertEqual(singleFlight.activeCount, 0)

        // Subsequent retry after failure is not stuck on the failed task.
        let retryOutcome = await singleFlight.run(key: "@lan:atum.test") {
            invocations += 1
            return .created("!dm1:atum.test")
        }
        XCTAssertEqual(retryOutcome, .created("!dm1:atum.test"))
        XCTAssertEqual(invocations, 2)
        XCTAssertEqual(singleFlight.activeCount, 0)
    }

    // MARK: - RoomCreationRetryController & RoomCreationRetryGate

    func testPreDispatchAndMatrixApiDefiniteFailuresDoNotLatch() async {
        let controller = RoomCreationRetryController()
        var rooms: [LiveMatrixRoomRow] = []
        var createCalls = 0
        var waitCalls = 0

        let first = await controller.run(
            key: "@lan:atum.test",
            uptime: { 100 },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@lan:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return RoomCreationFailureClassifier.outcome(
                    for: LiveMatrixAdapterFailure.unavailable,
                    dispatchedCreateRoom: false
                )
            },
            waitForRoom: { _, _ in
                waitCalls += 1
                return nil
            }
        )

        XCTAssertNil(first)
        XCTAssertEqual(createCalls, 1)
        XCTAssertEqual(waitCalls, 0, "Definite failure must not stall in waitFor*")
        XCTAssertTrue(controller.gate.entries.isEmpty)

        // Second attempt hits Matrix API refusal (M_LIMIT_EXCEEDED) — also definite, still does not latch.
        let second = await controller.run(
            key: "@lan:atum.test",
            uptime: { 101 },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@lan:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                let apiError = ClientError.MatrixApi(
                    kind: .limitExceeded(retryAfterMs: 1_000),
                    code: "M_LIMIT_EXCEEDED",
                    msg: "rate limited",
                    details: nil
                )
                return RoomCreationFailureClassifier.outcome(for: apiError, dispatchedCreateRoom: true)
            },
            waitForRoom: { _, _ in
                waitCalls += 1
                return nil
            }
        )

        XCTAssertNil(second)
        XCTAssertEqual(createCalls, 2)
        XCTAssertEqual(waitCalls, 0)
        XCTAssertTrue(controller.gate.entries.isEmpty)

        // Third attempt immediately calls createRoom and opens the room.
        let third = await controller.run(
            key: "@lan:atum.test",
            uptime: { 102 },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@lan:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                rooms = [self.makeRoomRow(
                    roomID: "!dm-lan:atum.test",
                    displayName: "Lan",
                    isDirect: true,
                    memberUserIDs: ["@lan:atum.test"]
                )]
                return .created("!dm-lan:atum.test")
            },
            waitForRoom: { preferred, _ in
                waitCalls += 1
                return preferred
            }
        )

        XCTAssertEqual(third, "!dm-lan:atum.test")
        XCTAssertEqual(createCalls, 3)
        XCTAssertEqual(waitCalls, 1)
        XCTAssertTrue(controller.gate.entries.isEmpty)
    }

    func testAmbiguousFailureReusesSyncedRoomWithoutSecondCreate() async {
        let controller = RoomCreationRetryController()
        var rooms = [makeRoomRow(roomID: "!existing:atum.test", displayName: "Old", isDirect: false)]
        var now: TimeInterval = 200
        var createCalls = 0
        let groupKey = "Lunch\n@lan:atum.test"

        // First attempt hits post-dispatch ambiguous transport error and initial wait misses the room.
        let first = await controller.run(
            key: groupKey,
            uptime: { now },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { baseline in
                HomeGroupPolicy.matchingRoomID(
                    in: rooms, named: "Lunch", participants: ["@lan:atum.test"], excluding: baseline
                )
            },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return RoomCreationFailureClassifier.outcome(
                    for: ClientError.Generic(msg: "timeout", details: nil),
                    dispatchedCreateRoom: true
                )
            },
            waitForRoom: { _, _ in nil }
        )

        XCTAssertNil(first)
        XCTAssertEqual(createCalls, 1)
        XCTAssertNotNil(controller.gate.entries[groupKey])

        // Sync now delivers the created group room.
        // Retry MUST check baseline diff FIRST and reuse it without calling createRoom again!
        now = 205
        rooms.append(makeRoomRow(
            roomID: "!lunch-new:atum.test", displayName: "Lunch", isDirect: false,
            memberUserIDs: ["@lan:atum.test"]
        ))

        let retry = await controller.run(
            key: groupKey,
            uptime: { now },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { baseline in
                HomeGroupPolicy.matchingRoomID(
                    in: rooms, named: "Lunch", participants: ["@lan:atum.test"], excluding: baseline
                )
            },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return .created("!duplicate:atum.test")
            },
            waitForRoom: { _, _ in
                XCTFail("Synced room should open immediately without waiting")
                return nil
            }
        )

        XCTAssertEqual(retry, "!lunch-new:atum.test")
        XCTAssertEqual(createCalls, 1)
        XCTAssertTrue(controller.gate.entries.isEmpty)
    }

    func testAmbiguousFailureIgnoresUnrelatedSyncAndExpiresOnCooldown() async {
        let controller = RoomCreationRetryController()
        var rooms: [LiveMatrixRoomRow] = []
        var now: TimeInterval = 500
        var createCalls = 0

        let first = await controller.run(
            key: "@minh:atum.test",
            uptime: { now },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@minh:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return .ambiguousFailure
            },
            waitForRoom: { _, _ in nil }
        )
        XCTAssertNil(first)
        XCTAssertEqual(createCalls, 1)

        // A retry before the 15 s cooldown observes sync without creating
        // again, even though unrelated roster updates were published.
        now = 514
        let earlyRetry = await controller.run(
            key: "@minh:atum.test",
            uptime: { now },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@minh:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return .created("!dup:atum.test")
            },
            waitForRoom: { _, _ in nil }
        )
        XCTAssertNil(earlyRetry)
        XCTAssertEqual(createCalls, 1)

        // The cooldown passes without the room appearing: retry creates cleanly.
        now = 515
        let recovered = await controller.run(
            key: "@minh:atum.test",
            uptime: { now },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@minh:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                rooms = [self.makeRoomRow(
                    roomID: "!dm-minh:atum.test",
                    displayName: "Minh",
                    isDirect: true,
                    memberUserIDs: ["@minh:atum.test"]
                )]
                return .created("!dm-minh:atum.test")
            },
            waitForRoom: { preferred, _ in preferred }
        )

        XCTAssertEqual(recovered, "!dm-minh:atum.test")
        XCTAssertEqual(createCalls, 2)
        XCTAssertTrue(controller.gate.entries.isEmpty)
    }

    func testAmbiguousFailureExpiresAfterCooldownWithoutSyncAdvance() throws {
        var gate = RoomCreationRetryGate()
        gate.recordAmbiguousFailure(
            key: "@an:atum.test",
            baseline: ["!old:atum.test"],
            failedAt: 1_000
        )

        // Just before 15s cooldown: still observes sync.
        let beforeExpiry = gate.nextAction(
            for: "@an:atum.test",
            uptime: 1_014.9,
            existingRoom: { _ in nil },
            containsRoom: { _ in false }
        )
        let token = try XCTUnwrap(gate.token(for: "@an:atum.test"))
        XCTAssertEqual(beforeExpiry, .observeAmbiguous(baseline: ["!old:atum.test"], token: token))

        // At 15s cooldown: expires and permits a fresh createRoom.
        let atExpiry = gate.nextAction(
            for: "@an:atum.test",
            uptime: 1_015.0,
            existingRoom: { _ in nil },
            containsRoom: { _ in false }
        )
        XCTAssertEqual(atExpiry, .create)
        XCTAssertTrue(gate.entries.isEmpty)
    }

    func testCreatedButSlowSyncReusesKnownRoomIDWithoutDuplicateCreate() async {
        let controller = RoomCreationRetryController()
        var rooms: [LiveMatrixRoomRow] = []
        var createCalls = 0
        var observedPreferredIDs: [String?] = []

        // First attempt creates !new:test on the server, but initial 10s waitFor* times out.
        let first = await controller.run(
            key: "@hoa:atum.test",
            uptime: { 300 },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@hoa:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return .created("!new:test")
            },
            waitForRoom: { preferred, _ in
                observedPreferredIDs.append(preferred)
                return nil
            }
        )

        XCTAssertNil(first)
        XCTAssertEqual(createCalls, 1)
        XCTAssertEqual(observedPreferredIDs, ["!new:test"])
        XCTAssertEqual(controller.gate.entries["@hoa:atum.test"], .created(roomID: "!new:test", baseline: []))

        // Retry while still not yet in session.rooms: waits on known !new:test, never calls createRoom again.
        let second = await controller.run(
            key: "@hoa:atum.test",
            uptime: { 320 },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { _ in HomeAddFriendPolicy.existingRoomID(in: rooms, matrixUserID: "@hoa:atum.test") },
            containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return .created("!duplicate:test")
            },
            waitForRoom: { preferred, _ in
                observedPreferredIDs.append(preferred)
                // Simulate !new:test arriving during the retry's wait.
                rooms.append(self.makeRoomRow(
                    roomID: "!new:test",
                    displayName: "Hoa",
                    isDirect: true,
                    memberUserIDs: ["@hoa:atum.test"]
                ))
                return preferred
            }
        )

        XCTAssertEqual(second, "!new:test")
        XCTAssertEqual(createCalls, 1, "Must never call createRoom a second time once roomID is known")
        XCTAssertEqual(observedPreferredIDs, ["!new:test", "!new:test"])
        XCTAssertTrue(controller.gate.entries.isEmpty)
    }

    // MARK: - R1 P1: a confirmed group room ID is authoritative

    func testGroupMatchRequiresTheExactSelectedParticipants() {
        let selected: Set<String> = ["@lan:atum.test", "@minh:atum.test"]
        let sameNameOtherPeople = makeRoomRow(
            roomID: "!other:atum.test", displayName: "Lunch", isDirect: false,
            memberUserIDs: ["@lan:atum.test", "@hoa:atum.test"]
        )
        let sameNameSubset = makeRoomRow(
            roomID: "!subset:atum.test", displayName: "Lunch", isDirect: false,
            memberUserIDs: ["@lan:atum.test"]
        )
        let sameNameExtraMember = makeRoomRow(
            roomID: "!extra:atum.test", displayName: "Lunch", isDirect: false,
            memberUserIDs: ["@lan:atum.test", "@minh:atum.test", "@hoa:atum.test"]
        )
        let exact = makeRoomRow(
            roomID: "!mine:atum.test", displayName: "Lunch", isDirect: false,
            memberUserIDs: ["@minh:atum.test", "@lan:atum.test"]
        )
        let otherName = makeRoomRow(
            roomID: "!dinner:atum.test", displayName: "Dinner", isDirect: false,
            memberUserIDs: ["@lan:atum.test", "@minh:atum.test"]
        )

        XCTAssertNil(HomeGroupPolicy.matchingRoomID(
            in: [sameNameOtherPeople, sameNameSubset, sameNameExtraMember, otherName],
            named: "Lunch", participants: selected, excluding: []
        ), "A same-name group with different people must never match")
        XCTAssertEqual(HomeGroupPolicy.matchingRoomID(
            in: [sameNameOtherPeople, sameNameSubset, exact],
            named: "Lunch", participants: selected, excluding: []
        ), "!mine:atum.test")
        XCTAssertNil(HomeGroupPolicy.matchingRoomID(
            in: [exact], named: "Lunch", participants: selected, excluding: ["!mine:atum.test"]
        ), "Rooms visible before the attempt are never treated as the new group")
    }

    func testGroupMatchAcceptsAnUnconfirmedSampleOnlyAsASubsetWithExactCount() {
        let selected = Set((1...7).map { "@p\($0):atum.test" })
        let heroes = (1...5).map { "@p\($0):atum.test" }
        let capped = makeRoomRow(
            roomID: "!big:atum.test", displayName: "Team", isDirect: false,
            memberUserIDs: heroes, memberCount: 8
        )
        XCTAssertTrue(HomeGroupPolicy.hasExactParticipants(capped, selected))

        var confirmed = capped
        confirmed.membersConfirmed = true
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(confirmed, selected),
                       "A confirmed member list must equal the selection exactly")

        let wrongCount = makeRoomRow(
            roomID: "!big2:atum.test", displayName: "Team", isDirect: false,
            memberUserIDs: heroes, memberCount: 9
        )
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(wrongCount, selected))

        let stranger = makeRoomRow(
            roomID: "!big3:atum.test", displayName: "Team", isDirect: false,
            memberUserIDs: Array(heroes.dropLast()) + ["@stranger:atum.test"], memberCount: 8
        )
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(stranger, selected))
    }

    func testConfirmedCreatedRoomIsNeverSwappedForAnotherMatchingRoom() {
        var gate = RoomCreationRetryGate()
        let token = gate.recordCreatedAwaitingSync(key: "Lunch\n@lan", roomID: "!mine:atum.test", baseline: [])

        // Another group with the same name (even the same people) is visible,
        // but the confirmed room is not yet synced: keep waiting for it.
        let decision = gate.nextAction(
            for: "Lunch\n@lan",
            uptime: 0,
            existingRoom: { _ in "!other:atum.test" },
            containsRoom: { $0 == "!other:atum.test" }
        )
        XCTAssertEqual(decision, .awaitCreated(roomID: "!mine:atum.test", baseline: [], token: token))
        XCTAssertEqual(gate.entries["Lunch\n@lan"], .created(roomID: "!mine:atum.test", baseline: []))

        let synced = gate.nextAction(
            for: "Lunch\n@lan",
            uptime: 0,
            existingRoom: { _ in "!other:atum.test" },
            containsRoom: { _ in true }
        )
        XCTAssertEqual(synced, .openExisting("!mine:atum.test"))
        XCTAssertTrue(gate.entries.isEmpty)
    }

    // MARK: - R1 P1: an older attempt cannot erase a newer confirmed create

    func testAmbiguousResultNeverReplacesAConfirmedRoomAndStaleTokensDoNotClear() throws {
        var gate = RoomCreationRetryGate()
        let ambiguousToken = try XCTUnwrap(gate.recordAmbiguousFailure(
            key: "k", baseline: [], failedAt: 0
        ))
        let createdToken = gate.recordCreatedAwaitingSync(key: "k", roomID: "!new:atum.test", baseline: [])
        XCTAssertNotEqual(ambiguousToken, createdToken)

        XCTAssertNil(gate.recordAmbiguousFailure(key: "k", baseline: [], failedAt: 1))
        gate.clear(key: "k", token: ambiguousToken)
        XCTAssertEqual(gate.entries["k"], .created(roomID: "!new:atum.test", baseline: []))

        gate.clear(key: "k", token: createdToken)
        XCTAssertTrue(gate.entries.isEmpty)
    }

    func testOlderAmbiguousWaiterCannotEraseNewerConfirmedCreate() async {
        let controller = RoomCreationRetryController()
        let key = "Lunch\n@lan:atum.test"
        var now: TimeInterval = 100
        var resumeOlderWaiter: CheckedContinuation<String?, Never>?
        var createCalls = 0

        let older = Task { @MainActor in
            await controller.run(
                key: key,
                uptime: { now },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { _ in false },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    return .ambiguousFailure
                },
                waitForRoom: { _, _ in
                    await withCheckedContinuation { resumeOlderWaiter = $0 }
                }
            )
        }
        while resumeOlderWaiter == nil { await Task.yield() }

        // The cooldown passes; a newer attempt creates and gets a confirmed ID,
        // but its own sync wait times out.
        now = 120
        let newer = await controller.run(
            key: key,
            uptime: { now },
            currentRoomIDs: { [] },
            existingRoom: { _ in nil },
            containsRoom: { _ in false },
            isSessionCurrent: { true },
            create: {
                createCalls += 1
                return .created("!confirmed:atum.test")
            },
            waitForRoom: { _, _ in nil }
        )
        XCTAssertNil(newer)
        XCTAssertEqual(createCalls, 2)
        XCTAssertEqual(controller.gate.entries[key], .created(roomID: "!confirmed:atum.test", baseline: []))

        // The older attempt's sync waiter now returns: it must not clear the
        // newer confirmed record.
        resumeOlderWaiter?.resume(returning: "!confirmed:atum.test")
        _ = await older.value
        XCTAssertEqual(controller.gate.entries[key], .created(roomID: "!confirmed:atum.test", baseline: []))
    }

    func testDefiniteFailureDoesNotClearAConcurrentAttemptsRecord() async {
        let controller = RoomCreationRetryController()
        let key = "@lan:atum.test"
        var releaseCreate: CheckedContinuation<RoomCreationOutcome, Never>?

        let pending = Task { @MainActor in
            await controller.run(
                key: key,
                uptime: { 0 },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { _ in false },
                isSessionCurrent: { true },
                create: { await withCheckedContinuation { releaseCreate = $0 } },
                waitForRoom: { _, _ in nil }
            )
        }
        while releaseCreate == nil { await Task.yield() }

        // A concurrent attempt confirms a room while the first is in flight.
        _ = await controller.run(
            key: key,
            uptime: { 0 },
            currentRoomIDs: { [] },
            existingRoom: { _ in nil },
            containsRoom: { _ in false },
            isSessionCurrent: { true },
            create: { .created("!confirmed:atum.test") },
            waitForRoom: { _, _ in nil }
        )
        releaseCreate?.resume(returning: .definiteFailure)
        _ = await pending.value
        XCTAssertEqual(controller.gate.entries[key], .created(roomID: "!confirmed:atum.test", baseline: []))
    }

    // MARK: - R1 P1: a cancelled caller never dispatches a create

    func testAlreadyCancelledCallerNeverStartsOrJoinsACreate() async {
        let singleFlight = RoomCreationSingleFlight<String>()
        var invocations = 0

        let cancelled = Task { @MainActor in
            await singleFlight.run(key: "@lan:atum.test") {
                invocations += 1
                return .created("!unexpected:atum.test")
            }
        }
        cancelled.cancel()
        let outcome = await cancelled.value
        XCTAssertEqual(outcome, .definiteFailure)
        XCTAssertEqual(invocations, 0)
        XCTAssertEqual(singleFlight.activeCount, 0)

        // A cancelled caller also never joins someone else's attempt.
        var release: CheckedContinuation<RoomCreationOutcome, Never>?
        let owner = Task { @MainActor in
            await singleFlight.run(key: "@lan:atum.test") {
                invocations += 1
                return await withCheckedContinuation { release = $0 }
            }
        }
        while release == nil { await Task.yield() }
        let joiner = Task { @MainActor in
            await singleFlight.run(key: "@lan:atum.test") {
                invocations += 1
                return .created("!unexpected:atum.test")
            }
        }
        joiner.cancel()
        let joined = await joiner.value
        XCTAssertEqual(joined, .definiteFailure)
        release?.resume(returning: .created("!dm:atum.test"))
        let owned = await owner.value
        XCTAssertEqual(owned, .created("!dm:atum.test"))
        XCTAssertEqual(invocations, 1)
    }

    func testOwnerCancellationReachesTheOperationBeforeDispatch() async {
        let singleFlight = RoomCreationSingleFlight<String>()
        var dispatched = false
        var resumePreDispatchRead: CheckedContinuation<Void, Never>?

        let owner = Task { @MainActor in
            await singleFlight.run(key: "Lunch") {
                // Stands in for the pre-dispatch reads, then the
                // `Task.checkCancellation()` placed right before `createRoom`.
                await withCheckedContinuation { resumePreDispatchRead = $0 }
                do {
                    try Task.checkCancellation()
                } catch {
                    return RoomCreationFailureClassifier.outcome(for: error, dispatchedCreateRoom: false)
                }
                dispatched = true
                return .created("!lunch:atum.test")
            }
        }
        while resumePreDispatchRead == nil { await Task.yield() }
        owner.cancel()
        resumePreDispatchRead?.resume()
        let outcome = await owner.value
        XCTAssertEqual(outcome, .definiteFailure)
        XCTAssertFalse(dispatched, "The caller's cancellation must reach the create path")
        XCTAssertEqual(singleFlight.activeCount, 0)
    }

    func testCancelledCallerNeverCallsCreateThroughTheRetryGate() async {
        let controller = RoomCreationRetryController()
        var createCalls = 0
        let cancelled = Task { @MainActor in
            await controller.run(
                key: "@lan:atum.test",
                uptime: { 0 },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { _ in false },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    return .created("!unexpected:atum.test")
                },
                waitForRoom: { preferred, _ in preferred }
            )
        }
        cancelled.cancel()
        let result = await cancelled.value
        XCTAssertNil(result)
        XCTAssertEqual(createCalls, 0)
        XCTAssertTrue(controller.gate.entries.isEmpty)
    }

    // MARK: - R1 P1: the arbitrated app-bot create keeps duplicate protection

    /// Mirrors `AppStartChatPort.createPlainChat`: a confirmed ID is returned
    /// without a sync wait; an ambiguous create is remembered so a retry finds
    /// the bot's new room instead of dispatching a second create.
    func testAppBotAmbiguousCreateIsNotDuplicatedOnRetry() async {
        let controller = RoomCreationRetryController()
        let bot = "@app-bot:atum.test"
        let olderDM = makeRoomRow(
            roomID: "!older:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot]
        )
        var rooms = [olderDM]
        var now: TimeInterval = 50
        var createCalls = 0

        func attempt(_ outcome: RoomCreationOutcome) async -> String? {
            await controller.run(
                key: bot,
                uptime: { now },
                currentRoomIDs: { Set(rooms.map(\.roomID)) },
                existingRoom: { baseline in
                    HomeAddFriendPolicy.existingRoomID(
                        in: rooms.filter { !baseline.contains($0.roomID) }, matrixUserID: bot
                    )
                },
                containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    return outcome
                },
                waitForRoom: { preferred, baseline in
                    if let preferred { return preferred }
                    return HomeAddFriendPolicy.existingRoomID(
                        in: rooms.filter { !baseline.contains($0.roomID) }, matrixUserID: bot
                    )
                }
            )
        }

        // The create reached Matrix but the response was lost; the older DM
        // with the bot (visible before the attempt) is never handed back.
        let first = await attempt(.ambiguousFailure)
        XCTAssertNil(first)
        XCTAssertEqual(createCalls, 1)

        // Retry before sync advanced or the cooldown passed: no second create.
        now = 55
        let early = await attempt(.created("!duplicate:atum.test"))
        XCTAssertNil(early)
        XCTAssertEqual(createCalls, 1)

        // Sync delivers the room the lost response created: reuse it.
        rooms.append(makeRoomRow(
            roomID: "!landed:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot]
        ))
        let reused = await attempt(.created("!duplicate:atum.test"))
        XCTAssertEqual(reused, "!landed:atum.test")
        XCTAssertEqual(createCalls, 1)
        XCTAssertTrue(controller.gate.entries.isEmpty)

        // A clean create returns its confirmed ID at once, without a sync wait.
        let fresh = RoomCreationRetryController()
        let confirmed = await fresh.run(
            key: bot,
            uptime: { 0 },
            currentRoomIDs: { [] },
            existingRoom: { _ in nil },
            containsRoom: { _ in false },
            isSessionCurrent: { true },
            create: { .created("!bot:atum.test") },
            waitForRoom: { preferred, _ in preferred }
        )
        XCTAssertEqual(confirmed, "!bot:atum.test")
        XCTAssertTrue(fresh.gate.entries.isEmpty)
    }

    // MARK: - R2 P1: a partial member sample identifies the new group

    func testRosterSampleKeepsIncompleteMembersAndHeroesWithoutThisAccount() {
        let partial = [
            LiveMatrixMemberRow(userID: "@me:atum.test", displayName: "Me", avatarURL: nil),
            LiveMatrixMemberRow(userID: "@lan:atum.test", displayName: "Lan", avatarURL: nil),
        ]
        XCTAssertEqual(
            LiveMatrixRoomRow.sampledMembers(read: partial, heroes: ["@minh:atum.test", "@lan:atum.test"],
                                             ownUserID: "@me:atum.test"),
            ["@lan:atum.test", "@minh:atum.test"]
        )
        XCTAssertEqual(LiveMatrixRoomRow.sampledMembers(read: nil, heroes: [], ownUserID: "@me:atum.test"), [])
    }

    func testGroupWithPartialSampleBelowFiveAndExactCountMatches() {
        let selected = Set((1...5).map { "@p\($0):atum.test" })
        let partial = makeRoomRow(
            roomID: "!new:atum.test", displayName: "Team", isDirect: false,
            memberCount: 6, sampled: ["@p1:atum.test", "@p2:atum.test", "@p3:atum.test"]
        )
        XCTAssertEqual(HomeGroupPolicy.matchingRoomID(
            in: [partial], named: "Team", participants: selected, excluding: []
        ), "!new:atum.test")

        let withStranger = makeRoomRow(
            roomID: "!other:atum.test", displayName: "Team", isDirect: false,
            memberCount: 6, sampled: ["@p1:atum.test", "@stranger:atum.test"]
        )
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(withStranger, selected))
        let noSample = makeRoomRow(roomID: "!blank:atum.test", displayName: "Team", isDirect: false, memberCount: 6)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(noSample, selected))
        let wrongCount = makeRoomRow(
            roomID: "!big:atum.test", displayName: "Team", isDirect: false,
            memberCount: 7, sampled: ["@p1:atum.test"]
        )
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(wrongCount, selected))
    }

    func testAmbiguousGroupRetryReusesPartiallySyncedRoomInsteadOfCreatingAgain() async {
        let controller = RoomCreationRetryController()
        let selected = Set((1...5).map { "@p\($0):atum.test" })
        let key = "Team\n" + selected.sorted().joined(separator: "\n")
        var rooms: [LiveMatrixRoomRow] = []
        var createCalls = 0

        func attempt() async -> String? {
            await controller.run(
                key: key,
                uptime: { 10 },
                currentRoomIDs: { Set(rooms.map(\.roomID)) },
                existingRoom: { baseline in
                    HomeGroupPolicy.matchingRoomID(in: rooms, named: "Team", participants: selected,
                                                   excluding: baseline)
                },
                containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    return createCalls == 1 ? .ambiguousFailure : .created("!duplicate:atum.test")
                },
                waitForRoom: { _, _ in nil }
            )
        }

        let first = await attempt()
        XCTAssertNil(first)
        // Sync advances and publishes the room with 3 of 5 invitees known.
        rooms.append(makeRoomRow(
            roomID: "!team:atum.test", displayName: "Team", isDirect: false,
            memberCount: 6, sampled: ["@p1:atum.test", "@p2:atum.test", "@p3:atum.test"]
        ))
        let retry = await attempt()
        XCTAssertEqual(retry, "!team:atum.test")
        XCTAssertEqual(createCalls, 1, "A partially synced group must not trigger a second createRoom")
    }

    // MARK: - R2 P1: cancelling a private DM or group never dispatches

    /// Mirrors the private DM and private group paths: a shared unstructured
    /// task whose last readiness check is followed by
    /// `Task.checkCancellation()` and then `createRoom`.
    @MainActor private final class PrivateCreationProbe {
        var dispatches = 0
        var readiness: CheckedContinuation<Void, Never>?
    }

    private func privateCreationTask(_ probe: PrivateCreationProbe) -> Task<String, Error> {
        Task { @MainActor in
            await withCheckedContinuation { probe.readiness = $0 }  // last readiness check
            try Task.checkCancellation()
            probe.dispatches += 1
            return "!private:atum.test"
        }
    }

    func testCancellingThePrivateCallerStopsDispatchForDirectAndGroup() async {
        for path in ["private DM", "private group"] {
            let probe = PrivateCreationProbe()
            let inner = privateCreationTask(probe)
            let caller = Task { @MainActor in
                try await RoomCreationCancellation.value(of: inner, cancelsWithCaller: true)
            }
            while probe.readiness == nil { await Task.yield() }
            caller.cancel()
            probe.readiness?.resume()
            let result = await caller.result
            XCTAssertThrowsError(try result.get(), path)
            XCTAssertEqual(probe.dispatches, 0, "\(path): a cancelled caller must not send createRoom or invites")
            let innerResult = await inner.result
            XCTAssertThrowsError(try innerResult.get(), path)
        }
    }

    func testCancelledJoinerDoesNotCancelTheOwnersPrivateCreate() async {
        let probe = PrivateCreationProbe()
        let inner = privateCreationTask(probe)
        let owner = Task { @MainActor in
            try await RoomCreationCancellation.value(of: inner, cancelsWithCaller: true)
        }
        let joiner = Task { @MainActor in
            try await RoomCreationCancellation.value(of: inner, cancelsWithCaller: false)
        }
        while probe.readiness == nil { await Task.yield() }
        joiner.cancel()
        probe.readiness?.resume()
        let ownerResult = await owner.result
        XCTAssertEqual(try ownerResult.get(), "!private:atum.test")
        XCTAssertEqual(probe.dispatches, 1)
        _ = await joiner.result
    }

    // MARK: - R2/R3 P1: the app-bot retry never hands arbitration an older or encrypted DM

    private static let me = "@me:atum.test"
    private static let bot = "@app-bot:atum.test"
    private static let attemptStart: UInt64 = 1_800_000_000_000

    private func botAttemptRoom(in rooms: [LiveMatrixRoomRow], excluding baseline: Set<String>) -> String? {
        HomeAddFriendPolicy.newPlainRoomID(
            in: rooms, matrixUserID: Self.bot, excluding: baseline,
            createdBy: Self.me, notBeforeMilliseconds: Self.attemptStart
        )
    }

    func testAppBotRecoveryRefusesPreexistingAndEncryptedRooms() {
        let bot = Self.bot
        let made = Self.attemptStart + 1_000
        // Known to the SDK before the attempt but outside the paged room list.
        let baseline: Set<String> = ["!older:atum.test"]
        let olderNowLoaded = makeRoomRow(roomID: "!older:atum.test", displayName: "Bot", isDirect: true,
                                         memberUserIDs: [bot], createdBy: Self.me, createdAt: made)
        let newEncrypted = makeRoomRow(roomID: "!enc:atum.test", displayName: "Bot", isDirect: true,
                                       memberUserIDs: [bot], isEncrypted: true, createdBy: Self.me, createdAt: made)
        let newUnknownEncryption = makeRoomRow(roomID: "!unknown:atum.test", displayName: "Bot", isDirect: true,
                                               memberUserIDs: [bot], isEncrypted: nil,
                                               createdBy: Self.me, createdAt: made)
        XCTAssertNil(botAttemptRoom(in: [olderNowLoaded, newEncrypted, newUnknownEncryption], excluding: baseline))

        let newPlainSampled = makeRoomRow(roomID: "!landed:atum.test", displayName: "Bot", isDirect: true,
                                          memberCount: 2, sampled: [bot], createdBy: Self.me, createdAt: made)
        XCTAssertEqual(botAttemptRoom(in: [olderNowLoaded, newEncrypted, newPlainSampled], excluding: baseline),
                       "!landed:atum.test")
    }

    /// R3: a pre-existing DM that was not in the SDK store when the attempt
    /// began syncs in during the wait. It is outside the baseline, so only its
    /// create event can show it is not this attempt's room.
    func testAppBotRecoveryRefusesALateSyncedPreexistingDM() {
        let bot = Self.bot
        let oldBot = makeRoomRow(roomID: "!old-bot:atum.test", displayName: "Bot", isDirect: true,
                                 memberUserIDs: [bot], createdBy: Self.me,
                                 createdAt: Self.attemptStart - 86_400_000)
        XCTAssertNil(botAttemptRoom(in: [oldBot], excluding: []), "an older DM is never this attempt's room")

        let botCreated = makeRoomRow(roomID: "!bot-made:atum.test", displayName: "Bot", isDirect: true,
                                     memberUserIDs: [bot], createdBy: bot, createdAt: Self.attemptStart + 500)
        XCTAssertNil(botAttemptRoom(in: [botCreated], excluding: []), "a room another account created is refused")

        let noCreateState = makeRoomRow(roomID: "!unknown-create:atum.test", displayName: "Bot", isDirect: true,
                                        memberUserIDs: [bot])
        XCTAssertNil(botAttemptRoom(in: [noCreateState], excluding: []), "missing create state proves nothing")

        // R4: no backward allowance. Rooms made 30 s, 1 s or 1 ms before the
        // attempt began are refused; one made at the start is accepted.
        for offset: UInt64 in [30_000, 1_000, 1] {
            let justBefore = makeRoomRow(
                roomID: "!before-\(offset):atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot],
                createdBy: Self.me, createdAt: Self.attemptStart - offset
            )
            XCTAssertNil(botAttemptRoom(in: [justBefore], excluding: []), "\(offset) ms before the attempt")
        }
        let atStart = makeRoomRow(
            roomID: "!at-start:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot],
            createdBy: Self.me, createdAt: Self.attemptStart
        )
        XCTAssertEqual(botAttemptRoom(in: [oldBot, atStart], excluding: []), "!at-start:atum.test")
    }

    // MARK: - R4: sign-out forgets every creation gate and bot-chat record

    func testRoomCreationSessionStateClearForgetsEverything() async {
        let state = RoomCreationSessionState()
        state.attemptedInvites = ["!invite:atum.test"]
        state.createdAppBotChats = [Self.bot: "!bot:atum.test"]
        state.attemptedAppBotChatTargets = [Self.bot]
        state.appBotAttempts = [Self.bot: .init(startedAtMilliseconds: Self.attemptStart, baselineComplete: true)]
        for controller in [state.direct, state.group, state.appBot] {
            _ = await controller.run(
                key: "k",
                uptime: { 0 },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { _ in false },
                isSessionCurrent: { true },
                create: { .ambiguousFailure },
                waitForRoom: { _, _ in nil }
            )
            XCTAssertFalse(controller.gate.entries.isEmpty)
        }
        XCTAssertFalse(state.isEmpty)

        let before = state.generation
        state.clear()
        XCTAssertTrue(state.isEmpty)
        XCTAssertNotEqual(state.generation, before)
    }

    // MARK: - R5 P1: a stale bot create cannot refill the next session

    /// Sol's repro: `createChat` is suspended in the bot pointer write, the
    /// account signs out and a new product session begins (both `clear()`),
    /// then the old call resumes and tries to cache its room.
    func testStaleAppBotCallCannotRefillAfterSignOutOrNewSession() {
        let state = RoomCreationSessionState()
        let startedIn = state.generation
        state.attemptedAppBotChatTargets.insert(Self.bot)

        state.clear()  // local sign-out
        state.clear()  // beginProduct for the next session
        XCTAssertFalse(state.recordAppBotChat("!stale:atum.test", for: Self.bot, generation: startedIn))
        XCTAssertTrue(state.isEmpty, "the next session must not see the old room")
        XCTAssertNil(state.createdAppBotChats[Self.bot])

        // A call that started in the current generation records normally.
        XCTAssertTrue(state.recordAppBotChat("!current:atum.test", for: Self.bot, generation: state.generation))
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!current:atum.test")
    }

    // MARK: - R5 P1: a phone clock behind the homeserver cannot pass an older bot DM off as new

    /// Sol's repro: `!old-bot` was created 30 s before the attempt in server
    /// time, the phone's clock is 31 s behind, so the room's create timestamp
    /// reads 1 s after the local attempt start. It was missing from the SDK
    /// store when the attempt began, which means the roster was not complete.
    func testPhoneClockBehindServerCannotRecoverALateSyncedOlderBotDM() {
        let serverAttemptStart = Self.attemptStart + 31_000
        let oldBot = makeRoomRow(
            roomID: "!old-bot:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [Self.bot],
            createdBy: Self.me, createdAt: serverAttemptStart - 30_000
        )
        XCTAssertEqual(oldBot.createdAtMilliseconds, Self.attemptStart + 1_000,
                       "the timestamp alone would wrongly admit it")
        let incomplete = RoomCreationSessionState.AppBotAttempt(
            startedAtMilliseconds: Self.attemptStart, baselineComplete: false
        )
        XCTAssertNil(HomeAddFriendPolicy.appBotAttemptRoomID(
            in: [oldBot], botUserID: Self.bot, excluding: [], createdBy: Self.me, attempt: incomplete
        ), "without a complete roster at the baseline nothing is recovered, whatever the clocks say")
        XCTAssertNil(HomeAddFriendPolicy.appBotAttemptRoomID(
            in: [oldBot], botUserID: Self.bot, excluding: [], createdBy: Self.me, attempt: nil
        ))

        // With a complete roster the old room would already be in the
        // baseline, and only a genuinely new room is recovered.
        let complete = RoomCreationSessionState.AppBotAttempt(
            startedAtMilliseconds: Self.attemptStart, baselineComplete: true
        )
        let landed = makeRoomRow(
            roomID: "!landed:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [Self.bot],
            createdBy: Self.me, createdAt: Self.attemptStart + 2_000
        )
        XCTAssertEqual(HomeAddFriendPolicy.appBotAttemptRoomID(
            in: [oldBot, landed], botUserID: Self.bot, excluding: ["!old-bot:atum.test"],
            createdBy: Self.me, attempt: complete
        ), "!landed:atum.test")
    }

    /// End to end through the retry gate: an ambiguous create taken from an
    /// incomplete roster never hands `!old-bot` to arbitration; after the
    /// cooldown it creates a fresh room instead.
    func testIncompleteRosterAttemptNeverReturnsTheLateSyncedOlderBotDM() async {
        let controller = RoomCreationRetryController()
        let incomplete = RoomCreationSessionState.AppBotAttempt(
            startedAtMilliseconds: Self.attemptStart, baselineComplete: false
        )
        var rooms: [LiveMatrixRoomRow] = []
        var now: TimeInterval = 10
        var createCalls = 0
        var returned: [String] = []

        func attempt() async -> String? {
            let result = await controller.run(
                key: Self.bot,
                uptime: { now },
                currentRoomIDs: { Set(rooms.map(\.roomID)) },
                existingRoom: { baseline in
                    HomeAddFriendPolicy.appBotAttemptRoomID(in: rooms, botUserID: Self.bot, excluding: baseline,
                                                            createdBy: Self.me, attempt: incomplete)
                },
                containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    if createCalls == 1 {
                        // !old-bot syncs in while the ambiguous create is in flight.
                        rooms.append(self.makeRoomRow(
                            roomID: "!old-bot:atum.test", displayName: "Bot", isDirect: true,
                            memberUserIDs: [Self.bot], createdBy: Self.me, createdAt: Self.attemptStart + 1_000
                        ))
                        return .ambiguousFailure
                    }
                    return .created("!fresh:atum.test")
                },
                waitForRoom: { preferred, baseline in
                    if let preferred { return preferred }
                    return HomeAddFriendPolicy.appBotAttemptRoomID(in: rooms, botUserID: Self.bot,
                                                                   excluding: baseline, createdBy: Self.me,
                                                                   attempt: incomplete)
                }
            )
            if let result { returned.append(result) }
            return result
        }

        _ = await attempt()
        now = 12
        _ = await attempt()
        now = 30
        _ = await attempt()
        XCTAssertFalse(returned.contains("!old-bot:atum.test"))
        XCTAssertEqual(returned, ["!fresh:atum.test"])
        XCTAssertEqual(createCalls, 2)
    }

    func testAppBotRetryWithLateSyncedOlderDMsCreatesFreshInsteadOfReturningThem() async {
        let controller = RoomCreationRetryController()
        let bot = Self.bot
        // The SDK store knows !older even though the room list has not paged it in.
        let knownIDs: Set<String> = ["!older:atum.test"]
        var rooms: [LiveMatrixRoomRow] = []
        var now: TimeInterval = 10
        var createCalls = 0

        func attempt() async -> String? {
            await controller.run(
                key: bot,
                uptime: { now },
                currentRoomIDs: { knownIDs.union(rooms.map(\.roomID)) },
                existingRoom: { baseline in self.botAttemptRoom(in: rooms, excluding: baseline) },
                containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    return createCalls == 1 ? .ambiguousFailure : .created("!fresh:atum.test")
                },
                waitForRoom: { preferred, baseline in
                    if let preferred { return preferred }
                    return self.botAttemptRoom(in: rooms, excluding: baseline)
                }
            )
        }

        let first = await attempt()
        XCTAssertNil(first)
        // The paged-out older DM, a server-side older DM missing from the SDK
        // store at the start, and a new encrypted DM all sync in. None is this
        // attempt's room.
        rooms = [
            makeRoomRow(roomID: "!older:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot],
                        createdBy: Self.me, createdAt: Self.attemptStart + 1),
            makeRoomRow(roomID: "!old-bot:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot],
                        createdBy: Self.me, createdAt: Self.attemptStart - 86_400_000),
            makeRoomRow(roomID: "!enc:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: [bot],
                        isEncrypted: true, createdBy: Self.me, createdAt: Self.attemptStart + 1),
        ]
        now = 12
        let early = await attempt()
        XCTAssertNil(early, "before the cooldown nothing is returned and nothing is created")
        XCTAssertEqual(createCalls, 1)

        now = 30
        let retry = await attempt()
        XCTAssertEqual(retry, "!fresh:atum.test")
        XCTAssertEqual(createCalls, 2)
    }

    // MARK: - R3 P1: an unresolved group candidate holds the retry gate

    func testAmbiguousGroupRetryWaitsForAnUnresolvedCandidateInsteadOfDuplicating() async {
        let controller = RoomCreationRetryController()
        let selected = Set((1...5).map { "@p\($0):atum.test" })
        let key = "Team\n" + selected.sorted().joined(separator: "\n")
        var rooms: [LiveMatrixRoomRow] = []
        var now: TimeInterval = 100
        var createCalls = 0

        func attempt() async -> String? {
            await controller.run(
                key: key,
                uptime: { now },
                currentRoomIDs: { Set(rooms.map(\.roomID)) },
                existingRoom: { baseline in
                    HomeGroupPolicy.matchingRoomID(in: rooms, named: "Team", participants: selected,
                                                   excluding: baseline)
                },
                unresolvedCandidate: { baseline in
                    HomeGroupPolicy.hasUnresolvedCandidate(in: rooms, named: "Team", participants: selected,
                                                           excluding: baseline)
                },
                containsRoom: { id in rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { true },
                create: {
                    createCalls += 1
                    return createCalls == 1 ? .ambiguousFailure : .created("!duplicate:atum.test")
                },
                waitForRoom: { _, _ in nil }
            )
        }

        let first = await attempt()
        XCTAssertNil(first)
        // The original group syncs in with the exact count but no members known yet.
        rooms.append(makeRoomRow(roomID: "!team:atum.test", displayName: "Team", isDirect: false, memberCount: 6))

        now = 111  // 11 s after the ambiguous result: still inside the cooldown.
        let at11 = await attempt()
        XCTAssertNil(at11)
        XCTAssertEqual(createCalls, 1, "a roster update must not expire the attempt early")

        now = 200  // Well past the cooldown, the candidate still holds the gate.
        let late = await attempt()
        XCTAssertNil(late)
        XCTAssertEqual(createCalls, 1, "an unresolved same-name, same-size group is never duplicated")

        // Its members arrive: the retry opens it.
        rooms = [makeRoomRow(roomID: "!team:atum.test", displayName: "Team", isDirect: false,
                             memberCount: 6, sampled: ["@p4:atum.test"])]
        let opened = await attempt()
        XCTAssertEqual(opened, "!team:atum.test")
        XCTAssertEqual(createCalls, 1)
    }

    func testUnresolvedCandidateRequiresNameCountAndUnknownMembers() {
        let selected: Set<String> = ["@a:atum.test", "@b:atum.test"]
        func candidate(_ row: LiveMatrixRoomRow, baseline: Set<String> = []) -> Bool {
            HomeGroupPolicy.hasUnresolvedCandidate(in: [row], named: "Team", participants: selected,
                                                   excluding: baseline)
        }
        XCTAssertTrue(candidate(makeRoomRow(roomID: "!r", displayName: "Team", isDirect: false, memberCount: 3)))
        XCTAssertFalse(candidate(makeRoomRow(roomID: "!r", displayName: "Team", isDirect: false, memberCount: 3),
                                 baseline: ["!r"]))
        XCTAssertFalse(candidate(makeRoomRow(roomID: "!r", displayName: "Other", isDirect: false, memberCount: 3)))
        XCTAssertFalse(candidate(makeRoomRow(roomID: "!r", displayName: "Team", isDirect: false, memberCount: 4)))
        XCTAssertFalse(candidate(makeRoomRow(roomID: "!r", displayName: "Team", isDirect: false, memberCount: 3,
                                             sampled: ["@stranger:atum.test"])),
                       "a known outsider rules the room out instead of holding the gate")
    }
}
