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
        let observer = Task { @MainActor in
            await RoomLookObservation.follow(interval: .milliseconds(5)) {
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
        }
        await fulfillment(of: [updates], timeout: 2)
        observer.cancel()
        await observer.value
        XCTAssertEqual(emitted, [.default, .none])
        XCTAssertGreaterThanOrEqual(reads, 4)
    }

    @MainActor
    func testTeardownDropsAnInFlightRead() async {
        var resume: CheckedContinuation<String?, Never>?
        let reading = expectation(description: "cache read started")
        let observer = Task { @MainActor in
            await RoomLookObservation.follow {
                await withCheckedContinuation { continuation in
                    resume = continuation
                    reading.fulfill()
                }
            } onChange: { _ in
                XCTFail("A cancelled observer published its late result")
            }
        }
        await fulfillment(of: [reading], timeout: 2)
        observer.cancel()
        resume?.resume(returning: #"{"v":1,"background":{"kind":"none"}}"#)
        await observer.value
    }
}
