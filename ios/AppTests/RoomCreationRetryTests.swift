@testable import AtumMobile
import AtumChat
import AtumNativeAPI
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
        membersConfirmed: Bool? = nil,
        membersCurrent: Bool? = nil,
        roomType: String? = nil
    ) -> LiveMatrixRoomRow {
        // In production `memberUserIDs` is filled only from a confirmed
        // member list, so a row that names members is confirmed by default.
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
            roomType: roomType,
            isEncrypted: isEncrypted
        )
        let isConfirmed = membersConfirmed ?? !memberUserIDs.isEmpty
        row.membersConfirmed = isConfirmed
        // A confirmed test row is current unless a test covers a stale,
        // retained roster explicitly.
        row.membersCurrent = membersCurrent ?? isConfirmed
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
        // R7: an unconfirmed sample never matches; it can only hold the gate.
        let selected = Set((1...7).map { "@p\($0):atum.test" })
        let heroes = (1...5).map { "@p\($0):atum.test" }
        func candidate(_ row: LiveMatrixRoomRow) -> Bool {
            HomeGroupPolicy.hasUnresolvedCandidate(in: [row], named: "Team", participants: selected, excluding: [])
        }
        let capped = makeRoomRow(roomID: "!big:atum.test", displayName: "Team", isDirect: false,
                                 memberCount: 8, sampled: heroes)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(capped, selected))
        XCTAssertNil(HomeGroupPolicy.matchingRoomID(in: [capped], named: "Team", participants: selected,
                                                    excluding: []))
        XCTAssertTrue(candidate(capped), "a subset sample with the exact count stays pending")

        let wrongCount = makeRoomRow(roomID: "!big2:atum.test", displayName: "Team", isDirect: false,
                                     memberCount: 9, sampled: heroes)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(wrongCount, selected))
        XCTAssertFalse(candidate(wrongCount))

        let stranger = makeRoomRow(roomID: "!big3:atum.test", displayName: "Team", isDirect: false,
                                   memberCount: 8, sampled: Array(heroes.dropLast()) + ["@stranger:atum.test"])
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(stranger, selected))
        XCTAssertFalse(candidate(stranger))

        let confirmedSubset = makeRoomRow(roomID: "!big4:atum.test", displayName: "Team", isDirect: false,
                                          memberUserIDs: heroes, memberCount: 8)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(confirmedSubset, selected),
                       "A confirmed member list must equal the selection exactly")

        let confirmedExact = makeRoomRow(roomID: "!big5:atum.test", displayName: "Team", isDirect: false,
                                         memberUserIDs: selected.sorted())
        XCTAssertTrue(HomeGroupPolicy.hasExactParticipants(confirmedExact, selected))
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

    // MARK: - R1/R6 P1: the arbitrated app-bot create never re-sends an ambiguous create early

    /// Runs the gate the way `AppStartChatPort.createPlainChat` does: a
    /// confirmed ID is handed over at once, and an unconfirmed room is never
    /// recovered from sync.
    private func arbitratedBotCreate(
        _ controller: RoomCreationRetryController, now: TimeInterval,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        create: @escaping @MainActor () async -> RoomCreationOutcome
    ) async -> String? {
        await controller.run(
            key: Self.bot,
            uptime: { now },
            currentRoomIDs: { [] },
            existingRoom: { _ in nil },
            containsRoom: { _ in false },
            isSessionCurrent: isCurrent,
            create: create,
            waitForRoom: { preferred, _ in preferred }
        )
    }

    func testAppBotAmbiguousCreateIsNotResentBeforeTheCooldown() async {
        let controller = RoomCreationRetryController()
        var createCalls = 0
        func create() -> RoomCreationOutcome {
            createCalls += 1
            return createCalls == 1 ? .ambiguousFailure : .created("!fresh:atum.test")
        }

        let first = await arbitratedBotCreate(controller, now: 50) { create() }
        XCTAssertNil(first)
        let early = await arbitratedBotCreate(controller, now: 55) { create() }
        XCTAssertNil(early)
        XCTAssertEqual(createCalls, 1, "no second create inside the cooldown")

        let later = await arbitratedBotCreate(controller, now: 66) { create() }
        XCTAssertEqual(later, "!fresh:atum.test")
        XCTAssertEqual(createCalls, 2)
        XCTAssertTrue(controller.gate.entries.isEmpty)

        let confirmed = await arbitratedBotCreate(RoomCreationRetryController(), now: 0) { .created("!bot:atum.test") }
        XCTAssertEqual(confirmed, "!bot:atum.test", "a confirmed ID is handed over without a sync wait")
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
        // R7: the partial sample keeps the room pending; it never matches.
        let selected = Set((1...5).map { "@p\($0):atum.test" })
        func candidate(_ row: LiveMatrixRoomRow) -> Bool {
            HomeGroupPolicy.hasUnresolvedCandidate(in: [row], named: "Team", participants: selected, excluding: [])
        }
        let partial = makeRoomRow(
            roomID: "!new:atum.test", displayName: "Team", isDirect: false,
            memberCount: 6, sampled: ["@p1:atum.test", "@p2:atum.test", "@p3:atum.test"]
        )
        XCTAssertNil(HomeGroupPolicy.matchingRoomID(in: [partial], named: "Team", participants: selected,
                                                    excluding: []))
        XCTAssertTrue(candidate(partial))
        XCTAssertEqual(HomeGroupPolicy.unresolvedCandidateIDs(in: [partial], named: "Team", participants: selected,
                                                              excluding: []), ["!new:atum.test"])

        let withStranger = makeRoomRow(
            roomID: "!other:atum.test", displayName: "Team", isDirect: false,
            memberCount: 6, sampled: ["@p1:atum.test", "@stranger:atum.test"]
        )
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(withStranger, selected))
        XCTAssertFalse(candidate(withStranger))
        let noSample = makeRoomRow(roomID: "!blank:atum.test", displayName: "Team", isDirect: false, memberCount: 6)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(noSample, selected))
        XCTAssertTrue(candidate(noSample))
        let wrongCount = makeRoomRow(
            roomID: "!big:atum.test", displayName: "Team", isDirect: false,
            memberCount: 7, sampled: ["@p1:atum.test"]
        )
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(wrongCount, selected))
        XCTAssertFalse(candidate(wrongCount))

        let confirmed = makeRoomRow(roomID: "!new:atum.test", displayName: "Team", isDirect: false,
                                    memberUserIDs: selected.sorted())
        XCTAssertEqual(HomeGroupPolicy.matchingRoomID(in: [confirmed], named: "Team", participants: selected,
                                                      excluding: []), "!new:atum.test")
    }

    func testAmbiguousGroupRetryReusesPartiallySyncedRoomInsteadOfCreatingAgain() async {
        let controller = RoomCreationRetryController()
        let selected = Set((1...5).map { "@p\($0):atum.test" })
        let key = "Team\n" + selected.sorted().joined(separator: "\n")
        var rooms: [LiveMatrixRoomRow] = []
        var now: TimeInterval = 10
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
        // Sync publishes the room with 3 of 5 invitees known: pending, not matched.
        rooms.append(makeRoomRow(
            roomID: "!team:atum.test", displayName: "Team", isDirect: false,
            memberCount: 6, sampled: ["@p1:atum.test", "@p2:atum.test", "@p3:atum.test"]
        ))
        now = 40
        let pending = await attempt()
        XCTAssertNil(pending)
        XCTAssertEqual(createCalls, 1, "A partially synced group must not trigger a second createRoom")

        // Its full membership is confirmed: the retry opens it.
        rooms = [makeRoomRow(roomID: "!team:atum.test", displayName: "Team", isDirect: false,
                             memberUserIDs: selected.sorted())]
        let opened = await attempt()
        XCTAssertEqual(opened, "!team:atum.test")
        XCTAssertEqual(createCalls, 1)
    }

    /// R7: a `{Alice}` sample for `{Alice, Bob}` never matches. Confirmed as
    /// `{Alice, Eve}` it is neither a match nor pending (so the cooldown may
    /// allow a retry); confirmed as `{Alice, Bob}` it matches.
    func testPartialAliceSampleNeverMatchesALateSyncedAliceEveGroup() {
        let selected: Set<String> = ["@alice:atum.test", "@bob:atum.test"]
        func match(_ row: LiveMatrixRoomRow) -> String? {
            HomeGroupPolicy.matchingRoomID(in: [row], named: "Team", participants: selected, excluding: [])
        }
        func pending(_ row: LiveMatrixRoomRow) -> Bool {
            HomeGroupPolicy.hasUnresolvedCandidate(in: [row], named: "Team", participants: selected, excluding: [])
        }
        let partial = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                  memberCount: 3, sampled: ["@alice:atum.test"], membersConfirmed: false)
        XCTAssertNil(match(partial))
        XCTAssertTrue(pending(partial))

        let aliceEve = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                   memberUserIDs: ["@alice:atum.test", "@eve:atum.test"])
        XCTAssertNil(match(aliceEve))
        XCTAssertFalse(pending(aliceEve))

        let aliceBob = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                   memberUserIDs: ["@alice:atum.test", "@bob:atum.test"])
        XCTAssertEqual(match(aliceBob), "!r:atum.test")
    }

    // MARK: - R7 P1: bot chat records stop as soon as the caller is stale

    /// Mirrors `LiveMatrixSession.AppBotChatRecords`: the caller fence runs
    /// before and after each SDK call and throws `CancellationError`, which
    /// `AppBotChatRecipe.finalize` never retries.
    @MainActor private final class FencedBotChatWriter: AppBotChatWriter {
        let isCurrent: @MainActor () -> Bool
        var markerSDKCalls = 0
        var pointerSDKCalls = 0
        var failMarker = false
        var failPointer = false
        var parksMarker = false
        var parksPointer = false
        var parkMarker: CheckedContinuation<Void, Never>?
        var parkPointer: CheckedContinuation<Void, Never>?
        var sleepCalls = 0
        var logged: [String] = []

        init(isCurrent: @escaping @MainActor () -> Bool) { self.isCurrent = isCurrent }

        private func requireCaller() throws {
            guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        }

        /// Same ordering as `AppBotChatRecords.writeMarker`.
        func writeMarker(roomID: String, content: String) async throws {
            try requireCaller()
            try requireCaller()
            do {
                markerSDKCalls += 1
                if parksMarker { await withCheckedContinuation { parkMarker = $0 } }
                if failMarker { throw LiveMatrixAdapterFailure.unavailable }
            } catch {
                try requireCaller()
                throw error
            }
            try requireCaller()
        }

        /// Same ordering as `AppBotChatRecords.writePointer`.
        func writePointer(content: String) async throws {
            try requireCaller()
            do {
                pointerSDKCalls += 1
                if parksPointer { await withCheckedContinuation { parkPointer = $0 } }
                if failPointer { throw LiveMatrixAdapterFailure.unavailable }
            } catch {
                try requireCaller()
                throw error
            }
            try requireCaller()
        }
    }

    /// R8: an ordinary SDK error that arrives after the generation cleared
    /// (during a suspended marker write) ends the recipe at once: no backoff,
    /// no retry, no pointer, nothing logged.
    func testSDKErrorAfterInvalidationDuringMarkerStopsTheRecipe() async {
        let state = RoomCreationSessionState()
        let generation = state.generation
        let writer = FencedBotChatWriter(isCurrent: { state.generation == generation })
        writer.parksMarker = true
        writer.failMarker = true
        let finalize = Task { @MainActor in
            await AppBotChatRecipe.finalize(roomID: "!bot:atum.test", appID: "app", botUserID: Self.bot,
                                            writer: writer, sleep: { _ in writer.sleepCalls += 1 },
                                            log: { writer.logged.append($0) })
        }
        while writer.parkMarker == nil { await Task.yield() }
        state.clear()
        writer.parkMarker?.resume()
        let outcome = await finalize.value
        XCTAssertEqual(outcome.markerAttempts, 1)
        XCTAssertEqual(outcome.pointerAttempts, 0)
        XCTAssertEqual(writer.sleepCalls, 0)
        XCTAssertEqual(writer.logged, [])
        XCTAssertEqual(writer.pointerSDKCalls, 0)
    }

    /// R8: the same for an SDK error in a suspended pointer write.
    func testSDKErrorAfterInvalidationDuringPointerStopsTheRecipe() async {
        let state = RoomCreationSessionState()
        let generation = state.generation
        let writer = FencedBotChatWriter(isCurrent: { state.generation == generation })
        writer.parksPointer = true
        writer.failPointer = true
        let finalize = Task { @MainActor in
            await AppBotChatRecipe.finalize(roomID: "!bot:atum.test", appID: "app", botUserID: Self.bot,
                                            writer: writer, sleep: { _ in writer.sleepCalls += 1 },
                                            log: { writer.logged.append($0) })
        }
        while writer.parkPointer == nil { await Task.yield() }
        state.clear()
        writer.parkPointer?.resume()
        let outcome = await finalize.value
        XCTAssertTrue(outcome.markerWritten)
        XCTAssertEqual(outcome.pointerAttempts, 1)
        XCTAssertEqual(writer.pointerSDKCalls, 1, "no pointer retry")
        XCTAssertEqual(writer.sleepCalls, 0)
        XCTAssertEqual(writer.logged, [])
    }

    // MARK: - R8 P1: a retained (stale) roster never matches as exact

    /// A row whose roster `retainConfirmedMembers` kept (`[Alice, Bob]`)
    /// while Bob was swapped for Eve is confirmed but not current: it never
    /// matches, it stays a candidate for enrichment, and after a refresh it
    /// is judged on the current list.
    func testRetainedStaleRosterNeverMatchesAndStaysACandidate() {
        let selected: Set<String> = ["@alice:atum.test", "@bob:atum.test"]
        func match(_ row: LiveMatrixRoomRow) -> String? {
            HomeGroupPolicy.matchingRoomID(in: [row], named: "Team", participants: selected, excluding: [])
        }
        func candidates(_ row: LiveMatrixRoomRow) -> [String] {
            HomeGroupPolicy.unresolvedCandidateIDs(in: [row], named: "Team", participants: selected, excluding: [])
        }
        func pending(_ row: LiveMatrixRoomRow) -> Bool {
            HomeGroupPolicy.hasUnresolvedCandidate(in: [row], named: "Team", participants: selected, excluding: [])
        }

        // Production path: an unconfirmed fresh row retains the previous roster.
        let previous = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                   memberUserIDs: ["@alice:atum.test", "@bob:atum.test"])
        var retained = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                   memberCount: 3, membersConfirmed: false)
        retained.retainConfirmedMembers(from: previous)
        XCTAssertTrue(retained.membersConfirmed)
        XCTAssertFalse(retained.membersCurrent)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(retained, selected))
        XCTAssertNil(match(retained))
        XCTAssertEqual(candidates(retained), ["!r:atum.test"])
        XCTAssertTrue(pending(retained))

        let refreshedEve = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                       memberUserIDs: ["@alice:atum.test", "@eve:atum.test"])
        XCTAssertNil(match(refreshedEve))
        XCTAssertFalse(pending(refreshedEve))

        let refreshedBob = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                       memberUserIDs: ["@alice:atum.test", "@bob:atum.test"])
        XCTAssertEqual(match(refreshedBob), "!r:atum.test")
    }

    func testBotChatRecordsStopWhenTheGenerationClearsDuringTheMarkerWrite() async {
        let state = RoomCreationSessionState()
        let generation = state.generation
        let writer = FencedBotChatWriter(isCurrent: { state.generation == generation })
        writer.parksMarker = true
        let finalize = Task { @MainActor in
            await AppBotChatRecipe.finalize(roomID: "!bot:atum.test", appID: "app", botUserID: Self.bot,
                                            writer: writer, sleep: { _ in }, log: { _ in })
        }
        while writer.parkMarker == nil { await Task.yield() }
        state.clear()  // sign-out while the marker write is suspended
        writer.parkMarker?.resume()
        let outcome = await finalize.value
        XCTAssertEqual(writer.markerSDKCalls, 1)
        XCTAssertEqual(writer.pointerSDKCalls, 0, "no pointer write after the generation cleared")
        XCTAssertFalse(outcome.pointerWritten)
    }

    func testBotChatRecordsStopWhenTheTaskIsCancelledDuringBackoff() async {
        let writer = FencedBotChatWriter(isCurrent: { true })
        writer.failMarker = true
        var sleeping: CheckedContinuation<Void, Never>?
        let finalize = Task { @MainActor in
            await AppBotChatRecipe.finalize(
                roomID: "!bot:atum.test", appID: "app", botUserID: Self.bot, writer: writer,
                sleep: { _ in await withCheckedContinuation { sleeping = $0 } }, log: { _ in }
            )
        }
        while sleeping == nil { await Task.yield() }
        finalize.cancel()  // cancelled during the backoff pause
        sleeping?.resume()
        _ = await finalize.value
        XCTAssertEqual(writer.markerSDKCalls, 1, "no marker retry reaches the SDK after cancellation")
        XCTAssertEqual(writer.pointerSDKCalls, 0, "no pointer write after cancellation")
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

    private static let bot = "@app-bot:atum.test"

    // MARK: - R4: sign-out forgets every creation gate and bot-chat record

    func testRoomCreationSessionStateClearForgetsEverything() async {
        let state = RoomCreationSessionState()
        state.attemptedInvites = ["!invite:atum.test"]
        state.createdAppBotChats = [Self.bot: "!bot:atum.test"]
        state.attemptedAppBotChatTargets = [Self.bot]
        state.confirmedCreatedAppBotRooms = ["!bot:atum.test"]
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
        XCTAssertFalse(state.recordAppBotChat("!stale:atum.test", for: Self.bot, generation: startedIn,
                                              confirmedCreated: true))
        XCTAssertTrue(state.isEmpty, "the next session must not see the old room")
        XCTAssertNil(state.createdAppBotChats[Self.bot])

        // A call that started in the current generation records normally.
        XCTAssertTrue(state.recordAppBotChat("!current:atum.test", for: Self.bot, generation: state.generation,
                                             confirmedCreated: true))
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!current:atum.test")
    }

    // MARK: - R6 P1: arbitration may leave only a room this session confirmed it created

    func testArbitrationMayLeaveOnlyAConfirmedCreatedBotRoom() {
        let state = RoomCreationSessionState()
        let generation = state.generation
        XCTAssertFalse(state.mayLeaveAppBotRoom("!old-bot:atum.test"), "a room never confirmed is never left")

        XCTAssertTrue(state.recordAppBotChat("!legacy:atum.test", for: "@other-bot:atum.test",
                                             generation: generation, confirmedCreated: false))
        XCTAssertFalse(state.mayLeaveAppBotRoom("!legacy:atum.test"))

        XCTAssertTrue(state.recordAppBotChat("!mine:atum.test", for: Self.bot,
                                             generation: generation, confirmedCreated: true))
        XCTAssertTrue(state.mayLeaveAppBotRoom("!mine:atum.test"))
        state.forgetAppBotRoom("!mine:atum.test")
        XCTAssertFalse(state.mayLeaveAppBotRoom("!mine:atum.test"))
        XCTAssertNil(state.createdAppBotChats[Self.bot])

        XCTAssertTrue(state.recordAppBotChat("!mine2:atum.test", for: Self.bot,
                                             generation: generation, confirmedCreated: true))
        state.clear()
        XCTAssertFalse(state.mayLeaveAppBotRoom("!mine2:atum.test"), "sign-out forgets confirmed rooms")
    }

    /// Sol's R6 repro: the roster is synced, another device's DM with the bot
    /// syncs in during an ambiguous create, and the phone clock lags 31 s.
    /// Nothing unconfirmed is recovered, so arbitration gets nothing to
    /// submit or leave until a confirmed create.
    func testAmbiguousBotCreateNeverHandsArbitrationAnUnconfirmedRoom() async {
        let controller = RoomCreationRetryController()
        let state = RoomCreationSessionState()
        var handed: [String] = []
        var leaves: [String] = []
        var createCalls = 0

        func arbitrate(_ mine: String?) {
            guard let mine else { return }
            handed.append(mine)
            if mine != "!winner:atum.test", state.mayLeaveAppBotRoom(mine) { leaves.append(mine) }
        }
        for now in [10.0, 12.0] {
            let mine = await arbitratedBotCreate(controller, now: now) {
                createCalls += 1
                return .ambiguousFailure  // !other-device-dm syncs in meanwhile
            }
            arbitrate(mine)
        }
        XCTAssertEqual(createCalls, 1)
        XCTAssertTrue(handed.isEmpty, "0 arbitration submissions")
        XCTAssertTrue(leaves.isEmpty, "0 leaves")
    }

    /// Sol's R6 repro: an ambiguous result arrives while sign-out awaits
    /// `stop()`. The generation was bumped first, so the gate is not refilled.
    func testAmbiguousResultDuringStopDoesNotRepopulateTheGate() async {
        let state = RoomCreationSessionState()
        let generation = state.generation
        var release: CheckedContinuation<RoomCreationOutcome, Never>?
        let pending = Task { @MainActor in
            await state.appBot.run(
                key: Self.bot,
                uptime: { 0 },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { _ in false },
                isSessionCurrent: { state.generation == generation },
                create: { await withCheckedContinuation { release = $0 } },
                waitForRoom: { preferred, _ in preferred }
            )
        }
        while release == nil { await Task.yield() }
        state.clear()  // detach + bump before `await stop()`
        release?.resume(returning: .ambiguousFailure)
        let result = await pending.value
        XCTAssertNil(result)
        XCTAssertTrue(state.appBot.gate.entries.isEmpty, "0 gate repopulation")
        XCTAssertTrue(state.isEmpty)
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

        // A partial sample still does not open it (R7)...
        rooms = [makeRoomRow(roomID: "!team:atum.test", displayName: "Team", isDirect: false,
                             memberCount: 6, sampled: ["@p4:atum.test"])]
        let partial = await attempt()
        XCTAssertNil(partial)
        XCTAssertEqual(createCalls, 1)

        // ...its confirmed member list does.
        rooms = [makeRoomRow(roomID: "!team:atum.test", displayName: "Team", isDirect: false,
                             memberUserIDs: selected.sorted())]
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

    // MARK: - R9 P1: a stop before dispatch never latches the bot or fails a live waiter

    /// Deterministic handshake: resumes once a caller has joined the leader.
    @MainActor private final class WaiterHandshake {
        private var didEnqueue = false
        private var waiting: CheckedContinuation<Void, Never>?

        func enqueued() {
            didEnqueue = true
            waiting?.resume()
            waiting = nil
        }

        func waitUntilEnqueued() async {
            guard !didEnqueue else { return }
            await withCheckedContinuation { waiting = $0 }
        }
    }

    func testLiveWaiterTakesOverWhenTheLeaderStopsBeforeDispatch() async {
        let handshake = WaiterHandshake()
        let singleFlight = RoomCreationSingleFlight<String>(onWaiterEnqueued: { _ in handshake.enqueued() })
        var releaseLeader: CheckedContinuation<RoomCreationFlightResolution, Never>?
        var waiterOperations = 0

        let leader = Task { @MainActor in
            await singleFlight.run(key: Self.bot, isCurrent: { true }) {
                await withCheckedContinuation { releaseLeader = $0 }
            }
        }
        while releaseLeader == nil { await Task.yield() }
        let waiter = Task { @MainActor in
            await singleFlight.run(key: Self.bot, isCurrent: { true }) {
                waiterOperations += 1
                return .settled(.created("!dm:atum.test"))
            }
        }
        await handshake.waitUntilEnqueued()
        XCTAssertEqual(waiterOperations, 0, "the waiter coalesced behind the leader")

        releaseLeader?.resume(returning: .stoppedBeforeDispatch)  // cancelled leader, nothing dispatched
        let leaderOutcome = await leader.value
        let waiterOutcome = await waiter.value
        XCTAssertEqual(leaderOutcome, .definiteFailure)
        XCTAssertEqual(waiterOutcome, .created("!dm:atum.test"), "the live waiter leads and succeeds")
        XCTAssertEqual(waiterOperations, 1)
        XCTAssertEqual(singleFlight.activeCount, 0)
    }

    func testStaleWaiterDoesNotTakeOverAfterAStopBeforeDispatch() async {
        let handshake = WaiterHandshake()
        let singleFlight = RoomCreationSingleFlight<String>(onWaiterEnqueued: { _ in handshake.enqueued() })
        var releaseLeader: CheckedContinuation<RoomCreationFlightResolution, Never>?
        var waiterIsCurrent = true
        var waiterOperations = 0
        let leader = Task { @MainActor in
            await singleFlight.run(key: Self.bot, isCurrent: { true }) {
                await withCheckedContinuation { releaseLeader = $0 }
            }
        }
        while releaseLeader == nil { await Task.yield() }
        let waiter = Task { @MainActor in
            await singleFlight.run(key: Self.bot, isCurrent: { waiterIsCurrent }) {
                waiterOperations += 1
                return .settled(.created("!unexpected:atum.test"))
            }
        }
        await handshake.waitUntilEnqueued()
        waiterIsCurrent = false
        releaseLeader?.resume(returning: .stoppedBeforeDispatch)
        _ = await leader.value
        let waiterOutcome = await waiter.value
        XCTAssertEqual(waiterOutcome, .definiteFailure)
        XCTAssertEqual(waiterOperations, 0)
    }

    func testLegacyBotCreateLatchesOnlyAnAmbiguousOutcome() {
        let state = RoomCreationSessionState()
        let generation = state.generation

        state.noteLegacyAppBotCreate(.definiteFailure, for: Self.bot, generation: generation)
        XCTAssertTrue(state.attemptedAppBotChatTargets.isEmpty, "a stop before dispatch latches nothing")
        XCTAssertTrue(state.isEmpty)

        state.noteLegacyAppBotCreate(.ambiguousFailure, for: Self.bot, generation: generation)
        XCTAssertEqual(state.attemptedAppBotChatTargets, [Self.bot], "a post-dispatch ambiguity latches")

        state.clear()
        state.noteLegacyAppBotCreate(.created("!room:atum.test"), for: Self.bot, generation: state.generation)
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!room:atum.test")
        XCTAssertFalse(state.mayLeaveAppBotRoom("!room:atum.test"), "a legacy room is never arbitration's to leave")

        state.noteLegacyAppBotCreate(.ambiguousFailure, for: "@other:atum.test", generation: generation)
        XCTAssertFalse(state.attemptedAppBotChatTargets.contains("@other:atum.test"), "a stale generation is ignored")
    }

    // MARK: - R9 P1: a fresh sample survives retention and rules out outsiders

    func testRetainedRosterKeepsItsFreshSampleAndAnOutsiderRulesItOut() {
        let selected: Set<String> = ["@alice:atum.test", "@bob:atum.test"]
        let previous = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                   memberUserIDs: ["@alice:atum.test", "@bob:atum.test"])
        func retained(sample: [String]) -> LiveMatrixRoomRow {
            var row = makeRoomRow(roomID: "!r:atum.test", displayName: "Team", isDirect: false,
                                  memberCount: 3, sampled: sample, membersConfirmed: false)
            row.retainConfirmedMembers(from: previous)
            return row
        }
        func candidates(_ row: LiveMatrixRoomRow) -> [String] {
            HomeGroupPolicy.unresolvedCandidateIDs(in: [row], named: "Team", participants: selected, excluding: [])
        }
        func pending(_ row: LiveMatrixRoomRow) -> Bool {
            HomeGroupPolicy.hasUnresolvedCandidate(in: [row], named: "Team", participants: selected, excluding: [])
        }

        let withEve = retained(sample: ["@eve:atum.test"])
        XCTAssertEqual(withEve.sampledMemberUserIDs, ["@eve:atum.test"], "the fresh sample is kept")
        XCTAssertTrue(withEve.membersConfirmed)
        XCTAssertFalse(withEve.membersCurrent)
        XCTAssertFalse(HomeGroupPolicy.hasExactParticipants(withEve, selected))
        XCTAssertEqual(candidates(withEve), [])
        XCTAssertFalse(pending(withEve), "an outsider frees the gate for a retry after the cooldown")

        XCTAssertEqual(candidates(retained(sample: [])), ["!r:atum.test"])
        XCTAssertTrue(pending(retained(sample: ["@alice:atum.test"])))
    }

    // MARK: - R10/R11 P1: bot chat creation and record repair

    /// Stands in for `LiveMatrixSession.createAppBotChat` and its records with
    /// the same order: a retired runtime never reports `onCreated`; otherwise
    /// `onCreated` runs right after `createRoom`, before the records are
    /// written, and `onRecordsWritten(roomID)` only when both were written.
    @MainActor private final class FakeBotChatSession {
        let roomID: String
        var runtimeIsCurrent = true
        var createRoomCalls = 0
        var recordWrites = 0
        var parksFirstRecordWrite = false
        /// Parks after `createRoom` is dispatched, before the room is reported.
        var parksBeforeOnCreated = false
        /// Parks in the `m.direct` write, after `onRoomCreated` fired.
        var parksInDirectWrite = false
        /// Results of successive record writes (true when both records were
        /// written); once exhausted, writes succeed while the runtime is current.
        var recordWriteResults: [Bool] = []
        var parkedRecords: CheckedContinuation<Void, Never>?
        var parkedCreate: CheckedContinuation<Void, Never>?
        var parkedDirectWrite: CheckedContinuation<Void, Never>?

        init(roomID: String) { self.roomID = roomID }

        func createAppBotChat(onCreated: @MainActor (String) -> Void,
                              onRecordsWritten: @MainActor (String) -> Void,
                              onDispatchCreateRoom: @MainActor () -> Void = {}) async -> RoomCreationOutcome {
            createRoomCalls += 1
            onDispatchCreateRoom()
            if parksBeforeOnCreated { await withCheckedContinuation { parkedCreate = $0 } }
            guard runtimeIsCurrent else { return .created(roomID) }
            onCreated(roomID)  // `onRoomCreated`, before `m.direct` is written
            if parksInDirectWrite { await withCheckedContinuation { parkedDirectWrite = $0 } }
            onCreated(roomID)  // again once `createDirectRoom` returns (idempotent)
            if await writeAppBotChatRecords(roomID) { onRecordsWritten(roomID) }
            return .created(roomID)
        }

        func writeAppBotChatRecords(_ roomID: String) async -> Bool {
            recordWrites += 1
            if parksFirstRecordWrite {
                parksFirstRecordWrite = false
                await withCheckedContinuation { parkedRecords = $0 }
            }
            if !recordWriteResults.isEmpty { return recordWriteResults.removeFirst() && runtimeIsCurrent }
            return runtimeIsCurrent
        }
    }

    @MainActor private final class FakeBotChatModel {
        var liveMatrix: FakeBotChatSession?
        var pointers = [String: String]()
    }

    /// Mirrors `AppStartChatPort.createChat`'s use of `RoomCreationSessionState`.
    private func legacyCreateChat(_ state: RoomCreationSessionState, _ model: FakeBotChatModel,
                                  _ session: FakeBotChatSession, generation: UInt64) async -> String? {
        if let made = state.createdAppBotChats[Self.bot] {
            if !state.recordedAppBotChatRecords.contains(made), await session.writeAppBotChatRecords(made) {
                state.noteAppBotRecordsWritten(made, generation: generation)
            }
            return made
        }
        if state.attemptedAppBotChatTargets.contains(Self.bot) { return nil }
        let outcome = await session.createAppBotChat(
            onCreated: { roomID in
                guard model.liveMatrix === session else { return }
                state.noteLegacyAppBotCreate(.created(roomID), for: Self.bot, generation: generation)
            },
            onRecordsWritten: { roomID in
                guard model.liveMatrix === session else { return }
                state.noteAppBotRecordsWritten(roomID, generation: generation)
            },
            onDispatchCreateRoom: {
                guard model.liveMatrix === session else { return }
                state.noteAppBotCreateDispatched(for: Self.bot, generation: generation)
            }
        )
        if model.liveMatrix === session {
            state.noteLegacyAppBotCreate(outcome, for: Self.bot, generation: generation)
        }
        if case let .created(roomID) = outcome { return roomID }
        return nil
    }

    /// Mirrors `AppStartChatPort.existingChat`'s record repair once the
    /// resolver has found `roomID` (a joined plain bot DM in sync).
    private func legacyExistingChat(_ state: RoomCreationSessionState, _ model: FakeBotChatModel,
                                    _ session: FakeBotChatSession, roomID: String,
                                    generation: UInt64) async -> String? {
        let needsRecordRepair = (
            state.createdAppBotChats[Self.bot] == roomID
            || state.attemptedAppBotChatTargets.contains(Self.bot)
            || state.dispatchedAppBotChatTargets.contains(Self.bot)
        ) && !state.recordedAppBotChatRecords.contains(roomID)
        if needsRecordRepair, await session.writeAppBotChatRecords(roomID) {
            state.noteAppBotRecordsWritten(roomID, generation: generation)
        }
        return roomID
    }

    /// The first create is parked in its record writes while the new room is
    /// in neither the room list nor `m.direct`. A superseding retry must find
    /// the room through the session cache, finish its records, and never
    /// dispatch a second `createRoom`.
    func testRetryDuringParkedRecordWritesNeverCreatesASecondRoom() async {
        let state = RoomCreationSessionState()
        let session = FakeBotChatSession(roomID: "!bot-room:atum.test")
        session.parksFirstRecordWrite = true
        let model = FakeBotChatModel()
        model.liveMatrix = session
        let generation = state.generation

        let first = Task { @MainActor in await self.legacyCreateChat(state, model, session, generation: generation) }
        while session.parkedRecords == nil { await Task.yield() }
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!bot-room:atum.test",
                       "the room is remembered before its records are written")
        XCTAssertFalse(state.recordedAppBotChatRecords.contains("!bot-room:atum.test"))

        let retry = await legacyCreateChat(state, model, session, generation: generation)
        XCTAssertEqual(retry, "!bot-room:atum.test")
        XCTAssertEqual(session.createRoomCalls, 1, "only one createRoom is dispatched")
        XCTAssertEqual(state.recordedAppBotChatRecords, ["!bot-room:atum.test"], "keyed by room, not bot")

        session.parkedRecords?.resume()
        let firstResult = await first.value
        XCTAssertEqual(firstResult, "!bot-room:atum.test")
        XCTAssertEqual(session.createRoomCalls, 1)
        XCTAssertEqual(session.recordWrites, 2)
        XCTAssertTrue(state.attemptedAppBotChatTargets.isEmpty)

        state.clear()
        XCTAssertTrue(state.isEmpty, "clear() also forgets which records were written")
    }

    /// R11-1: the first create is parked in its record writes and the room
    /// reaches sync as a joined plain bot DM. The superseding retry resolves
    /// it in `existingChat`, which writes the missing records and marks the
    /// room; a later `existingChat` does not write them again.
    func testExistingChatRepairsTheRecordsOfARoomThatSyncedBeforeThem() async {
        let state = RoomCreationSessionState()
        let session = FakeBotChatSession(roomID: "!bot-room:atum.test")
        session.parksFirstRecordWrite = true
        let model = FakeBotChatModel()
        model.liveMatrix = session
        let generation = state.generation

        let first = Task { @MainActor in await self.legacyCreateChat(state, model, session, generation: generation) }
        while session.parkedRecords == nil { await Task.yield() }
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!bot-room:atum.test")
        XCTAssertFalse(state.recordedAppBotChatRecords.contains("!bot-room:atum.test"))

        // The room is now in sync; the retry takes the existing-chat path.
        let resolved = await legacyExistingChat(state, model, session, roomID: "!bot-room:atum.test",
                                                generation: generation)
        XCTAssertEqual(resolved, "!bot-room:atum.test")
        XCTAssertEqual(session.recordWrites, 2, "the parked write plus the repair")
        XCTAssertTrue(state.recordedAppBotChatRecords.contains("!bot-room:atum.test"))

        let again = await legacyExistingChat(state, model, session, roomID: "!bot-room:atum.test",
                                             generation: generation)
        XCTAssertEqual(again, "!bot-room:atum.test")
        XCTAssertEqual(session.recordWrites, 2, "a recorded room is not rewritten")

        session.parkedRecords?.resume()
        _ = await first.value
        XCTAssertEqual(session.createRoomCalls, 1)
    }

    /// R11-2: runtime A creates `roomA` and parks before reporting it. The
    /// Matrix runtime is replaced by B (same creation generation), which
    /// creates and records `roomB`. Releasing A never overwrites `roomB`.
    func testRetiredRuntimeNeverOverwritesTheReplacementRuntimesRoom() async {
        let state = RoomCreationSessionState()
        let model = FakeBotChatModel()
        let runtimeA = FakeBotChatSession(roomID: "!room-a:atum.test")
        runtimeA.parksBeforeOnCreated = true
        model.liveMatrix = runtimeA
        let generation = state.generation

        let first = Task { @MainActor in await self.legacyCreateChat(state, model, runtimeA, generation: generation) }
        while runtimeA.parkedCreate == nil { await Task.yield() }

        runtimeA.runtimeIsCurrent = false
        let runtimeB = FakeBotChatSession(roomID: "!room-b:atum.test")
        model.liveMatrix = runtimeB
        let replacement = await legacyCreateChat(state, model, runtimeB, generation: generation)
        XCTAssertEqual(replacement, "!room-b:atum.test")
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!room-b:atum.test")
        XCTAssertEqual(state.recordedAppBotChatRecords, ["!room-b:atum.test"])

        runtimeA.parkedCreate?.resume()
        _ = await first.value
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!room-b:atum.test", "roomA never replaces roomB")
        XCTAssertEqual(state.recordedAppBotChatRecords, ["!room-b:atum.test"])
        XCTAssertFalse(state.recordedAppBotChatRecords.contains(Self.bot), "records are keyed by room, not bot")

        // A late created outcome on the same state never replaces a recorded room either.
        state.noteLegacyAppBotCreate(.created("!room-a:atum.test"), for: Self.bot, generation: generation)
        XCTAssertEqual(state.createdAppBotChats[Self.bot], "!room-b:atum.test")
        state.forgetAppBotRoom("!room-b:atum.test")
        XCTAssertTrue(state.recordedAppBotChatRecords.isEmpty, "forgetting a room forgets its records")
    }

    // MARK: - R12 P1: record repair across every window, eligible rooms only

    /// Mirrors `AppStartChatPort.createChat`'s `repairObserved`: only a room
    /// the `verifiedChat` selector would open is repaired, and its records are
    /// written until they are recorded, whatever the pointer says.
    private func repairObserved(_ state: RoomCreationSessionState, _ session: FakeBotChatSession,
                                observed: String?, rooms: [LiveMatrixRoomRow],
                                pointers: [String: String], generation: UInt64) async -> String? {
        guard let observed,
              let choice = LiveRosterRows.botChatChoice(forBot: Self.bot, appID: "app", rooms: rooms, invites: [],
                                                        pointers: pointers, catalogBotUserIDs: [Self.bot]),
              choice.action == .open, choice.roomID == observed else { return nil }
        if !state.recordedAppBotChatRecords.contains(observed), await session.writeAppBotChatRecords(observed) {
            state.noteAppBotRecordsWritten(observed, generation: generation)
        }
        return observed
    }

    private func botRoom(_ roomID: String, encrypted: Bool? = false,
                         retired: Bool = false) -> LiveMatrixRoomRow {
        var row = makeRoomRow(roomID: roomID, displayName: "Bot", isDirect: true, memberUserIDs: [Self.bot],
                              isEncrypted: encrypted)
        if retired { row.legacyAppBotMove = MobileLegacyAppBotMove(appID: "app", botUserID: Self.bot, movedAt: 1) }
        return row
    }

    /// R12-1a: the first create dispatched `createRoom` and is parked either
    /// before the room is reported or in the `m.direct` write after it was.
    /// The room reaches sync and the retry's `existingChat` repairs both
    /// records in either window.
    func testExistingChatRepairsWhileTheFirstCreateIsParkedAroundOnCreated() async {
        for parksBeforeReport in [true, false] {
            let label = parksBeforeReport ? "before onCreated" : "in the m.direct write"
            let state = RoomCreationSessionState()
            let session = FakeBotChatSession(roomID: "!bot-room:atum.test")
            if parksBeforeReport { session.parksBeforeOnCreated = true } else { session.parksInDirectWrite = true }
            let model = FakeBotChatModel()
            model.liveMatrix = session
            let generation = state.generation

            let first = Task { @MainActor in await self.legacyCreateChat(state, model, session, generation: generation) }
            while session.parkedCreate == nil && session.parkedDirectWrite == nil { await Task.yield() }
            XCTAssertTrue(state.dispatchedAppBotChatTargets.contains(Self.bot), label)
            XCTAssertEqual(state.createdAppBotChats[Self.bot] == nil, parksBeforeReport, label)

            let resolved = await legacyExistingChat(state, model, session, roomID: "!bot-room:atum.test",
                                                    generation: generation)
            XCTAssertEqual(resolved, "!bot-room:atum.test", label)
            XCTAssertTrue(state.recordedAppBotChatRecords.contains("!bot-room:atum.test"), "\(label): repaired")
            XCTAssertEqual(session.recordWrites, 1, label)

            session.parkedCreate?.resume()
            session.parkedDirectWrite?.resume()
            _ = await first.value
            XCTAssertEqual(session.createRoomCalls, 1, label)
            XCTAssertEqual(state.createdAppBotChats[Self.bot], "!bot-room:atum.test", label)
        }
    }

    /// R12-1b: the marker failed while the pointer was written, so the
    /// pointer names the room but its records are not recorded. Both
    /// `existingChat` and `repairObserved` still repair and complete them.
    func testPartialRecordWriteIsRepairedEvenWhenThePointerNamesTheRoom() async {
        let state = RoomCreationSessionState()
        let session = FakeBotChatSession(roomID: "!bot-room:atum.test")
        session.recordWriteResults = [false]  // marker failed, pointer written
        let model = FakeBotChatModel()
        model.liveMatrix = session
        model.pointers["app"] = "!bot-room:atum.test"
        let generation = state.generation

        let created = await legacyCreateChat(state, model, session, generation: generation)
        XCTAssertEqual(created, "!bot-room:atum.test")
        XCTAssertFalse(state.recordedAppBotChatRecords.contains("!bot-room:atum.test"))

        _ = await legacyExistingChat(state, model, session, roomID: "!bot-room:atum.test", generation: generation)
        XCTAssertTrue(state.recordedAppBotChatRecords.contains("!bot-room:atum.test"), "existingChat repaired it")
        XCTAssertEqual(session.recordWrites, 2)

        // The same partial state reached through ambiguous recovery.
        let recovery = RoomCreationSessionState()
        let recoverySession = FakeBotChatSession(roomID: "!bot-room:atum.test")
        let observed = await repairObserved(recovery, recoverySession, observed: "!bot-room:atum.test",
                                            rooms: [botRoom("!bot-room:atum.test")],
                                            pointers: ["app": "!bot-room:atum.test"],
                                            generation: recovery.generation)
        XCTAssertEqual(observed, "!bot-room:atum.test")
        XCTAssertEqual(recoverySession.recordWrites, 1, "the pointer naming the room does not skip the repair")
        XCTAssertTrue(recovery.recordedAppBotChatRecords.contains("!bot-room:atum.test"))
    }

    /// R12-2: during ambiguous recovery an encrypted or retired DM with the
    /// bot is never accepted and never gets the bot's marker or pointer; a
    /// joined, plain, eligible room is accepted and repaired.
    func testAmbiguousRecoveryAcceptsOnlyAnEligibleBotRoom() async {
        let state = RoomCreationSessionState()
        let session = FakeBotChatSession(roomID: "!unused:atum.test")
        let encrypted = botRoom("!encrypted:atum.test", encrypted: true)
        let retired = botRoom("!retired:atum.test", retired: true)
        let plain = botRoom("!plain:atum.test")

        // The `waitForAppBotRoom` selector.
        XCTAssertNil(LiveRosterRows.botChatChoice(forBot: Self.bot, appID: "app", rooms: [encrypted, retired],
                                                  invites: [], pointers: [:], catalogBotUserIDs: [Self.bot]))
        let choice = LiveRosterRows.botChatChoice(forBot: Self.bot, appID: "app",
                                                  rooms: [encrypted, retired, plain],
                                                  invites: [], pointers: [:], catalogBotUserIDs: [Self.bot])
        XCTAssertEqual(choice?.roomID, "!plain:atum.test")
        XCTAssertEqual(choice?.action, .open)

        for rejected in [encrypted, retired] {
            let result = await repairObserved(state, session, observed: rejected.roomID,
                                              rooms: [encrypted, retired], pointers: [:],
                                              generation: state.generation)
            XCTAssertNil(result, rejected.roomID)
        }
        XCTAssertEqual(session.recordWrites, 0, "no marker or pointer for an ineligible room")

        let accepted = await repairObserved(state, session, observed: "!plain:atum.test",
                                            rooms: [encrypted, retired, plain], pointers: [:],
                                            generation: state.generation)
        XCTAssertEqual(accepted, "!plain:atum.test")
        XCTAssertEqual(session.recordWrites, 1)
        XCTAssertEqual(state.recordedAppBotChatRecords, ["!plain:atum.test"])
    }

    // MARK: - R13 P1: existingChat never repairs or returns an ineligible room on retry

    private enum PriorCreate: CaseIterable { case dispatched, attempted, createdElsewhere }

    /// Drives the real `LiveAppModel.resolveExistingAppBotChat` with the real
    /// `AppBotChatResolver`, `LiveRosterRows.botChatChoice` and
    /// `RoomCreationSessionState`. A join lands the room in the synced list.
    @MainActor private final class ExistingChatHarness {
        let state = RoomCreationSessionState()
        var rooms: [LiveMatrixRoomRow] = []
        var invites: [LiveMatrixInvite] = []
        var pointers: [String: String] = [:]
        var landsOnJoin: [String: LiveMatrixRoomRow] = [:]
        var joins: [String] = []
        var appearsCalls: [String] = []
        var writes: [String] = []
        var unhides: [String] = []

        func note(_ prior: PriorCreate) {
            switch prior {
            case .dispatched:
                state.noteAppBotCreateDispatched(for: RoomCreationRetryTests.bot, generation: state.generation)
            case .attempted:
                state.noteLegacyAppBotCreate(.ambiguousFailure, for: RoomCreationRetryTests.bot,
                                             generation: state.generation)
            case .createdElsewhere:
                state.noteLegacyAppBotCreate(.created("!new-unsynced:atum.test"), for: RoomCreationRetryTests.bot,
                                             generation: state.generation)
            }
        }

        func resolve() async -> String? {
            let bot = RoomCreationRetryTests.bot
            return await LiveAppModel.resolveExistingAppBotChat(
                botUserID: bot,
                roomCreation: state,
                generation: state.generation,
                isCurrent: { true },
                refreshPointer: {},
                currentChoice: {
                    LiveRosterRows.botChatChoice(forBot: bot, appID: "app", rooms: self.rooms,
                                                 invites: self.invites, pointers: self.pointers,
                                                 catalogBotUserIDs: [bot])
                },
                pointerRoomID: { self.pointers["app"] },
                join: { roomID in
                    self.joins.append(roomID)
                    self.invites.removeAll { $0.roomID == roomID }
                    if let row = self.landsOnJoin[roomID], !self.rooms.contains(where: { $0.roomID == roomID }) {
                        self.rooms.append(row)
                    }
                    return true
                },
                appears: { roomID in
                    self.appearsCalls.append(roomID)
                    return self.rooms.contains { $0.roomID == roomID }
                },
                writeRecords: { roomID in
                    self.writes.append(roomID)
                    return true
                },
                unhide: { self.unhides.append($0) }
            )
        }
    }

    private func pointerHarness(to row: LiveMatrixRoomRow, prior: PriorCreate?) -> ExistingChatHarness {
        let harness = ExistingChatHarness()
        harness.pointers["app"] = row.roomID
        harness.landsOnJoin[row.roomID] = row
        if let prior { harness.note(prior) }
        return harness
    }

    /// Case 1: a retry plus an account pointer to an encrypted room.
    func testRetryNeverRepairsOrReturnsAnEncryptedPointerRoom() async {
        for prior in PriorCreate.allCases {
            let harness = pointerHarness(to: botRoom("!encrypted:atum.test", encrypted: true), prior: prior)
            let result = await harness.resolve()
            XCTAssertNil(result, "\(prior)")
            XCTAssertEqual(harness.joins, ["!encrypted:atum.test"], "\(prior): the pointer fallback joined")
            XCTAssertEqual(harness.appearsCalls, ["!encrypted:atum.test"], "\(prior)")
            XCTAssertEqual(harness.writes, [], "\(prior): no marker or pointer for an encrypted room")
            XCTAssertEqual(harness.unhides, [], "\(prior)")
        }
    }

    /// Case 2: a retry plus an account pointer to a retired room.
    func testRetryNeverRepairsOrReturnsARetiredPointerRoom() async {
        for prior in [PriorCreate.dispatched, .attempted] {
            let harness = pointerHarness(to: botRoom("!retired:atum.test", retired: true), prior: prior)
            let result = await harness.resolve()
            XCTAssertNil(result, "\(prior)")
            XCTAssertEqual(harness.joins, ["!retired:atum.test"], "\(prior)")
            XCTAssertEqual(harness.writes, [], "\(prior)")
        }
    }

    /// Case 3: a retry plus an account pointer to an eligible plain room.
    func testRetryRepairsAnEligiblePointerRoomOnce() async {
        for prior in [PriorCreate.dispatched, .attempted] {
            let harness = pointerHarness(to: botRoom("!plain:atum.test"), prior: prior)
            let first = await harness.resolve()
            XCTAssertEqual(first, "!plain:atum.test", "\(prior)")
            XCTAssertEqual(harness.joins, ["!plain:atum.test"], "\(prior)")
            XCTAssertEqual(harness.writes, ["!plain:atum.test"], "\(prior): records repaired once")
            XCTAssertTrue(harness.state.recordedAppBotChatRecords.contains("!plain:atum.test"), "\(prior)")
            XCTAssertEqual(harness.unhides, ["!plain:atum.test"], "\(prior)")

            let second = await harness.resolve()
            XCTAssertEqual(second, "!plain:atum.test", "\(prior)")
            XCTAssertEqual(harness.writes, ["!plain:atum.test"], "\(prior): a recorded room is not rewritten")
        }
        // A remembered room that has not synced yet: an eligible pointer room
        // that is a different room is still checked, repaired and returned
        // only because it is the selector's `.open` choice.
        let elsewhere = pointerHarness(to: botRoom("!plain:atum.test"), prior: .createdElsewhere)
        let result = await elsewhere.resolve()
        XCTAssertEqual(result, "!plain:atum.test")
        XCTAssertEqual(elsewhere.writes, ["!plain:atum.test"])
    }

    /// Case 4: a retry whose local choice is the bot's invitation.
    func testRetryAwaitsAJoinedInvitationAndVerifiesItBeforeRepairing() async {
        for (encrypted, label) in [(false, "eligible"), (true, "encrypted once joined")] {
            let harness = ExistingChatHarness()
            harness.invites = [LiveMatrixInvite(roomID: "!invite:atum.test", inviterID: Self.bot, isEncrypted: false)]
            harness.landsOnJoin["!invite:atum.test"] = botRoom("!invite:atum.test", encrypted: encrypted)
            harness.note(.dispatched)
            let result = await harness.resolve()
            XCTAssertEqual(harness.joins, ["!invite:atum.test"], label)
            XCTAssertEqual(harness.appearsCalls, ["!invite:atum.test"], "\(label): the joined room is awaited")
            if encrypted {
                XCTAssertNil(result, label)
                XCTAssertEqual(harness.writes, [], label)
            } else {
                XCTAssertEqual(result, "!invite:atum.test", label)
                XCTAssertEqual(harness.writes, ["!invite:atum.test"], label)
            }
        }
    }

    /// Case 5: no earlier or in-flight create keeps the resolver's answer.
    func testNonRetryKeepsTheResolversAnswerWithoutRecordWrites() async {
        let harness = pointerHarness(to: botRoom("!encrypted:atum.test", encrypted: true), prior: nil)
        let result = await harness.resolve()
        XCTAssertEqual(result, "!encrypted:atum.test", "pre-existing existingChat behavior is unchanged")
        XCTAssertEqual(harness.writes, [])
        XCTAssertEqual(harness.unhides, ["!encrypted:atum.test"])
    }

    // MARK: - R14 P1: a cached ineligible room is never repaired or reopened

    /// A Bot API app (`transport_mode: bot_api`, no guest start), decoded the
    /// same way the catalog is.
    private func botAPIDescriptor() throws -> AppDescriptor {
        let icon: [String: Any] = ["url": "https://cdn.atumplatform.com/apps/acme.png",
                                   "sha256": String(repeating: "a", count: 64)]
        let app: [String: Any] = [
            "app": "acme", "app_id": "00000000-0000-4000-8000-f6222a1106ee",
            "app_version_id": "00000000-0000-4000-8000-f1d11edf5c5c",
            "name": ["en": "Acme"], "subtitle": ["en": "Plan with clarity"],
            "description": NSNull(), "icon": icon, "accent": NSNull(), "affiliation": NSNull(),
            "verified": false, "availability": "available", "roster_default": true,
            "roster_order": 5, "supported_modes": ["direct"], "has_surface": false,
            "terms_url": "https://acme.example/terms",
            "link": ["mode": "external_account", "state": "never_linked"],
            "bot": [
                "v": 1, "user_id": "@app-acme:atumplatform.com", "handle": "acme_bot",
                "display_name": "Acme", "avatar": icon, "device_generation": 1,
                "device": ["device_id": "X.1", "ed25519": String(repeating: "A", count: 43),
                           "curve25519": String(repeating: "B", count: 43)],
                "state": "active", "groups": false, "consent": "required",
                "disclosure_version": 1, "open_route_id": "open",
                "open_shared_memory": false, "purchase_route_id": "purchase",
                "transport_mode": "bot_api",
            ] as [String: Any],
        ]
        let body = try JSONSerialization.data(withJSONObject: ["profile": "atum.app-catalog/1", "apps": [app]])
        return try NativeAPI.decode(AppCatalogResponse.self, from: body).apps[0]
    }

    /// A Bot API start port wired to the real `resolveExistingAppBotChat` and
    /// `repairCachedAppBotChat`, the real resolver, selector and session state.
    @MainActor private final class DirectStartPort: AppBotChatPort {
        let state = RoomCreationSessionState()
        var rooms: [LiveMatrixRoomRow] = []
        var pointers: [String: String] = [:]
        var writes: [String] = []
        var opens: [String] = []
        var unhides: [String] = []

        func existingChat(appID: String, botUserID: String) async -> String? {
            await LiveAppModel.resolveExistingAppBotChat(
                botUserID: botUserID, roomCreation: state, generation: state.generation,
                isCurrent: { true }, refreshPointer: {},
                currentChoice: {
                    LiveRosterRows.botChatChoice(forBot: botUserID, appID: appID, rooms: self.rooms, invites: [],
                                                 pointers: self.pointers, catalogBotUserIDs: [botUserID])
                },
                pointerRoomID: { self.pointers[appID] },
                join: { _ in true },
                appears: { roomID in self.rooms.contains { $0.roomID == roomID } },
                writeRecords: { roomID in self.writes.append(roomID); return true },
                unhide: { self.unhides.append($0) }
            )
        }

        func createChat(appID: String, botUserID: String) async -> String? {
            // These cases cover the cached-room branch only.
            guard let made = state.createdAppBotChats[botUserID] else { return nil }
            return await LiveAppModel.repairCachedAppBotChat(
                made: made, appID: appID, botUserID: botUserID,
                roomCreation: state, generation: state.generation,
                isCurrent: { true },
                syncedRoom: { roomID in self.rooms.first { $0.roomID == roomID } },
                writeRecords: { roomID in self.writes.append(roomID); return true }
            )
        }

        func verifiedChat(appID: String, botUserID: String) async -> String? { nil }
        func createPlainChat(botUserID: String) async -> String? { nil }
        func writeChatRecords(roomID: String, appID: String, botUserID: String) async {}
        func leave(roomID: String) async {}
        func open(roomID: String) async -> Bool {
            opens.append(roomID)
            return true
        }
    }

    private func cachedPort(_ app: AppDescriptor, made: String, pointer: String?,
                            synced: LiveMatrixRoomRow?) throws -> DirectStartPort {
        let port = DirectStartPort()
        let bot = try XCTUnwrap(app.bot).userID.rawValue
        port.state.noteLegacyAppBotCreate(.created(made), for: bot, generation: port.state.generation)
        if let pointer { port.pointers[app.appID.rawValue] = pointer }
        if let synced { port.rooms = [synced] }
        return port
    }

    func testBotAPIStartRejectsACachedEncryptedOrRetiredRoom() async throws {
        let app = try botAPIDescriptor()
        let bot = try XCTUnwrap(app.bot).userID.rawValue
        var retired = makeRoomRow(roomID: "!ret:atum.test", displayName: "Acme", isDirect: true, memberUserIDs: [bot])
        retired.legacyAppBotMove = MobileLegacyAppBotMove(appID: app.appID.rawValue, botUserID: bot, movedAt: 1)
        let encrypted = makeRoomRow(roomID: "!enc:atum.test", displayName: "Acme", isDirect: true,
                                    memberUserIDs: [bot], isEncrypted: true)
        for room in [encrypted, retired] {
            let port = try cachedPort(app, made: room.roomID, pointer: room.roomID, synced: room)
            do {
                _ = try await AppBotDirectStart.run(app: app, chats: port)
                XCTFail("\(room.roomID) must not be opened")
            } catch let failure as AppStartFailure {
                XCTAssertEqual(failure, .noChat, room.roomID)
            }
            XCTAssertEqual(port.writes, [], "\(room.roomID): no records")
            XCTAssertEqual(port.opens, [], "\(room.roomID): not opened")
            XCTAssertEqual(port.unhides, [], "\(room.roomID): not unhidden")
        }
    }

    func testBotAPIStartRepairsAndOpensACachedFreshPlainRoom() async throws {
        let app = try botAPIDescriptor()
        // Not synced yet, and synced while `m.direct` and encryption metadata are pending.
        let pending = makeRoomRow(roomID: "!new:atum.test", displayName: "Acme", isDirect: false, isEncrypted: nil)
        for synced in [nil, pending] {
            let port = try cachedPort(app, made: "!new:atum.test", pointer: nil, synced: synced)
            let roomID = try await AppBotDirectStart.run(app: app, chats: port)
            let label = synced == nil ? "unsynced" : "pending metadata"
            XCTAssertEqual(roomID, "!new:atum.test", label)
            XCTAssertEqual(port.writes, ["!new:atum.test"], "\(label): records written once")
            XCTAssertTrue(port.state.recordedAppBotChatRecords.contains("!new:atum.test"), label)
            XCTAssertEqual(port.opens, ["!new:atum.test"], label)
        }
    }

    func testSyncedAppBotRoomDisqualification() {
        let bot = Self.bot
        func row(encrypted: Bool? = false, members: [String] = [bot], count: UInt64? = nil,
                 roomType: String? = nil) -> LiveMatrixRoomRow {
            makeRoomRow(roomID: "!r:atum.test", displayName: "Bot", isDirect: true, memberUserIDs: members,
                        memberCount: count, isEncrypted: encrypted, roomType: roomType)
        }
        func disqualified(_ room: LiveMatrixRoomRow) -> Bool {
            LiveAppModel.isSyncedAppBotRoomDisqualified(room, appID: "app", botUserID: bot)
        }
        XCTAssertTrue(disqualified(row(encrypted: true)))
        var retired = row()
        retired.legacyAppBotMove = MobileLegacyAppBotMove(appID: "app", botUserID: bot, movedAt: 1)
        XCTAssertTrue(disqualified(retired))
        XCTAssertTrue(LiveAppModel.isSyncedAppBotRoomDisqualified(retired, appID: nil, botUserID: bot),
                      "without an app ID, any retirement for this bot counts")
        XCTAssertTrue(disqualified(row(roomType: TeamSpaceRoomType.channel)))
        XCTAssertTrue(disqualified(row(members: [bot, "@friend:atum.test"], count: 3)))
        XCTAssertTrue(disqualified(row(members: ["@friend:atum.test"])))

        XCTAssertFalse(disqualified(row()))
        XCTAssertFalse(disqualified(row(encrypted: nil, members: [])), "pending metadata is not disqualifying")
    }
}
