@testable import AtumMobile
import AtumChat
import MatrixRustSDK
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

    func testNativeResetAndPartialWindowRetainJoinedRosterUntilMembershipLoss() throws {
        var nativeWindow = ["a", "b"]
        var display = nativeWindow
        var removed = Set<String>()
        for updates: [RoomListDiff] in [[.reset([])], [.append(["b"])], [.set(index: 0, roomID: "c")]] {
            _ = try RoomListController<String>.apply(updates, to: &nativeWindow)
            display = JoinedRoomRoster.merging(current: nativeWindow, previous: display, id: { $0 },
                                               removed: removed.contains)
            XCTAssertTrue(display.contains("a"))
            XCTAssertTrue(display.contains("b"))
        }
        removed.insert("a")
        display = JoinedRoomRoster.merging(current: nativeWindow, previous: display, id: { $0 },
                                           removed: removed.contains)
        XCTAssertEqual(display, ["c", "b"])
    }

    func testNativeAuthenticationListenerClearsOnlyForHardRejection() {
        let revoked = expectation(description: "hard Matrix authorization rejection")
        revoked.assertForOverFulfill = true
        let listener = RosterAuthenticationListener { revoked.fulfill() }
        listener.didReceiveAuthError(isSoftLogout: true)
        listener.didReceiveAuthError(isSoftLogout: false)
        wait(for: [revoked], timeout: 1)
    }

    func testAuthoritativeHomeRowsRetainAssistantAfterCatalogAndRoomWindowBlip() throws {
        let home = HomeRow(id: "!assistant:example.test", kind: .assistant, name: "Assistant",
                           preview: .init(prefix: .none, value: .text("Verified answer"), sendState: .sent))
        let partial = HomeRow(id: home.id, kind: .person, name: "Unknown")
        let cached = [home.snapshotRow]
        let kept = try XCTUnwrap(ChatListSnapshot.retainingAuthoritativeRows(in: [partial], cachedRows: cached).first)
        XCTAssertEqual(kept.kind, .assistant)
        XCTAssertEqual(kept.preview, home.preview)
        XCTAssertEqual(ChatListSnapshot.retainingAuthoritativeRows(in: [], cachedRows: cached), [home])
        XCTAssertTrue(ChatListSnapshot.retainingAuthoritativeRows(in: [], cachedRows: []).isEmpty)
    }

    func testAuthoritativeHomePreservesPendingPreviewsWhileRetainingAssistantIdentity() throws {
        let assistant = HomeRow(id: "!assistant:example.test", kind: .assistant, name: "Assistant",
                                preview: .init(prefix: .none, value: .text("Verified answer"), sendState: .sent))
        var failed = HomeRow(id: assistant.id, kind: .person, name: "Unknown",
                             preview: .init(prefix: .currentUser, value: .text("Failed"), sendState: .cannotBeSent),
                             latestEventAt: Date(timeIntervalSince1970: 10))
        failed.previewState = .unresolved
        failed.isLowPriority = true
        var sending = HomeRow(id: "!other:example.test", kind: .assistant, name: "Other",
                              preview: .init(prefix: .currentUser, value: .text("Sending"), sendState: .sending),
                              latestEventAt: Date(timeIntervalSince1970: 20))
        sending.localPreviewFallbackState = .unresolved
        var earlier = sending.snapshotRow
        earlier.preview = assistant.preview
        earlier.previewState = .resolved

        let rows = ChatListSnapshot.retainingAuthoritativeRows(in: [failed, sending],
                                                               cachedRows: [assistant.snapshotRow, earlier])
        XCTAssertEqual(rows.map(\.id), [failed.id, sending.id])
        let reclassified = try XCTUnwrap(rows.first)
        XCTAssertEqual(reclassified.kind, .assistant)
        XCTAssertEqual(reclassified.name, assistant.name)
        XCTAssertEqual(reclassified.preview, failed.preview)
        XCTAssertEqual(reclassified.latestEventAt, failed.latestEventAt)
        XCTAssertEqual(reclassified.previewState, failed.previewState)
        XCTAssertTrue(reclassified.isLowPriority)
        XCTAssertEqual(rows.last, sending)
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
