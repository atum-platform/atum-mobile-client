import AtumChat
import AtumNativeAPI
@testable import AtumMobile
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@MainActor
final class WidgetSnapshotPublisherTests: XCTestCase {
    func testMapsHomeOrderAndMarksWhileCountingEveryHomeAndCompanyRow() async throws {
        let fixture = try Fixture()
        let kinds: [HomeRow.Kind] = [.atum, .assistant, .app, .person, .group]
        let rows = (0...24).map { index in
            HomeRow(id: "!room\(index)", kind: kinds[index % kinds.count], name: "Chat \(index)",
                    latestEventAt: fixture.clock.now + Double(index),
                    badgeInput: index == 0 ? .init(highlights: 3, notifications: 2, isMuted: true)
                        : .init(notifications: index == 24 ? 7 : 1))
        }
        let home = HomePresentation(state: .ready, rows: [
            HomeRow(id: "!invited", kind: .invitation, name: "Invitation", badgeInput: .init(notifications: 40)),
            HomeRow(id: "!closed", kind: .group, name: "Closed", badgeInput: .init(notifications: 2), canOpen: false),
            HomeRow(id: "assistant:draft", kind: .assistant, name: "Draft"),
            HomeRow(id: "!", kind: .group, name: "Invalid room")
        ] + rows, companyAppIconRows: [.init(input: .init(notifications: 5))])
        try await fixture.publish(home)

        let snapshot = try XCTUnwrap(fixture.store.readSnapshot())
        let chats = try XCTUnwrap(snapshot.identity?.chats)
        XCTAssertEqual(home.appIconCount, 37)
        XCTAssertEqual(snapshot.counts.appIconCount, 37)
        XCTAssertEqual(chats.map(\.roomID), Array(rows.prefix(24)).map(\.roomID))
        XCTAssertEqual(chats.map(\.kind).prefix(5), [.atum, .assistant, .app, .person, .group])
        XCTAssertEqual(chats.first?.latestEventAt, rows[0].latestEventAt)
        XCTAssertEqual(chats.filter(\.isAtum).map(\.roomID), rows.prefix(24).filter { $0.kind == .atum }.map(\.roomID))
        XCTAssertEqual(snapshot.counts.marks.count, 24)
        XCTAssertEqual(snapshot.counts.marks[chats[0].id], .mention(3))
        XCTAssertEqual(snapshot.counts.atumRoomKey, WidgetSnapshot.roomKey(generation: fixture.generation, roomID: "!room0"))
        XCTAssertEqual(fixture.renderer.rendered, chats.map(\.name))
    }

    func testDuplicateRoomKeepsItsFirstHomeRow() async throws {
        let fixture = try Fixture()
        let home = HomePresentation(state: .ready, rows: [
            HomeRow(id: "roster-first", roomID: "!shared", kind: .atum, name: "First"),
            HomeRow(id: "roster-second", roomID: "!shared", kind: .group, name: "Second")
        ])
        try await fixture.publish(home)
        XCTAssertEqual(fixture.store.readIdentity()?.chats.map(\.name), ["First"])
    }

    func testUpgradePredecessorIsOmittedFromTheWidgetRoster() async throws {
        let fixture = try Fixture()
        var home = HomePresentation(state: .ready, rows: [
            HomeRow(id: "old-row", roomID: "!old", kind: .group, name: "Old room",
                    badgeInput: .init(notifications: 3)),
            HomeRow(id: "!new", kind: .group, name: "Replacement", badgeInput: .init(notifications: 1))
        ])
        home.hiddenUpgradePredecessors = ["!old"]
        try await fixture.publish(home)

        let snapshot = try XCTUnwrap(fixture.store.readSnapshot())
        let replacementKey = WidgetSnapshot.roomKey(generation: fixture.generation, roomID: "!new")
        XCTAssertEqual(snapshot.identity?.chats.map(\.roomID), ["!new"])
        XCTAssertEqual(Set(snapshot.counts.marks.keys), [replacementKey])
        XCTAssertEqual(snapshot.counts.appIconCount, 4)
        XCTAssertEqual(fixture.renderer.rendered, ["Replacement"])
    }

