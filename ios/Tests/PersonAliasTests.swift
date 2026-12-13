import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// The signed-in person's own public handle (`spec/public-handles/v1`):
/// what the phone checks before asking, and what it sends.
@MainActor final class PersonAliasTests: XCTestCase {
    func testTypingFoldsOnlyALeadingAtAndCapitals() {
        XCTAssertEqual(PersonHandleRules.typed("  @Lan_Nguyen "), "lan_nguyen")
        XCTAssertEqual(PersonHandleRules.typed("@@minh"), "minh")
        // Never mapped: an accent, a hyphen or a dot stays and is refused.
        XCTAssertEqual(PersonHandleRules.typed("Đức"), "Đức")
        XCTAssertEqual(PersonHandleRules.localProblem(PersonHandleRules.typed("Đức")), .invalid)
        XCTAssertEqual(PersonHandleRules.localProblem("lan-nguyen"), .invalid)
        XCTAssertEqual(PersonHandleRules.localProblem("lan.nguyen"), .invalid)
    }

    func testPersonGrammarAndSuffixRule() {
        XCTAssertNil(PersonHandleRules.localProblem("lan"))
        XCTAssertNil(PersonHandleRules.localProblem("lan_nguyen_2"))
        XCTAssertNil(PersonHandleRules.localProblem(String(repeating: "a", count: 32)))
        XCTAssertEqual(PersonHandleRules.localProblem("ab"), .invalid)
        XCTAssertEqual(PersonHandleRules.localProblem("2lan"), .invalid)
        XCTAssertEqual(PersonHandleRules.localProblem(String(repeating: "a", count: 33)), .invalid)
        // People never end in _bot.
        XCTAssertEqual(PersonHandleRules.localProblem("lan_bot"), .botReserved)
    }

    func testRequestsCarryNoAssistantOwnerOrTarget() throws {
        let id = try NativeID("00000000-0000-4000-8000-0000000000e1")
        let claim = PersonAliasClaimRequest(handle: try NativeHandle("lan_nguyen"), requestId: id)
        let claimed = try JSONSerialization.jsonObject(with: JSONEncoder().encode(claim)) as! [String: String]
        XCTAssertEqual(claimed, ["handle": "lan_nguyen", "requestId": id.rawValue])

        let rename = try PersonAliasRenameRequest(handle: try NativeHandle("lan_ng"),
                                                  from: try NativeHandle("lan_nguyen"), requestId: id)
        let renamed = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rename)) as! [String: String]
        XCTAssertEqual(renamed, ["handle": "lan_ng", "from": "lan_nguyen", "requestId": id.rawValue])
        // The client's sorted-key encoding gives the same bytes every time, so a
        // resend is a replay. (A default JSONEncoder does not fix key order.)
        let sorted = JSONEncoder()
        sorted.outputFormatting = [.sortedKeys]
        let bytes = try sorted.encode(rename)
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self),
                       #"{"from":"lan_nguyen","handle":"lan_ng","requestId":"\#(id.rawValue)"}"#)
        XCTAssertEqual(bytes, try sorted.encode(rename))
    }

    func testARenameToTheSameHandleIsRefusedBeforeSending() throws {
        let handle = try NativeHandle("lan_nguyen")
        XCTAssertThrowsError(try PersonAliasRenameRequest(handle: handle, from: handle,
                                                          requestId: try NativeID("00000000-0000-4000-8000-0000000000e2")))
    }

    func testRenameWaitIsOnlyForTheRenameCooldown() throws {
        func failure(_ body: String, retryAfter: String = "60", status: Int = 429) throws -> Error {
            NativeDomainClientFailure.http(try NativeHTTPFailure(
                status: status, headers: ["Retry-After": retryAfter], body: Data(body.utf8)))
        }
        XCTAssertEqual(AgentAliasRefusal.renameWait(
            try failure(#"{"error":"matrix_429","details":{"reason":"alias_rename_too_soon"}}"#, retryAfter: "3600")), 3600)
        XCTAssertNil(AgentAliasRefusal.renameWait(try failure(#"{"error":"matrix_429"}"#)))
        XCTAssertNil(AgentAliasRefusal.renameWait(
            try failure(#"{"error":"matrix_403","details":{"reason":"alias_claims_closed"}}"#, status: 403)))
        XCTAssertNil(AgentAliasRefusal.renameWait(NativeDomainClientFailure.transportUnavailable))
    }
}
