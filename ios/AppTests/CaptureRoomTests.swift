@testable import AtumMobile
import Foundation
import XCTest

@MainActor
final class CaptureRoomTests: XCTestCase {
    func testUsesJoinedOpaqueRoomAndRegistersWithoutCreating() async throws {
        let id = "!cRDqllroS8CY-p5JrGhehjf46o2m4rgW4RyUVJA79hY"
        var registered: [String] = []
        let room = CaptureRoom(operations: .init(
            read: { id }, isJoined: { $0 == id },
            create: { XCTFail("Already joined"); return "!unexpected" },
            write: { _ in XCTFail("Already published") }, leave: { _ in XCTFail("No candidate") },
            register: { registered.append($0) }
        ))
        let result = try await room.ensure()
        XCTAssertEqual(result, id)
        XCTAssertEqual(registered, [id])
    }

    func testRereadAdoptsWinnerAndLeavesOnlyLocallyCreatedRoom() async throws {
        var reads = [nil, nil, "!winner"] as [String?]
        var operations: [String] = []
        let room = CaptureRoom(operations: .init(
            read: { reads.removeFirst() }, isJoined: { $0 == "!winner" },
            create: { operations.append("create"); return "!local" },
            write: { operations.append("publish " + $0) },
            leave: { operations.append("leave " + $0) },
            register: { operations.append("register " + $0) }
        ))
        let result = try await room.ensure()
        XCTAssertEqual(result, "!winner")
        XCTAssertEqual(operations, ["create", "publish !local", "leave !local", "register !winner"])
    }

    func testPrivateRoomProofRejectsInviteKnockThirdPartyInviteAndPublicJoins() throws {
        let owner = "@owner:test"
        func event(_ type: String, _ key: String = "", _ content: [String: Any]) -> [String: Any] {
            ["type": type, "state_key": key, "content": content]
        }
        let state = [
            event("m.room.member", owner, ["membership": "join"]),
            event("m.room.encryption", "", ["algorithm": "m.megolm.v1.aes-sha2"]),
            event("io.atum.capture_room", "", ["v": 1])
        ]
        func accepts(_ rule: String, extra: [[String: Any]] = []) throws -> Bool {
            try CaptureRoomProof.isValid(JSONSerialization.data(withJSONObject:
                state + [event("m.room.join_rules", "", ["join_rule": rule])] + extra), owner: owner)
        }
        XCTAssertTrue(try accepts("invite"))
        XCTAssertFalse(try accepts("public"))
        for membership in ["knock", "invite", "join"] {
            XCTAssertFalse(try accepts("invite", extra: [event("m.room.member", "@other:test", ["membership": membership])]))
        }
        XCTAssertFalse(try accepts("invite", extra: [event("m.room.third_party_invite", "invite-token", [:])]))
    }
}
