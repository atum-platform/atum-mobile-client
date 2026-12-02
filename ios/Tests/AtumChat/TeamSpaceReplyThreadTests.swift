import XCTest
@testable import AtumChat

/// Team Space wave 1: Reply opens the thread (Mattermost mobile collapsed reply
/// threads, `app/screens/post_options` "Reply" → `fetchAndSwitchToThread`).
/// The parent stays in the channel; the replies stay together in the thread.
final class TeamSpaceReplyThreadTests: XCTestCase {
    func testTeamSpaceReplyOpensTheThreadInsteadOfQuoting() {
        let message = F.text("t", from: F.friend, "Chào")
        XCTAssertEqual(MessageMenuRules.items(for: message, in: .group, threads: true, replyOpensThread: true),
                       [.react, .replyThread, .copy, .report])
        XCTAssertEqual(MessageMenuRules.items(for: F.mine("m", "Ok"), in: .group, threads: true,
                                              replyOpensThread: true),
                       [.react, .replyThread, .copy, .edit, .delete])
    }

    func testOneReplyNeverTwo() {
        let items = MessageMenuRules.items(for: F.text("t", from: F.friend, "Chào"), in: .group, threads: true,
                                           replyOpensThread: true)
        XCTAssertFalse(items.contains(.reply))
        XCTAssertFalse(items.contains(.replyInThread))
    }

    func testRowsThatCannotRootAThreadKeepTheQuotingReply() {
        // A thread reply (no nested threads) and a send the server has not taken.
        let reply = F.text("r", from: F.friend, "Trong chuỗi", threadRoot: "$root")
        XCTAssertFalse(MessageMenuRules.items(for: reply, in: .group, threads: true, replyOpensThread: true)
            .contains(.replyThread))
        XCTAssertFalse(MessageMenuRules.items(for: F.echo("e"), in: .group, threads: true, replyOpensThread: true)
            .contains(.replyThread))
    }

    func testWithoutThreadsTheFlagChangesNothing() {
        let message = F.text("t", from: F.friend, "Chào")
        XCTAssertEqual(MessageMenuRules.items(for: message, in: .group, threads: false, replyOpensThread: true),
                       MessageMenuRules.items(for: message, in: .group))
    }

    func testPeopleGroupsKeepBothReplies() {
        let message = F.text("t", from: F.friend, "Chào")
        XCTAssertEqual(MessageMenuRules.items(for: message, in: .group, threads: true),
                       [.react, .reply, .replyInThread, .copy, .report])
    }
}