    func testPreviewNeverAppearsInSnapshotFilesOrFaceInput() async throws {
        let fixture = try Fixture()
        let sentinel = "PRIVATE_WIDGET_TEST_PREVIEW"
        let sender = "PRIVATE_WIDGET_TEST_SENDER"
        fixture.renderer.result = try facePNG()
        let row = HomeRow(id: "!chat", kind: .person, name: "Public name",
                          preview: .init(prefix: .sender(sender), value: .text(sentinel), sendState: .sent))
        try await fixture.publish(HomePresentation(state: .ready, rows: [row]))

        let hidden = [Data(sentinel.utf8), Data(sender.utf8)]
        let folder = fixture.root.appendingPathComponent(fixture.generation)
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        XCTAssertTrue(files.contains("counts.json"))
        XCTAssertTrue(files.contains("identity.json"))
        XCTAssertEqual(files.filter { $0.hasSuffix(".png") }.count, 1)
        for file in files where file.hasSuffix(".json") || file.hasSuffix(".png") {
            let bytes = try Data(contentsOf: folder.appendingPathComponent(file))
            for privateText in hidden {
                XCTAssertNil(bytes.range(of: privateText), file)
            }
        }
        XCTAssertEqual(fixture.renderer.rendered, ["Public name"])
        let originalFace = fixture.store.readIdentity()?.chats.first?.faceFile
        var changed = row
        changed.preview = .init(prefix: .none, value: .text("Another private message"), sendState: .sent)
        try await fixture.publish(HomePresentation(state: .ready, rows: [changed]))
        XCTAssertEqual(fixture.store.readIdentity()?.chats.first?.faceFile, originalFace)
        XCTAssertEqual(fixture.renderer.rendered, ["Public name"])
    }

