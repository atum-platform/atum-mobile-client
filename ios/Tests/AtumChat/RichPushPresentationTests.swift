import XCTest
@testable import AtumChat

final class RichPushPresentationTests: XCTestCase {
    private let copy = RichPushPresentation.Copy(generic: "New message", unnamed: "Atum user", image: "Photo",
        video: "Video", audio: "Audio", file: "File", sticker: "Sticker", invite: "Invited you to chat")
    private func item(_ kind: RichPushItem.Kind, direct: Bool = true, name: String? = "Mai",
                      room: String? = "Book club", sender: String = "@mai:example.test") -> RichPushItem {
        .init(senderID: sender, senderName: name, roomName: room, isDirect: direct, kind: kind)
    }
    private func content(_ item: RichPushItem, copy: RichPushPresentation.Copy? = nil) throws -> RichPushPresentation.Content {
        guard case let .content(value) = RichPushPresentation.map(item, ownUserID: "@me:example.test", copy: copy ?? self.copy)
        else { throw Failure.noContent }
        return value
    }
    private enum Failure: Error { case noContent }

    func testDirectTextAndNoticeUseSenderTitle() throws {
        for kind in [RichPushItem.Kind.text("Hello"), .notice("Hello")] {
            let value = try content(item(kind))
            XCTAssertEqual(value.title, "Mai"); XCTAssertEqual(value.subtitle, ""); XCTAssertEqual(value.body, "Hello")
        }
    }
    func testGroupUsesRoomTitleAndSenderSubtitle() throws {
        let value = try content(item(.text("Hello"), direct: false))
        XCTAssertEqual(value.title, "Book club"); XCTAssertEqual(value.subtitle, "Mai"); XCTAssertEqual(value.body, "Hello")
    }
    func testEmoteIncludesNameInAction() throws {
        XCTAssertEqual(try content(item(.emote("waves"))).body, "Mai waves")
    }
    func testMediaAndInvitesUseExportedCopy() throws {
        let cases: [(RichPushItem.Kind, String)] = [(.image, "Photo"), (.video, "Video"), (.audio, "Audio"),
            (.file, "File"), (.sticker, "Sticker"), (.invite, "Invited you to chat"), (.location, "New message")]
        for (kind, expected) in cases { XCTAssertEqual(try content(item(kind)).body, expected) }
    }
    func testMissingMediaCopyKeepsGenericBody() throws {
        let missing = RichPushPresentation.Copy(generic: "New message", unnamed: "Atum user")
        for kind in [RichPushItem.Kind.image, .video, .audio, .file, .sticker, .invite, .location] {
            XCTAssertEqual(try content(item(kind), copy: missing).body, "New message")
        }
    }
    func testNamesNeverFallBackToIDsLocalpartsOrServers() throws {
        for raw in [nil, "", "@mai:example.test", "mai", "example.test", "another.test", "Other (@other:example.test)"] as [String?] {
            XCTAssertEqual(try content(item(.text("Hello"), name: raw)).title, "Atum user")
        }
        XCTAssertEqual(try content(item(.text("Hello"), name: "Mai (@mai:example.test)")).title, "Mai")
        let noFallback = RichPushPresentation.Copy(generic: "New message")
        XCTAssertEqual(RichPushPresentation.map(item(.text("Hello"), name: nil), ownUserID: "me", copy: noFallback), .generic)
    }
    func testMissingOrIdentityRoomNamesKeepGeneric() {
        for room in [nil, "", "@mai:example.test", "mai", "example.test", "!room:example.test", "#room:example.test"] as [String?] {
            XCTAssertEqual(RichPushPresentation.map(item(.text("Hello"), direct: false, room: room), ownUserID: "me", copy: copy), .generic)
        }
    }
    func testUndecryptableUnsupportedAndEmptyTextKeepGeneric() {
        for kind in [RichPushItem.Kind.undecryptable, .unsupported, .text(" \n"), .emote(" \n")] {
            XCTAssertEqual(RichPushPresentation.map(item(kind), ownUserID: "me", copy: copy), .generic)
        }
    }
    func testOwnEventsAreSuppressed() {
        XCTAssertEqual(RichPushPresentation.map(item(.text("mine"), sender: "me"), ownUserID: "me", copy: copy), .suppress)
    }

    // MARK: Messaging slice 2: passive cold invitations

    func testInvitesArePassiveAndSilentInDirectAndGroupLayouts() throws {
        for direct in [true, false] {
            let value = try content(item(.invite, direct: direct))
            XCTAssertEqual(value.interruption, .passive, "direct: \(direct)")
            XCTAssertEqual(value.body, "Invited you to chat")
        }
    }

