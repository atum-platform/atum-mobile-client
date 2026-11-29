import Foundation
import XCTest
@testable import AtumNativeAPI

final class RoomLookTests: XCTestCase {
    func testStrictV1ReadAndWriteOfEverySelection() throws {
        let id = LookFixtures.moonID
        let cases: [(String, RoomLookSelection)] = [
            (#"{"v":1,"background":{"kind":"default"}}"#, .default),
            (#"{"v":1,"background":{"kind":"none"}}"#, .none),
            (#"{"v":1,"background":{"kind":"pack","pack_id":"\#(id.uppercased())"}}"#, .pack(id)),
        ]
        for (content, selection) in cases {
            XCTAssertEqual(RoomLookSelection.read(eventJSON: content), selection)
            let event = #"{"type":"io.atum.chat.look","content":\#(content)}"#
            XCTAssertEqual(RoomLookSelection.read(eventJSON: event), selection)
            let encoded = try JSONEncoder().encode(selection)
            XCTAssertEqual(try JSONDecoder().decode(RoomLookSelection.self, from: encoded), selection)
        }
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(RoomLookSelection.pack(id.uppercased())))
        XCTAssertEqual(body as? NSDictionary, ["v": 1, "background": ["kind": "pack", "pack_id": id]])
        XCTAssertThrowsError(try JSONEncoder().encode(RoomLookSelection.pack("../../bad")))
    }

    func testMissingAndFutureSelectionsDisplayDefault() {
        let events = [
            nil, "bad JSON",
            #"{"v":2,"background":{"kind":"none"}}"#,
            #"{"v":1,"background":{"kind":"future"}}"#,
            #"{"v":1,"background":{"kind":"none","added":true}}"#,
            #"{"v":1,"background":{"kind":"none"},"added":true}"#,
            #"{"v":true,"background":{"kind":"none"}}"#,
            #"{"type":"io.atum.other","content":{"v":1,"background":{"kind":"none"}}}"#,
        ]
        for event in events {
            XCTAssertEqual(RoomLookSelection.read(eventJSON: event), .default, event ?? "nil")
        }
    }

    @MainActor
    func testOpenRoomFollowsRemoteCacheChangesAndIgnoresTransientReadFailure() async {
        let updates = expectation(description: "initial and remote selection")
        updates.expectedFulfillmentCount = 2
        var emitted: [RoomLookSelection] = []
        var reads = 0
        var subscribed = false
        let released = expectation(description: "closed room released")
        let observer = RoomLookObservation()
        observer.start(roomID: "old-room", interval: .milliseconds(5)) {
            subscribed = true
        } release: {
            subscribed = false
            released.fulfill()
        } read: {
            XCTAssertTrue(subscribed)
            reads += 1
            switch reads {
            case 1, 2: return nil
            case 3: throw URLError(.cannotDecodeRawData)
            default: return #"{"v":1,"background":{"kind":"none"}}"#
            }
        } onChange: {
            emitted.append($0)
            updates.fulfill()
        }
        await fulfillment(of: [updates], timeout: 2)
        observer.stop()
        await fulfillment(of: [released], timeout: 2)
        XCTAssertEqual(emitted, [.default, .none])
        XCTAssertGreaterThanOrEqual(reads, 4)
        XCTAssertFalse(subscribed)
    }

    @MainActor
    func testTeardownDropsAnInFlightRead() async {
        var resume: CheckedContinuation<String?, Never>?
        let reading = expectation(description: "cache read started")
        let released = expectation(description: "old session released")
        let observer = RoomLookObservation()
        observer.start(roomID: "room", subscribe: {}, release: { released.fulfill() }) {
            await withCheckedContinuation { continuation in
                resume = continuation
                reading.fulfill()
            }
        } onChange: { _ in
            XCTFail("A cancelled observer published its late result")
        }
        await fulfillment(of: [reading], timeout: 2)
        observer.stop()
        resume?.resume(returning: #"{"v":1,"background":{"kind":"none"}}"#)
        await fulfillment(of: [released], timeout: 2)
    }

    @MainActor
    func testReplacementReleasesAnInFlightSubscriptionBeforeReopeningTheSameRoom() async {
        let subscribing = expectation(description: "old subscription started")
        let reopened = expectation(description: "replacement room loaded")
        let released = expectation(description: "replacement room released")
        var finishSubscribe: CheckedContinuation<Void, Never>?
        var events: [String] = []
        let observer = RoomLookObservation()
        observer.start(roomID: "room") {
            events.append("old subscribe")
            await withCheckedContinuation { continuation in
                finishSubscribe = continuation
                subscribing.fulfill()
            }
        } release: {
            events.append("old release")
        } read: {
            XCTFail("The retired session read its cache after subscribing")
            return nil
        } onChange: { _ in
            XCTFail("The retired session published a look")
        }
        await fulfillment(of: [subscribing], timeout: 2)
        observer.stop()
        observer.start(roomID: "room") {
            events.append("new subscribe")
        } release: {
            events.append("new release")
            released.fulfill()
        } read: {
            nil
        } onChange: { _ in
            reopened.fulfill()
        }
        finishSubscribe?.resume()
        await fulfillment(of: [reopened], timeout: 2)
        observer.stop()
        await fulfillment(of: [released], timeout: 2)
        XCTAssertEqual(events, ["old subscribe", "old release", "new subscribe", "new release"])
    }

    /// Review r1: an initial subscription failure is tried again, and the
    /// observation then follows the room.
    @MainActor
    func testAFailedSubscriptionIsTriedAgain() async {
        let loaded = expectation(description: "the room's look after a retry")
        var attempts = 0
        let observer = RoomLookObservation()
        observer.start(roomID: "room", interval: .milliseconds(5)) {
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
        } release: {
        } read: {
            #"{"v":1,"background":{"kind":"none"}}"#
        } onChange: { value in
            XCTAssertEqual(value, .none)
            loaded.fulfill()
        }
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(observer.observedRoomID, "room")
        observer.stop()
    }

    /// Review r1: a subscription that keeps failing no longer leaves the room
    /// marked observed, so starting the same room again restarts it.
    @MainActor
    func testASubscriptionThatKeepsFailingLetsTheSameRoomStartAgain() async throws {
        let released = expectation(description: "the failed attempt released")
        var attempts = 0
        let observer = RoomLookObservation()
        observer.start(roomID: "room", interval: .milliseconds(5)) {
            attempts += 1
            throw URLError(.notConnectedToInternet)
        } release: {
            released.fulfill()
        } read: {
            XCTFail("A failed subscription read the cache")
            return nil
        } onChange: { _ in
            XCTFail("A failed subscription published a look")
        }
        await fulfillment(of: [released], timeout: 2)
        XCTAssertEqual(attempts, RoomLookObservation.subscribeAttempts)
        XCTAssertNil(observer.observedRoomID, "the room stayed marked observed")

        let loaded = expectation(description: "the restarted observation")
        observer.start(roomID: "room", interval: .milliseconds(5)) {
        } release: {
        } read: {
            nil
        } onChange: { value in
            XCTAssertEqual(value, .default)
            loaded.fulfill()
        }
        await fulfillment(of: [loaded], timeout: 2)
        observer.stop()
    }
}
