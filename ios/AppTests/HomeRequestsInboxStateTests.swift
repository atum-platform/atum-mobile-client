@testable import AtumMobile
import XCTest
import AtumNativeAPI
import AtumChat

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

    private func waitUntil(timeout: Duration = .seconds(1), _ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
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
        var releaseJoin: CheckedContinuation<Bool, Never>?
        var previewActions = actions(calls)
        previewActions.accept = { roomID in
            calls.accepts.append(roomID)
            return await withCheckedContinuation { releaseJoin = $0 }
        }
        let model = HomeInvitePreviewModel(row: row(), actions: previewActions)
        model.onDismiss = { dismissed += 1 }
        await model.loadIfNeeded()

        let first = Task { await model.accept() }
        await waitUntil { model.phase == .acting(.accept) && releaseJoin != nil }
        XCTAssertTrue(model.isActing)
        await model.accept()
        await model.decline()
        XCTAssertEqual(calls.accepts, ["!r"], "second tap while acting must be ignored")
        XCTAssertTrue(calls.declines.isEmpty)

        releaseJoin?.resume(returning: true)
        await first.value
        XCTAssertEqual(model.phase, .finished)
        XCTAssertEqual(dismissed, 1)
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

        // Protected account rejected before touching Matrix.
        let protectedResult = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@founder:atum.test",
            isCurrentSession: { true }, isJoined: { false }, isActiveInvite: { true },
            canBlock: { _ in false },
            actualInviter: { "@founder:atum.test" },
            setIgnored: { _ in ignoredCalled = true; return true },
            declineInvite: { declinedCalled = true; return true }
        )
        XCTAssertFalse(protectedResult)
        XCTAssertFalse(ignoredCalled)
        XCTAssertFalse(declinedCalled)

        // Mismatched inviter rejected before calling setIgnored.
        let mismatchResult = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@victim:atum.test",
            isCurrentSession: { true }, isJoined: { false }, isActiveInvite: { true },
            canBlock: { _ in true },
            actualInviter: { "@real-inviter:atum.test" },
            setIgnored: { _ in ignoredCalled = true; return true },
            declineInvite: { declinedCalled = true; return true }
        )
        XCTAssertFalse(mismatchResult)
        XCTAssertFalse(ignoredCalled)
        XCTAssertFalse(declinedCalled)
    }

    func testSessionReplacementDuringDeclineReturnsFalseInsteadOfMaskingSuccess() async {
        let model = LiveAppModel()
        var sessionIsCurrent = true
        let result = await model.performDeclineInvitation(
            roomID: "!r",
            isCurrentSession: { sessionIsCurrent },
            isJoined: { false },
            isActiveInvite: { true },
            canBlock: { _ in true },
            actualInviter: { "@spam:evil.org" },
            setIgnored: { _ in true },
            declineInvite: {
                sessionIsCurrent = false
                return false
            }
        )
        XCTAssertFalse(result, "session replacement during declineInvite must never return true")
    }

    func testPartialFailureRetrySucceedsIdempotentlyAfterSyncRemovesInviteAndRefusesJoinedRoom() async {
        let model = LiveAppModel()
        var activeInvite = true
        var joinedRoom = false
        var leaveSucceeds = false
        var blockedNotified: [String] = []

        // Attempt 1: setIgnored succeeds, declineInvite fails.
        let first = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@spam:evil.org",
            onBlocked: { blockedNotified.append($0) },
            isCurrentSession: { true },
            isJoined: { joinedRoom },
            isActiveInvite: { activeInvite },
            canBlock: { _ in true },
            actualInviter: { "@spam:evil.org" },
            setIgnored: { _ in true },
            declineInvite: { leaveSucceeds }
        )
        XCTAssertFalse(first)
        XCTAssertEqual(blockedNotified, ["@spam:evil.org"])

        // Sync already removed the invite row, and room was not joined.
        activeInvite = false
        leaveSucceeds = true
        let retry = await model.performDeclineInvitation(
            roomID: "!r", blocking: "@spam:evil.org",
            onBlocked: { blockedNotified.append($0) },
            isCurrentSession: { true },
            isJoined: { joinedRoom },
            isActiveInvite: { activeInvite },
            canBlock: { _ in true },
            actualInviter: { nil },
            setIgnored: { _ in true },
            declineInvite: { leaveSucceeds }
        )
        XCTAssertTrue(retry, "retry must succeed idempotently when sync already removed the invite")

        // Never decline a room that became joined in the meantime.
        joinedRoom = true
        let joinedRetry = await model.performDeclineInvitation(
            roomID: "!joined",
            isCurrentSession: { true },
            isJoined: { joinedRoom },
            isActiveInvite: { false },
            canBlock: { _ in true },
            actualInviter: { nil },
            setIgnored: { _ in true },
            declineInvite: { true }
        )
        XCTAssertFalse(joinedRetry)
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