    func testUnnamedAndSanitizedGroupInvitesStayPassiveInsteadOfGeneric() throws {
        for room in [nil, "", "evil.com", "!room:evil.org", "#room:evil.org", "@mai:example.test"] as [String?] {
            let value = try content(item(.invite, direct: false, room: room))
            XCTAssertEqual(value.interruption, .passive, room ?? "nil")
            XCTAssertEqual(value.title, "Mai", room ?? "nil")
            XCTAssertEqual(value.subtitle, "", room ?? "nil")
            XCTAssertNil(value.roomName, room ?? "nil")
            XCTAssertEqual(value.body, "Invited you to chat", room ?? "nil")
        }
        let noFallback = RichPushPresentation.Copy(generic: "New message")
        XCTAssertEqual(
            RichPushPresentation.map(item(.invite, direct: false, name: nil, room: "evil.com"),
                                     ownUserID: "@me:example.test", copy: noFallback),
            .passiveGeneric
        )
    }

    func testTeamSpaceAuthorityDenialOnDecodedInviteReturnsPassiveGeneric() {
        let allowsRich = TeamSpacePushAuthority.allowsRichContent(
            roomID: "!team:example.test",
            claimsTeamSpaceType: true,
            directory: nil,
            ownUserID: "@me:example.test",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertFalse(allowsRich)
        XCTAssertEqual(
            RichPushPresentation.map(item(.invite, direct: false), ownUserID: "@me:example.test",
                                     copy: copy, allowsRichContent: allowsRich),
            .passiveGeneric,
            "decoded invite denied rich content must stay passiveGeneric instead of loud generic"
        )
        XCTAssertEqual(
            RichPushPresentation.map(item(.invite, direct: false, sender: "@spam:example.test"),
                                     ownUserID: "@me:example.test", copy: copy,
                                     ignoredUserIDs: ["@spam:example.test"],
                                     allowsRichContent: allowsRich),
            .suppress,
            "blocked inviter stays suppressed even when rich content is denied"
        )
        XCTAssertEqual(
            RichPushPresentation.map(item(.text("Hello"), direct: false), ownUserID: "@me:example.test",
                                     copy: copy, allowsRichContent: allowsRich),
            .generic,
            "accepted room messages denied rich content keep normal generic fallback"
        )
    }

    func testAcceptedChatMessagesStayActiveAndLoud() throws {
        for kind in [RichPushItem.Kind.text("Hello"), .notice("Hi"), .emote("waves"), .image, .video,
                     .audio, .file, .sticker, .location] {
            for direct in [true, false] {
                let value = try content(item(kind, direct: direct))
                XCTAssertEqual(value.interruption, .active, "\(kind) direct: \(direct)")
            }
        }
        XCTAssertEqual(RichPushPresentation.interruption(for: .invite), .passive)
        XCTAssertEqual(RichPushPresentation.interruption(for: .text("x")), .active)
    }

    func testBlockedInvitersAreSuppressedLocally() {
        let ignored: Set<String> = ["@spam-bot:example.test"]
        XCTAssertEqual(RichPushPresentation.map(item(.invite, sender: "@spam-bot:example.test"),
                                                ownUserID: "@me:example.test", copy: copy, ignoredUserIDs: ignored),
                       .suppress)
        guard case .content = RichPushPresentation.map(item(.invite), ownUserID: "@me:example.test", copy: copy,
                                                       ignoredUserIDs: ignored)
        else { return XCTFail("an invitation from someone not blocked still shows") }
    }

    func testIgnoredUserListParsesContentOrEventAndFailsClosedToEmpty() {
        XCTAssertEqual(RichPushPresentation.ignoredUserIDs(
            accountDataJSON: #"{"ignored_users":{"@a:example.test":{},"@b:example.test":{}}}"#),
            ["@a:example.test", "@b:example.test"])
        XCTAssertEqual(RichPushPresentation.ignoredUserIDs(
            accountDataJSON: #"{"type":"m.ignored_user_list","content":{"ignored_users":{"@a:example.test":{}}}}"#),
            ["@a:example.test"])
        for raw in [nil, "", "not json", "[]", #"{"ignored_users":[]}"#, #"{"content":{}}"#] as [String?] {
            XCTAssertEqual(RichPushPresentation.ignoredUserIDs(accountDataJSON: raw), [], raw ?? "nil")
        }
        XCTAssertEqual(RichPushPresentation.ignoredUserIDs(
            accountDataJSON: #"{"ignored_users":{"not-a-user":{},"@ok:example.test":{}}}"#), ["@ok:example.test"])
        let padding = String(repeating: " ", count: RichPushPresentation.maxIgnoredUserListBytes)
        let oversized = #"{"ignored_users":{"@ok:example.test":{}}}"# + padding
        XCTAssertEqual(RichPushPresentation.ignoredUserIDs(accountDataJSON: oversized), [],
                       "oversized ignored-user-list JSON must be rejected before parsing")
    }
}