    func testNonauthoritativeAndCachedChangesKeepLastAuthoritativeSnapshot() async throws {
        let fixture = try Fixture()
        XCTAssertNil(fixture.observe(home("Cached first paint"), authoritative: false))
        XCTAssertNil(fixture.store.readCounts())

        let task = try XCTUnwrap(fixture.observe(home("Live")))
        fixture.elapse(.seconds(1))
        XCTAssertNil(fixture.observe(home("Lagging"), authoritative: false))
        fixture.elapse(.seconds(1))
        await task.value
        let counts = try XCTUnwrap(fixture.store.readCounts())
        let identity = try XCTUnwrap(fixture.store.readIdentity())
        fixture.elapse(.seconds(8))
        XCTAssertNil(fixture.observe(home("Lagging"), authoritative: false))
        var cached = home("Cached")
        cached.rowsProvenance = .cached
        XCTAssertNil(fixture.observe(cached))
        await fixture.publisher.sceneEnteredBackground()?.value
        XCTAssertEqual(fixture.store.readCounts(), counts)
        XCTAssertEqual(fixture.store.readIdentity(), identity)
        XCTAssertEqual(identity.chats.map(\.name), ["Live"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)
    }

    func testDebounceRestartsAndCommitsWithLatestObservationTime() async throws {
        let fixture = try Fixture()
        let sleeping = XCTestExpectation(description: "First observation is sleeping")
        fixture.scheduler.onSleep = { sleeping.fulfill() }
        let first = try XCTUnwrap(fixture.observe(home("First")))
        let sleepResult = await XCTWaiter.fulfillment(of: [sleeping], timeout: 1)
        XCTAssertEqual(sleepResult, .completed)
        fixture.scheduler.onSleep = nil

        fixture.elapse(.seconds(1))
        let replacementObservedAt = fixture.clock.now
        let replacement = try XCTUnwrap(fixture.observe(home("Latest")))
        let cancelled = XCTestExpectation(description: "First observation ends before its deadline")
        let completion = Task {
            await first.value
            cancelled.fulfill()
        }
        let cancelResult = await XCTWaiter.fulfillment(of: [cancelled], timeout: 1)
        XCTAssertEqual(cancelResult, .completed)
        fixture.elapse(.seconds(1))
        await completion.value
        XCTAssertNil(fixture.store.readCounts())

        fixture.clock.now += 3_600
        fixture.elapse(.seconds(1))
        await replacement.value
        let counts = try XCTUnwrap(fixture.store.readCounts())
        XCTAssertEqual(counts.observedAt, replacementObservedAt)
        XCTAssertEqual(counts.writtenAt, fixture.clock.now)
        XCTAssertEqual(fixture.renderer.rendered, ["Latest"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)
    }

    func testBackgroundFlushesMidDebounceWithItsOriginalTicket() async throws {
        let fixture = try Fixture()
        fixture.renderer.pauseNext = true
        let observedAt = fixture.clock.now
        let task = try XCTUnwrap(fixture.observe(home("Pending")))
        fixture.elapse(.seconds(1))
        XCTAssertNil(fixture.store.readCounts())
        XCTAssertTrue(fixture.renderer.rendered.isEmpty)

        let flush = try XCTUnwrap(fixture.publisher.sceneEnteredBackground())
        await fixture.renderer.waitForPause()
        let running = fixture.publisher.sceneEnteredBackground()
        fixture.renderer.resume()
        XCTAssertEqual(running, flush)
        await flush.value
        await task.value

        let counts = try XCTUnwrap(fixture.store.readCounts())
        XCTAssertEqual(counts.observedAt, observedAt)
        XCTAssertEqual(counts.writtenAt, fixture.clock.now)
        XCTAssertEqual(fixture.renderer.rendered, ["Pending"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)
    }

    func testBackgroundWhileIdleDoesNotWriteOrRefreshAnObservation() async throws {
        let fixture = try Fixture()
        XCTAssertNil(fixture.publisher.sceneEnteredBackground())
        XCTAssertNil(fixture.store.readSnapshot())

        try await fixture.publish(home("Published"))
        let counts = try XCTUnwrap(fixture.store.readCounts())
        let identity = try XCTUnwrap(fixture.store.readIdentity())
        fixture.elapse(.seconds(5))

        XCTAssertNil(fixture.publisher.sceneEnteredBackground())
        XCTAssertEqual(fixture.store.readCounts(), counts)
        XCTAssertEqual(fixture.store.readIdentity(), identity)
        XCTAssertEqual(fixture.renderer.rendered, ["Published"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)
    }

    func testCompanyOnlyCountRepublishesAndAnIdenticalSnapshotSkipsReload() async throws {
        let fixture = try Fixture()
        let original = home("Unchanged")
        try await fixture.publish(original)
        let originalIdentity = fixture.store.readIdentity()
        let originalObserved = fixture.store.readCounts()?.observedAt

        var changed = original
        changed.companyAppIconRows = [.init(input: .init(notifications: 11))]
        try await fixture.publish(changed)
        let counts = try XCTUnwrap(fixture.store.readCounts())
        XCTAssertEqual(counts.appIconCount, 11)
        XCTAssertNotEqual(counts.observedAt, originalObserved)
        XCTAssertEqual(fixture.store.readIdentity(), originalIdentity)
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds)

        fixture.clock.now = try XCTUnwrap(counts.observedAt)
        let duplicate = try XCTUnwrap(fixture.observe(changed))
        fixture.scheduler.advance(.seconds(2))
        fixture.clock.now = counts.writtenAt + 10
        await duplicate.value
        XCTAssertEqual(fixture.store.readCounts(), counts)
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds)
    }

    func testIdenticalSnapshotWithBoundedNamesPreservesWriteTime() async throws {
        let fixture = try Fixture()
        fixture.renderer.result = try facePNG()
        let longName = String(repeating: "👩🏽‍💻", count: 63)
        let home = HomePresentation(state: .ready, rows: [
            HomeRow(id: "!trimmed", kind: .person, name: " \n Alice \t"),
            HomeRow(id: "!long", kind: .person, name: "\(longName) more")
        ])
        try await fixture.publish(home)
        let snapshot = try XCTUnwrap(fixture.store.readSnapshot())
        XCTAssertEqual(snapshot.identity?.chats.map(\.name), ["Alice", longName])

        fixture.clock.now = try XCTUnwrap(snapshot.counts.observedAt)
        let duplicate = try XCTUnwrap(fixture.observe(home))
        fixture.scheduler.advance(.seconds(2))
        fixture.clock.now = snapshot.counts.writtenAt + 10
        await duplicate.value

        XCTAssertEqual(fixture.store.readCounts(), snapshot.counts)
        XCTAssertEqual(fixture.store.readIdentity(), snapshot.identity)
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)
    }

    func testCommitsCachedFacesAndPrunesUnusedFacesWithTheSnapshot() async throws {
        let fixture = try Fixture()
        let png = try facePNG()
        fixture.renderer.result = png
        let alice = HomeRow(id: "!alice", kind: .person, name: "Alice")
        let bob = HomeRow(id: "!bob", kind: .person, name: "Bob")
        try await fixture.publish(HomePresentation(state: .ready, rows: [alice, bob]))
        let chats = try XCTUnwrap(fixture.store.readIdentity()?.chats)
        let aliceFile = try XCTUnwrap(chats.first?.faceFile)
        let bobFile = try XCTUnwrap(chats.last?.faceFile)
        let aliceURL = try XCTUnwrap(fixture.store.faceURL(aliceFile))
        XCTAssertEqual(try Data(contentsOf: aliceURL), png)
        XCTAssertNotNil(fixture.store.faceURL(bobFile))

        try await fixture.publish(HomePresentation(state: .ready, rows: [alice]))
        XCTAssertEqual(fixture.renderer.rendered, ["Alice", "Bob"])
        XCTAssertEqual(fixture.store.readIdentity()?.chats.map(\.faceFile), [aliceFile])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: aliceURL.deletingLastPathComponent().path),
                       [aliceFile])
    }

    func testSignOutCancelsDebounceAndPurgesPriorSnapshot() async throws {
        let fixture = try Fixture()
        try await fixture.publish(home("Before sign-out"))
        let pending = try XCTUnwrap(fixture.observe(home("Pending")))
        try fixture.publisher.setAccountGeneration(nil)
        fixture.elapse(.seconds(2))
        await pending.value
        XCTAssertNil(fixture.store.readSnapshot())
        XCTAssertNil(fixture.observe(home("Old callback")))
        XCTAssertEqual(fixture.renderer.rendered, ["Before sign-out"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["current"])
    }

    func testAuthorizationWithdrawalPurgesSnapshotAndSameAccountResumesAfterRebind() async throws {
        let fixture = try Fixture()
        fixture.renderer.result = try facePNG()
        try await fixture.publish(home("Revoked chat"))
        let pending = try XCTUnwrap(fixture.observe(home("Pending after revoke")))
        fixture.reloader.kinds.removeAll()

        try fixture.publisher.setAccountGeneration(nil)
        fixture.elapse(.seconds(2))
        await pending.value
        XCTAssertNil(fixture.store.readSnapshot())
        XCTAssertNil(fixture.store.readCounts())
        XCTAssertNil(fixture.store.readIdentity())
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)
        XCTAssertNil(fixture.observe(home("Blocked while withdrawn")))

        try fixture.publisher.setAccountGeneration(fixture.account)
        try await fixture.publish(home("Restored chat"))
        XCTAssertEqual(fixture.store.readIdentity()?.chats.map(\.name), ["Restored chat"])
    }

    func testRenderReturningAfterSignOutCannotWriteIntoANewAccount() async throws {
        let fixture = try Fixture()
        fixture.renderer.result = try facePNG()
        fixture.renderer.pauseNext = true
        let old = try XCTUnwrap(fixture.observe(home("Old account")))
        fixture.elapse(.seconds(2))
        await fixture.renderer.waitForPause()

        try fixture.publisher.setAccountGeneration(nil)
        XCTAssertNil(fixture.store.readSnapshot())
        let otherAccount = UUID()
        try fixture.publisher.setAccountGeneration(otherAccount)
        let current = try XCTUnwrap(fixture.publisher.observe(home("New account"), accountGeneration: otherAccount,
                                                              isAuthoritative: true))
        fixture.elapse(.seconds(2))
        await current.value
        let committed = try XCTUnwrap(fixture.store.readCounts())
        fixture.renderer.resume()
        await old.value

        let newGeneration = WidgetSnapshot.generation(for: otherAccount)
        let chats = try XCTUnwrap(fixture.store.readIdentity()?.chats)
        XCTAssertTrue(fixture.renderer.pausedRenderWasCancelled)
        XCTAssertEqual(chats.map(\.name), ["New account"])
        XCTAssertEqual(chats.map(\.id), [WidgetSnapshot.roomKey(generation: newGeneration, roomID: "!shared")])
        XCTAssertNotEqual(chats.first?.id, WidgetSnapshot.roomKey(generation: fixture.generation, roomID: "!shared"))
        XCTAssertEqual(fixture.store.readCounts(), committed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(fixture.generation).path))
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds)
    }

    func testStoreEpochRejectsFinishingRenderAfterIndependentPurge() async throws {
        let fixture = try Fixture()
        fixture.renderer.result = try facePNG()
        fixture.renderer.pauseNext = true
        let pending = try XCTUnwrap(fixture.observe(home("Old observation")))
        fixture.elapse(.seconds(2))
        await fixture.renderer.waitForPause()

        try fixture.store.signOut()
        fixture.renderer.resume()
        await pending.value

        XCTAssertFalse(fixture.renderer.pausedRenderWasCancelled)
        XCTAssertNil(fixture.store.readSnapshot())
        XCTAssertTrue(fixture.reloader.kinds.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), ["current"])
    }

    func testBootstrapRetainsMatchingGenerationAndClearsWhenSignedOut() async throws {
        let fixture = try Fixture()
        try await fixture.publish(home("Persisted"))
        let saved = try XCTUnwrap(fixture.store.readCounts())
        let relaunched = fixture.makePublisher()
        try relaunched.setAccountGeneration(fixture.account)
        XCTAssertEqual(fixture.store.readCounts(), saved)
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds)

        let resumedSignOut = fixture.makePublisher()
        try resumedSignOut.setAccountGeneration(nil)
        XCTAssertNil(fixture.store.readSnapshot())
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds)
    }

    func testBootstrapWithDifferentGenerationClearsBeforeFreshPublication() async throws {
        let fixture = try Fixture()
        try await fixture.publish(home("Persisted"))
        let relaunched = fixture.makePublisher()
        let otherAccount = UUID()
        try relaunched.setAccountGeneration(otherAccount)
        XCTAssertNil(fixture.store.readSnapshot())
        XCTAssertNil(relaunched.observe(home("Old scope"), accountGeneration: fixture.account, isAuthoritative: true))
        let next = try XCTUnwrap(relaunched.observe(home("Fresh"), accountGeneration: otherAccount, isAuthoritative: true))
        fixture.elapse(.seconds(2))
        await next.value
        XCTAssertEqual(fixture.store.readIdentity()?.chats.map(\.name), ["Fresh"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds + Self.bothKinds)
    }

    func testGenerationSwitchCancelsPendingPublication() async throws {
        let fixture = try Fixture()
        try await fixture.publish(home("Previous account"))
        let pending = try XCTUnwrap(fixture.observe(home("Pending")))
        try fixture.publisher.setAccountGeneration(UUID())
        XCTAssertNil(fixture.store.readSnapshot())
        fixture.elapse(.seconds(2))
        await pending.value
        XCTAssertNil(fixture.store.readSnapshot())
        XCTAssertEqual(fixture.renderer.rendered, ["Previous account"])
        XCTAssertEqual(fixture.reloader.kinds, Self.bothKinds + Self.bothKinds)
    }

    func testProductionRendererSuppliesAStoreSizedLightFace() async throws {
        let fixture = try Fixture()
        let renderer = WidgetAvatarRenderer(design: try LiveDesign(), loadMatrixThumbnail: { _, _ in nil })
        let publisher = WidgetSnapshotPublisher(store: fixture.store, renderer: renderer,
                                                clock: fixture.clock, scheduler: fixture.scheduler,
                                                reloader: fixture.reloader)
        try publisher.setAccountGeneration(fixture.account)
        let task = try XCTUnwrap(publisher.observe(home("Alice"), accountGeneration: fixture.account, isAuthoritative: true))
        fixture.elapse(.seconds(2))
        await task.value
        let file = try XCTUnwrap(fixture.store.readIdentity()?.chats.first?.faceFile)
        let faceURL = try XCTUnwrap(fixture.store.faceURL(file))
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(faceURL as CFURL, nil))
        let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        XCTAssertEqual(cgImage.width, 168)
        XCTAssertEqual(cgImage.height, 168)
    }

    private static let bothKinds = ["com.atum.mobile.widget.chats", "com.atum.mobile.widget.chat"]

    private func home(_ name: String) -> HomePresentation {
        HomePresentation(state: .ready, rows: [HomeRow(id: "!shared", kind: .person, name: name)])
    }

    private func facePNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 168, height: 168, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let buffer = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(buffer as CFMutableData,
                                                                         UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return buffer as Data
    }
}

