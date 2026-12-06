import AtumNativeAPI
import Foundation
import XCTest

final class WidgetActivationTests: XCTestCase {
    private let legacyRouteValue = "ax4iowe2ER2I9tOtgjrXHoydJ7kGXLbcidN6mwtl9T4"

    func testColdActivationWaitsForTheRestoredGenerationAndBindsOnce() throws {
        var store = WidgetActivationStore()
        let receivedAt = WidgetStoreFixture.now
        let route = WidgetRoute.chat(roomKey: legacyRouteValue)
        store.hold(.route(route), at: receivedAt)
        XCTAssertNil(store.bind(to: nil, now: receivedAt.addingTimeInterval(1)))

        let generation = WidgetStoreFixture.generation
        let activation = try XCTUnwrap(store.bind(to: generation, now: receivedAt.addingTimeInterval(85)))
        XCTAssertEqual(activation.generation, generation)
        XCTAssertEqual(activation.destination, .route(route))
        XCTAssertEqual(activation.createdAt, receivedAt)
        XCTAssertNil(store.bind(to: generation, now: receivedAt.addingTimeInterval(86)))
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

    func testConfirmedSignOutDiscardsTheColdActivation() {
        var store = WidgetActivationStore()
        let started = WidgetStoreFixture.now
        store.hold(.route(.home), at: started)
        store.discard()
        XCTAssertNil(store.bind(to: WidgetStoreFixture.otherGeneration, now: started))

    }

    func testDifferentReadyGenerationDiscardsAWarmActivation() {
        var store = WidgetActivationStore()
        let started = WidgetStoreFixture.now
        store.hold(.askAtum, generation: WidgetStoreFixture.generation, at: started)
        XCTAssertNil(store.bind(to: WidgetStoreFixture.otherGeneration, now: started + 1))
        XCTAssertNil(store.bind(to: WidgetStoreFixture.generation, now: started + 2))
    }

    func testReadinessSetsExpiryAndDoesNotExtendOnLaterObservations() {
        var store = WidgetActivationStore()
        let started = WidgetStoreFixture.now
        let generation = WidgetStoreFixture.generation
        store.hold(.askAtum, at: started)
        store.sessionReady(generation: generation, at: started + 60)
        store.sessionReady(generation: generation, at: started + 89)
        XCTAssertNil(store.bind(to: generation, now: started + 91))
    }

    func testAbsoluteExpiryStillAppliesWhenReadinessIsDelayed() {
        var store = WidgetActivationStore()
        let started = WidgetStoreFixture.now
        let generation = WidgetStoreFixture.generation
        store.hold(.askAtum, at: started)
        store.sessionReady(generation: generation, at: started + 119)
        XCTAssertNil(store.bind(to: generation, now: started + 121))
    }
}
