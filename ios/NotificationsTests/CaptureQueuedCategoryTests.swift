import AtumExtensionCore
import MatrixRustSDK
import UserNotifications
import XCTest

final class CaptureQueuedCategoryTests: XCTestCase {
    private let id = "0b5e2c1a-5f49-4e91-b7c8-272d08125aa0"

    func testOnlyAdmittedSDKTextWithTrustedMarkerGetsStopCategory() throws {
        let marker = "\"io.atum.capture_queued\":{\"v\":1,\"capture_id\":\"\(id)\"}"
        let valid = eventJSON(content: "\"msgtype\":\"m.text\",\(marker)")
        let result = RichPushPresentation.map(.init(senderID: "@agent:test", senderName: "Agent",
                                                     roomName: "Agent", isDirect: true, kind: .text("Queued")),
                                              ownUserID: "@owner:test", copy: .init(generic: "New message"))
        let sdkItem = status(valid, sdkText: true)
        let captureID = MatrixNotificationFetcher.queuedCaptureID(sdkItem, result: result, eventID: "$event")
        let original = UNMutableNotificationContent()
        original.userInfo = ["room_id": "!chat", "event_id": "$event"]
        let categorized = CaptureQueuedCategory.applying(captureID, to: original)
        XCTAssertEqual(categorized.categoryIdentifier, "capture.queued")
        XCTAssertEqual(categorized.userInfo["capture_id"] as? String, id)
        XCTAssertEqual(categorized.userInfo["room_id"] as? String, "!chat")
        XCTAssertEqual(original.categoryIdentifier, "")

        for candidate in [status(eventJSON(content: "\"msgtype\":\"m.text\""), sdkText: true),
                          status(eventJSON(content: "\"msgtype\":\"m.text\"", extra: ",\(marker)"), sdkText: true),
                          status(valid, sdkText: false)] {
            XCTAssertNil(MatrixNotificationFetcher.queuedCaptureID(candidate, result: result, eventID: "$event"))
        }
        XCTAssertNil(MatrixNotificationFetcher.queuedCaptureID(sdkItem, result: .suppress, eventID: "$event"))
        XCTAssertNil(MatrixNotificationFetcher.queuedCaptureID(sdkItem, result: result, eventID: "$wrong"))
        XCTAssertEqual(CaptureQueuedCategory.applying(nil, to: original).categoryIdentifier, "")
    }

    func testStopIsDestructiveAndRunsWithoutOpeningTheApp() throws {
        let category = CaptureQueuedCategory.category()
        let action = try XCTUnwrap(category.actions.first)
        XCTAssertEqual(category.actions.count, 1)
        XCTAssertEqual(action.identifier, "capture.notify.stop")
        XCTAssertEqual(action.options, [.destructive])
    }

    private func eventJSON(content: String, extra: String = "") -> String {
        "{\"event_id\":\"$event\",\"type\":\"m.room.message\",\"content\":{\(content)}\(extra)}"
    }

    private func status(_ json: String, sdkText: Bool) -> NotificationStatus {
        .event(item: NotificationItem(event: .timeline(event: FixtureEvent(sdkText)), rawEvent: json,
            senderInfo: .init(displayName: "Agent", avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: .init(displayName: "Agent", avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil,
                            joinedMembersCount: 2, activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: true,
                            isDirect: true, isSpace: false, isDm: true, canSendMessage: true),
            isNoisy: true, hasMention: false, threadId: nil, actions: nil))
    }

    private final class FixtureEvent: TimelineEvent, @unchecked Sendable {
        let text: Bool
        init(_ text: Bool) { self.text = text; super.init(noHandle: .init()) }
        required init(unsafeFromHandle handle: UInt64) { fatalError("Fixture has no Rust handle") }
        override func eventId() -> String { "$event" }
        override func content() throws -> TimelineEventContent {
            if !text { return .messageLike(content: .roomEncrypted) }
            return .messageLike(content: .roomMessage(messageType: .text(content: .init(body: "Queued", formatted: nil)),
                                                       inReplyToEventId: nil))
        }
    }
}
