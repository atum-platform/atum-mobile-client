import Foundation
import XCTest
@testable import AtumChat

/// `atum.agent-turns/1.7` `io.atum.served`, read like protocol
/// `readAgentServed`: the exact closed shape or absent. The markers below are
/// the pack's own fixtures (atum-platform PR #992, `spec/agent-turns/v1.7/fixtures`,
/// PINNED-SHA256 e0507c84…).
final class ServedMarkerTests: XCTestCase {
    private let device = "00000000-0000-4000-8000-0000000000d1"

    func testThePackAcceptFixturesRead() {
        XCTAssertEqual(parse(#"{"version":1,"place":"mac","deviceServiceId":"\#(device)"}"#), .mac(deviceServiceID: device))
        XCTAssertEqual(parse(#"{"version":1,"place":"cloud"}"#), .cloud)
        // served-progress-mac: the marker beside an unchanged progress marker.
        let progress = """
            {"msgtype":"m.notice","body":"Working on it.","m.relates_to":{"m.in_reply_to":{"event_id":"$owner-question"}},
             "io.atum.progress":{"profile":"atum.agent-turns/1.3","scope":"owner_private","phase":"working","kind":"interim","revision":0},
             "io.atum.served":{"version":1,"place":"mac","deviceServiceId":"\(device)"}}
            """
        XCTAssertEqual(ChatServedMarker.parse(json: progress), .mac(deviceServiceID: device))
        // A full event with the content inside reads the same.
        XCTAssertEqual(ChatServedMarker.parse(json: #"{"type":"m.room.message","content":\#(progress)}"#),
                       .mac(deviceServiceID: device))
    }

    func testThePackRejectFixturesAreAbsent() {
        for marker in [
            #"{"version":1,"place":"mac","deviceServiceId":"macbook-pro"}"#,                 // bad-device-id
            #"{"version":1,"place":"cloud","deviceServiceId":"\#(device)"}"#,                // cloud-with-device
            #"{"version":1,"place":"mac","deviceServiceId":"\#(device)","deviceName":"MacBook Pro"}"#, // device-name
            #"{"version":1,"place":"mac"}"#,                                                  // mac-without-device
            #"{"version":1,"place":"phone"}"#,                                                // unknown-place
            #"{"version":2,"place":"mac","deviceServiceId":"\#(device)"}"#,                  // version-2
            #"{"version":1,"place":"mac","deviceServiceId":"\#(device)","credential":"x"}"#, // progress-credential
            #"{"version":true,"place":"cloud"}"#,
            #"{"version":"1","place":"cloud"}"#,
            #"{"version":1,"place":"mac","deviceServiceId":"00000000-0000-4000-8000-0000000000D1"}"#,
            #""cloud""#,
        ] {
            XCTAssertNil(parse(marker), marker)
        }
        XCTAssertNil(ChatServedMarker.parse(json: #"{"msgtype":"m.text","body":"The report is ready."}"#)) // missing-marker
        XCTAssertNil(ChatServedMarker.parse(json: "not json"))
        XCTAssertNil(ChatServedMarker.parse(json: nil))
    }

    func testTheNewestMarkerFromTheAssistantWinsAndOthersAreNeverRead() {
        let agent = "@agent:atum"
        var mac = ChatItem(id: "1", kind: .message, sender: agent)
        mac.served = .mac(deviceServiceID: device)
        let plain = ChatItem(id: "2", kind: .message, sender: agent)
        var cloud = ChatItem(id: "3", kind: .notice, sender: agent)
        cloud.served = .cloud
        var mine = ChatItem(id: "4", kind: .message, sender: "@me:atum", isOwn: true)
        mine.served = .mac(deviceServiceID: device)
        var stranger = ChatItem(id: "5", kind: .message, sender: "@other:atum")
        stranger.served = .mac(deviceServiceID: device)

        XCTAssertEqual(ChatServedMarker.latest([mac, plain], agent: agent), .mac(deviceServiceID: device))
        XCTAssertEqual(ChatServedMarker.latest([mac, plain, cloud, mine, stranger], agent: agent), .cloud)
        XCTAssertNil(ChatServedMarker.latest([plain, mine, stranger], agent: agent))
        XCTAssertNil(ChatServedMarker.latest([mac], agent: nil))
    }

    private func parse(_ marker: String) -> ChatServedMarker? {
        ChatServedMarker.parse(json: #"{"msgtype":"m.text","body":"x","io.atum.served":\#(marker)}"#)
    }
}
