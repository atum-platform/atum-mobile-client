@testable import AtumMobile
import XCTest
import AtumNativeAPI
import AtumChat

/// Messaging slice 2: the Requests inbox and the safe invite preview, as the
/// app wires them. The pure reducer is covered in `RequestsInboxTests`.
@MainActor
final class HomeRequestsInboxStateTests: XCTestCase {
    /// Records which session operations the preview ran.
    private final class Calls {
        var loads: [String] = []
        var accepts: [String] = []
        var declines: [String] = []
        var blocks: [(roomID: String, inviterID: String)] = []
    }

    private func actions(_ calls: Calls, load: InvitePreview.LoadResult? = nil,
                         succeed: Bool = true) -> HomeInvitePreviewActions {
        HomeInvitePreviewActions(
            load: { roomID in
                calls.loads.append(roomID)
                return load ?? .success(InvitePreview.Details(
                    roomID: roomID, roomName: "Lan's assistant", isDirect: true,
                    inviterID: "@agent-lan:atum.test", inviterName: "Lan's assistant", attribution: .assistant))
            },
            accept: { roomID in calls.accepts.append(roomID); return succeed },
            decline: { roomID in calls.declines.append(roomID); return succeed },
            declineAndBlock: { roomID, inviterID in calls.blocks.append((roomID, inviterID)); return succeed }
        )
    }

    private func settle(_ model: HomeInvitePreviewModel, until done: @escaping () -> Bool) async {
        for _ in 0..<200 where !done() {
            await Task.yield()
        }
    }

    func testOpeningAPreviewLoadsButNeverJoins() async {
        let calls = Calls()
        let model = HomeInvitePreviewModel(seed: .init(roomID: "!r", name: "Lan"), actions: actions(calls))
        model.start()
        model.start()
        await settle(model) { model.flow.phase == .ready }
        XCTAssertEqual(calls.loads, ["!r"], "one read, however often the sheet appears")
        XCTAssertTrue(calls.accepts.isEmpty, "opening the preview must not join")
        XCTAssertTrue(calls.declines.isEmpty && calls.blocks.isEmpty)
        XCTAssertEqual(model.flow.details?.attribution, .assistant)
    }

    func testAcceptRunsTheJoinOnceAndFinishes() async {
        let calls = Calls()
        var outcomes: [InvitePreview.Outcome] = []
        let model = HomeInvitePreviewModel(seed: .init(roomID: "!r", name: "Lan"), actions: actions(calls))
        model.onFinished = { outcome, _ in outcomes.append(outcome) }
        model.start()
        await settle(model) { model.flow.phase == .ready }
        model.request(.accept)
        model.request(.accept)
        await settle(model) { model.flow.isFinished }
        XCTAssertEqual(calls.accepts, ["!r"])
        XCTAssertEqual(outcomes, [.accepted])
    }

    func testDeclineAndBlockPassesTheInviterAndReportsIt() async {
        let calls = Calls()
        var blocked: String?
        let model = HomeInvitePreviewModel(seed: .init(roomID: "!r", name: "Lan"), actions: actions(calls))
        model.onFinished = { outcome, details in
            if outcome == .declinedAndBlocked { blocked = details?.inviterID }
        }
        model.start()
        await settle(model) { model.flow.phase == .ready }
        model.request(.declineAndBlock)
        await settle(model) { model.flow.isFinished }
        XCTAssertEqual(calls.blocks.map(\.roomID), ["!r"])
        XCTAssertEqual(calls.blocks.map(\.inviterID), ["@agent-lan:atum.test"])
        XCTAssertTrue(calls.declines.isEmpty && calls.accepts.isEmpty)
        XCTAssertEqual(blocked, "@agent-lan:atum.test")
    }

    func testAFailedDeclineStaysOpenWithTheFailure() async {
        let calls = Calls()
        var finished = false
        let model = HomeInvitePreviewModel(seed: .init(roomID: "!r", name: "Lan"),
                                           actions: actions(calls, succeed: false))
        model.onFinished = { _, _ in finished = true }
        model.start()
        await settle(model) { model.flow.phase == .ready }
        model.request(.decline)
        await settle(model) { model.flow.phase == .actionFailed(.decline) }
        XCTAssertEqual(model.flow.phase, .actionFailed(.decline))
        XCTAssertFalse(finished)
    }

    func testAFailedReadIsAFailureWithRetry() async {
        let calls = Calls()
        let model = HomeInvitePreviewModel(seed: .init(roomID: "!r", name: "Lan"),
                                           actions: actions(calls, load: .failure(.unavailable)))
        model.start()
        await settle(model) { model.flow.phase == .failedToLoad(.unavailable) }
        XCTAssertEqual(model.flow.phase, .failedToLoad(.unavailable))
        XCTAssertNil(model.flow.details)
        model.retry()
        await settle(model) { calls.loads.count == 2 }
        XCTAssertEqual(calls.loads, ["!r", "!r"])
        XCTAssertTrue(calls.accepts.isEmpty)
    }

    func testFallbackPreviewForHostsWithoutTheSessionReadStillNeverJoinsOnOpen() async {
        var joined: [String] = []
        let home = HomeActions(openRoom: { _ in },
                               joinInvitation: { joined.append($0); return true },
                               refresh: {},
                               declineInvitation: { _ in })
        let row = HomeRow(id: "!invite:atum.test", kind: .invitation, name: "Đặng")
        guard let preview = home.invitePreviewActions(for: row) else { return XCTFail("missing fallback") }
        let model = HomeInvitePreviewModel(seed: .init(row: row), actions: preview)
        model.start()
        await settle(model) { model.flow.phase == .ready }
        XCTAssertTrue(joined.isEmpty)
        XCTAssertEqual(model.flow.details?.roomName, "Đặng")
        XCTAssertFalse(model.flow.canDeclineAndBlock, "no inviter is known on the fallback path")
        model.request(.accept)
        await settle(model) { model.flow.isFinished }
        XCTAssertEqual(joined, ["!invite:atum.test"])
    }

    func testAFriendsAssistantInvitationLandsInRequestsNotAutoAccepted() {
        // A friend's assistant is not one of this account's agents or bots,
        // so the session leaves its invitation for the person.
        let invite = LiveMatrixInvite(roomID: "!friend-bot:atum.test", inviterID: "@agent-lan:atum.test",
                                      displayName: nil, inviterDisplayName: "Lan's assistant", isDirect: true)
        XCTAssertFalse(MobileInvitePolicy.shouldAutoAccept(inviterID: invite.inviterID,
                                                           knownAgentAndBotUserIDs: ["@agent-mine:atum.test"]))
        let rows = LiveRosterRows.rows(.init(agents: [], apps: [], rooms: [], invites: [invite], pointers: [:],
                                             hiddenRooms: MobileHiddenRoomLedger(), locale: "en")).rows
        XCTAssertEqual(rows.map(\.id), [invite.roomID])
        XCTAssertTrue(rows.allSatisfy(\.isInvitation))
        let home = rows.map { HomeRow(product: $0, locale: Locale(identifier: "en")) }
        let split = RequestsInboxBanner.partition(home, isRequest: \.isInvitation)
        XCTAssertTrue(split.chats.isEmpty, "a request is never an active chat")
        XCTAssertEqual(split.requests.map(\.roomID), [invite.roomID])
        XCTAssertEqual(InviterAttribution.classify(inviterID: invite.inviterID), .assistant)
    }
}