@MainActor
private final class Fixture {
    let account = UUID()
    var generation: String { WidgetSnapshot.generation(for: account) }
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        .appendingPathComponent("AtumWidgets", isDirectory: true)
    let store: WidgetSnapshotStore
    let clock = ManualClock()
    let scheduler = ManualScheduler()
    let renderer = FaceRenderer()
    let reloader = Reloader()
    let publisher: WidgetSnapshotPublisher

    init() throws {
        store = WidgetSnapshotStore(root: root)
        publisher = WidgetSnapshotPublisher(store: store, renderer: renderer, clock: clock,
                                            scheduler: scheduler, reloader: reloader)
        try publisher.setAccountGeneration(account)
        reloader.kinds.removeAll()
    }

    deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    func makePublisher() -> WidgetSnapshotPublisher {
        WidgetSnapshotPublisher(store: store, renderer: renderer, clock: clock, scheduler: scheduler, reloader: reloader)
    }

    func observe(_ home: HomePresentation, authoritative: Bool = true) -> Task<Void, Never>? {
        publisher.observe(home, accountGeneration: account, isAuthoritative: authoritative)
    }

    func publish(_ home: HomePresentation) async throws {
        let task = try XCTUnwrap(observe(home))
        elapse(.seconds(2))
        await task.value
    }

