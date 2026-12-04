@testable import AtumMobile
import XCTest
import AtumNativeAPI
import AtumChat
import MatrixRustSDK

/// Messaging slice 2: the Requests inbox, safe invite preview, accept-before-
/// dismiss routing, and protected-account / partial-failure decline guards.
@MainActor
final class HomeRequestsInboxStateTests: XCTestCase {
    private let owner = "@user-0123456789abcdef0123456789abcdef:atum.test"
    private let friendAssistant = "@agent-0123456789abcdef0123:atum.test"

    /// Records which session operations the preview ran.
    private final class Calls {
        var loads: [String] = []
        var accepts: [String] = []
        var declines: [String] = []
        var blocks: [(roomID: String, inviterID: String)] = []
    }

    private func row(_ roomID: String = "!r", name: String = "Lan") -> HomeRow {
        HomeRow(id: roomID, kind: .invitation, name: name)
    }

    private func actions(_ calls: Calls, load: InvitePreview.LoadResult? = nil,
                         succeed: Bool = true, blockSucceeds: Bool? = nil) -> HomeInvitePreviewActions {
        HomeInvitePreviewActions(
            load: { [friendAssistant] roomID in
                calls.loads.append(roomID)
                return load ?? .success(InvitePreview.Details(
                    roomID: roomID, roomName: "Lan's assistant", isDirect: true,
                    inviterID: friendAssistant, inviterName: "Lan's assistant",
                    attribution: .assistant, canBlockInviter: true))
            },
            accept: { roomID in calls.accepts.append(roomID); return succeed },
            decline: { roomID in calls.declines.append(roomID); return succeed },
            declineAndBlock: { roomID, inviterID, onBlocked in
                calls.blocks.append((roomID, inviterID))
                if blockSucceeds ?? succeed { onBlocked(inviterID) }
                return succeed
            }
        )
    }

    /// Single-shot async gate that cannot hang a test if resolved before the
    /// waiter arrives, if a second concurrent waiter enters, or if a timeout
    /// aborts the test early.
    @MainActor
    private final class Gate<Value: Sendable> {
        private let fallback: Value
        private var continuation: CheckedContinuation<Value, Never>?
        private var resolvedValue: Value?
        private(set) var isWaiting = false
        private(set) var duplicateWaitCount = 0

        init(fallback: Value) {
            self.fallback = fallback
        }

        func wait(file: StaticString = #filePath, line: UInt = #line) async -> Value {
            if let resolvedValue {
                return resolvedValue
            }
            if continuation != nil {
                duplicateWaitCount += 1
                XCTFail("unexpected concurrent waiter on single-shot Gate", file: file, line: line)
                return fallback
            }
            isWaiting = true
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
            }
        }

