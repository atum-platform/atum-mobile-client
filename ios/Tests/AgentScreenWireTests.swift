@testable import AtumNativeAPI
import XCTest

final class AgentScreenWireTests: XCTestCase {
    func testSaturatedPointerQueueStillAcceptsTheMatchingRelease() throws {
        var queue = AgentScreenInputQueue()
        let down = AgentScreenInput.pointer(x: 20, y: 30, buttons: 1)
        let up = AgentScreenInput.pointer(x: 20, y: 30, buttons: 0)
        try queue.enqueue(down)
        for _ in 1..<31 { try queue.enqueue(down) }
        XCTAssertThrowsError(try queue.enqueue(.pointer(x: 40, y: 50, buttons: 1)))
        try queue.enqueue(up)
        XCTAssertThrowsError(try queue.enqueue(up), "only a matching release can use the reserved slot")

        for _ in 0..<31 { XCTAssertEqual(queue.dequeue(), down.bytes) }
        XCTAssertEqual(queue.dequeue(), up.bytes)
        XCTAssertNil(queue.dequeue())
    }

    func testKeyboardBatchesDrainInOrderWithCompletePairs() throws {
        var queue = AgentScreenInputQueue()
        let first = AgentScreenInput.pointer(x: 1, y: 2, buttons: 0)
        let last = AgentScreenInput.pointer(x: 3, y: 4, buttons: 0)
        let keysyms = AgentScreenPointer.keysyms(for: String(repeating: "e", count: 300) + "e\u{323}\u{302}")
        try queue.enqueue(first)
        queue.enqueueKeys(keysyms)
        try queue.enqueue(last)

        XCTAssertEqual(queue.dequeue(), first.bytes)
        let firstBatch = try XCTUnwrap(queue.dequeue())
        let lastBatch = try XCTUnwrap(queue.dequeue())
        XCTAssertEqual(firstBatch.count, 256 * 16)
        XCTAssertEqual(lastBatch.count, 45 * 16)
        let expected = keysyms.reduce(into: Data()) { bytes, keysym in
            bytes.append(AgentScreenInput.key(keysym: keysym, down: true).bytes)
            bytes.append(AgentScreenInput.key(keysym: keysym, down: false).bytes)
        }
        XCTAssertEqual(firstBatch + lastBatch, expected)
        XCTAssertEqual(queue.dequeue(), last.bytes)
        XCTAssertNil(queue.dequeue())
    }

    func testHandbackAndRedeemEnvelopeMatchesPlatformContract() throws {
        let scope = AgentScreenScope(ownerPrincipal: try NativeID("11111111-1111-4111-8111-111111111111"),
                                     ownerUserID: "@owner:example.test", deviceID: "PHONE",
                                     roomID: "!private:example.test",
                                     agentPrincipal: try NativeID("22222222-2222-4222-8222-222222222222"))
        let session = try NativeID("33333333-3333-4333-8333-333333333333")
        let value = try AgentScreenRequest.handback(session: session, revision: 0, ask: "$login")
            .encode(scope: scope, token: "fixture-device-token")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["op", "accessToken", "ownerPrincipal", "agentPrincipal", "sessionId",
                                        "expectedControlRevision", "askEventId"])
        XCTAssertEqual(json["op"] as? String, "handback")
        XCTAssertEqual(json["expectedControlRevision"] as? Int, 0)
        XCTAssertEqual(json["askEventId"] as? String, "$login")