    func elapse(_ duration: Duration) {
        let parts = duration.components
        clock.now += Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        scheduler.advance(duration)
    }
}

@MainActor
private final class ManualClock: WidgetPublicationClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private final class ManualScheduler: WidgetPublicationScheduler {
    private(set) var now = ContinuousClock().now
    var onSleep: (() -> Void)?
    private var sleepers: [UUID: (deadline: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Error>)] = [:]

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard now < deadline else { return }
            try await withCheckedThrowingContinuation {
                sleepers[id] = (deadline, $0)
                onSleep?()
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor in
                sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func advance(_ duration: Duration) {
        now = now.advanced(by: duration)
        let ready = sleepers.filter { $0.value.deadline <= now }
        for id in ready.keys {
            sleepers.removeValue(forKey: id)?.continuation.resume()
        }
    }
}

@MainActor
private final class FaceRenderer: WidgetFaceRendering {
    var result: Data?
    var pauseNext = false
    private(set) var rendered: [String] = []
    private(set) var pausedRenderWasCancelled = false
    private var hold: CheckedContinuation<Void, Never>?
    private var pauseObserver: CheckedContinuation<Void, Never>?

    func png(for face: WidgetSnapshotPublisher.Face) async -> Data? {
        rendered.append(face.name)
        if pauseNext {
            pauseNext = false
            await withCheckedContinuation {
                hold = $0
                pauseObserver?.resume()
                pauseObserver = nil
            }
            pausedRenderWasCancelled = Task.isCancelled
        }
        return result
    }

    func waitForPause() async {
        if hold == nil { await withCheckedContinuation { pauseObserver = $0 } }
    }

    func resume() {
        hold?.resume()
        hold = nil
    }
}

@MainActor
private final class Reloader: WidgetTimelineReloading {
    var kinds: [String] = []
    func reloadTimelines(ofKind kind: String) { kinds.append(kind) }
}