        func release(_ value: Value) {
            guard resolvedValue == nil else { return }
            resolvedValue = value
            if let continuation {
                self.continuation = nil
                isWaiting = false
                continuation.resume(returning: value)
            }
        }
    }

    @MainActor
    private final class CompletionFlag {
        var isCompleted = false
    }

    @discardableResult
    private func waitUntil(timeout: Duration = .seconds(1), _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @discardableResult
    private func waitForCompletion(
        of task: Task<Void, Never>,
        timeout: Duration = .seconds(1)
    ) async -> Bool {
        let flag = CompletionFlag()
        let observer = Task { @MainActor in
            await task.value
            flag.isCompleted = true
        }
        let completed = await waitUntil(timeout: timeout) { flag.isCompleted }
        if !completed {
            task.cancel()
            observer.cancel()
        }
        return completed
    }

    // MARK: Invite preview lifecycle

    func testOpeningAPreviewLoadsOnceAndNeverJoins() async {
        let calls = Calls()
        let model = HomeInvitePreviewModel(row: row(), actions: actions(calls))
        await model.loadIfNeeded()
        await model.loadIfNeeded()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(calls.loads, ["!r"], "one read, however often the sheet appears")
        XCTAssertTrue(calls.accepts.isEmpty, "opening the preview must not join")
        XCTAssertTrue(calls.declines.isEmpty && calls.blocks.isEmpty)
        XCTAssertEqual(model.details?.attribution, .assistant)
    }

    func testAcceptRunsOnceWhileInFlightAndDismissesOnSuccess() async {
        let calls = Calls()
        var dismissed = 0
        let joinGate = Gate<Bool>(fallback: false)
        var previewActions = actions(calls)
        previewActions.accept = { roomID in
            calls.accepts.append(roomID)
            return await joinGate.wait()
        }
        let model = HomeInvitePreviewModel(row: row(), actions: previewActions)
        model.onDismiss = { dismissed += 1 }
        await model.loadIfNeeded()

        let first = Task { await model.accept() }
        defer { joinGate.release(false) }
        let reached = await waitUntil { model.phase == .acting(.accept) && joinGate.isWaiting }
        guard reached else {
            joinGate.release(false)
            _ = await waitForCompletion(of: first)
            return XCTFail("timed out waiting for in-flight accept")
        }
        XCTAssertTrue(model.isActing)
        await model.accept()
        await model.decline()
        XCTAssertEqual(calls.accepts, ["!r"], "second tap while acting must be ignored")
        XCTAssertEqual(joinGate.duplicateWaitCount, 0)
        XCTAssertTrue(calls.declines.isEmpty)

        joinGate.release(true)
        let completed = await waitForCompletion(of: first)
        XCTAssertTrue(completed, "timed out waiting for accept task completion")
        XCTAssertEqual(model.phase, .finished)
        XCTAssertEqual(dismissed, 1)
    }

    func testLateDeclineCompletionForPreviewADoesNotDismissPreviewB() async {
        let calls = Calls()
        let declineGate = Gate<Bool>(fallback: false)
        var actionsA = actions(calls)
        actionsA.decline = { roomID in
            calls.declines.append(roomID)
            return await declineGate.wait()
        }

        var presented: HomeInvitePreviewModel?
        let previewA = HomeInvitePreviewModel(row: row("!a", name: "Alice"), actions: actionsA)
        previewA.onDismiss = { [weak previewA] in
            guard let previewA, HomeScreen.shouldDismissInvitePreview(previewA, current: presented) else { return }
            presented = nil
        }
        presented = previewA
        await previewA.loadIfNeeded()

        let declineA = Task { await previewA.decline() }
        defer { declineGate.release(false) }
        let reached = await waitUntil { previewA.phase == .acting(.decline) && declineGate.isWaiting }
        guard reached else {
            declineGate.release(false)
            _ = await waitForCompletion(of: declineA)
            return XCTFail("timed out waiting for in-flight decline")
        }

        // Navigation dismisses preview A and Home opens preview B while Decline A is still in flight.
        presented = nil
        let previewB = HomeInvitePreviewModel(row: row("!b", name: "Bao"), actions: actions(calls))
        previewB.onDismiss = { [weak previewB] in
            guard let previewB, HomeScreen.shouldDismissInvitePreview(previewB, current: presented) else { return }
            presented = nil
        }
        presented = previewB

        declineGate.release(true)
        let completed = await waitForCompletion(of: declineA)
        XCTAssertTrue(completed, "timed out waiting for decline task completion")
        XCTAssertEqual(previewA.phase, .finished)
        XCTAssertTrue(presented === previewB, "late Decline completion for preview A must not dismiss preview B")

        // Even a freshly reopened preview for the same room ID (!a) has a distinct preview instance ID.
        let reopenedA = HomeInvitePreviewModel(row: row("!a", name: "Alice"), actions: actions(calls))
        presented = reopenedA
        XCTAssertFalse(HomeScreen.shouldDismissInvitePreview(previewA, current: presented),
                       "stale preview instance must not dismiss a reopened preview for the same room")

        // The currently presented preview still dismisses cleanly.
        XCTAssertTrue(HomeScreen.shouldDismissInvitePreview(reopenedA, current: presented))
    }

    func testDeclineAndBlockPassesInviterAndUpdatesBlockedEvenOnPartialFailure() async {
        let calls = Calls()
        var dismissed = 0
        var blocked: Set<String> = []
        let model = HomeInvitePreviewModel(row: row(),
                                           actions: actions(calls, succeed: false, blockSucceeds: true))
        model.onDismiss = { dismissed += 1 }
        model.onBlocked = { blocked.insert($0) }
        await model.loadIfNeeded()

        await model.declineAndBlock()
        XCTAssertEqual(calls.blocks.map(\.roomID), ["!r"])
        XCTAssertEqual(calls.blocks.map(\.inviterID), [friendAssistant])
        XCTAssertEqual(model.phase, .actionFailed(.declineAndBlock))
        XCTAssertEqual(dismissed, 0, "sheet stays open for Retry on partial failure")
        XCTAssertEqual(blocked, [friendAssistant], "blockedUserIDs still reflects the succeeded ignore")
    }

    func testDeclineAndBlockIsHiddenAndIgnoredWhenCanBlockInviterIsFalse() async {
        let calls = Calls()
        let load: InvitePreview.LoadResult = .success(InvitePreview.Details(
            roomID: "!r", roomName: "Founder", isDirect: true,
            inviterID: "@founder:atum.test", inviterName: "Founder",
            attribution: .person, canBlockInviter: false))
        let model = HomeInvitePreviewModel(row: row(), actions: actions(calls, load: load))
        await model.loadIfNeeded()
        XCTAssertFalse(model.canDeclineAndBlock)
        await model.declineAndBlock()
        XCTAssertTrue(calls.blocks.isEmpty)
        XCTAssertEqual(model.phase, .ready)
    }

    func testAFailedReadIsAFailureWithRetryAndWithdrawnOffersNoRetry() async {
        let calls = Calls()
        let model = HomeInvitePreviewModel(row: row(), actions: actions(calls, load: .failure(.unavailable)))
        await model.loadIfNeeded()
        XCTAssertEqual(model.phase, .failedToLoad(.unavailable))
        XCTAssertNil(model.details)
        XCTAssertFalse(model.canAccept)
        XCTAssertTrue(model.canDecline)

        await model.retryLoad()
        XCTAssertEqual(calls.loads, ["!r", "!r"])
        XCTAssertTrue(calls.accepts.isEmpty)

        let withdrawn = HomeInvitePreviewModel(row: row(),
                                               actions: actions(calls, load: .failure(.noLongerInvited)))
        await withdrawn.loadIfNeeded()
        XCTAssertEqual(withdrawn.phase, .failedToLoad(.noLongerInvited))
        XCTAssertFalse(withdrawn.canAccept || withdrawn.canDecline || withdrawn.canDeclineAndBlock)
        let loadsBefore = calls.loads.count
        await withdrawn.retryLoad()
        XCTAssertEqual(calls.loads.count, loadsBefore)
    }

    func testFallbackPreviewForHostsWithoutSessionReadStillNeverJoinsOnOpen() async {
        var joined: [String] = []
        let home = HomeActions(openRoom: { _ in },
                               joinInvitation: { joined.append($0); return true },
                               refresh: {},
                               declineInvitation: { _ in })
        let inviteRow = row("!invite:atum.test", name: "Đặng")
        guard let preview = home.invitePreviewActions(for: inviteRow) else { return XCTFail("missing fallback") }
        let model = HomeInvitePreviewModel(row: inviteRow, actions: preview)
        await model.loadIfNeeded()
        XCTAssertTrue(joined.isEmpty)
        XCTAssertEqual(model.details?.roomName, "Đặng")
        XCTAssertFalse(model.canDeclineAndBlock, "no inviter is known on the fallback path")
        await model.accept()
        XCTAssertEqual(joined, ["!invite:atum.test"])
        XCTAssertEqual(model.phase, .finished)
    }

    // MARK: Blocker 3 regression: Accept must join BEFORE router dismisses sheet

    func testFailedAcceptKeepsSheetOpenAndNeverTriggersPrematureDismissal() async {
        let router = Router()
        var dismissRequests = 0
        var sheetPresented = true
        router.dismissPresentation = {
            dismissRequests += 1
            sheetPresented = false
        }

        var shouldJoinSucceed = false
        var routeCalls = 0
        let previewActions = HomeInvitePreviewActions(
            load: { roomID in
                .success(InvitePreview.Details(roomID: roomID, roomName: "Mai", isDirect: true,
                                               inviterID: "@mai:atum.test", inviterName: "Mai"))
            },
            accept: { roomID in
                await AppRoot.acceptInviteAndRoute(
                    roomID: roomID,
                    router: router,
                    join: { _, stillCurrent in
                        XCTAssertTrue(stillCurrent(), "router must not have reset navigation before join")
                        XCTAssertEqual(dismissRequests, 0, "sheet must remain open while acceptInvite runs")
                        return shouldJoinSucceed
                    },
                    route: { id in
                        routeCalls += 1
                        router.showHomeRoot()
                        router.open(roomId: id)
                        return true
                    }
                )
            },
            decline: { _ in false },
            declineAndBlock: { _, _, _ in false }
        )

        let model = HomeInvitePreviewModel(row: row("!inv:atum.test", name: "Mai"), actions: previewActions)
        model.onDismiss = { sheetPresented = false }
        await model.loadIfNeeded()

        // First attempt fails: no router.showHomeRoot(), no dismissal, inline retry preserved.
        await model.accept()
        XCTAssertEqual(model.phase, .actionFailed(.accept))
        XCTAssertTrue(sheetPresented, "failed Accept must keep the preview sheet open")
        XCTAssertEqual(dismissRequests, 0, "failed Accept must not trigger premature dismissal")
        XCTAssertEqual(routeCalls, 0)
        XCTAssertNil(router.homeRoomID)

        // Retry succeeds: routes only after join succeeds, then dismisses and opens the room.
        shouldJoinSucceed = true
        await model.accept()
        XCTAssertEqual(model.phase, .finished)
        XCTAssertFalse(sheetPresented)
        XCTAssertEqual(routeCalls, 1)
        XCTAssertEqual(router.homeRoomID, "!inv:atum.test")
    }

    // MARK: Blocker 2 regressions: protected accounts, unloaded rosters, session replacement, partial-failure retry

    func testUnloadedRostersFailClosedForCanBlockUserAndSetIgnored() async {
        let model = LiveAppModel()
        XCTAssertFalse(model.canBlockUser("@stranger:evil.org"),
                       "unloaded agents/apps/official-accounts rosters must fail closed")
        let blocked = await model.setIgnored(userID: "@stranger:evil.org", ignored: true)
        XCTAssertFalse(blocked)
    }

    func testPerformDeclineRejectsProtectedAccountAndInviterMismatch() async {
        let model = LiveAppModel()
        var ignoredCalled = false
        var declinedCalled = false

        // Protected account rejected by guarded setIgnored before touching Matrix.
        let protectedResult = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@founder:atum.test",
            isCurrentSession: { true },
            inviteState: { .invited(inviterID: "@founder:atum.test") },
            setIgnored: { userID in
                await model.performSetIgnored(
                    userID: userID, ignored: true,
                    isCurrentSession: { true },
                    canBlock: { _ in false },
                    write: { _, _ in ignoredCalled = true; return true }
                )
            },
            declineInvite: { declinedCalled = true; return true }
        )
        XCTAssertFalse(protectedResult)
        XCTAssertFalse(ignoredCalled)
        XCTAssertFalse(declinedCalled)

        // Mismatched inviter rejected before calling setIgnored.
        let mismatchResult = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@victim:atum.test",
            isCurrentSession: { true },
            inviteState: { .invited(inviterID: "@real-inviter:atum.test") },
            setIgnored: { _ in ignoredCalled = true; return true },
            declineInvite: { declinedCalled = true; return true }
        )
        XCTAssertFalse(mismatchResult)
        XCTAssertFalse(ignoredCalled)
        XCTAssertFalse(declinedCalled)
    }

    func testFreshDeclineAndBlockFailsClosedWhenSDKInviterIsNilEvenWithStalePublishedRow() async {
        let model = LiveAppModel()
        let publishedInvite = LiveMatrixInvite(
            roomID: "!stale-inviter",
            inviterID: "@old-inviter:evil.org",
            displayName: "Old Invite",
            inviterDisplayName: "Old Inviter",
            isDirect: true
        )

        // Authoritative SDK room state has RoomInfo.inviter == nil while the published
        // invite row still carries "@old-inviter:evil.org"; inviteDeclineState must not
        // substitute the published row's inviter.
        let sdkState = LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: nil)
        XCTAssertEqual(sdkState, .invited(inviterID: nil))

        var ignoreWrites = 0
        var declineCalls = 0
        let freshBlocked = await model.performDeclineInvitation(
            roomID: publishedInvite.roomID,
            blocking: publishedInvite.inviterID,
            isCurrentSession: { true },
            inviteState: { sdkState },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertFalse(freshBlocked, "fresh Decline & Block must fail closed when SDK RoomInfo.inviter is nil")
        XCTAssertEqual(ignoreWrites, 0, "must never write ignore without fresh SDK inviter evidence")
        XCTAssertEqual(declineCalls, 0)

        // Plain Decline fails leave; escalating to Decline & Block when SDK inviter is nil
        // must still fail closed with no ignore write.
        let failedPlainDecline = await model.performDeclineInvitation(
            roomID: "!plain-then-block",
            blocking: nil,
            isCurrentSession: { true },
            inviteState: { LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: nil) },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return false }
        )
        XCTAssertFalse(failedPlainDecline)
        XCTAssertEqual(declineCalls, 1)

        let escalatedBlock = await model.performDeclineInvitation(
            roomID: "!plain-then-block",
            blocking: publishedInvite.inviterID,
            isCurrentSession: { true },
            inviteState: { LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: nil) },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertFalse(escalatedBlock, "plain-decline retry must not write ignore when SDK inviter is nil")
        XCTAssertEqual(ignoreWrites, 0)
        XCTAssertEqual(declineCalls, 1)

        // Retry of a Decline & Block whose ignore already completed succeeds leaving even if
        // SDK RoomInfo.inviter is subsequently nil, without issuing a second ignore write.
        let initialPartial = await model.performDeclineInvitation(
            roomID: "!retry-nil-inviter",
            blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: "@spam:evil.org") },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return false }
        )
        XCTAssertFalse(initialPartial)
        XCTAssertEqual(ignoreWrites, 1)
        XCTAssertEqual(declineCalls, 2)

        let retriedNilInviter = await model.performDeclineInvitation(
            roomID: "!retry-nil-inviter",
            blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: nil) },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertTrue(retriedNilInviter, "retry after completed ignore may still finish leaving when SDK inviter is nil")
        XCTAssertEqual(ignoreWrites, 1, "retry must not write ignore again without a fresh SDK inviter")
        XCTAssertEqual(declineCalls, 3)

        // If the SDK reports a different non-nil inviter on retry, refuse to leave or ignore.
        let initialBeforeChange = await model.performDeclineInvitation(
            roomID: "!retry-different-inviter",
            blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: "@spam:evil.org") },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return false }
        )
        XCTAssertFalse(initialBeforeChange)
        XCTAssertEqual(ignoreWrites, 2)
        XCTAssertEqual(declineCalls, 4)

        let retriedDifferentInviter = await model.performDeclineInvitation(
            roomID: "!retry-different-inviter",
            blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { LiveMatrixSession.inviteDeclineState(membership: .invited, sdkInviterID: "@different:evil.org") },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertFalse(retriedDifferentInviter, "retry must fail closed if SDK reports a different inviter")
        XCTAssertEqual(ignoreWrites, 2)
        XCTAssertEqual(declineCalls, 4)
    }

    func testProtectedRosterClearingOrUpdatingAcrossAwaitBlocksIgnoreWrite() async {
        let model = LiveAppModel()
        var officialAccounts: Set<String>? = ["@founder:atum.test"]
        var writeCalls = 0
        var declineCalls = 0

        // Case 1: protected roster clears to nil during the await before setIgnored.
        let clearedResult = await model.performDeclineInvitation(
            roomID: "!r1", blocking: "@stranger:evil.org",
            isCurrentSession: { true },
            inviteState: {
                await Task.yield()
                officialAccounts = nil
                return .invited(inviterID: "@stranger:evil.org")
            },
            setIgnored: { userID in
                await model.performSetIgnored(
                    userID: userID, ignored: true,
                    isCurrentSession: { true },
                    canBlock: {
                        InvitePreview.canBlock(
                            userID: $0, ownUserID: self.owner,
                            ownAssistantUserIDs: [], catalogBotUserIDs: [],
                            officialAccountUserIDs: officialAccounts
                        )
                    },
                    write: { _, _ in writeCalls += 1; return true }
                )
            },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertFalse(clearedResult, "roster clearing across await must fail closed before ignore write")
        XCTAssertEqual(writeCalls, 0)
        XCTAssertEqual(declineCalls, 0)

        // Case 2: protected roster updates during the await to mark the inviter as official/protected.
        officialAccounts = ["@founder:atum.test"]
        let updatedResult = await model.performDeclineInvitation(
            roomID: "!r2", blocking: "@support:atum.test",
            isCurrentSession: { true },
            inviteState: {
                await Task.yield()
                officialAccounts?.insert("@support:atum.test")
                return .invited(inviterID: "@support:atum.test")
            },
            setIgnored: { userID in
                await model.performSetIgnored(
                    userID: userID, ignored: true,
                    isCurrentSession: { true },
                    canBlock: {
                        InvitePreview.canBlock(
                            userID: $0, ownUserID: self.owner,
                            ownAssistantUserIDs: [], catalogBotUserIDs: [],
                            officialAccountUserIDs: officialAccounts
                        )
                    },
                    write: { _, _ in writeCalls += 1; return true }
                )
            },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertFalse(updatedResult, "roster updating across await must block protected inviter before ignore write")
        XCTAssertEqual(writeCalls, 0)
        XCTAssertEqual(declineCalls, 0)
    }

    func testSessionReplacementDuringDeclineReturnsFalseInsteadOfMaskingSuccess() async {
        let model = LiveAppModel()
        var sessionIsCurrent = true
        let result = await model.performDeclineInvitation(
            roomID: "!r",
            isCurrentSession: { sessionIsCurrent },
            inviteState: { .invited(inviterID: "@spam:evil.org") },
            setIgnored: { _ in true },
            declineInvite: {
                sessionIsCurrent = false
                return false
            }
        )
        XCTAssertFalse(result, "session replacement during declineInvite must never return true")
    }

    func testPartialFailureRetrySucceedsWhenSDKIsLeftEvenWhileHomeListsInviteAndRefusesJoined() async {
        let model = LiveAppModel()
        let homeStillListsInvite = true
        var sdkState: LiveMatrixSession.InviteDeclineState = .invited(inviterID: "@spam:evil.org")
        var leaveSucceeds = false
        var ignoreWrites = 0
        var declineCalls = 0
        var blockedNotified: [String] = []

        // Attempt 1: setIgnored succeeds, declineInvite fails.
        let first = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@spam:evil.org",
            onBlocked: { blockedNotified.append($0) },
            isCurrentSession: { true },
            inviteState: { sdkState },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return leaveSucceeds }
        )
        XCTAssertFalse(first)
        XCTAssertEqual(ignoreWrites, 1)
        XCTAssertEqual(declineCalls, 1)
        XCTAssertEqual(blockedNotified, ["@spam:evil.org"])

        // SDK already reports .left/absent while Home's lagging roster still lists the invite.
        XCTAssertTrue(homeStillListsInvite)
        sdkState = .leftOrAbsent
        leaveSucceeds = true
        let retry = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@spam:evil.org",
            onBlocked: { blockedNotified.append($0) },
            isCurrentSession: { true },
            inviteState: { sdkState },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return leaveSucceeds }
        )
        XCTAssertTrue(retry, "retry must complete cleanly when SDK reports .left even while Home still lists invite")
        XCTAssertEqual(ignoreWrites, 1, "idempotent .left retry must not issue a new ignore write without fresh inviter match")

        // A fresh Decline & Block (no prior pending retry) on a .left/absent room must refuse and never write ignore.
        let freshLeft = await model.performDeclineInvitation(
            roomID: "!never-retried", blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { .leftOrAbsent },
            setIgnored: { _ in ignoreWrites += 1; return true },
            declineInvite: { declineCalls += 1; return true }
        )
        XCTAssertFalse(freshLeft, "fresh Decline & Block must require a fresh .invited inviter match")
        XCTAssertEqual(ignoreWrites, 1)

        // Lagged Home roster when SDK membership is .joined: must refuse both ignore write and leave,
        // even when a prior pending retry existed for the room.
        var joinedIgnoreWrites = 0
        var joinedDeclineCalls = 0
        let firstBeforeJoin = await model.performDeclineInvitation(
            roomID: "!joined-lag", blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { .invited(inviterID: "@spam:evil.org") },
            setIgnored: { _ in joinedIgnoreWrites += 1; return true },
            declineInvite: { joinedDeclineCalls += 1; return false }
        )
        XCTAssertFalse(firstBeforeJoin)
        XCTAssertEqual(joinedIgnoreWrites, 1)
        XCTAssertEqual(joinedDeclineCalls, 1)

        XCTAssertTrue(homeStillListsInvite, "Home roster lags and still lists !joined-lag as an invite")
        let joinedRetry = await model.performDeclineInvitation(
            roomID: "!joined-lag", blocking: "@spam:evil.org",
            isCurrentSession: { true },
            inviteState: { .joined },
            setIgnored: { _ in joinedIgnoreWrites += 1; return true },
            declineInvite: { joinedDeclineCalls += 1; return true }
        )
        XCTAssertFalse(joinedRetry, "must refuse Decline & Block when SDK reports .joined even if Home lags")
        XCTAssertEqual(joinedIgnoreWrites, 1, "must never write ignore once SDK reports .joined")
        XCTAssertEqual(joinedDeclineCalls, 1, "must never leave once SDK reports .joined")
    }

    // MARK: Requests inbox projection + attribution

    func testAFriendsAssistantInvitationLandsInRequestsNotAutoAccepted() {
        let invite = LiveMatrixInvite(roomID: "!friend-bot:atum.test", inviterID: friendAssistant,
                                      displayName: nil, inviterDisplayName: "Lan's assistant", isDirect: true)
        XCTAssertFalse(MobileInvitePolicy.shouldAutoAccept(inviterID: invite.inviterID,
                                                           knownAgentAndBotUserIDs: ["@agent-mine:atum.test"]))
        let rows = LiveRosterRows.rows(.init(agents: [], apps: [], rooms: [], invites: [invite], pointers: [:],
                                             hiddenRooms: MobileHiddenRoomLedger(), locale: "en")).rows
        XCTAssertEqual(rows.map(\.id), [invite.roomID])
        XCTAssertTrue(rows.allSatisfy(\.isInvitation))
        let home = rows.map { HomeRow(product: $0, locale: Locale(identifier: "en")) }
        let chats = home.filter { !$0.isInvitation }
        let requests = home.filter(\.isInvitation)
        XCTAssertTrue(chats.isEmpty, "a request is never an active chat")
        XCTAssertEqual(requests.map(\.roomID), [invite.roomID])
        XCTAssertEqual(InviterAttribution.classify(inviterID: invite.inviterID, ownerUserID: owner), .assistant)
        XCTAssertEqual(InviterAttribution.classify(inviterID: "@agent-support:evil.org", ownerUserID: owner), .person)
    }
}
