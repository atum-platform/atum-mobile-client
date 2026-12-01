import AtumNativeAPI
import Foundation
import XCTest

final class WidgetRouteTests: XCTestCase {
    private let legacyRouteValue = "ax4iowe2ER2I9tOtgjrXHoydJ7kGXLbcidN6mwtl9T4"

    func testRoundTripsHomeAndChat() throws {
        let home = try XCTUnwrap(URL(string: "atum-widget://home"))
        XCTAssertEqual(WidgetRoute(url: home), .home)
        XCTAssertEqual(WidgetRoute.home.url, home)

        let chat = try XCTUnwrap(URL(string: "atum-widget://chat?room=\(legacyRouteValue)"))
        XCTAssertEqual(WidgetRoute(url: chat), .chat(roomKey: legacyRouteValue))
        XCTAssertEqual(WidgetRoute.chat(roomKey: legacyRouteValue).url, chat)
        let escapedValue = try XCTUnwrap(URL(string: "atum-widget://chat?room=%61\(legacyRouteValue.dropFirst())"))
        XCTAssertEqual(WidgetRoute(url: escapedValue), .chat(roomKey: legacyRouteValue))
    }

    func testRejectsInvalidKeyAlphabetAndLength() throws {
        let prefix = String(legacyRouteValue.dropLast())
        for invalid in ["", prefix, legacyRouteValue + "x", prefix + "+", prefix + "/", prefix + "%2B", prefix + "%2f",
                        prefix + "%26", prefix + "%3D", prefix + "%23", prefix + "%2526", prefix + "%0A",
                        prefix + "é", "!abc:server"] {
            let url = try XCTUnwrap(URL(string: "atum-widget://chat?room=\(invalid)"))
            XCTAssertNil(WidgetRoute(url: url), url.absoluteString)
        }
    }

    func testRejectsDuplicateOrExtraParametersAndEncodedDelimiters() throws {
        for suffix in ["&room=\(legacyRouteValue)", "&r%6Fom=\(legacyRouteValue)", "&room", "&action=record", "&",
                       "%26room%3D\(legacyRouteValue)", "%26action%3Drecord", ";action=record", "#fragment", "#"] {
            let url = try XCTUnwrap(URL(string: "atum-widget://chat?room=\(legacyRouteValue)\(suffix)"))
            XCTAssertNil(WidgetRoute(url: url), url.absoluteString)
        }
        for query in ["", "?", "?other=\(legacyRouteValue)", "?r%6Fom=\(legacyRouteValue)", "?room%3D\(legacyRouteValue)"] {
            let url = try XCTUnwrap(URL(string: "atum-widget://chat\(query)"))
            XCTAssertNil(WidgetRoute(url: url), url.absoluteString)
        }
    }

    func testRejectsOtherSchemesHostsAndURLComponents() throws {
        let invalid = ["https://chat?room=\(legacyRouteValue)", "atum-capture://chat?room=\(legacyRouteValue)", "atum-widget://ask",
                       "atum-widget://action?room=\(legacyRouteValue)", "atum-widget://%63hat?room=\(legacyRouteValue)",
                       "atum-widget://chat/?room=\(legacyRouteValue)", "atum-widget://chat:123?room=\(legacyRouteValue)",
                       "atum-widget://chat:?room=\(legacyRouteValue)", "atum-widget://user:password@chat?room=\(legacyRouteValue)",
                       "atum-widget://@chat?room=\(legacyRouteValue)", "atum-widget://home/", "atum-widget://home?",
                       "atum-widget://home:123", "atum-widget://home:", "atum-widget://home#fragment"]
        for raw in invalid {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertNil(WidgetRoute(url: url), raw)
        }
    }

    func testRoomKeyVectorsForLegacyV12AndDelimitedIDs() {
        let generation = WidgetStoreFixture.generation
        XCTAssertEqual(generation, "7a245f41c55123f16323f70cca2b6815bd98bdb25d105e911a5421ebe92b8796")
        let vectors = [("!abc:server", legacyRouteValue),
                       ("!AbCdEf0123456789_-", "Qk6TW1rbTyj3jCQEfVDbH6H9OQVbhDzflSTmMZH48SE"),
                       ("!legacy/%2F?room=x&room=y#tag:server", "OGKoL3FIuxa0Az4_UmuYtONsqilX1EnLs92VigGXwOQ")]
        for (roomID, expected) in vectors {
            let roomKey = WidgetSnapshot.roomKey(generation: generation, roomID: roomID)
            XCTAssertEqual(roomKey, expected)
            XCTAssertNotEqual(roomKey, WidgetSnapshot.roomKey(generation: WidgetStoreFixture.otherGeneration, roomID: roomID))
            XCTAssertEqual(WidgetRoute(url: WidgetRoute.chat(roomKey: roomKey).url), .chat(roomKey: roomKey))
        }
    }

    func testColdActivationWaitsForTheRestoredGenerationAndBindsOnce() throws {
        var store = WidgetActivationStore()
        let receivedAt = WidgetStoreFixture.now
        let route = WidgetRoute.chat(roomKey: legacyRouteValue)
        store.hold(.route(route), at: receivedAt)
        XCTAssertNil(store.bind(to: nil, now: receivedAt.addingTimeInterval(1)))

        let generation = WidgetStoreFixture.generation
        let activation = try XCTUnwrap(store.bind(to: generation, now: receivedAt.addingTimeInterval(3)))
        XCTAssertEqual(activation.generation, generation)
        XCTAssertEqual(activation.destination, .route(route))
        XCTAssertEqual(activation.createdAt, receivedAt)
        XCTAssertNil(store.bind(to: generation, now: receivedAt.addingTimeInterval(4)))
    }

    func testNewerActivationSupersedesAnEarlierActivationDuringRestore() throws {
        var store = WidgetActivationStore()
        let started = WidgetStoreFixture.now
        store.hold(.route(.home), at: started)
        let receivedAt = started.addingTimeInterval(2)
        store.hold(.askAtum, at: receivedAt)
        let restored = try XCTUnwrap(store.bind(to: WidgetStoreFixture.generation, now: receivedAt))
        XCTAssertEqual(restored.destination, .askAtum)
        XCTAssertEqual(restored.createdAt, receivedAt)
    }

    func testConfirmedSignOutOrExpiryDiscardsTheColdActivation() {
        var store = WidgetActivationStore()
        let started = WidgetStoreFixture.now
        store.hold(.route(.home), at: started)
        store.discard()
        XCTAssertNil(store.bind(to: WidgetStoreFixture.otherGeneration, now: started))

        store.hold(.askAtum, at: started)
        XCTAssertNil(store.bind(to: WidgetStoreFixture.generation, now: started.addingTimeInterval(31)))
        XCTAssertNil(store.bind(to: WidgetStoreFixture.generation, now: started))
    }
}
