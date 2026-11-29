@testable import AtumMobile
import XCTest

final class ChatBlipRosterTests: XCTestCase {
    func testNativeListDiffTouchesOnlyTheCarriedRoom() throws {
        var ids = ["a", "b", "c"]
        let touched = try RoomListController<String>.apply([
            .set(index: 1, roomID: "b"), .remove(index: 2)
        ], to: &ids)
        XCTAssertEqual(ids, ["a", "b"])
        XCTAssertEqual(touched, ["b"])
    }

    func testAReadCanCrossAnUnrelatedCallbackButCannotCrossAReplacementOrRemoval() {
        var fence = RoomListReadFence<String>()
        let oldA = fence.begin("a")
        let b = fence.begin("b")
        let latestA = fence.begin("a")
        XCTAssertTrue(fence.finish("b", token: b, value: "unrelated"))
        XCTAssertFalse(fence.finish("a", token: oldA, value: "stale"))
        XCTAssertTrue(fence.finish("a", token: latestA, value: "current"))
        let removed = fence.begin("a")
        fence.retain(["b"])
        let rejoined = fence.begin("a")
        XCTAssertFalse(fence.finish("a", token: removed, value: "pre-removal"))
        XCTAssertTrue(fence.finish("a", token: rejoined, value: "rejoined"))
        XCTAssertEqual(fence.values, ["a": "rejoined", "b": "unrelated"])
    }

    func testMemberFailureKeepsConfirmedIdentityAcrossOwnPreviewButMembershipChangeInvalidatesIt() {
        let own = "@me:example.test"
        let assistant = "@agent:example.test"
        let confirmed = [
            LiveMatrixMemberRow(userID: assistant, displayName: "Assistant", avatarURL: nil),
            LiveMatrixMemberRow(userID: own, displayName: "Me", avatarURL: nil),
        ]
        let row = makeRow(own: own, members: confirmed)
        var current = makeRow(own: own, members: [], memberCount: 2, membersConfirmed: false)
        XCTAssertNil(LiveMatrixRoomRow.completeMembers(nil, ownUserID: own, memberCount: 2))
        current.retainConfirmedMembers(from: row)
        XCTAssertEqual(current.memberProfiles, confirmed)
        XCTAssertFalse(current.membersCurrent)
        XCTAssertEqual(current.conversationCandidates(ownUserID: own), [assistant])
        var changed = makeRow(own: own, members: [], memberCount: 1, membersConfirmed: false)
        changed.retainConfirmedMembers(from: row)
        XCTAssertFalse(changed.membersConfirmed)
        let confirmedReplacement = makeRow(own: own, members: [confirmed[1]])
        XCTAssertEqual(confirmedReplacement.conversationCandidates(ownUserID: own), [])
    }

    private func makeRow(own: String, members: [LiveMatrixMemberRow], memberCount: UInt64? = nil,
                         membersConfirmed: Bool = true) -> LiveMatrixRoomRow {
        LiveMatrixRoomRow(roomID: "!room:example.test", displayName: "Chat", avatarURL: nil,
                          latestText: "An own message", latestPreviewContent: .none, latestSenderID: own,
                          latestSenderName: "Me", latestIsOwn: true, latestIsNotice: false, latestSendState: .sent,
                          latestTimestamp: nil, unreadCount: 0, notificationCount: 0, highlightCount: 0,
                          isMarkedUnread: false, isFavourite: false, isMuted: false, isDirect: true,
                          memberUserIDs: members.map(\.userID).filter { $0 != own },
                          memberCount: memberCount ?? UInt64(members.count), roomType: nil, isEncrypted: false,
                          memberProfiles: members, membersConfirmed: membersConfirmed, membersCurrent: membersConfirmed)
    }
}
