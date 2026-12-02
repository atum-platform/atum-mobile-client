import XCTest
@testable import AtumNativeAPI

/// Team Space wave 1: a thread you took part in or were mentioned in stays
/// followed on every device (Mattermost auto-follow, kept server-side), and an
/// explicit unfollow is never overwritten.
final class TeamSpaceThreadAutoFollowTests: XCTestCase {
    private func message(_ id: String, at time: Int64, own: Bool = false, mentions: Bool = false)
        -> CompanyThreadMessage {
        CompanyThreadMessage(eventID: id, senderID: own ? "@me:example.test" : "@bao:example.test",
                             senderName: nil, isOwn: own, body: "Hi", sentAt: time, mentionsViewer: mentions)
    }

    private func project(_ roots: [(CompanyThreadMessage, CompanyThreadMessage?)],
                         attention: CompanyThreadAttention) -> [CompanyThread] {
        CompanyThreads.project(roomID: "!design:example.test",
                               roots: roots.map { (root: $0.0, latest: $0.1, replyCount: 1) },
                               attention: attention, activity: [])
    }

    func testAMentionOrParticipationIsKeptAsAnExplicitFollow() {
        let attention = CompanyThreadAttention()
        let threads = project([
            (message("$mentioned", at: 1), message("$reply1", at: 3, mentions: true)),
            (message("$mine", at: 2, own: true), nil),
            (message("$quiet", at: 4), message("$reply2", at: 5)),
        ], attention: attention)
        XCTAssertEqual(CompanyThreads.automaticFollowsToKeep(threads, attention: attention), ["$mentioned", "$mine"])
    }

    func testAnExplicitChoiceIsNeverRewritten() {
        let attention = CompanyThreadAttention(followed: ["$mine"], unfollowed: ["$mentioned"])
        let threads = project([
            (message("$mentioned", at: 1), message("$reply1", at: 3, mentions: true)),
            (message("$mine", at: 2, own: true), nil),
        ], attention: attention)
        XCTAssertTrue(CompanyThreads.automaticFollowsToKeep(threads, attention: attention).isEmpty)
    }

    func testWritesPerReadAreBounded() {
        let roots = (0..<12).map { index in (message("$own\(index)", at: Int64(index), own: true),
                                             Optional<CompanyThreadMessage>.none) }
        let threads = project(roots, attention: CompanyThreadAttention())
        XCTAssertEqual(CompanyThreads.automaticFollowsToKeep(threads, attention: CompanyThreadAttention()).count,
                       CompanyThreads.autoFollowWritesPerRead)
    }

    func testAQueuedAutomaticFollowNeverOverridesALaterExplicitUnfollow() {
        // Scheduled from an older record; the person unfollowed "$b" before the write ran.
        let latest = CompanyThreadAttention.parse(#"{"v":1,"followed":[],"unfollowed":["$b"]}"#)
        let next = latest.addingAutomaticFollows(["$a", "$b"])
        XCTAssertEqual(next?.followed, ["$a"])
        XCTAssertEqual(next?.unfollowed, ["$b"])
        XCTAssertNil(next?.addingAutomaticFollows(["$a", "$b"]), "nothing new: no write")
    }
}
