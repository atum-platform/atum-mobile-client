import Foundation
import XCTest
@testable import AtumChat

/// `io.atum.served`: drawn only for a verified final answer from the chat's
/// own assistant; every doubt draws nothing.
final class ServedOnMacTests: XCTestCase {
    private let owner = "@owner:atum.test"
    private let agent = "@assistant:atum.test"
    private let mac = "11111111-1111-4111-8111-111111111111"
    private let eventID = "$answer:atum.test"
    private var names: [String: String] { [mac: "Studio Mac"] }

    private var room: RoomContext { RoomContext(kind: .assistant, ownUserID: owner, agentUserIDs: [agent]) }

    private func provenance(_ change: (inout ServedOnMac.Provenance) -> Void = { _ in }) -> ServedOnMac.Provenance {
        var value = ServedOnMac.Provenance(sender: agent, eventID: eventID, isOwn: false, isLocalEcho: false,
                                           isRemote: true, isEdited: false)
        change(&value)
        return value
    }

    private func marker(_ change: (inout [String: Any]) -> Void = { _ in }) -> [String: Any] {
        var value: [String: Any] = ["version": 1, "place": "mac", "deviceServiceId": mac]
        change(&value)
        return value
    }

    private func event(marker: Any? = nil, content change: (inout [String: Any]) -> Void = { _ in },
                       event changeEvent: (inout [String: Any]) -> Void = { _ in }) throws -> String {
        var content: [String: Any] = [
            "msgtype": "m.text", "body": "Done.",
            "m.relates_to": ["m.in_reply_to": ["event_id": "$question:atum.test"]],
            "io.atum.turn": "22222222-2222-4222-8222-222222222222",
            "io.atum.served": marker ?? self.marker(),
        ]
        change(&content)
        var event: [String: Any] = ["type": "m.room.message", "sender": agent, "event_id": eventID, "content": content]
        changeEvent(&event)
        return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
    }

    private func admitted(_ json: String?, _ provenance: ServedOnMac.Provenance? = nil,
                          in context: RoomContext? = nil) -> ServedOnMac? {
        ServedOnMac.admitted(json: json, provenance: provenance ?? self.provenance(), context: context ?? room)
    }

    func testAFinalAnswerInTheOwnersPrivateChatNamesTheMac() throws {
        let served = try XCTUnwrap(admitted(event()))
        XCTAssertEqual(served.deviceServiceID, mac)
        XCTAssertEqual(served.name(in: names), "Studio Mac")
        XCTAssertNil(admitted(try event(content: { $0["io.atum.turn"] = nil })))
        XCTAssertNil(admitted(try event(content: { $0["io.atum.result"] = ["status": "failed"] })))
        var item = ChatItem(id: eventID, kind: .message, sender: agent, body: "Done.")
        item.servedOnMac = served
        XCTAssertEqual(item.visibleServedOnMac, served)
    }

    func testOnlyThisAccountsOwnReadableMacNameIsEverShown() {
        let served = ServedOnMac(deviceServiceID: mac)
        XCTAssertNil(served.name(in: [:]), "a list not read, another account's, or a signed-out one")
        XCTAssertNil(served.name(in: ["33333333-3333-4333-8333-333333333333": "Other Mac"]), "an unknown Mac")
        XCTAssertNil(served.name(in: [mac: mac]), "never a raw ID")
        XCTAssertNil(served.name(in: [mac: "  "]))
    }

    func testTheSDKsOwnFactsMustAllHold() throws {
        let json = try event()
        for (label, facts) in [
            ("own", provenance { $0.isOwn = true }), ("echo", provenance { $0.isLocalEcho = true }),
            ("not remote", provenance { $0.isRemote = false }), ("edited", provenance { $0.isEdited = true }),
            ("no event", provenance { $0.eventID = nil }), ("other event", provenance { $0.eventID = "$other:atum.test" }),
            ("stranger", provenance { $0.sender = "@stranger:atum.test" }), ("me", provenance { $0.sender = owner }),
        ] { XCTAssertNil(admitted(json, facts), label) }
        XCTAssertNil(admitted(nil))
        XCTAssertNil(admitted("io.atum.served"))
        // The event's own words must agree with the SDK.
        XCTAssertNil(admitted(try event(event: { $0["sender"] = "@stranger:atum.test" })))
        XCTAssertNil(admitted(try event(event: { $0["event_id"] = "$other:atum.test" })))
        XCTAssertNil(admitted(try event(event: { $0["type"] = "m.sticker" })))
    }

