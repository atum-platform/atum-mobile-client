import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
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

    func testThumbnailAppliesEXIFOrientationBeforeDisplay() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            jpeg, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let thumbnail = try XCTUnwrap(ExtensionImageThumbnail.cgImage(data: jpeg as Data, maxPixelSize: 40))
        XCTAssertEqual(thumbnail.width, 20)
        XCTAssertEqual(thumbnail.height, 40)
    }

    func testExtensionMonogramRendererAndImageThumbnailBoundedDecode() throws {
        let png = try XCTUnwrap(ExtensionMonogramRenderer.pngData(for: "mai anh", side: 96))
        XCTAssertTrue(ExtensionImageThumbnail.isValidImage(
            png, typeIdentifier: UTType.png.identifier, width: 96, height: 96, maximumBytes: 64 * 1_024
        ))
        XCTAssertFalse(ExtensionImageThumbnail.isValidImage(
            png, typeIdentifier: UTType.png.identifier, width: 168, height: 168, maximumBytes: 64 * 1_024
        ))

        let image = try XCTUnwrap(ExtensionImageThumbnail.cgImage(data: png, maxPixelSize: 96))
        XCTAssertEqual(image.width, 96)
        XCTAssertEqual(image.height, 96)

        // Verify circular clip (corner alpha == 0) and top-to-bottom light gradient (top.red > bottom.red).
        func pixel(_ cg: CGImage, x: Int, y: Int) throws -> (red: UInt8, alpha: UInt8) {
            var bytes = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
            return (bytes[0], bytes[3])
        }
        XCTAssertEqual(try pixel(image, x: 1, y: 1).alpha, 0)
        let top = try pixel(image, x: 48, y: 6)
        let bottom = try pixel(image, x: 48, y: 90)
        XCTAssertEqual(top.alpha, 255)
        XCTAssertGreaterThan(top.red, bottom.red)

        let downsampled = try XCTUnwrap(ExtensionImageThumbnail.normalizedData(from: png, maxPixelSize: 48))
        let small = try XCTUnwrap(ExtensionImageThumbnail.cgImage(data: downsampled, maxPixelSize: 96))
        XCTAssertLessThanOrEqual(max(small.width, small.height), 48)
        XCTAssertNil(ExtensionImageThumbnail.normalizedData(from: Data("not an image".utf8), maxPixelSize: 48))
        XCTAssertNil(ExtensionImageThumbnail.normalizedData(from: png, maxPixelSize: 48, maximumBytes: 10))
    }
}
