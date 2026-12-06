import AtumChat
import AtumNativeAPI
@testable import AtumMobile
import XCTest

@MainActor
final class WidgetNavigationTests: XCTestCase {
    private let generation = String(repeating: "a", count: 64)
    private let roomID = "!widget-route:example.test"
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private var adapter: WidgetRouteAdapter {
        let generation = generation, roomID = roomID
        return WidgetRouteAdapter {
            .init(generation: generation, chats: [
                .init(id: WidgetSnapshot.roomKey(generation: generation, roomID: roomID),
                      roomID: roomID, kind: .person, name: "A chat", isAtum: false)
            ])
        }
    }

    func testURLHeldThroughBootAndConsumedOnceAfterRestoration() async throws {
        let router = Router()
        let url = WidgetRoute.chat(roomKey: WidgetSnapshot.roomKey(generation: generation, roomID: roomID)).url
        router.holdWidgetActivation(.route(try XCTUnwrap(WidgetRoute(url: url))), generation: nil, at: start)
        XCTAssertNil(router.pendingWidgetAction)
        router.applyAccountScope(replacesAccount: false)
        router.widgetSessionReady(generation, at: start + 95)
        let action = try XCTUnwrap(router.widgetAction(generation: generation, adapter: adapter, at: start + 100))
        XCTAssertEqual(action.navigation, .chat(roomID: roomID))
        XCTAssertEqual(router.consumeWidgetAction(id: action.id), action)
        XCTAssertNil(router.consumeWidgetAction(id: action.id))
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start + 101))
    }

    func testBootingActionDiscardedOnConfirmedSignOut() async {
        let router = Router()
        router.holdWidgetActivation(.askAtum, generation: nil, at: start)
        router.cancelWidgetAction(reason: .signedOut)
        router.widgetSessionReady(generation, at: start + 5)
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start + 6))
    }

    func testWarmActionDiscardedWhenRestorationBindsDifferentGeneration() async {
        let router = Router()
        let replacement = String(repeating: "b", count: 64)
        router.holdWidgetActivation(.route(.home), generation: generation, at: start)
        router.widgetSessionReady(replacement, at: start + 2)
        XCTAssertNil(router.widgetAction(generation: replacement, adapter: adapter, at: start + 3))
    }

    func testUserTabAndNotificationSupersedePendingAction() async {
        let router = Router()
        router.holdWidgetActivation(.route(.home), generation: generation, at: start)
        router.select(tab: .drive)
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start))
        router.holdWidgetActivation(.askAtum, generation: generation, at: start)
        router.receivePushIntent(roomID: roomID)
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start))
        XCTAssertEqual(router.latestPushIntentRoomID, roomID)
    }

    func testExpiryFromReadinessAndAbsoluteArrival() async {
        let router = Router()
        router.holdWidgetActivation(.askAtum, generation: nil, at: start)
        router.widgetSessionReady(generation, at: start + 70)
        XCTAssertNotNil(router.widgetAction(generation: generation, adapter: adapter, at: start + 100))
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start + 101))
        router.holdWidgetActivation(.askAtum, generation: nil, at: start)
        router.widgetSessionReady(generation, at: start + 119)
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start + 121))
    }

    func testUnknownRoomKeyFallsBackToHomeAndAnOldSnapshotCannotResolve() async throws {
        let router = Router()
        let unknown = WidgetRoute.chat(roomKey: String(repeating: "x", count: 43))
        XCTAssertEqual(adapter.resolve(unknown, generation: generation), .unknown)
        let known = WidgetRoute.chat(roomKey: WidgetSnapshot.roomKey(generation: generation, roomID: roomID))
        XCTAssertEqual(adapter.resolve(known, generation: String(repeating: "b", count: 64)), .unknown)
        router.holdWidgetActivation(.route(unknown), generation: generation, at: start)
        let action = try XCTUnwrap(router.widgetAction(generation: generation, adapter: adapter, at: start))
        XCTAssertEqual(action.navigation, .home)
    }

    func testDenialFallsBackToHomeAfterClassificationSettles() async throws {
        let router = Router()
        router.holdWidgetActivation(.askAtum, generation: generation, at: start)
        let action = try XCTUnwrap(router.widgetAction(generation: generation, adapter: adapter, at: start))
        XCTAssertNil(router.takeWidgetLanding(action, roomID: roomID, decide: { _ in .pending }))
        XCTAssertEqual(router.takeWidgetLanding(action, roomID: roomID, decide: { _ in .deny }), .home)
        XCTAssertNil(router.widgetAction(generation: generation, adapter: adapter, at: start))
    }

    func testSameRoomLandingSkipsTheCurrentRoomPushCallback() async throws {
        let router = Router()
        router.open(roomId: roomID)
        router.onOpenCurrentRoom = { _ in XCTFail("Widget repeated the room-open notification path") }
        router.holdWidgetActivation(.askAtum, generation: generation, at: start)
        let action = try XCTUnwrap(router.widgetAction(generation: generation, adapter: adapter, at: start))
        XCTAssertEqual(router.takeWidgetLanding(action, roomID: roomID, decide: { _ in .allow }), .alreadyOpen(roomID))
        XCTAssertEqual(router.homePath.count, 1)
        XCTAssertNil(router.consumeWidgetAction(id: action.id))
    }

    func testCompanyOnlyUnreadChangePassesPublicationEqualityAndReachesStore() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WidgetSnapshotStore(root: root.appendingPathComponent("AtumWidgets"))
        let account = UUID()
        let publisher = WidgetSnapshotPublisher(store: store, renderer: NoFaces(), reloader: NoReload())
        try publisher.setAccountGeneration(account)
        let original = HomePresentation(state: .ready)
        var changed = original
        changed.companyAppIconRows = [.init(input: .init(notifications: 11))]
        func publication(_ home: HomePresentation) -> HomeSnapshotPublication {
            .init(scope: nil, authoritative: true, rows: home.rows, appIconCount: home.appIconCount)
        }
        XCTAssertEqual(original.rows, changed.rows)
        XCTAssertNotEqual(publication(original), publication(changed))
        for home in [original, changed] {
            publisher.observe(home, accountGeneration: account, isAuthoritative: true)
            let flush = try XCTUnwrap(publisher.sceneEnteredBackground())
            await flush.value
            XCTAssertEqual(store.readCounts()?.appIconCount, home.appIconCount)
        }
    }

    private struct NoFaces: WidgetFaceRendering {
        func png(for face: WidgetSnapshotPublisher.Face) async -> Data? { nil }
    }

    private struct NoReload: WidgetTimelineReloading {
        func reloadTimelines(ofKind kind: String) {}
    }
}
