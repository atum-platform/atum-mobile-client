import XCTest
import AtumExtensionCore

final class AtumExtensionCoreTests: XCTestCase {
    func testPublicExtensionCoreSurfaceWorksWithoutAppModules() throws {
        // Widgets surface
        let generation = WidgetSnapshot.generation(for: UUID())
        let roomKey = WidgetSnapshot.roomKey(generation: generation, roomID: "!room:example.test")
        let route = WidgetRoute.chat(roomKey: roomKey)
        XCTAssertEqual(WidgetRoute(url: route.url), route)
        XCTAssertEqual(Badge.pillText(140), "99+")

        // Share surface
        let account = ShareAccount(userID: "@owner:example.test", generation: UUID())
        let chat = ShareChat(id: "!room:example.test", name: "Alice", isGroup: false, recipients: ["@alice:example.test"], face: .person)
        let directory = ShareDirectory(account: account, chats: [chat])
        XCTAssertEqual(directory.admittingAssistants(false).chats, [chat])
        XCTAssertEqual(AvatarShapePolicy.frame(for: .app), .squircle)
        XCTAssertEqual(AvatarMonogram.text(for: "@mai"), "M")

        // Notifications surface
        let payloadJSON = Data("""
        {"room_id":"!room:example.test","event_id":"$evt1","aps":{"alert":{"loc-key":"ATUM_NEW_MESSAGE"},"mutable-content":1,"badge":2}}
        """.utf8)
        let payload = try MobilePush.payload(payloadJSON)
        XCTAssertEqual(payload.roomID.rawValue, "!room:example.test")
        XCTAssertEqual(payload.eventID.rawValue, "$evt1")
        XCTAssertEqual(payload.badge, 2)

        let presentation = RichPushPresentation.map(
            RichPushItem(senderID: "@mai:example.test", senderName: "Mai", roomName: nil, isDirect: true, kind: .text("Hello")),
            ownUserID: "@owner:example.test",
            copy: .init(generic: "New message")
        )
        XCTAssertEqual(presentation, .content(.init(title: "Mai", subtitle: "", body: "Hello", senderName: "Mai")))
    }

    func testNotificationFetchGateSerializesAndEnforcesQueueCap() async throws {
        let gate = NotificationFetchGate(maxWaiters: 1)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let first = Task {
            try await gate.run {
                started.continuation.yield()
                for await _ in release.stream { break }
                return 1
            }
        }
        for await _ in started.stream { break }
        let second = Task {
            try await gate.run { 2 }
        }
        // If the third call queues first it can never reach the release below.
        defer { release.continuation.finish() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await gate.waitingCount == 0 {
            guard ContinuousClock.now < deadline else {
                return XCTFail("second call did not enter the queue")
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        do {
            _ = try await gate.run { 3 }
            XCTFail("expected Full when queue cap is reached")
        } catch is NotificationFetchGate.Full {}
        release.continuation.yield()
        let firstValue = try await first.value
        let secondValue = try await second.value
        XCTAssertEqual(firstValue, 1)
        XCTAssertEqual(secondValue, 2)
    }
}
