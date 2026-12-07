import XCTest
@testable import AtumChat

/// REQ-AGENT-GRAY-DOT-REMOVE-01: an agent row's routine background activity
/// earns no quiet gray dot (and so no bold name, Unread-filter match or
/// app-icon nudge). Real counts, mentions and mark-unread still show.
final class AgentQuietDotTests: XCTestCase {
    private func agent(h: Int = 0, n: Int = 0, activity: Bool = false,
                       markedUnread: Bool = false, muted: Bool = false) -> Badge.Input {
        Badge.Input(highlights: h, notifications: n, hasUnreadActivity: activity,
                    isMarkedUnread: markedUnread, isMuted: muted, isAgent: true)
    }

    func testRoutineAgentActivityIsNoMark() {
        XCTAssertEqual(Badge.mark(for: agent(activity: true)), .none)
        XCTAssertEqual(Badge.mark(for: agent()), .none)
    }

    func testMutedAgentActivityStaysQuiet() {
        XCTAssertEqual(Badge.mark(for: agent(activity: true, muted: true)), .none)
        XCTAssertEqual(Badge.mark(for: agent(n: 3, activity: true, muted: true)), .none)
    }

    func testAgentKeepsRealCountsMentionsAndMarkUnread() {
        XCTAssertEqual(Badge.mark(for: agent(n: 2, activity: true)), .count(2))
        XCTAssertEqual(Badge.mark(for: agent(h: 1, n: 4, activity: true)), .mention(4))
        XCTAssertEqual(Badge.mark(for: agent(h: 2, muted: true)), .mention(2))
        XCTAssertEqual(Badge.mark(for: agent(markedUnread: true)), .dot)
        XCTAssertEqual(Badge.mark(for: agent(activity: true, markedUnread: true, muted: true)), .dot)
    }

    func testRoutineAgentActivityIsNotUnreadAndAddsNoAppIconNudge() {
        typealias Filter = ChatRoomListFilter
        let quiet = Filter.Row(hasRoom: true, badge: agent(activity: true), isFavourite: false)
        XCTAssertFalse(Filter.unread.includes(quiet))
        XCTAssertEqual(Filter.available(in: [quiet]), [.all])
        XCTAssertTrue(Filter.unread.includes(.init(hasRoom: true, badge: agent(n: 1, activity: true),
                                                   isFavourite: false)))
        XCTAssertTrue(Filter.unread.includes(.init(hasRoom: true, badge: agent(markedUnread: true),
                                                   isFavourite: false)))

        let rows: [Badge.AppIconRow] = [
            .init(input: agent(activity: true)),
            .init(input: agent(n: 2, activity: true)), // 2
            .init(input: agent(markedUnread: true)), // 1
        ]
        XCTAssertEqual(Badge.appIconCount(rows), 3)
    }

    func testPeopleGroupsAndChannelsKeepTheQuietDot() {
        XCTAssertEqual(Badge.mark(for: .init(hasUnreadActivity: true)), .quietDot)
        XCTAssertEqual(Badge.mark(for: .init(notifications: 3, isMuted: true)), .quietDot)
    }
}