    func testAnyOtherRoomOrSenderSuppressesIt() throws {
        let json = try event()
        for kind in [RoomKind.group, .appBot] {
            XCTAssertNil(admitted(json, in: RoomContext(kind: kind, ownUserID: owner, agentUserIDs: [agent])))
        }
        XCTAssertNil(admitted(json, in: RoomContext(kind: .assistant, ownUserID: owner, agentUserIDs: [agent],
                                                    isCompanyPrivateCos: true)))
        var company = room
        company.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        XCTAssertNil(admitted(json, in: company))
        // Another of the account's agents, or a bot, in this chat.
        XCTAssertNil(admitted(json, in: RoomContext(kind: .assistant, ownUserID: owner,
                                                    agentUserIDs: ["@other-agent:atum.test"],
                                                    knownAgentUserIDs: [agent, "@other-agent:atum.test"])))
        // No single bound assistant: none is trusted.
        XCTAssertNil(admitted(json, in: RoomContext(kind: .assistant, ownUserID: owner,
                                                    agentUserIDs: [agent, "@other-agent:atum.test"])))
    }

    func testTheMarkerIsClosed() throws {
        let bad: [(String, Any)] = [
            ("version 2", marker { $0["version"] = 2 }), ("version text", marker { $0["version"] = "1" }),
            ("version bool", marker { $0["version"] = true }), ("version real", marker { $0["version"] = 1.5 }),
            ("cloud", marker { $0["place"] = "cloud" }), ("place case", marker { $0["place"] = "Mac" }),
            ("extra", marker { $0["deviceName"] = "Studio Mac" }), ("no place", marker { $0["place"] = nil }),
            ("no id", marker { $0["deviceServiceId"] = nil }), ("name as id", marker { $0["deviceServiceId"] = "Studio Mac" }),
            ("upper id", marker { $0["deviceServiceId"] = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA" }),
            ("padded id", marker { $0["deviceServiceId"] = mac + "\n" }),
            ("text", "mac"), ("list", [marker()]), ("null", NSNull()),
        ]
        for (label, value) in bad { XCTAssertNil(admitted(try event(marker: value)), label) }
    }

    func testOnlyAFinalAnswerCarriesIt() throws {
        let changes: [(String, (inout [String: Any]) -> Void)] = [
            ("notice", { $0["msgtype"] = "m.notice" }), ("emote", { $0["msgtype"] = "m.emote" }),
            ("empty", { $0["body"] = "  " }), ("edit", { $0["m.new_content"] = ["body": "x"] }),
            ("no relation", { $0["m.relates_to"] = nil }),
            ("replacement", { $0["m.relates_to"] = ["rel_type": "m.replace", "event_id": "$x:atum.test"] }),
            ("thread", { $0["m.relates_to"] = ["rel_type": "m.thread", "event_id": "$x:atum.test",
                                               "m.in_reply_to": ["event_id": "$x:atum.test"]] }),
            ("quoted copy", { $0["quoted"] = $0["io.atum.served"]; $0["io.atum.served"] = nil }),
            ("forwarded", { $0["io.atum.forwarded"] = true }), ("progress", { $0["io.atum.progress"] = true }),
            ("interim", { $0["io.atum.interim"] = true }), ("result warning", { $0["io.atum.result_warning"] = "x" }),
            ("a marker not known yet", { $0["io.atum.something_new"] = 1 }),
            ("non-v4 turn", { $0["io.atum.turn"] = "22222222-2222-1222-8222-222222222222" }),
            ("bad turn", { $0["io.atum.turn"] = "turn-1" }),
        ]
        for (label, change) in changes { XCTAssertNil(admitted(try event(content: change)), label) }
    }

    func testARowThatStopsBeingThePlainAnswerDropsTheLine() {
        func item(_ change: (inout ChatItem) -> Void) -> ChatItem {
            var item = ChatItem(id: eventID, kind: .message, sender: agent, body: "Done.")
            item.servedOnMac = ServedOnMac(deviceServiceID: mac)
            change(&item)
            return item
        }
        XCTAssertNotNil(item { _ in }.visibleServedOnMac)
        XCTAssertNil(item { $0.isEdited = true }.visibleServedOnMac)
        XCTAssertNil(item { $0.kind = .placeholder(.redacted) }.visibleServedOnMac)
        XCTAssertNil(item { $0.isOwn = true }.visibleServedOnMac)
        XCTAssertNil(item { $0.kind = .notice }.visibleServedOnMac)
        XCTAssertNil(item { $0.servedOnMac = nil }.visibleServedOnMac)
    }
}
