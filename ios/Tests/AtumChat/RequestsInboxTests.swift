import XCTest
@testable import AtumChat

/// Messaging slice 2: the Requests inbox (Element X's separate invites),
/// homeserver-scoped inviter attribution, and fail-closed block eligibility.
final class RequestsInboxTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let owner = "@user-0123456789abcdef0123456789abcdef:atumplatform.com"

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

    // MARK: Attribution

    func testSameServerOpaqueAssistantsAndKnownIDsAreAttributedAndSpoofsAreRejected() {
        XCTAssertEqual(
            InviterAttribution.classify(inviterID: "@agent-0123456789abcdef0123:atumplatform.com",
                                        ownerUserID: owner),
            .assistant
        )
        XCTAssertEqual(
            InviterAttribution.classify(inviterID: "@app-0123456789abcdef:atumplatform.com",
                                        ownerUserID: owner),
            .assistant
        )
        XCTAssertEqual(
            InviterAttribution.classify(inviterID: "@agent-0123456789abcdef0123:ATUMPLATFORM.COM",
                                        ownerUserID: owner),
            .assistant
        )
        XCTAssertEqual(
            InviterAttribution.classify(inviterID: "@custom:other.example",
                                        ownerUserID: owner,
                                        knownAssistantUserIDs: ["@custom:other.example"]),
            .assistant,
            "exact known assistant/bot IDs bypass server and localpart matching"
        )
        XCTAssertEqual(
            InviterAttribution.classify(inviterID: "@app-moon:atumplatform.com",
                                        ownerUserID: owner,
                                        knownAssistantUserIDs: ["@app-moon:atumplatform.com"]),
            .assistant
        )

        // Federated, non-opaque, malformed, and missing-server spoofs must stay .person.
        let rejected: [String?] = [
            "@agent-support:evil.org",
            "@Agent-Lan:other.example",
            "@agent-0123456789abcdef0123:evil.org",
            "@app-0123456789abcdef:evil.org",
            "@agent-x:",
            "@agent-0123456789abcdef0123:",
            "@agent-support:atumplatform.com",
            "@agent-0123abcd:atumplatform.com",
            "@app-moon:atumplatform.com",
            "@Agent-0123456789abcdef:atumplatform.com",
            "@mai:atumplatform.com",
            "@agent:atumplatform.com",
            "@agent-:atumplatform.com",
            "@agentsmith:atumplatform.com",
            "@application:atumplatform.com",
            "agent-0123456789abcdef:atumplatform.com",
            "@agent-0123456789abcdef",
            "@:atumplatform.com",
            nil,
        ]
        for candidate in rejected {
            XCTAssertEqual(
                InviterAttribution.classify(inviterID: candidate, ownerUserID: owner),
                .person,
                candidate ?? "nil"
            )
        }

        // Missing or invalid ownerUserID (including malformed Matrix server names)
        // must fail closed for both pattern matching and `knownAssistantUserIDs`.
        let allowlist: Set<String> = [
            "@custom:other.example",
            "@agent-0123456789abcdef0123:atumplatform.com",
        ]
        let badOwners: [String?] = [
            nil,
            "",
            "@me:",
            "me",
            "@:atumplatform.com",
            "@me: ",
            "@me::",
            "@me:example.com:",
            "@me::8448",
            "@me:bad host",
            "@@me:example.com",
            "@me:example.com:0",
            "@me:example.com:65536",
            "@me:example.com:abc",
            "@me:example.com:08448",
            "@me:::1",
            "@me:[not-ipv6]",
            "@me:[::1]:",
            "@me:999.0.0.1",
            "@me:-bad.example",
            "@me:example..com",
        ]
        for badOwner in badOwners {
            XCTAssertEqual(
                InviterAttribution.classify(inviterID: "@agent-0123456789abcdef0123:atumplatform.com",
                                            ownerUserID: badOwner),
                .person,
                "missing/invalid owner must fail closed: \(badOwner ?? "nil")"
            )
            for candidate in allowlist {
                XCTAssertEqual(
                    InviterAttribution.classify(inviterID: candidate,
                                                ownerUserID: badOwner,
                                                knownAssistantUserIDs: allowlist),
                    .person,
                    "allowlist must not bypass ownerUserID validation for \(candidate) / \(badOwner ?? "nil")"
                )
            }
        }

        // Valid Matrix server names with port, IPv4, or bracketed IPv6 remain accepted.
        for validServer in ["atumplatform.com:8448", "127.0.0.1:8448", "[2001:db8::1]:8448", "[::1]"] {
            XCTAssertEqual(
                InviterAttribution.classify(
                    inviterID: "@agent-0123456789abcdef0123:\(validServer)",
                    ownerUserID: "@user-0123456789abcdef0123456789abcdef:\(validServer)"
                ),
                .assistant,
                "valid Matrix server name should match: \(validServer)"
            )
        }
    }

    // MARK: Protected-account block guard

    func testBlockPolicyRefusesProtectedAccountsAndUnloadedRosters() {
        let ownAssistants: Set<String> = ["@agent-0123456789abcdef0123:atumplatform.com"]
        let catalogBots: Set<String> = ["@app-moon:atumplatform.com"]
        let officialAccounts: Set<String> = ["@founder:atumplatform.com", "@support:atumplatform.com"]

        XCTAssertTrue(InvitePreview.canBlock(
            userID: "@stranger:evil.org", ownUserID: owner,
            ownAssistantUserIDs: ownAssistants, catalogBotUserIDs: catalogBots,
            officialAccountUserIDs: officialAccounts
        ))
        XCTAssertTrue(InvitePreview.canBlock(
            userID: "@agent-fedcba9876543210abcd:atumplatform.com", ownUserID: owner,
            ownAssistantUserIDs: ownAssistants, catalogBotUserIDs: catalogBots,
            officialAccountUserIDs: officialAccounts
        ), "someone else's assistant may still be blocked")

        for protected in [owner, "@agent-0123456789abcdef0123:atumplatform.com",
                          "@app-moon:atumplatform.com", "@founder:atumplatform.com",
                          "@support:atumplatform.com", "", nil] as [String?] {
            XCTAssertFalse(InvitePreview.canBlock(
                userID: protected, ownUserID: owner,
                ownAssistantUserIDs: ownAssistants, catalogBotUserIDs: catalogBots,
                officialAccountUserIDs: officialAccounts
            ), "must refuse protected/empty ID: \(protected ?? "nil")")
        }

        // Fail closed when owner or any roster is unloaded.
        XCTAssertFalse(InvitePreview.canBlock(
            userID: "@stranger:evil.org", ownUserID: nil,
            ownAssistantUserIDs: ownAssistants, catalogBotUserIDs: catalogBots,
            officialAccountUserIDs: officialAccounts
        ))
        XCTAssertFalse(InvitePreview.canBlock(
            userID: "@stranger:evil.org", ownUserID: owner,
            ownAssistantUserIDs: nil, catalogBotUserIDs: catalogBots,
            officialAccountUserIDs: officialAccounts
        ))
        XCTAssertFalse(InvitePreview.canBlock(
            userID: "@stranger:evil.org", ownUserID: owner,
            ownAssistantUserIDs: ownAssistants, catalogBotUserIDs: nil,
            officialAccountUserIDs: officialAccounts
        ))
        XCTAssertFalse(InvitePreview.canBlock(
            userID: "@stranger:evil.org", ownUserID: owner,
            ownAssistantUserIDs: ownAssistants, catalogBotUserIDs: catalogBots,
            officialAccountUserIDs: nil
        ))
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
