import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Offline conformance to the frozen Platform pack `atum.calls/1`, vendored
/// byte-for-byte at `Fixtures/calls-v1` from `spec/calls/v1`.
///
/// Coverage gap, recorded on purpose: this pack carries no `T7i`, `F11-i` or
/// `rtc-status` fixtures or messages, and the client models none of them; no
/// wire field was invented for them. The `internal.*` and `slot.*` fixtures
/// are server-only (gate <-> module) and are accounted for, not decoded.
final class CallsContractV1Tests: XCTestCase {
    // MARK: Pack access

    private var packRoot: URL {
        if let bundled = Bundle.module.url(forResource: "calls-v1", withExtension: nil) { return bundled }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/calls-v1", isDirectory: true)
    }

    private func data(_ relative: String) throws -> Data {
        try Data(contentsOf: packRoot.appendingPathComponent(relative))
    }

    private func fixture(_ name: String) throws -> Data { try data("fixtures/" + name) }

    private func contract() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data("contract.json")) as? [String: Any])
    }

    private func object(_ value: Any?) throws -> [String: Any] { try XCTUnwrap(value as? [String: Any]) }

    // MARK: Pin

    func testVendoredPackMatchesPinnedSHA256() throws {
        let pin = try XCTUnwrap(String(data: data("PINNED-SHA256"), encoding: .utf8))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pin, "a06f86abeb9cf3b0b0d57eea820d15c05ae549849ea415c3b15f0144f518d50e")
        XCTAssertEqual(pin, CallsContractV1.pinnedSHA256)

        let contract = try contract()
        XCTAssertEqual(contract["contract_id"] as? String, CallsContractV1.contractID)
        XCTAssertEqual(contract["version"] as? Int, CallsContractV1.version)
        XCTAssertEqual(contract["status"] as? String, "frozen")
        let packFiles = try XCTUnwrap(contract["pack_files"] as? [String])
        XCTAssertEqual(packFiles, packFiles.sorted())
        XCTAssertEqual(packFiles.count, 30)
        XCTAssertEqual(try Self.packDigest(root: packRoot, files: packFiles), pin)
    }

    /// `spec/_tools/contract_pack.py` `pack_digest`: for each declared file in
    /// order, a 4-byte big-endian path length, the UTF-8 path, an 8-byte
    /// big-endian body length, then the body.
    private static func packDigest(root: URL, files: [String]) throws -> String {
        var hasher = SHA256()
        for relative in files {
            let name = Data(relative.utf8)
            var nameLength = UInt32(name.count).bigEndian
            hasher.update(data: Data(bytes: &nameLength, count: 4))
            hasher.update(data: name)
            let body = try Data(contentsOf: root.appendingPathComponent(relative))
            var bodyLength = UInt64(body.count).bigEndian
            hasher.update(data: Data(bytes: &bodyLength, count: 8))
            hasher.update(data: body)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Fixture inventory

    private static let clientFixtures: Set<String> = [
        "fixtures/token.request.json", "fixtures/token.request.no-member.reject.json",
        "fixtures/token.request.user-id.reject.json", "fixtures/token.ok.json",
        "fixtures/call-member.join.json", "fixtures/call-member.leave.json",
        "fixtures/call-member.leave.nonempty.reject.json", "fixtures/call-member.no-device.reject.json",
        "fixtures/enable.request.json", "fixtures/enable.ok.enabled.json", "fixtures/enable.ok.already-on.json",
        "fixtures/enable.ok.unknown-status.reject.json",
        "fixtures/error.gate.identity-mismatch.json", "fixtures/error.gate.registry-unknown.json",
        "fixtures/error.module.device-unverified.json", "fixtures/error.module.rate-limit.json",
        "fixtures/error.module.with-reason.reject.json",
        "fixtures/ended-call-membership.sequence.json", "fixtures/ended-call-membership.live-again.reject.json",
    ]

    private static let serverOnlyFixtures: Set<String> = [
        "fixtures/internal.cleanup-result.json", "fixtures/internal.request.cleanup.json",
        "fixtures/internal.request.room-facts.json", "fixtures/internal.request.sender.reject.json",
        "fixtures/internal.room-facts.json",
        "fixtures/slot.failed-persist.sequence.json", "fixtures/slot.held-after-leave.reject.json",
        "fixtures/slot.sequence.json", "fixtures/slot.unadmitted-live.reject.json",
    ]

    func testEveryFixtureFileIsAccountedForAsClientOrServerOnly() throws {
        let contract = try contract()
        let entries = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        let declared = Set(entries.compactMap { $0["file"] as? String })
        XCTAssertEqual(declared.count, entries.count, "each fixture is declared once")

        let onDisk = try FileManager.default.contentsOfDirectory(atPath: packRoot.appendingPathComponent("fixtures").path)
            .filter { $0.hasSuffix(".json") }.map { "fixtures/" + $0 }
        let packFixtures = try XCTUnwrap(contract["pack_files"] as? [String]).filter { $0.hasPrefix("fixtures/") }
        XCTAssertEqual(Set(onDisk), declared)
        XCTAssertEqual(Set(packFixtures), declared)

        XCTAssertTrue(Self.clientFixtures.isDisjoint(with: Self.serverOnlyFixtures))
        XCTAssertEqual(Self.clientFixtures.union(Self.serverOnlyFixtures), declared)
        XCTAssertEqual(Self.clientFixtures.count, 19)
        XCTAssertEqual(Self.serverOnlyFixtures.count, 9)

        // Server-only means exactly: a gate <-> module message, or the slot machine.
        let messages = try object(contract["messages"])
        for entry in entries {
            let file = try XCTUnwrap(entry["file"] as? String)
            let serverOnly: Bool
            if let name = entry["message"] as? String {
                let direction = try XCTUnwrap(try object(messages[name])["direction"] as? String)
                serverOnly = ["gate_to_module", "module_to_gate"].contains(direction)
                XCTAssertEqual(serverOnly, name.hasPrefix("internal."), file)
            } else {
                serverOnly = try XCTUnwrap(entry["machine"] as? String) == "slot"
            }
            XCTAssertEqual(serverOnly, Self.serverOnlyFixtures.contains(file), file)
        }
    }

    // MARK: Fixture verdicts, driven by `contract.json` -> `fixtures`

    func testEveryClientFixtureVerdictMatchesTheContract() throws {
        let entries = try XCTUnwrap(try contract()["fixtures"] as? [[String: Any]])
        var checked = 0
        for entry in entries {
            let file = try XCTUnwrap(entry["file"] as? String)
            guard Self.clientFixtures.contains(file) else { continue }
            let body = try data(file)
            let run: () throws -> Void
            switch (entry["message"] as? String) ?? "machine:" + (entry["machine"] as? String ?? "") {
            case "token.request": run = { _ = try CallTokenRequest.decode(body) }
            case "token.ok": run = { _ = try CallTokenGrant.decode(body) }
            case "error.gate": run = { _ = try CallsRefusal.decodeGate(body) }
            case "error.module": run = { _ = try CallsRefusal.decodeModule(body) }
            case "enable.request": run = { _ = try EnableCallsRequest.decode(body) }
            case "enable.ok": run = { _ = try EnableCallsResponse.decode(body) }
            case "call_member.content": run = { _ = try CallMembership.decodeMember(body) }
            case "call_member.leave": run = { _ = try CallMembership.decodeLeave(body) }
            case "machine:ended_call_membership": run = { _ = try EndedCallMembership.replay(EndedCallMembership.decodeSteps(body)) }
            case let other: XCTFail("\(file): no client decoder for \(other)"); continue
            }
            if entry["expect"] as? String == "accept" {
                XCTAssertNoThrow(try run(), file)
            } else {
                let violation = try XCTUnwrap(entry["violation"] as? String)
                XCTAssertThrowsError(try run(), file) { error in
                    XCTAssertEqual(Self.category(error), Self.expectedCategory[violation], "\(file): \(error)")
                }
            }
            checked += 1
        }
        XCTAssertEqual(checked, Self.clientFixtures.count)
    }

    private static let expectedCategory: [String: String] = [
        "missing": "missing", "forbidden_field": "forbidden_field", "unknown_field": "unknown_field",
        "bound": "value", "variant": "value", "const": "value", "pattern": "value", "transition": "transition",
    ]

    private static func category(_ error: Error) -> String {
        switch error {
        case ContractViolation.missingField: "missing"
        case ContractViolation.forbiddenField: "forbidden_field"
        case ContractViolation.unknownField: "unknown_field"
        case ContractViolation.invalidValue: "value"
        case is EndedCallMembership.IllegalTransition: "transition"
        default: "other: \(error)"
        }
    }

    // MARK: Token route (F-3)

    func testTokenRequestDecodesAndEncodesTheFixtureExactly() throws {
        let decoded = try CallTokenRequest.decode(fixture("token.request.json"))
        XCTAssertEqual(decoded.roomID, "!calls-v1-vector:atumplatform.com")
        XCTAssertEqual(decoded.memberID, "@alice_smith:atumplatform.com:DEV_ICE_1")
        XCTAssertEqual(decoded.claimedDeviceID, "DEV_ICE_1")

        let built = try CallTokenRequest(roomID: "!calls-v1-vector:atumplatform.com",
                                         userID: "@alice_smith:atumplatform.com", deviceID: "DEV_ICE_1")
        XCTAssertEqual(built, decoded)
        let encoded = try built.encoded()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: encoded) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: fixture("token.request.json")) as? NSDictionary)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["room_id", "slot_id", "member"], "never user_id")

        XCTAssertThrowsError(try CallTokenRequest(roomID: "not-a-room", userID: "@a:b.c", deviceID: "D"))
        XCTAssertThrowsError(try CallTokenRequest(roomID: "!r:b.c", userID: "alice", deviceID: "D"))
        XCTAssertThrowsError(try CallTokenRequest(roomID: "!r:b.c", userID: "@a:b.c", deviceID: ""))
        // Any key holding `secret` is forbidden in every direction.
        XCTAssertThrowsError(try EnableCallsRequest.decode(Data(#"{"room_id":"!r:b.c","Client_Secret":1}"#.utf8))) {
            XCTAssertEqual($0 as? ContractViolation, .forbiddenField)
        }
    }

    func testTokenGrantNeverPrintsTheBearerToken() throws {
        let grant = try CallTokenGrant.decode(fixture("token.ok.json"))
        XCTAssertEqual(grant.url, "wss://atum-calls.livekit.example")
        // Compared with the fixture's own value so no token-shaped literal lives in source.
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("token.ok.json")) as? [String: String])
        XCTAssertEqual(grant.jwt, raw["jwt"])
        XCTAssertEqual(grant.jwt.split(separator: ".").count, 3)
        for text in [grant.description, String(reflecting: grant), String(describing: grant)] {
            XCTAssertFalse(text.contains(grant.jwt), text)
        }
        var dumped = ""
        dump(grant, to: &dumped)
        XCTAssertFalse(dumped.contains(grant.jwt))
        XCTAssertThrowsError(try CallTokenGrant.decode(Data(#"{"url":"https://x.example","jwt":"a.b.c"}"#.utf8)))
    }

    // MARK: Refusals

    func testRefusalShapesReadReasonOrError() throws {
        let mismatch = try CallsRefusal.decode(fixture("error.gate.identity-mismatch.json"))
        XCTAssertEqual(mismatch.shape, .gate)
        XCTAssertEqual(mismatch.code, "identity_mismatch")
        XCTAssertEqual(CallTokenErrorHandling.classify(status: 403, refusal: mismatch), .terminal)

        let registry = try CallsRefusal.decode(fixture("error.gate.registry-unknown.json"))
        XCTAssertEqual(registry.errcode, "M_UNAVAILABLE")
        XCTAssertEqual(registry.code, "registry_unknown")
        XCTAssertEqual(CallTokenErrorHandling.classify(status: 503, refusal: registry), .boundedBackoff)
        XCTAssertEqual(CallTokenErrorHandling.classify(status: 403, refusal: registry), .terminal,
                       "status and code must match a row")

        let device = try CallsRefusal.decode(fixture("error.module.device-unverified.json"))
        XCTAssertEqual(device.shape, .module)
        XCTAssertNil(device.reason)
        XCTAssertEqual(device.code, "device_unverified")
        XCTAssertEqual(CallTokenErrorHandling.classify(status: 403, refusal: device), .terminal)

        let limit = try CallsRefusal.decode(fixture("error.module.rate-limit.json"))
        XCTAssertEqual(limit.shape, .module)
        XCTAssertEqual(limit.retryAfterMs, 1500)
        XCTAssertEqual(limit.code, "Too Many Requests")
        XCTAssertEqual(CallTokenErrorHandling.classify(status: 429, refusal: limit), .boundedBackoff)

        // Refused as a module body (it carries `reason`), yet a valid gate body: clients read `reason ?? error`.
        let withReason = try fixture("error.module.with-reason.reject.json")
        XCTAssertThrowsError(try CallsRefusal.decodeModule(withReason)) {
            XCTAssertEqual($0 as? ContractViolation, .unknownField)
        }
        XCTAssertEqual(try CallsRefusal.decode(withReason).shape, .gate)

        XCTAssertEqual(CallTokenErrorHandling.classify(status: 503, body: Data()), .terminal)
        XCTAssertEqual(CallTokenErrorHandling.classify(
            status: 403, body: Data(#"{"errcode":"M_FORBIDDEN","reason":"brand_new_code","error":"x"}"#.utf8)), .terminal)
        XCTAssertEqual(CallTokenErrorHandling.classify(
            status: 403, body: Data(#"{"errcode":"M_FORBIDDEN","reason":"no_membership","error":"no_membership"}"#.utf8)),
                       .retryNoMembership)
    }

    func testBoundedBackoffWaitsRetryAfterCappedAtFiveSeconds() {
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: nil), 5)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: "2"), 2)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: " 0 "), 0)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: "30"), 5)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: "-1"), 5)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: "1.5"), 5)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT"), 5)
        XCTAssertEqual(CallTokenErrorHandling.backoffSeconds(retryAfter: "99999999999999999999999"), 5)
    }

    func testTokenEndpointTableMatchesTheContract() throws {
        let endpoint = try object(try contract()["token_endpoint"])
        XCTAssertEqual(endpoint["method"] as? String, CallsContractV1.Route.method)
        XCTAssertEqual(endpoint["path"] as? String, CallsContractV1.Route.token)
        XCTAssertEqual(endpoint["identity_mode"] as? String, "direct")
        XCTAssertEqual(endpoint["error_code_fields"] as? [String], ["reason", "error"])
        let rows = try XCTUnwrap(endpoint["errors"] as? [[String: Any]])
        XCTAssertEqual(rows.count, CallTokenErrorHandling.table.count)
        for (row, ours) in zip(rows, CallTokenErrorHandling.table) {
            let status = try XCTUnwrap(row["status"] as? Int)
            let code = try XCTUnwrap(row["code"] as? String)
            let handling = try XCTUnwrap(CallTokenErrorHandling(rawValue: try XCTUnwrap(row["handling"] as? String)))
            XCTAssertEqual(ours.status, status)
            XCTAssertEqual(ours.code, code)
            XCTAssertEqual(ours.handling, handling)
            // Both wire shapes classify the same way.
            let gate = #"{"errcode":"M_FORBIDDEN","reason":"\#(code)","error":"\#(code)"}"#
            let module = code.hasPrefix("M_") ? #"{"errcode":"\#(code)","error":"Too Many Requests"}"#
                                              : #"{"errcode":"M_FORBIDDEN","error":"\#(code)"}"#
            if !code.hasPrefix("M_") {
                XCTAssertEqual(CallTokenErrorHandling.classify(status: status, body: Data(gate.utf8)), handling, code)
            }
            XCTAssertEqual(CallTokenErrorHandling.classify(status: status, body: Data(module.utf8)), handling, code)
        }
    }

    // MARK: Enable (§8)

    func testEnableRequestAndAnswers() throws {
        let request = try EnableCallsRequest.decode(fixture("enable.request.json"))
        XCTAssertEqual(request, try EnableCallsRequest(roomID: "!calls-v1-vector:atumplatform.com"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: request.encoded()) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: fixture("enable.request.json")) as? NSDictionary)

        XCTAssertEqual(try EnableCallsResponse.decode(fixture("enable.ok.enabled.json")),
                       .enabled(roomID: "!calls-v1-vector:atumplatform.com", eventID: "$calls-v1-vector-power-levels"))
        XCTAssertEqual(try EnableCallsResponse.decode(fixture("enable.ok.already-on.json")),
                       .alreadyOn(roomID: "!calls-v1-vector:atumplatform.com"))
        // Each variant is closed: `already_on` carries no event ID.
        XCTAssertThrowsError(try EnableCallsResponse.decode(
            Data(#"{"status":"already_on","room_id":"!r:b.c","event_id":"$e"}"#.utf8)))
        XCTAssertThrowsError(try EnableCallsResponse.decode(Data(#"{"status":"enabled","room_id":"!r:b.c"}"#.utf8)))
    }

    // MARK: Call membership

    func testCallMembershipJoinAndLeave() throws {
        let join = try CallMembership.decodeMember(fixture("call-member.join.json"))
        XCTAssertEqual(join.deviceID, "DEV_ICE_1")
        XCTAssertEqual(join.application, CallsContractV1.application)
        XCTAssertEqual(join.expires, 14_400_000)
        XCTAssertEqual(join.createdTS, 1_796_860_800_000)
        XCTAssertEqual(join.expiryMs(originServerTS: nil), 1_796_860_800_000 + 14_400_000)
        XCTAssertEqual(try CallMembership.decode(fixture("call-member.join.json")), .member(join))

        XCTAssertEqual(try CallMembership.decode(fixture("call-member.leave.json")), .leave)
        // `{"device_id"}` is not a leave; as any membership content it is a (minimal) membership.
        XCTAssertThrowsError(try CallMembership.decodeLeave(fixture("call-member.leave.nonempty.reject.json")))
        XCTAssertEqual(try CallMembership.decode(fixture("call-member.leave.nonempty.reject.json")),
                       .member(try CallMembership.decodeMember(fixture("call-member.leave.nonempty.reject.json"))))

        let defaulted = try CallMembership.decodeMember(Data(#"{"device_id":"D"}"#.utf8))
        XCTAssertEqual(defaulted.expiryMs(originServerTS: 1_000), 1_000 + CallsContractV1.Limits.membershipDefaultExpiresMs)
        XCTAssertNil(defaulted.expiryMs(originServerTS: nil))
        let explicit = try CallMembership.decodeMember(Data(#"{"device_id":"D","expires_ts":7,"created_ts":1}"#.utf8))
        XCTAssertEqual(explicit.expiryMs(originServerTS: 99), 7)

        for bad in [#"{"device_id":"D","application":"m.other"}"#, #"{"device_id":"D","expires":0}"#,
                    #"{"device_id":"D","membershipID":""}"#, #"{"device_id":"D","extra":1.5}"#,
                    #"{"device_id":"D","jwt":"x"}"#, #"{"device_id":"D","foci":[{"api_secret":"x"}]}"#] {
            XCTAssertThrowsError(try CallMembership.decodeMember(Data(bad.utf8)), bad)
        }
        XCTAssertNoThrow(try CallMembership.decodeMember(Data(#"{"device_id":"D","x":[null,true,"s",{"n":3}]}"#.utf8)))
    }

    func testMembershipAliasesAreRefusedAsUnsupportedType() throws {
        let events = try object(try contract()["event_types"])
        let aliases = try XCTUnwrap(events["refused_member_aliases"] as? [String])
        XCTAssertEqual(aliases, CallsContractV1.EventType.refusedMemberAliases)
        XCTAssertEqual(aliases, ["m.call.member", "m.rtc.member"])
        for alias in aliases {
            XCTAssertThrowsError(try CallMembershipEventType.isCallMembership(alias)) {
                XCTAssertEqual($0 as? CallModuleReason, .unsupportedType)
            }
        }
        XCTAssertEqual(CallModuleReason.unsupportedType.httpStatus, 403)
        XCTAssertTrue(try CallMembershipEventType.isCallMembership("org.matrix.msc3401.call.member"))
        XCTAssertFalse(try CallMembershipEventType.isCallMembership(CallsContractV1.EventType.ring))
        XCTAssertFalse(try CallMembershipEventType.isCallMembership("org.matrix.msc4143.rtc.member"))
    }

    // MARK: State key (§4)

    func testStateKeyVectorsAndRefusals() throws {
        let stateKey = try object(try contract()["state_key"])
        XCTAssertEqual(stateKey["format"] as? String, "<prefix><sender>_<device>_m.call")
        XCTAssertEqual(stateKey["application"] as? String, CallsContractV1.application)
        XCTAssertEqual(stateKey["prefix"] as? String, CallStateKey.prefix)
        XCTAssertEqual(stateKey["unprefixed_room_version_pattern"] as? String, CallStateKey.unprefixedRoomVersionPattern)

        let vectors = try XCTUnwrap(stateKey["vectors"] as? [[String: String]])
        XCTAssertEqual(vectors.count, 4)
        for vector in vectors {
            let (sender, device, version, key) = (vector["sender"]!, vector["device_id"]!, vector["room_version"]!,
                                                  vector["state_key"]!)
            XCTAssertEqual(try CallStateKey.make(sender: sender, deviceID: device, roomVersion: version), key)
            XCTAssertEqual(try CallStateKey.ownedDevice(stateKey: key, sender: sender, roomVersion: version), device)
        }
        let refused = try XCTUnwrap(stateKey["refused_vectors"] as? [[String: String]])
        XCTAssertEqual(refused.count, 5)
        for vector in refused {
            XCTAssertThrowsError(try CallStateKey.ownedDevice(stateKey: vector["state_key"]!, sender: vector["sender"]!,
                                                              roomVersion: vector["room_version"]!), vector["why"]!) {
                XCTAssertEqual($0 as? CallAdmissionReason, .notOwner)
            }
        }

        // Never split on `_`: a device ID with underscores survives intact.
        let key = try CallStateKey.make(sender: "@a_b:x.y", deviceID: "D_E_F", roomVersion: "10")
        XCTAssertEqual(key, "_@a_b:x.y_D_E_F_m.call")
        XCTAssertEqual(try CallStateKey.ownedDevice(stateKey: key, sender: "@a_b:x.y", roomVersion: "10"), "D_E_F")
        // A non-empty membership must name the key's own device; a leave may not be refused for content.
        let other = try CallMembership.decodeMember(Data(#"{"device_id":"OTHER"}"#.utf8))
        XCTAssertThrowsError(try CallStateKey.checkOwnership(stateKey: key, sender: "@a_b:x.y", roomVersion: "10",
                                                             membership: .member(other)))
        XCTAssertNoThrow(try CallStateKey.checkOwnership(stateKey: key, sender: "@a_b:x.y", roomVersion: "10",
                                                         membership: .leave))
        // Exact code points: U+212A KELVIN SIGN is canonically "K" to Swift `==`, not to the provider.
        XCTAssertThrowsError(try CallStateKey.ownedDevice(stateKey: "_@\u{212A}:x.y_D_m.call", sender: "@K:x.y",
                                                          roomVersion: "10")) {
            XCTAssertEqual($0 as? CallAdmissionReason, .notOwner)
        }
        XCTAssertThrowsError(try CallStateKey.make(sender: "alice", deviceID: "D", roomVersion: "10"))
    }

    // MARK: Ended call membership machine

    func testEndedCallMembershipMachineMatchesTheContract() throws {
        let machine = try object(try object(try contract()["state_machines"])["ended_call_membership"])
        XCTAssertEqual(machine["states"] as? [String], EndedCallMembership.State.allCases.map(\.rawValue))
        XCTAssertEqual(machine["initial"] as? [String], [EndedCallMembership.initial.rawValue])
        XCTAssertEqual(Set(try XCTUnwrap(machine["terminal"] as? [String])),
                       Set(EndedCallMembership.State.allCases.filter(\.isTerminal).map(\.rawValue)))
        let declared = Set(try XCTUnwrap(machine["transitions"] as? [[String]]))
        var ours = Set<[String]>()
        for state in EndedCallMembership.State.allCases {
            for event in EndedCallMembership.Event.allCases {
                if let target = EndedCallMembership.next(from: state, on: event) {
                    ours.insert([state.rawValue, target.rawValue, event.rawValue])
                }
            }
        }
        XCTAssertEqual(ours, declared)
        XCTAssertEqual(Set(declared.map { $0[2] }), Set(EndedCallMembership.Event.allCases.map(\.rawValue)))
        XCTAssertFalse(ours.contains { $0[1] == "live" }, "never live again")

        XCTAssertEqual(try EndedCallMembership.replay(
            EndedCallMembership.decodeSteps(fixture("ended-call-membership.sequence.json"))), .cleared)
        XCTAssertThrowsError(try EndedCallMembership.replay(
            EndedCallMembership.decodeSteps(fixture("ended-call-membership.live-again.reject.json")))) {
            XCTAssertEqual($0 as? EndedCallMembership.IllegalTransition, .init(index: 1))
        }
        XCTAssertThrowsError(try EndedCallMembership.replay([]))
        XCTAssertThrowsError(try EndedCallMembership.replay([.init(from: "ended", to: "cleared", event: "owner_leave_sent")]),
                             "must start at live")
        XCTAssertThrowsError(try EndedCallMembership.replay([
            .init(from: "live", to: "ended", event: "calls_off"),
            .init(from: "live", to: "ended", event: "calls_off"),
        ]), "steps must chain")
    }

    // MARK: Constants parity

    func testConstantsMatchTheContract() throws {
        let contract = try contract()
        let events = try object(contract["event_types"])
        XCTAssertEqual(events["call_member"] as? String, CallsContractV1.EventType.callMember)
        XCTAssertEqual(events["ring"] as? String, CallsContractV1.EventType.ring)
        XCTAssertEqual(events["decline"] as? String, CallsContractV1.EventType.decline)
        XCTAssertEqual(events["power_levels"] as? String, CallsContractV1.EventType.powerLevels)

        let routes = try XCTUnwrap(contract["routes"] as? [String: String])
        XCTAssertEqual(Set(routes.keys), ["enable", "internal", "token"])
        XCTAssertEqual(routes["enable"], CallsContractV1.Route.enable)
        XCTAssertEqual(routes["token"], CallsContractV1.Route.token)
        // `internal` is the gate's HMAC-signed hop to the module; a client never calls it.

        let limits = try XCTUnwrap(contract["limits"] as? [String: Int])
        typealias L = CallsContractV1.Limits
        let ours: [String: Int64] = [
            "max_participants": L.maxParticipants, "slot_reservation_ttl_seconds": L.slotReservationTTLSeconds,
            "session_starts_per_window": L.sessionStartsPerWindow,
            "session_start_window_seconds": L.sessionStartWindowSeconds,
            "power_level_cas_ttl_seconds": L.powerLevelCASTTLSeconds, "enable_attempts": L.enableAttempts,
            "token_max_lifetime_seconds": L.tokenMaxLifetimeSeconds, "unknown_ceiling_seconds": L.unknownCeilingSeconds,
            "internal_hmac_max_skew_seconds": L.internalHMACMaxSkewSeconds,
            "membership_default_expires_ms": L.membershipDefaultExpiresMs, "ring_lifetime_ms": L.ringLifetimeMs,
            "max_event_delay_seconds": L.maxEventDelaySeconds, "max_delayed_events_per_user": L.maxDelayedEventsPerUser,
            "token_no_membership_retries": L.tokenNoMembershipRetries,
            "token_no_membership_retry_window_ms": L.tokenNoMembershipRetryWindowMs,
            "token_retry_after_cap_seconds": L.tokenRetryAfterCapSeconds, "token_max_attempts": L.tokenMaxAttempts,
            "media_key_deadline_seconds": L.mediaKeyDeadlineSeconds, "max_held_keys": L.maxHeldKeys,
        ]
        XCTAssertEqual(limits.mapValues { Int64($0) }, ours)

        let actions = try XCTUnwrap(contract["actions"] as? [String: [String: Bool]])
        XCTAssertEqual(Set(actions.keys), Set(CallAction.allCases.map(\.rawValue)))
        for action in CallAction.allCases {
            let checks = action.checks
            XCTAssertEqual(actions[action.rawValue], [
                "state_key_ownership": checks.stateKeyOwnership, "call_start_rule": checks.callStartRule,
                "live_membership": checks.liveMembership, "capacity": checks.capacity,
                "session_start_budget": checks.sessionStartBudget,
            ], action.rawValue)
        }

        let reasons = try XCTUnwrap(contract["reasons"] as? [String: [String: Int]])
        XCTAssertEqual(reasons["admission"], Dictionary(uniqueKeysWithValues: CallAdmissionReason.allCases.map {
            ($0.rawValue, $0.httpStatus)
        }))
        XCTAssertEqual(reasons["module"], Dictionary(uniqueKeysWithValues: CallModuleReason.allCases.map {
            ($0.rawValue, $0.httpStatus)
        }))

        let token = try object(try object(contract["messages"])["token.request"])
        let slot = try object(try object(try object(token["schema"])["required"])["slot_id"])
        XCTAssertEqual(slot["const"] as? String, CallsContractV1.slotID)

        let client = try object(contract["client"])
        XCTAssertEqual(client["states"] as? [String], CallMediaKeyState.allCases.map(\.rawValue))
    }

    // MARK: Coverage gap

    func testPackCarriesNoT7iF11iOrRTCStatusSurface() throws {
        let contract = try contract()
        let messages = Set(try object(contract["messages"]).keys)
        XCTAssertEqual(messages, [
            "token.request", "token.ok", "error.gate", "error.module", "enable.request", "enable.ok",
            "internal.request", "internal.room_facts", "internal.cleanup_result",
            "call_member.content", "call_member.leave",
        ])
        XCTAssertEqual(Set(try object(contract["state_machines"]).keys), ["slot", "ended_call_membership"])
        let files = try XCTUnwrap(contract["pack_files"] as? [String]).map { $0.lowercased() }
        let names = files + messages.map { $0.lowercased() } + (try XCTUnwrap(contract["routes"] as? [String: String])).values.map { $0.lowercased() }
        for absent in ["t7i", "f11-i", "f11i", "rtc-status", "rtc_status"] {
            XCTAssertFalse(names.contains { $0.contains(absent) }, "\(absent) is not in atum.calls/1; nothing is modelled for it")
        }
    }
}
