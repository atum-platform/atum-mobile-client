import XCTest
import UserNotifications
import AtumExtensionCore
import MatrixRustSDK

final class NotificationServiceTests: XCTestCase {
    private let payload: [AnyHashable: Any] = ["room_id": "!room:example.test", "event_id": "$event",
        "unread_count": 3, "aps": ["alert": ["loc-key": "ATUM_NEW_MESSAGE"], "mutable-content": 1, "badge": 4]]

    func testGenericContentKeepsOnlyValidatedRoutingBadgeAndSound() {
        let content = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        XCTAssertFalse(content.body.isEmpty)
        XCTAssertEqual(content.title, ""); XCTAssertEqual(content.subtitle, "")
        XCTAssertEqual(content.userInfo as NSDictionary, ["room_id": "!room:example.test", "event_id": "$event"] as NSDictionary)
        XCTAssertEqual(content.threadIdentifier, "!room:example.test")
        XCTAssertEqual(content.badge, 4); XCTAssertNotNil(content.sound); XCTAssertTrue(content.attachments.isEmpty)
    }
    func testUntrustedPayloadCannotSupplyDisplayOrRouting() {
        var bad = payload; bad["sender"] = "Injected"
        let content = NotificationService.genericContent(userInfo: bad, bundle: .init(for: Self.self))
        XCTAssertEqual(content.title, ""); XCTAssertTrue(content.userInfo.isEmpty)
        XCTAssertNil(content.badge); XCTAssertNil(content.sound); XCTAssertEqual(content.threadIdentifier, "")
    }
    func testRichContentKeepsGenericMetadata() {
        let generic = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        let result = RichPushPresentation.map(.init(senderID: "@mai:example.test", senderName: "Mai",
            roomName: "Book club", isDirect: false, kind: .text("Hello")), ownUserID: "me", copy: .init(generic: "New message"))
        let rich = NotificationService.content(result, generic: generic)
        XCTAssertEqual(rich.title, "Book club"); XCTAssertEqual(rich.subtitle, "Mai"); XCTAssertEqual(rich.body, "Hello")
        XCTAssertEqual(rich.userInfo as NSDictionary, generic.userInfo as NSDictionary)
        XCTAssertEqual(rich.threadIdentifier, generic.threadIdentifier); XCTAssertEqual(rich.badge, generic.badge)
        XCTAssertNotNil(rich.sound)
    }
    func testFilteredAndRedactedNotificationsAreSilentBadgeOnly() throws {
        for status in [NotificationStatus.eventFilteredOut, .eventRedacted] {
            let result = try MatrixNotificationFetcher.presentation(status, eventID: "$event", ownUserID: "me", copy: .init(generic: "New message"))
            XCTAssertEqual(result, .suppress)
            let content = NotificationService.content(result, generic: NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self)))
            XCTAssertEqual(content.body, ""); XCTAssertEqual(content.title, ""); XCTAssertNil(content.sound)
            XCTAssertTrue(content.userInfo.isEmpty); XCTAssertEqual(content.badge, 4)
        }
    }
    func testNotFoundKeepsGeneric() throws {
        XCTAssertThrowsError(try MatrixNotificationFetcher.presentation(.eventNotFound, eventID: "$event", ownUserID: "me", copy: .init(generic: "New message"))) {
            XCTAssertEqual($0 as? NotificationFallbackReason, .eventNotFound)
        }
    }
    func testSDKTimelineTextNoticeAndEmoteProjection() throws {
        let types: [(MessageType, String)] = [
            (.text(content: .init(body: "Hello", formatted: nil)), "Hello"),
            (.notice(content: .init(body: "Notice", formatted: nil)), "Notice"),
            (.emote(content: .init(body: "waves", formatted: nil)), "Mai waves")]
        for (type, expected) in types {
            let event = FakeTimelineEvent(.messageLike(content: .roomMessage(messageType: type, inReplyToEventId: nil)))
            guard case let .content(content) = try project(event) else { return XCTFail("Missing message content") }
            XCTAssertEqual(content.title, "Mai"); XCTAssertEqual(content.body, expected)
        }
    }
    func testSDKUTDAndWrongEventIDKeepGeneric() throws {
        XCTAssertThrowsError(try project(FakeTimelineEvent(.messageLike(content: .roomEncrypted)))) {
            XCTAssertEqual($0 as? NotificationFallbackReason, .presentationUnavailable)
        }
        let event = FakeTimelineEvent(.messageLike(content: .roomMessage(messageType: .text(content: .init(body: "wrong", formatted: nil)), inReplyToEventId: nil)))
        XCTAssertThrowsError(try project(event, eventID: "$different")) {
            XCTAssertEqual($0 as? NotificationFallbackReason, .eventMismatch)
        }
    }
    func testOSExpiryBeforeReceiveStillDeliversGenericOnce() {
        let service = NotificationService()
        service.serviceExtensionTimeWillExpire()
        let content = UNMutableNotificationContent(); content.userInfo = payload
        var calls = 0
        service.didReceive(.init(identifier: "test", content: content, trigger: nil)) { result in
            calls += 1
            XCTAssertEqual(result.title, ""); XCTAssertFalse(result.body.isEmpty)
        }
        service.serviceExtensionTimeWillExpire()
        XCTAssertEqual(calls, 1)
    }

    func testOSExpiryOnlyExpiresActiveDeliveriesSoReusedInstanceStillAcceptsLaterPushes() {
        let service = NotificationService()
        let content = UNMutableNotificationContent(); content.userInfo = payload

        var firstCalls = 0
        service.didReceive(.init(identifier: "first", content: content, trigger: nil)) { result in
            firstCalls += 1
            XCTAssertEqual(result.title, "")
        }
        service.serviceExtensionTimeWillExpire()
        XCTAssertEqual(firstCalls, 1)

        // A later push on the reused NotificationService instance must NOT be
        // immediately short-circuited synchronously as expired.
        var secondDeliveredSynchronously = false
        var secondCalls = 0
        service.didReceive(.init(identifier: "second", content: content, trigger: nil)) { _ in
            secondCalls += 1
        }
        secondDeliveredSynchronously = secondCalls > 0
        XCTAssertFalse(secondDeliveredSynchronously, "reused instance must not stay latched expired")

        // Expiring the second active delivery completes it cleanly once.
        service.serviceExtensionTimeWillExpire()
        XCTAssertEqual(secondCalls, 1)
        XCTAssertEqual(firstCalls, 1)
    }
    private func project(_ event: TimelineEvent, eventID: String = "$event") throws -> RichPushPresentation.Result {
        let item = NotificationItem(event: .timeline(event: event), rawEvent: "untrusted raw display text",
            senderInfo: .init(displayName: "Mai", avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: .init(displayName: "Book club", avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil,
                joinedMembersCount: 2, activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: true,
                isDirect: true, isSpace: false, isDm: true, canSendMessage: true), isNoisy: true, hasMention: false, threadId: nil, actions: nil)
        return try MatrixNotificationFetcher.presentation(.event(item: item), eventID: eventID, ownUserID: "me", copy: .init(generic: "New message"))
    }
    private final class FakeTimelineEvent: TimelineEvent, @unchecked Sendable {
        private let value: TimelineEventContent
        init(_ value: TimelineEventContent) { self.value = value; super.init(noHandle: .init()) }
        required init(unsafeFromHandle handle: UInt64) { fatalError("Not a Rust-backed fixture") }
        override func content() throws -> TimelineEventContent { value }
        override func eventId() -> String { "$event" }
        override func senderId() -> String { "@mai:example.test" }
    }
    func testSDKInviteMapsThroughExportedLocalizedCopy() throws {
        let item = NotificationItem(event: .invite(sender: "@mai:example.test"), rawEvent: "not display input",
            senderInfo: .init(displayName: "Mai", avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: .init(displayName: "Book club", avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil,
                joinedMembersCount: 3, activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: true,
                isDirect: false, isSpace: false, isDm: false, canSendMessage: true), isNoisy: true, hasMention: false, threadId: nil, actions: nil)
        let copy = NotificationService.copy(bundle: .init(for: Self.self))
        guard case let .content(content) = try MatrixNotificationFetcher.presentation(.event(item: item), eventID: "$event", ownUserID: "me", copy: copy)
        else { return XCTFail("Missing invite content") }
        XCTAssertEqual(content.title, "Book club"); XCTAssertEqual(content.subtitle, "Mai")
        XCTAssertEqual(content.body, copy.invite)
        XCTAssertNotNil(copy.invite); XCTAssertNotNil(copy.unnamed); XCTAssertNotNil(copy.image)
    }

    // MARK: Messaging slice 2: passive cold invitations

    private func inviteItem(sender: String = "@mai:example.test", direct: Bool = true,
                            roomName: String = "Book club") -> NotificationItem {
        NotificationItem(event: .invite(sender: sender), rawEvent: "not display input",
            senderInfo: .init(displayName: "Mai", avatarUrl: "mxc://example.test/untrusted", isNameAmbiguous: false),
            roomInfo: .init(displayName: roomName, avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil,
                joinedMembersCount: 3, activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: true,
                isDirect: direct, isSpace: false, isDm: direct, canSendMessage: true), isNoisy: true, hasMention: false, threadId: nil, actions: nil)
    }

    func testUnnamedAndDomainLikeGroupInvitesDeliverPassivelyWithoutSound() throws {
        let generic = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        let copy = NotificationService.copy(bundle: .init(for: Self.self))
        for roomName in ["", "evil.com", "!room:evil.org"] {
            let status = NotificationStatus.event(item: inviteItem(direct: false, roomName: roomName))
            let result = try MatrixNotificationFetcher.presentation(status, eventID: "$event", ownUserID: "me", copy: copy)
            let content = NotificationService.content(result, generic: generic)
            XCTAssertEqual(content.interruptionLevel, .passive, roomName)
            XCTAssertNil(content.sound, "unnamed/sanitized group invite must stay silent: \(roomName)")
            XCTAssertEqual(content.title, "Mai", roomName)
            XCTAssertEqual(content.body, copy.invite, roomName)
        }
        let passiveFallback = NotificationService.content(.passiveGeneric, generic: generic)
        XCTAssertEqual(passiveFallback.interruptionLevel, .passive)
        XCTAssertNil(passiveFallback.sound)
        XCTAssertEqual(passiveFallback.badge, generic.badge)
    }

    func testTeamSpaceAuthorityDenialOnDecodedInviteReturnsPassiveGenericWithNoSound() throws {
        let generic = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        XCTAssertNotNil(generic.sound)
        let copy = NotificationService.copy(bundle: .init(for: Self.self))
        let allowsRich = TeamSpacePushAuthority.allowsRichContent(
            roomID: "!room:example.test",
            claimsTeamSpaceType: true,
            directory: nil,
            ownUserID: "me",
            now: .now
        )
        XCTAssertFalse(allowsRich)

        let inviteStatus = NotificationStatus.event(item: inviteItem(direct: false, roomName: "Secret Team"))
        let inviteResult = try MatrixNotificationFetcher.presentation(
            inviteStatus, eventID: "$event", ownUserID: "me", copy: copy, allowsRichContent: allowsRich
        )
        XCTAssertEqual(inviteResult, .passiveGeneric)

        let inviteContent = NotificationService.content(inviteResult, generic: generic)
        XCTAssertEqual(inviteContent.interruptionLevel, .passive)
        XCTAssertNil(inviteContent.sound, "Team Space denial on decoded invite must not fall back to loud sound")
        XCTAssertEqual(inviteContent.title, "")
        XCTAssertEqual(inviteContent.body, generic.body)
        XCTAssertEqual(inviteContent.badge, generic.badge)

        let event = FakeTimelineEvent(.messageLike(content: .roomMessage(
            messageType: .text(content: .init(body: "Secret", formatted: nil)), inReplyToEventId: nil)))
        let timelineStatus = NotificationStatus.event(item: NotificationItem(
            event: .timeline(event: event), rawEvent: "",
            senderInfo: .init(displayName: "Mai", avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: inviteItem(direct: false).roomInfo,
            isNoisy: true, hasMention: false, threadId: nil, actions: nil
        ))
        XCTAssertThrowsError(try MatrixNotificationFetcher.presentation(
            timelineStatus, eventID: "$event", ownUserID: "me", copy: copy, allowsRichContent: allowsRich
        )) {
            XCTAssertEqual($0 as? NotificationFallbackReason, .teamSpaceUnverified)
        }
    }

    func testInviteNotificationIsPassiveAndSilent() throws {
        let generic = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        XCTAssertNotNil(generic.sound, "the generic fallback keeps its sound")
        let copy = NotificationService.copy(bundle: .init(for: Self.self))
        for direct in [true, false] {
            let status = NotificationStatus.event(item: inviteItem(direct: direct))
            XCTAssertTrue(MatrixNotificationFetcher.isInvite(status))
            let result = try MatrixNotificationFetcher.presentation(status, eventID: "$event", ownUserID: "me", copy: copy)
            let content = NotificationService.content(result, generic: generic)
            XCTAssertEqual(content.interruptionLevel, .passive, "direct: \(direct)")
            XCTAssertNil(content.sound, "a cold invitation never buzzes")
            XCTAssertEqual(content.body, copy.invite)
            XCTAssertEqual(content.badge, generic.badge, "the badge still reconciles")
            XCTAssertEqual(content.userInfo as NSDictionary, generic.userInfo as NSDictionary)
        }
    }

    func testAcceptedChatMessagesKeepSoundAndActiveLevel() throws {
        let generic = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        let event = FakeTimelineEvent(.messageLike(content: .roomMessage(
            messageType: .text(content: .init(body: "Hello", formatted: nil)), inReplyToEventId: nil)))
        XCTAssertFalse(MatrixNotificationFetcher.isInvite(.event(item: NotificationItem(
            event: .timeline(event: event), rawEvent: "", senderInfo: .init(displayName: "Mai", avatarUrl: nil,
                                                                            isNameAmbiguous: false),
            roomInfo: inviteItem().roomInfo, isNoisy: true, hasMention: false, threadId: nil, actions: nil))))
        let content = NotificationService.content(try project(event), generic: generic)
        XCTAssertEqual(content.interruptionLevel, .active)
        XCTAssertNotNil(content.sound)
    }

    func testBlockedInviterInviteIsSuppressedToBadgeOnly() throws {
        let generic = NotificationService.genericContent(userInfo: payload, bundle: .init(for: Self.self))
        let result = try MatrixNotificationFetcher.presentation(
            .event(item: inviteItem(sender: "@spam:example.test")), eventID: "$event", ownUserID: "me",
            copy: NotificationService.copy(bundle: .init(for: Self.self)),
            ignoredUserIDs: RichPushPresentation.ignoredUserIDs(
                accountDataJSON: #"{"ignored_users":{"@spam:example.test":{}}}"#))
        XCTAssertEqual(result, .suppress)
        let content = NotificationService.content(result, generic: generic)
        XCTAssertEqual(content.body, ""); XCTAssertNil(content.sound); XCTAssertEqual(content.badge, 4)
    }

    func testCommunicationUpdateCannotMakeAPassiveInviteLoud() {
        let quiet = UNMutableNotificationContent()
        NotificationService.apply(.passive, to: quiet)
        let loud = UNMutableNotificationContent()
        loud.sound = .default; loud.interruptionLevel = .active
        let kept = NotificationService.keepingInterruption(of: quiet, on: loud)
        XCTAssertEqual(kept.interruptionLevel, .passive)
        XCTAssertNil(kept.sound)

        let message = UNMutableNotificationContent()
        message.sound = .default
        let untouched = NotificationService.keepingInterruption(of: message, on: loud)
        XCTAssertNotNil(untouched.sound, "an accepted chat's alert keeps its sound")
        XCTAssertEqual(untouched.interruptionLevel, .active)
    }

    func testPreservingRoutingRestoresRoomEventAndThreadAfterCommunicationIntentRewrite() {
        let source = UNMutableNotificationContent()
        source.userInfo = ["room_id": "!axe:atum.test", "event_id": "$evt1"]
        source.threadIdentifier = "!axe:atum.test"

        let stripped = UNMutableNotificationContent()
        stripped.userInfo = ["unrelated": true]
        stripped.threadIdentifier = ""

        let preserved = NotificationService.preservingRouting(of: source, on: stripped)
        XCTAssertEqual(preserved.userInfo["room_id"] as? String, "!axe:atum.test")
        XCTAssertEqual(preserved.userInfo["event_id"] as? String, "$evt1")
        XCTAssertEqual(preserved.threadIdentifier, "!axe:atum.test")
        XCTAssertEqual(preserved.userInfo["unrelated"] as? Bool, true)
    }

    // MARK: Bot API 1.2 push controls (`io.atum.bot_api.rich`)

    private let catalogBot = "@app-zephyr:example.test"
    private let richBotID = "33333333-3333-4333-8333-333333333333"

    private final class SenderTimelineEvent: TimelineEvent, @unchecked Sendable {
        private let value: TimelineEventContent
        private let sender: String
        init(_ value: TimelineEventContent, sender: String) {
            self.value = value; self.sender = sender; super.init(noHandle: .init())
        }
        required init(unsafeFromHandle handle: UInt64) { fatalError("Not a Rust-backed fixture") }
        override func content() throws -> TimelineEventContent { value }
        override func eventId() -> String { "$event" }
        override func senderId() -> String { sender }
    }

    private func botRawEvent(sender: String, rich: [String: Any]) throws -> String {
        var block: [String: Any] = ["version": "io.atum.bot_api.rich/1", "bot_id": richBotID, "public_message_id": 7]
        rich.forEach { block[$0.key] = $0.value }
        let content: [String: Any] = [
            "msgtype": "m.text", "body": "Your weekly summary is ready to read in full.",
            "io.atum.bot_api": ["version": "io.atum.bot_api/1", "bot_id": richBotID, "public_message_id": 7],
            "io.atum.bot_api.rich": block,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["event_id": "$event", "sender": sender,
                                                               "type": "m.room.message", "content": content])
        return String(decoding: data, as: UTF8.self)
    }

    private func botPush(eventSender: String? = nil, rawSender: String? = nil, encrypted: Bool? = false,
                         expected: String?, rich: [String: Any]) throws -> UNNotificationContent {
        let sender = eventSender ?? catalogBot
        let event = SenderTimelineEvent(.messageLike(content: .roomMessage(
            messageType: .text(content: .init(body: "Your weekly summary is ready to read in full.", formatted: nil)),
            inReplyToEventId: nil)), sender: sender)
        let item = NotificationItem(event: .timeline(event: event),
            rawEvent: try botRawEvent(sender: rawSender ?? sender, rich: rich),
            senderInfo: .init(displayName: "Zephyr", avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: .init(displayName: "Zephyr", avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil,
                joinedMembersCount: 2, activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: encrypted,
                isDirect: true, isSpace: false, isDm: true, canSendMessage: true), isNoisy: true, hasMention: false, threadId: nil, actions: nil)
        let result = try MatrixNotificationFetcher.presentation(.event(item: item), eventID: "$event", ownUserID: "me",
                                                               copy: .init(generic: "New message"),
                                                               expectedCatalogBotUserID: expected)
        return NotificationService.content(result, generic: NotificationService.genericContent(
            userInfo: payload, bundle: .init(for: Self.self)))
    }

    func testVerifiedCatalogBotSilentPushIsPassiveWithoutSound() throws {
        let content = try botPush(expected: catalogBot, rich: ["notify": "silent"])
        XCTAssertEqual(content.interruptionLevel, .passive)
        XCTAssertNil(content.sound)
        XCTAssertEqual(content.body, "Your weekly summary is ready to read in full.")
        let kept = NotificationService.keepingInterruption(of: content, on: {
            let loud = UNMutableNotificationContent(); loud.sound = .default; loud.interruptionLevel = .active
            return loud
        }())
        XCTAssertEqual(kept.interruptionLevel, .passive, "the communication update keeps it quiet")
        XCTAssertNil(kept.sound)
    }

    func testVerifiedCatalogBotPushPreviewBecomesTheBody() throws {
        let content = try botPush(expected: catalogBot, rich: ["push_preview": "Weekly summary ready"])
        XCTAssertEqual(content.body, "Weekly summary ready")
        XCTAssertEqual(content.title, "Zephyr")
        XCTAssertEqual(content.interruptionLevel, .active)
        XCTAssertNotNil(content.sound)
    }

    func testUnverifiedSendersAndRoomsCannotUseBotPushControls() throws {
        let rich: [String: Any] = ["notify": "silent", "push_preview": "Injected preview"]
        let cases: [(String, UNNotificationContent)] = [
            ("another member as the sender", try botPush(eventSender: "@mallory:example.test",
                                                         expected: catalogBot, rich: rich)),
            ("a raw event from someone else", try botPush(rawSender: "@mallory:example.test",
                                                          expected: catalogBot, rich: rich)),
            ("an encrypted room", try botPush(encrypted: true, expected: catalogBot, rich: rich)),
            ("an unknown encryption state", try botPush(encrypted: nil, expected: catalogBot, rich: rich)),
            ("no recorded catalog bot", try botPush(expected: nil, rich: rich)),
            ("a different recorded bot", try botPush(expected: "@app-other:example.test", rich: rich)),
        ]
        for (name, content) in cases {
            XCTAssertEqual(content.body, "Your weekly summary is ready to read in full.", name)
            XCTAssertEqual(content.interruptionLevel, .active, name)
            XCTAssertNotNil(content.sound, name)
        }
    }

    func testInviteFaceNeverDownloadsTheInvitersRemoteAvatar() {
        // `fetch` gates its SDK thumbnail reader on this: an invitation's face
        // is an app-drawn or already-cached image, else the monogram.
        XCTAssertFalse(MatrixNotificationFetcher.allowsRemoteFaceImage(.event(item: inviteItem())))
        let event = FakeTimelineEvent(.messageLike(content: .roomMessage(
            messageType: .text(content: .init(body: "Hello", formatted: nil)), inReplyToEventId: nil)))
        XCTAssertTrue(MatrixNotificationFetcher.allowsRemoteFaceImage(.event(item: NotificationItem(
            event: .timeline(event: event), rawEvent: "", senderInfo: inviteItem().senderInfo,
            roomInfo: inviteItem().roomInfo, isNoisy: true, hasMention: false, threadId: nil, actions: nil))))
    }
}

// REQ-NOTIF-RICH-NAV-01: the rich-notification fetch has room inside the
// 20-second NotificationService deadline on a slow or waking network.
extension NotificationServiceTests {
    func testNotificationFetchUsesWidenedButBoundedTimeouts() {
        XCTAssertEqual(MatrixNotificationFetcher.requestConfig,
                       RequestConfig(retryLimit: 1, timeout: 10_000, maxConcurrentRequests: 2, maxRetryTime: 10_000))
        XCTAssertEqual(MatrixNotificationFetcher.notificationTimeouts,
                       NotificationClientTimeouts(syncPollTimeout: 2, syncNetworkTimeout: 8, decryptionDeadline: 8,
                                                  encryptionSyncPollTimeout: 2, encryptionSyncNetworkTimeout: 6))
        // Each SDK request (and its one retry window) still ends before the delivery deadline.
        XCTAssertLessThan(MatrixNotificationFetcher.requestConfig.timeout ?? .max, 20_000)
        XCTAssertLessThan(MatrixNotificationFetcher.requestConfig.maxRetryTime ?? .max, 20_000)
    }
}
