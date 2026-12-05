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
        memberUserIDs: [String] = []
    ) -> LiveMatrixRoomRow {
        LiveMatrixRoomRow(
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
            memberCount: UInt64(memberUserIDs.count + 1),
            roomType: nil,
            isEncrypted: false
        )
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
            roomPublication: { 1 },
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
            roomPublication: { 1 },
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
            roomPublication: { 1 },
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
        var publication: UInt64 = 5
        var now: TimeInterval = 200
        var createCalls = 0
        let groupKey = "Lunch\n@lan:atum.test"

        // First attempt hits post-dispatch ambiguous transport error and initial wait misses the room.
        let first = await controller.run(
            key: groupKey,
            uptime: { now },
            roomPublication: { publication },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { baseline in
                HomeGroupPolicy.matchingRoomID(in: rooms, named: "Lunch", excluding: baseline)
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

        // Sync now delivers the created group room (advancing roomPublication).
        // Retry MUST check baseline diff FIRST and reuse it without calling createRoom again!
        publication = 6
        now = 205
        rooms.append(makeRoomRow(roomID: "!lunch-new:atum.test", displayName: "Lunch", isDirect: false))

        let retry = await controller.run(
            key: groupKey,
            uptime: { now },
            roomPublication: { publication },
            currentRoomIDs: { Set(rooms.map(\.roomID)) },
            existingRoom: { baseline in
                HomeGroupPolicy.matchingRoomID(in: rooms, named: "Lunch", excluding: baseline)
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

    func testAmbiguousFailureExpiresOnSyncAdvanceWithoutRoom() async {
        let controller = RoomCreationRetryController()
        var rooms: [LiveMatrixRoomRow] = []
        var publication: UInt64 = 10
        var now: TimeInterval = 500
        var createCalls = 0

        let first = await controller.run(
            key: "@minh:atum.test",
            uptime: { now },
            roomPublication: { publication },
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

        // Rapid retry before sync advance and before 15s cooldown observes sync without creating again.
        now = 504
        let earlyRetry = await controller.run(
            key: "@minh:atum.test",
            uptime: { now },
            roomPublication: { publication },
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

        // Fresh sync arrives without the room -> guard expires and retry creates cleanly.
        publication = 11
        now = 505
        let recovered = await controller.run(
            key: "@minh:atum.test",
            uptime: { now },
            roomPublication: { publication },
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

    func testAmbiguousFailureExpiresAfterCooldownWithoutSyncAdvance() {
        var gate = RoomCreationRetryGate()
        gate.recordAmbiguousFailure(
            key: "@an:atum.test",
            baseline: ["!old:atum.test"],
            failedAt: 1_000,
            roomPublication: 7
        )

        // Just before 15s cooldown: still observes sync.
        let beforeExpiry = gate.nextAction(
            for: "@an:atum.test",
            uptime: 1_014.9,
            roomPublication: 7,
            existingRoom: { _ in nil },
            containsRoom: { _ in false }
        )
        XCTAssertEqual(beforeExpiry, .observeAmbiguous(baseline: ["!old:atum.test"]))

        // At 15s cooldown: expires and permits a fresh createRoom.
        let atExpiry = gate.nextAction(
            for: "@an:atum.test",
            uptime: 1_015.0,
            roomPublication: 7,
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
            roomPublication: { 2 },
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
            roomPublication: { 5 },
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
}