        let ticket = String(repeating: "T", count: 43)
        let redeem = try AgentScreenRequest.redeem(ticket: ticket, token: "fixture-device-token")
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: Data(redeem.utf8)),
                       ["op": "redeem", "accessToken": "fixture-device-token", "ticket": ticket])
        XCTAssertThrowsError(try AgentScreenWire.decode(AgentScreenStatus.self, text: #"{"error":"stale_revision"}"#)) {
            XCTAssertEqual($0 as? AgentScreenFailure, .staleRevision)
        }
    }

    func testContinuationPUTHasSameEndpointAndBodyAfterTokenRenewal() throws {
        let transaction = String(repeating: "R", count: 43)
        let first = try AgentScreenMatrixContinuation.request(homeserver: "https://example.test/prefix/",
            accessToken: "fixture-token", roomID: "!room:example.test", body: "続けてください。", transactionID: transaction)
        let retry = try AgentScreenMatrixContinuation.request(homeserver: "https://example.test/prefix",
            accessToken: "fixture-renewed-token", roomID: "!room:example.test", body: "続けてください。", transactionID: transaction)
        XCTAssertEqual(first.url, retry.url)
        XCTAssertEqual(first.url?.absoluteString,
                       "https://example.test/prefix/_matrix/client/v3/rooms/%21room%3Aexample.test/send/m.room.message/" + transaction)
        XCTAssertEqual(first.httpMethod, "PUT")
        XCTAssertFalse(first.httpShouldHandleCookies)
        XCTAssertEqual(retry.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-renewed-token")
        XCTAssertEqual(first.httpBody, retry.httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(retry.httpBody)),
                       ["msgtype": "m.text", "body": "続けてください。"])
        XCTAssertNoThrow(try AgentScreenMatrixContinuation.confirm(status: 200, body: Data(#"{"event_id":"$sent"}"#.utf8)))
        XCTAssertThrowsError(try AgentScreenMatrixContinuation.confirm(status: 200, body: Data(#"{"event_id":"wrong"}"#.utf8)))
    }

    func testRFBReadsFragmentedUpdatesAndRequestsFullFrameAfterResize() async throws {
        var input = Self.greeting
        // 2x1 full update, then 1x1 at x=1, then DesktopSize to 1x1.
        input += [0, 0, 0, 1, 0, 0, 0, 0, 0, 2, 0, 1, 0, 0, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0]
        input += [0, 0, 0, 1, 0, 1, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 255, 0]
        input += [0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 255, 255, 255, 33]
        let socket = RFBFixture(input)
        let rfb = AgentScreenRFB(wire: socket)
        let first = try await rfb.nextFrame()
        let second = try await rfb.nextFrame()
        let resized = try await rfb.nextFrame()
        XCTAssertEqual(first.width, 2)
        XCTAssertEqual(first.pixels, Data([255, 0, 0, 0, 0, 255, 0, 0]))
        XCTAssertEqual(second.pixels, Data([255, 0, 0, 0, 0, 0, 255, 0]))
        XCTAssertEqual(resized, AgentScreenFrame(width: 1, height: 1, pixels: Data(count: 4)))
        let writes = await socket.writes
        XCTAssertEqual(writes.first, Data("RFB 003.008\n".utf8))
        XCTAssertEqual(writes[1...2], [Data([1]), Data([1])])
        XCTAssertEqual(writes[5], Data([3, 0, 0, 0, 0, 0, 0, 2, 0, 1]))
        XCTAssertEqual(writes[6][1], 1)
        XCTAssertEqual(writes.last, Data([3, 0, 0, 0, 0, 0, 0, 1, 0, 1]))
    }

    func testRFBRejectsUnexpectedAuthenticationAndOutOfBoundsRectangle() async {
        let badSecurity = RFBFixture(Array(Data("RFB 003.008\n".utf8)) + [1, 2])
        let badRectangle = RFBFixture(Self.greeting + [0, 0, 0, 1, 0, 2, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0])
        for socket in [badSecurity, badRectangle] {
            do {
                _ = try await AgentScreenRFB(wire: socket).nextFrame()
                XCTFail("Expected invalid RFB to be refused")
            } catch {
                XCTAssertEqual(error as? AgentScreenFailure, .unavailable)
            }
        }
        XCTAssertEqual(AgentScreenInput.key(keysym: 0xff0d, down: true).bytes, Data([4, 1, 0, 0, 0, 0, 255, 13]))
        XCTAssertEqual(AgentScreenInput.pointer(x: 257, y: 2, buttons: 1).bytes, Data([5, 1, 1, 1, 0, 2]))
    }

    private static var greeting: [UInt8] {
        var bytes = Array("RFB 003.008\n".utf8)
        bytes += [1, 1, 0, 0, 0, 0, 0, 2, 0, 1]
        bytes += Array(repeating: 0, count: 16)
        bytes += [0, 0, 0, 4]
        bytes += Array("test".utf8)
        return bytes
    }
}

private actor RFBFixture: AgentScreenRFBWire {
    var writes = [Data]()
    private var input: Data

    init(_ input: [UInt8]) { self.input = Data(input) }

    func receiveBytes() throws -> Data {
        guard !input.isEmpty else { throw AgentScreenDisconnected(code: 1006) }
        let chunk = input.prefix(7)
        input.removeFirst(chunk.count)
        return chunk
    }

    func sendBytes(_ data: Data) { writes.append(data) }
}
