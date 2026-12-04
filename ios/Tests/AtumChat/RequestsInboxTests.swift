import XCTest
@testable import AtumChat

/// Messaging slice 2: the Requests inbox (Element X's separate invites), the
/// safe invite preview's state machine and inviter attribution.
final class RequestsInboxTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func room(_ id: String, _ kind: RosterProjection.Room.Kind,
                      membership: RosterProjection.Room.Membership = .joined, ago: TimeInterval? = nil,
                      favourite: Bool = false, hidden: Bool = false) -> RosterProjection.Room {
        .init(id: id, kind: kind, membership: membership,
              latestEventAt: ago.map { now.addingTimeInterval(-$0) }, isFavourite: favourite,
              isHiddenOnThisDevice: hidden)
    }

    // MARK: RosterProjection: Chats vs Requests

    func testJoinedRoomsAreChatsAndInvitedPeopleAndGroupsAreRequests() {
        let output = RosterProjection.project(.init(
            assistants: [.init(id: "own", conversationRoomID: "!own", isPrimary: true, agentOrder: 0)],
            rooms: [
                room("!own", .assistant(agentID: "own"), ago: 1),
                room("!alice", .person, ago: 30),
                room("!team", .group, ago: 60),
                room("!friend-bot-dm", .person, membership: .invited, ago: 5),
                room("!book-club", .group, membership: .invited, ago: 120),
                room("!pinned", .person, ago: 600, favourite: true),
            ],
            apps: []
        ))
        XCTAssertEqual(output.assistants.map(\.roomID), ["!own"],
                       "the owner's own assistant room stays an assistant, never a request")
        XCTAssertEqual(output.chats.map(\.roomID), ["!pinned", "!alice", "!team"],
                       "Chats lists joined rooms only")
        XCTAssertEqual(output.requests.map(\.roomID), ["!friend-bot-dm", "!book-club"],
                       "requests are the invitations, newest first")
        XCTAssertTrue(output.requests.allSatisfy { $0.kind == .invitation })
        XCTAssertTrue(Set(output.chats.map(\.roomID)).isDisjoint(with: output.requests.map(\.roomID)))
    }

    func testInvitedAssistantAndAppRoomsNeverBecomeRequests() {
        let output = RosterProjection.project(.init(
            assistants: [.init(id: "own", conversationRoomID: "!own-invite", agentOrder: 0)],
            rooms: [
                room("!own-invite", .assistant(agentID: "own"), membership: .invited),
                room("!moon-invite", .app(appID: "moon"), membership: .invited),
            ],
            apps: [.init(id: "moon", rosterOrder: 0, conversationRoomID: "!moon-invite")]
        ))
        XCTAssertTrue(output.assistants.isEmpty, "an invited assistant room waits for the session's auto-accept")
        XCTAssertTrue(output.requests.isEmpty, "own-assistant and app-bot invitations are auto-handled")
        XCTAssertTrue(output.chats.isEmpty)
    }

    func testHiddenAndDuplicateInvitationsAreNotListedTwice() {
        let output = RosterProjection.project(.init(
            assistants: [],
            rooms: [
                room("!dup", .person, membership: .invited, ago: 10),
                room("!dup", .person, membership: .invited, ago: 1),
                room("!hidden", .person, membership: .invited, hidden: true),
                room("", .person, membership: .invited),
            ],
            apps: []
        ))
        XCTAssertEqual(output.requests.map(\.roomID), ["!dup"])
    }

    func testRequestsWithTheSameTimeOrderByRoomIDAndAnUndatedOneLast() {
        let output = RosterProjection.project(.init(
            assistants: [],
            rooms: [
                room("!b", .person, membership: .invited, ago: 5),
                room("!undated", .group, membership: .invited),
                room("!a", .person, membership: .invited, ago: 5),
            ],
            apps: []
        ))
        XCTAssertEqual(output.requests.map(\.roomID), ["!a", "!b", "!undated"])
    }

    func testAnInvitedFounderRoomIsARequestNotTheFirstChat() {
        let output = RosterProjection.project(.init(
            assistants: [], rooms: [room("!founder", .person, membership: .invited), room("!alice", .person)],
            apps: [], founderRoomID: "!founder"
        ))
        XCTAssertEqual(output.chats.map(\.roomID), ["!alice"])
        XCTAssertEqual(output.requests.map(\.roomID), ["!founder"])
    }

    // MARK: Banner

    func testBannerIsHiddenWithoutRequestsAndShowsRowsOnlyWhileOpen() {
        XCTAssertFalse(RequestsInboxBanner(count: 0, isExpanded: true).isVisible)
        XCTAssertFalse(RequestsInboxBanner(count: 0, isExpanded: true).showsRows)
        XCTAssertFalse(RequestsInboxBanner(count: -3, isExpanded: true).isVisible)
        XCTAssertTrue(RequestsInboxBanner(count: 2, isExpanded: true).showsRows)
        let folded = RequestsInboxBanner(count: 2, isExpanded: false)
        XCTAssertTrue(folded.isVisible)
        XCTAssertFalse(folded.showsRows)
        XCTAssertEqual(folded.countText, "2")
        XCTAssertEqual(RequestsInboxBanner(count: 140, isExpanded: true).countText, "99+")
    }

    func testPartitionKeepsEachSidesOrder() {
        let rows = [("a", false), ("b", true), ("c", false), ("d", true)]
        let split = RequestsInboxBanner.partition(rows) { $0.1 }
        XCTAssertEqual(split.chats.map(\.0), ["a", "c"])
        XCTAssertEqual(split.requests.map(\.0), ["b", "d"])
    }

    // MARK: Attribution

    func testFriendsAssistantIsAttributedWarmlyAndPeopleAreNot() {
        XCTAssertEqual(InviterAttribution.classify(inviterID: "@agent-0123abcd:atumplatform.com"), .assistant)
        XCTAssertEqual(InviterAttribution.classify(inviterID: "@app-moon:atumplatform.com"), .assistant)
        XCTAssertEqual(InviterAttribution.classify(inviterID: "@Agent-Lan:other.example"), .assistant)
        XCTAssertEqual(InviterAttribution.classify(inviterID: "@custom:atum.test",
                                                   knownAssistantUserIDs: ["@custom:atum.test"]), .assistant)
        for person in ["@mai:atum.test", "@agent:atum.test", "@agent-:atum.test", "@agentsmith:atum.test",
                       "@application:atum.test", "agent-1:atum.test", "@agent-1", nil] as [String?] {
            XCTAssertEqual(InviterAttribution.classify(inviterID: person), .person, person ?? "nil")
        }
    }

    // MARK: InvitePreview state machine

    private func details(inviter: String? = "@agent-lan:atum.test",
                         attribution: InviterAttribution = .assistant) -> InvitePreview.Details {
        .init(roomID: "!r", roomName: "Lan's assistant", isDirect: true, inviterID: inviter,
              inviterName: "Lan's assistant", attribution: attribution)
    }

    func testOpeningThePreviewOnlyLoadsAndNeverJoins() {
        var flow = InvitePreview(roomID: "!r")
        XCTAssertEqual(flow.initialEffect, .load(roomID: "!r"))
        XCTAssertEqual(flow.phase, .loading)
        XCTAssertTrue(flow.isBusy)
        XCTAssertFalse(flow.canAccept)
        XCTAssertNil(flow.send(.request(.accept)), "no join before the person has seen the invitation")
        XCTAssertNil(flow.send(.request(.decline)))
        XCTAssertNil(flow.send(.request(.declineAndBlock)))
        XCTAssertEqual(flow.phase, .loading)
    }

    func testAcceptJoinsOnlyOnExplicitChoiceAndFinishes() {
        var flow = InvitePreview(roomID: "!r")
        XCTAssertNil(flow.send(.loaded(.success(details()))))
        XCTAssertEqual(flow.phase, .ready)
        XCTAssertEqual(flow.details?.attribution, .assistant)
        XCTAssertTrue(flow.canAccept && flow.canDecline && flow.canDeclineAndBlock)

        XCTAssertEqual(flow.send(.request(.accept)), .accept(roomID: "!r"))
        XCTAssertEqual(flow.phase, .acting(.accept))
        XCTAssertNil(flow.send(.request(.accept)), "a second tap while joining does nothing")
        XCTAssertNil(flow.send(.request(.decline)), "nothing else runs while joining")
        XCTAssertNil(flow.send(.succeeded(.decline)), "a stray outcome for another action is ignored")
        XCTAssertNil(flow.send(.succeeded(.accept)))
        XCTAssertEqual(flow.phase, .finished(.accepted))
        XCTAssertTrue(flow.isFinished)
        XCTAssertNil(flow.send(.request(.decline)), "a finished preview takes no further action")
    }

    func testDeclineLeaves() {
        var flow = InvitePreview(roomID: "!r")
        flow.send(.loaded(.success(details())))
        XCTAssertEqual(flow.send(.request(.decline)), .decline(roomID: "!r"))
        flow.send(.succeeded(.decline))
        XCTAssertEqual(flow.phase, .finished(.declined))
    }

    func testDeclineAndBlockCarriesTheInviter() {
        var flow = InvitePreview(roomID: "!r")
        flow.send(.loaded(.success(details())))
        XCTAssertEqual(flow.send(.request(.declineAndBlock)),
                       .declineAndBlock(roomID: "!r", inviterID: "@agent-lan:atum.test"))
        XCTAssertEqual(flow.phase, .acting(.declineAndBlock))
        flow.send(.succeeded(.declineAndBlock))
        XCTAssertEqual(flow.phase, .finished(.declinedAndBlocked))
    }

    func testDeclineAndBlockNeedsAnInviter() {
        for inviter in [nil, ""] as [String?] {
            var flow = InvitePreview(roomID: "!r")
            flow.send(.loaded(.success(details(inviter: inviter, attribution: .person))))
            XCTAssertFalse(flow.canDeclineAndBlock)
            XCTAssertNil(flow.send(.request(.declineAndBlock)))
            XCTAssertEqual(flow.phase, .ready)
            XCTAssertTrue(flow.canAccept, "accept and decline stay available")
        }
    }

    func testAFailedActionCanBeRetriedAndOthersChosen() {
        var flow = InvitePreview(roomID: "!r")
        flow.send(.loaded(.success(details())))
        flow.send(.request(.accept))
        XCTAssertNil(flow.send(.failed(.accept)))
        XCTAssertEqual(flow.phase, .actionFailed(.accept))
        XCTAssertFalse(flow.isFinished)
        XCTAssertEqual(flow.send(.request(.declineAndBlock)),
                       .declineAndBlock(roomID: "!r", inviterID: "@agent-lan:atum.test"))
        flow.send(.failed(.declineAndBlock))
        XCTAssertEqual(flow.send(.request(.declineAndBlock)),
                       .declineAndBlock(roomID: "!r", inviterID: "@agent-lan:atum.test"),
                       "blocking is idempotent, so the same choice can be retried")
    }

    func testALoadFailureIsShownWithRetryNeverAsAnEmptyPreview() {
        var flow = InvitePreview(roomID: "!r")
        flow.send(.loaded(.failure(.unavailable)))
        XCTAssertEqual(flow.phase, .failedToLoad(.unavailable))
        XCTAssertNil(flow.details, "nothing is invented for a failed read")
        XCTAssertFalse(flow.canAccept, "never accept an invitation the person could not see")
        XCTAssertFalse(flow.canDeclineAndBlock)
        XCTAssertTrue(flow.canDecline, "declining stays safe")
        XCTAssertEqual(flow.send(.retry), .load(roomID: "!r"))
        XCTAssertEqual(flow.phase, .loading)
        flow.send(.loaded(.success(details())))
        XCTAssertEqual(flow.phase, .ready)
    }

    func testAWithdrawnInvitationOffersNoActionAndNoRetry() {
        var flow = InvitePreview(roomID: "!r")
        flow.send(.loaded(.failure(.noLongerInvited)))
        XCTAssertEqual(flow.phase, .failedToLoad(.noLongerInvited))
        XCTAssertNil(flow.send(.retry))
        XCTAssertFalse(flow.canAccept || flow.canDecline || flow.canDeclineAndBlock)
    }

    func testDetailsForAnotherRoomAreAFailureAndLateLoadsAreIgnored() {
        var flow = InvitePreview(roomID: "!r")
        flow.send(.loaded(.success(.init(roomID: "!other"))))
        XCTAssertEqual(flow.phase, .failedToLoad(.unavailable))
        XCTAssertNil(flow.details)

        var ready = InvitePreview(roomID: "!r")
        ready.send(.loaded(.success(details())))
        ready.send(.loaded(.failure(.unavailable)))
        XCTAssertEqual(ready.phase, .ready, "a late second load never replaces a shown preview")
    }

    // MARK: Pending copy

    func testEveryLocaleHasEveryKeyAndTheArgumentIsFilled() {
        for locale in RequestsInboxPendingCopy.locales {
            let table = RequestsInboxPendingCopy.tables[locale] ?? [:]
            for key in RequestsInboxPendingCopy.Key.allCases {
                XCTAssertFalse((table[key] ?? "").isEmpty, "\(locale) \(key)")
            }
            for key in [RequestsInboxPendingCopy.Key.invitedDirect, .invitedGroup] {
                XCTAssertTrue(table[key]?.contains("%1$@") == true, "\(locale) \(key)")
            }
        }
        XCTAssertEqual(RequestsInboxPendingCopy.text(.invitedDirect, locale: "en", argument: "Lan"),
                       "Lan wants to chat with you")
        XCTAssertEqual(RequestsInboxPendingCopy.text(.requests, locale: "zh_TW"), "請求")
        XCTAssertEqual(RequestsInboxPendingCopy.text(.requests, locale: "de"), "Requests")
        XCTAssertTrue(RequestsInboxPendingCopy.Key.requests.exportKey.hasPrefix("src.matrix.mobile-copy."))
    }
}
