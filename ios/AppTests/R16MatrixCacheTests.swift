import AtumChat
import XCTest
@testable import AtumMobile

final class R16MatrixCacheTests: XCTestCase {
    func testRosterCoverageRejectsPartialAndFailedMappings() {
        XCTAssertFalse(LiveRoomRosterCoverage.isComplete(
            maximum: 2, activeCount: 1, activeNonSpaceIDs: ["a"], publishedIDs: ["a"]))
        XCTAssertFalse(LiveRoomRosterCoverage.isComplete(
            maximum: 2, activeCount: 2, activeNonSpaceIDs: ["a", "b"], publishedIDs: ["a"]))
        XCTAssertTrue(LiveRoomRosterCoverage.isComplete(
            maximum: 2, activeCount: 2, activeNonSpaceIDs: ["a"], publishedIDs: ["a"]))
    }

    func testRosterCoverageAcceptsConfirmedEmptyButRejectsCachedJoinedRooms() {
        XCTAssertTrue(LiveRoomRosterCoverage.isComplete(
            maximum: 0, activeCount: 0, activeNonSpaceIDs: [], publishedIDs: []))
        XCTAssertFalse(LiveRoomRosterCoverage.isComplete(
            maximum: 0, activeCount: 1, activeNonSpaceIDs: ["a"], publishedIDs: []))
    }

    @MainActor
    func testStartReturnsAfterInitialPublicationAndAppliesLiveUpdateInPlace() async {
        let source = LocalResetSource(items: [.init(id: "cache", kind: .message, body: "Cached")])
        let controller = makeController(source)
        defer { controller.close() }
        let refresh = expectation(description: "live publication")
        var initialIDs: [String]?
        var publications = [[String]]()
        controller.onInitialBatch = { initialIDs = $0.projected.snapshot.rows.map(\.id) }
        controller.onPublication = { publication in
            let ids = publication.projected.snapshot.rows.map(\.id)
            publications.append(ids)
            if ids.contains("live") { refresh.fulfill() }
        }

        await controller.start(awaitingInitialBatch: true)
        XCTAssertEqual(initialIDs, ["cache"])
        XCTAssertEqual(publications, [["cache"]])

        await source.append(.init(id: "live", kind: .message, body: "Refreshed"))
        await fulfillment(of: [refresh], timeout: 2)
        XCTAssertEqual(publications.last, ["cache", "live"])
    }

    @MainActor
    func testEmptyInitialResetStillCompletesStartup() async {
        let controller = makeController(LocalResetSource(items: []))
        defer { controller.close() }
        var initialCount: Int?
        controller.onInitialBatch = { initialCount = $0.projected.snapshot.rows.count }
        await controller.start(awaitingInitialBatch: true)
        XCTAssertEqual(initialCount, 0)
    }

    @MainActor
    private func makeController(_ source: LocalResetSource) -> RoomTimelineController {
        RoomTimelineController(source: source, roomID: "!cache:example.test",
                               context: RoomContext(kind: .person, ownUserID: "@owner:example.test"),
                               generation: 1, clock: { Date() })
    }
}

private actor LocalResetSource: ChatTimelineSource {
    nonisolated let outputs: AsyncStream<ChatTimelineOutput>
    private let continuation: AsyncStream<ChatTimelineOutput>.Continuation
    private let items: [ChatItem]

    init(items: [ChatItem]) {
        self.items = items
        (outputs, continuation) = AsyncStream.makeStream(of: ChatTimelineOutput.self)
    }

    func start() { continuation.yield(.batch(.init(diffs: [.reset(items)]))) }
    func stop() { continuation.finish() }
    func append(_ item: ChatItem) { continuation.yield(.batch(.init(diffs: [.pushBack(item)]))) }
    func send(text: String, replyTo eventID: String?) async throws {}
    func edit(_ item: ChatEventRef, text: String) async throws {}
    func redact(_ item: ChatEventRef) async throws {}
    func toggleReaction(_ item: ChatEventRef, key: String) async throws {}
    func isSendQueueEnabled() async -> Bool { true }
    func enableSendQueue() async {}
    func retrySend(_ item: ChatEventRef) async throws {}
    func abortSend(_ item: ChatEventRef) async throws {}
    func paginateBackwards(numEvents: UInt16) async throws -> Bool { false }
    func sendReceipt(_ receipt: ChatReceipt) async throws {}
    func fetchReplyDetails(eventID: String) async {}
}
