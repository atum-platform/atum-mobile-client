import CryptoKit
import Foundation
import XCTest
@testable import AtumChat

/// The frozen `spec/apple-device/v1` pack (`atum.apple-device/1`,
/// REQ-APPLE-INTEGRATIONS-01 Wave 3), vendored byte for byte under
/// `Fixtures/apple-device-v1/`, and the phone core run against it.
///
/// - The pin: `PINNED-SHA256` is the frozen digest and matches the vendored
///   bytes under the pack recipe (each `pack_files` entry as a 4-byte
///   big-endian name length, the name, an 8-byte big-endian body length and
///   the body, in order).
/// - The pack checker: every one of the 331 fixtures (and both state
///   machines) is accepted or refused exactly as `contract.json` says, by a
///   Swift port of the pack's generic checker (types, refused names per
///   direction, encoded-size caps, invariants, legal transitions).
/// - The phone seams: every fixture the phone parses or decides goes
///   through the S4m core (`AppleDeviceWire`, `AppleDeviceGate`,
///   `AppleWriteLedger`, `AppleSourcesPolicy`) and must agree.
///
/// `contract.json` is vendored as exact-byte base64 (`contract.json.base64`):
/// one fixture's name ends in `.local.json`, which the public-boundary
/// guard's private-hostname pattern reads as a host name. The digest is
/// taken over the decoded bytes, so the pin proves they are the frozen file.
final class AppleDeviceSpecFixtureTests: XCTestCase {
    static let pinnedDigest = "c78933702173629948a288db67d7e4cfac5a35fd61c7c192fda8ddeaa23b9d8f"

    // MARK: Pin

    func testVendoredPackMatchesTheFrozenPin() throws {
        let pinned = String(decoding: try Pack.data("PINNED-SHA256"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pinned, Self.pinnedDigest)

        let contract = try Pack.contract()
        XCTAssertEqual(contract["contract_id"] as? String, "atum.apple-device")
        XCTAssertEqual(contract["version"] as? Int, 1)
        XCTAssertEqual(contract["status"] as? String, "frozen")
        let files = try XCTUnwrap(contract["pack_files"] as? [String])
        XCTAssertEqual(files.count, 333)
        var hash = SHA256()
        for file in files {
            let name = Data(file.utf8)
            let body = try Pack.data(file)
            hash.update(data: Self.bigEndian(UInt32(name.count)))
            hash.update(data: name)
            hash.update(data: Self.bigEndian(UInt64(body.count)))
            hash.update(data: body)
        }
        XCTAssertEqual(hash.finalize().map { String(format: "%02x", $0) }.joined(), Self.pinnedDigest)
    }

    // MARK: Pack checker

    func testEveryFixtureMatchesThePackExpectation() throws {
        let checker = try ContractChecker(contract: Pack.contract())
        var accepted = 0, rejected = 0, machines = 0
        for fixture in try Pack.fixtures() {
            let value = try Pack.json(fixture.file)
            let verdict: Bool
            if let machine = fixture.machine {
                verdict = checker.machineAccepts(machine, value)
                machines += 1
            } else {
                verdict = checker.accepts(try XCTUnwrap(fixture.message), value)
            }
            XCTAssertEqual(verdict, fixture.accept, "\(fixture.file) must be \(fixture.accept ? "accepted" : "refused")")
            if fixture.accept { accepted += 1 } else { rejected += 1 }
        }
        XCTAssertEqual(accepted + rejected, 331)
        XCTAssertEqual(accepted, 195)
        XCTAssertEqual(rejected, 136)
        XCTAssertEqual(machines, 28, "both state machines: 8 write_effect + 20 request_waiter sequences")
    }

    /// The checker is not vacuous: it refuses the faults the pack names.
    func testPackCheckerRefusesSyntheticFaults() throws {
        let checker = try ContractChecker(contract: Pack.contract())
        var origin = try XCTUnwrap(try Pack.json("fixtures/origin.all-sources.json") as? [String: Any])
        XCTAssertTrue(checker.accepts("io.atum.origin", origin))
        origin["sender"] = "x"
        XCTAssertFalse(checker.accepts("io.atum.origin", origin), "identity names are refused at any depth")
        var result = try XCTUnwrap(try Pack.json("fixtures/result.calendar.create.json") as? [String: Any])
        result["confirmed"] = false
        result["destination"] = ["name": "Work", "verified_personal": false]
        XCTAssertFalse(checker.accepts("result.calendar.create", result), "OD-2 invariant")
        XCTAssertFalse(checker.accepts("result.status", ["calendar": "ready", "reminders": "ready",
                                                         "contacts": "on"]))
    }

    // MARK: Phone seams: messages and arguments

    /// Messages the phone parses (requests, cancels, and its own origin,
    /// progress and presence) agree with the core parser. The phone's own
    /// messages also re-encode to the fixture.
    func testWireMessagesAgreeWithTheCoreParser() throws {
        var checked = 0
        for fixture in try Pack.fixtures() {
            guard let message = fixture.message else { continue }
            let text = try Pack.compactText(fixture.file)
            let reencoded: String?
            switch message {
            case "io.atum.origin": reencoded = (try? AppleOriginHint.parse(text))?.contentJSON
            case "io.atum.device.progress": reencoded = (try? AppleDeviceProgress.parse(text))?.contentJSON
            case "io.atum.device.presence": reencoded = (try? AppleDevicePresence.parse(text))?.contentJSON
            case "io.atum.device.cancel": reencoded = (try? AppleDeviceCancel.parse(text))?.contentJSON
            case "io.atum.device.request": reencoded = (try? AppleDeviceRequest.parse(text)).map { _ in text }
            default: continue
            }
            checked += 1
            XCTAssertEqual(reencoded != nil, fixture.accept, "\(fixture.file): core parser disagrees")
            if fixture.accept, let reencoded {
                XCTAssertTrue(try Self.sameJSON(reencoded, text), "\(fixture.file) does not re-encode to itself")
            }
        }
        XCTAssertEqual(checked, 10 + 7 + 4 + 5 + 20)
    }

    /// The phone produces responses: every accepted response re-encodes to
    /// itself through `AppleDeviceResponse`, and the oversize one becomes
    /// exactly `response.unavailable.oversize.json` (bytes, not characters).
    func testResponsesReencodeAndOversizeBecomesUnavailable() throws {
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "io.atum.device.response" && fixture.accept {
            let text = try Pack.compactText(fixture.file)
            let response = try AppleDeviceResponse.parse(text)
            XCTAssertTrue(try Self.sameJSON(response.contentJSON, text), fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 18)

        let oversize = try XCTUnwrap(try Pack.json("fixtures/response.oversize.reject.json") as? [String: Any])
        let compact = try Pack.compactText("fixtures/response.oversize.reject.json")
        XCTAssertGreaterThan(compact.utf8.count, AppleDeviceWire.responseByteCap)
        XCTAssertLessThanOrEqual(compact.unicodeScalars.count, AppleDeviceWire.responseByteCap,
                                 "the fixture catches a count taken in characters")
        XCTAssertThrowsError(try AppleDeviceResponse.parse(compact))
        let result = try JSONDecoder().decode(AppleDeviceJSON.self,
                                              from: JSONSerialization.data(withJSONObject: try XCTUnwrap(oversize["result"])))
        let produced = AppleDeviceResponse(id: try XCTUnwrap(oversize["id"] as? String),
                                           effectID: oversize["effect_id"] as? String, status: .ok, result: result)
        XCTAssertTrue(try Self.sameJSON(produced.contentJSON,
                                        try Pack.compactText("fixtures/response.unavailable.oversize.json")))
    }

    func testOperationArgumentsAgreeWithTheCoreParser() throws {
        var checked = 0
        for fixture in try Pack.fixtures() {
            guard let message = fixture.message, message.hasPrefix("args.") else { continue }
            let operation = try XCTUnwrap(AppleDeviceOperation(rawValue: String(message.dropFirst("args.".count))))
            let args = try JSONDecoder().decode(AppleDeviceJSON.self, from: Data(try Pack.compactText(fixture.file).utf8))
            let parsed = try? AppleDeviceArgs.parse(operation, args)
            XCTAssertEqual(parsed != nil, fixture.accept, "\(fixture.file): core parser disagrees")
            checked += 1
        }
        XCTAssertEqual(checked, 44)
    }

    func testCalendarSpanVectors() throws {
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.calendar-span" {
            let vector = try Pack.object(fixture.file)
            let op = try XCTUnwrap(AppleDeviceOperation(rawValue: try XCTUnwrap(vector["op"] as? String)))
            let start = try XCTUnwrap(vector["start"] as? String), end = try XCTUnwrap(vector["end"] as? String)
            var object: [String: AppleDeviceJSON] = ["start": .string(start), "end": .string(end)]
            if op == .calendarCreate {
                object["title"] = .string("Span probe")
                object[AppleDeviceArgs.externalFlagKey] = .bool(false)
            }
            let parses = (try? AppleDeviceArgs.parse(op, .object(object))) != nil
            let stated = try XCTUnwrap(vector["parses"] as? Bool)
            XCTAssertEqual(parses == stated, fixture.accept, fixture.file)
            if let from = AppleWireTime.instant(start), let to = AppleWireTime.instant(end) {
                XCTAssertEqual(Int64((to.timeIntervalSince(from) * 1_000).rounded()), (vector["span_ms"] as? NSNumber)?.int64Value,
                               fixture.file)
            }
            checked += 1
        }
        XCTAssertEqual(checked, 9)
    }

    // MARK: Phone seams: decision vectors

    func testGateVectors() throws {
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.gate" {
            let vector = try Pack.object(fixture.file)
            let facts = try XCTUnwrap(vector["facts"] as? [String: Any])
            let actual = try GateScenario(facts: facts).run()
            let stated = Self.statedVerdict(vector)
            if fixture.accept {
                XCTAssertEqual(actual, stated, fixture.file)
            } else {
                XCTAssertNotEqual(actual, stated, "\(fixture.file): the core produced the wrong outcome")
            }
            checked += 1
        }
        XCTAssertEqual(checked, 40)
    }

    func testCancelVectors() throws {
        let sender = GateScenario.sender, other = "@other-assistant:atum.example", device = GateScenario.device
        let pendingID = try XCTUnwrap(try Pack.object("fixtures/cancel.json")["id"] as? String)
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.cancel" {
            let vector = try Pack.object(fixture.file)
            let facts = try XCTUnwrap(vector["facts"] as? [String: Any])
            func flag(_ key: String) -> Bool { facts[key] as? Bool ?? false }
            let attested = flag("sender_matches_pending") ? sender : other
            let transport = AppleDeviceTransportFacts(
                isEncrypted: flag("encrypted"), attestedSenderID: attested,
                senderDeviceID: flag("sender_device_present") ? (flag("device_matches_pending") ? device : "OTHERDEVICE") : nil,
                shieldRedFlag: GateScenario.shield(facts["shield_strict"] as? String))
            let content = flag("parses") ? try Pack.compactText("fixtures/cancel.json") : #"{"v":1,"id":7}"#
            let expected = flag("id_matches_pending") ? pendingID : "not-the-pending-request"
            let result = AppleDeviceGate.screenCancel(
                content: content, transport: transport,
                ownAssistantIDs: flag("sender_in_own_assistants") ? [sender, other] : ["@stranger:atum.example"],
                expectedSenderID: sender, expectedDeviceID: device)
            let actual: String
            if case let .success(cancel) = result, cancel.id == expected { actual = "cancel" } else { actual = "drop" }
            XCTAssertEqual(actual == (vector["verdict"] as? String), fixture.accept, fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 7)
    }

    func testLedgerBeginVectors() throws {
        let now = Date(timeIntervalSince1970: 1_796_954_000)
        let create = try Self.requestArgs("fixtures/request.reminders.create.json")
        let complete = try Self.requestArgs("fixtures/request.reminders.complete.json")
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.ledger-begin" {
            let vector = try Pack.object(fixture.file)
            let facts = try XCTUnwrap(vector["facts"] as? [String: Any])
            let completion = facts["completion"] as? Bool ?? false
            let args = completion ? complete : create
            let owner = "$owner", effect = "effect-under-test"
            var ledger = AppleWriteLedger()
            let record = facts["record"] as? String ?? "absent"
            if record != "absent" {
                let recorded = (facts["same_write"] as? Bool ?? true) ? args : Self.changed(args)
                XCTAssertEqual(ledger.begin(effectID: effect, ownerEventID: owner, args: recorded, now: now), .proceed)
                switch record {
                case "done":
                    ledger.finish(effectID: effect, outcome: AppleWriteOutcome(status: .ok, result: .object([:])), now: now)
                case "outcome_unknown": ledger.markOutcomeUnknown(effectID: effect, now: now)
                default: break
                }
            }
            let begun = (facts["completions_begun_for_owner_event"] as? Int) ?? 0
            var extra = 0
            while ledger.completionCount(ownerEventID: owner) < begun {
                extra += 1
                let other = AppleDeviceArgs.remindersComplete(reminderID: "reminder-\(extra)", externalContentReadInTurn: false)
                XCTAssertEqual(ledger.begin(effectID: "completion-\(extra)", ownerEventID: owner, args: other, now: now),
                               .proceed)
            }
            if facts["ledger_full"] as? Bool == true {
                var index = 0
                while ledger.records.count < AppleWriteLedger.capacity {
                    index += 1
                    _ = ledger.begin(effectID: "live-\(index)", ownerEventID: "$live-\(index)", args: create,
                                     turnExpiresAt: now.addingTimeInterval(600), now: now)
                }
            }
            let actual: String = switch ledger.begin(effectID: effect, ownerEventID: owner, args: args, now: now) {
            case .proceed: "proceed"
            case .replay: "replay"
            case .outcomeUnknown: "outcome_unknown"
            case .limitReached: "limit_reached"
            case .conflict: "conflict"
            case .unavailable: "unavailable"
            }
            XCTAssertEqual(actual == (vector["begin"] as? String), fixture.accept, fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 14)
    }

    func testOD2Vectors() throws {
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.od2" {
            let vector = try Pack.object(fixture.file)
            let facts = try XCTUnwrap(vector["facts"] as? [String: Any])
            let destination = try XCTUnwrap(facts["destination"] as? [String: Any])
            let kind = try XCTUnwrap(AppleWriteKind(rawValue: try XCTUnwrap(facts["kind"] as? String)))
            let decision = AppleWriteLedger.decide(
                kind: kind, liveOwnerTurn: facts["live_owner_turn"] as? Bool ?? false,
                externalContentReadInTurn: facts["external_content_read_in_turn"] as? Bool ?? true,
                destination: .eventKit(isLocal: destination["type"] as? String == "local",
                                       isSubscribed: destination["subscribed"] as? Bool ?? true))
            let (name, reason): (String, String?) = switch decision {
            case .autoSave: ("auto_save", nil)
            case let .confirmRequired(reason): ("confirm_required", reason.rawValue)
            }
            let matches = name == (vector["decision"] as? String) && reason == (vector["reason"] as? String)
            XCTAssertEqual(matches, fixture.accept, fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 11)
    }

    /// §5.1: consent, then the switch, then the grant, from the core's
    /// `AppleSourceUIState.gateStatus`.
    func testReleaseRecheckVectors() throws {
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.release" {
            let vector = try Pack.object(fixture.file)
            let facts = try XCTUnwrap(vector["facts"] as? [String: Any])
            var refusal: AppleDeviceStatus?
            if facts["ai_consent"] as? Bool != true {
                refusal = .sourceOff
            } else if facts["source"] as? String != "none" {
                refusal = GateScenario.uiState(facts["source_state"] as? String).gateStatus
            }
            let matches = refusal == nil
                ? vector["verdict"] as? String == "proceed"
                : vector["verdict"] as? String == "refuse" && vector["status"] as? String == refusal?.rawValue
            XCTAssertEqual(matches, fixture.accept, fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 14)
    }

    /// §5.2 over the core ledger: a refusal of a write whose same-write
    /// record exists (any state) answers `outcome_unknown`, never the
    /// "nothing saved" status and never the stored echo. The bridge's
    /// `recordedWriteRefusal` applies exactly this rule.
    func testRecordedWriteVectors() throws {
        let now = Date(timeIntervalSince1970: 1_796_954_000)
        let args = try Self.requestArgs("fixtures/request.reminders.create.json")
        let nothingSaved: Set<AppleDeviceStatus> = [.limitReached, .unavailable, .phoneNotOpen, .sourceOff, .needsPermission]
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.message == "vector.recorded-write" {
            let vector = try Pack.object(fixture.file)
            let facts = try XCTUnwrap(vector["facts"] as? [String: Any])
            let gateStatus = try XCTUnwrap(AppleDeviceStatus(rawValue: try XCTUnwrap(facts["gate_status"] as? String)))
            var ledger = AppleWriteLedger()
            let state = facts["record"] as? String ?? "absent"
            if state != "absent" {
                let recorded = (facts["same_write"] as? Bool ?? true) ? args : Self.changed(args)
                _ = ledger.begin(effectID: "effect", ownerEventID: "$owner", args: recorded, now: now)
                if state == "done" {
                    ledger.finish(effectID: "effect", outcome: AppleWriteOutcome(status: .ok, result: .object([:])), now: now)
                } else if state == "outcome_unknown" {
                    ledger.markOutcomeUnknown(effectID: "effect", now: now)
                }
            }
            var answer = gateStatus
            if facts["kind"] as? String == "write", nothingSaved.contains(gateStatus),
               let record = ledger.record(effectID: "effect"), record.ownerEventID == "$owner",
               record.operation == args.operation, record.argumentsDigest == AppleWriteLedger.argumentsDigest(args) {
                answer = .outcomeUnknown
            }
            XCTAssertEqual(answer.rawValue == (vector["status"] as? String), fixture.accept, fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 14)
    }

    /// `write_effect` over the core ledger: a step is legal only when the
    /// record is in its `from` state, the ledger applies the event (the
    /// record changes) and lands in `to`.
    func testWriteEffectMachineAgreesWithTheCoreLedger() throws {
        let args = try Self.requestArgs("fixtures/request.reminders.create.json")
        var checked = 0
        for fixture in try Pack.fixtures() where fixture.machine == "write_effect" {
            let steps = try XCTUnwrap(try Pack.object(fixture.file)["steps"] as? [[String: String]])
            var ledger = AppleWriteLedger()
            var clock = Date(timeIntervalSince1970: 1_796_954_000)
            XCTAssertEqual(ledger.begin(effectID: "effect", ownerEventID: "$owner", args: args, now: clock), .proceed)
            var legal = true
            for step in steps {
                clock = clock.addingTimeInterval(1)
                let before = ledger.record(effectID: "effect")
                guard before?.state.rawValue == step["from"] else { legal = false; break }
                switch step["event"] {
                case "saved":
                    ledger.finish(effectID: "effect", outcome: AppleWriteOutcome(status: .ok, result: .object([:])), now: clock)
                case "not_saved":
                    ledger.finish(effectID: "effect", outcome: AppleWriteOutcome(status: .cancelled), now: clock)
                case "save_threw": ledger.markOutcomeUnknown(effectID: "effect", now: clock)
                case "launch_found_pending": ledger.markInFlightAsOutcomeUnknown()
                default: _ = ledger.begin(effectID: "effect", ownerEventID: "$owner", args: args, now: clock)
                }
                let after = ledger.record(effectID: "effect")
                guard after != before, after?.state.rawValue == step["to"] else { legal = false; break }
            }
            XCTAssertEqual(legal, fixture.accept, fixture.file)
            checked += 1
        }
        XCTAssertEqual(checked, 8)
    }

    // MARK: Helpers

    private static func statedVerdict(_ vector: [String: Any]) -> String {
        let verdict = vector["verdict"] as? String ?? ""
        return verdict == "respond" ? "respond:\(vector["status"] as? String ?? "")" : verdict
    }

    private static func requestArgs(_ file: String) throws -> AppleDeviceArgs {
        try AppleDeviceRequest.parse(try Pack.compactText(file)).args
    }

    /// The same operation with different arguments.
    private static func changed(_ args: AppleDeviceArgs) -> AppleDeviceArgs {
        switch args {
        case var .remindersCreate(value):
            value.title += " (changed)"
            return .remindersCreate(value)
        case let .remindersComplete(id, flag):
            return .remindersComplete(reminderID: id + "-changed", externalContentReadInTurn: flag)
        default:
            return args
        }
    }

    private static func sameJSON(_ lhs: String, _ rhs: String) throws -> Bool {
        let left = try JSONSerialization.jsonObject(with: Data(lhs.utf8)) as? NSDictionary
        let right = try JSONSerialization.jsonObject(with: Data(rhs.utf8)) as? NSDictionary
        return left != nil && left == right
    }

    private static func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

// MARK: - The gate scenario of one `vector.gate` fact set

private struct GateScenario {
    static let sender = "@assistant:atum.example"
    static let device = "ASSISTANTDEVICE"

    let facts: [String: Any]

    init(facts: [String: Any]) {
        self.facts = facts
    }

    private func flag(_ key: String) -> Bool { facts[key] as? Bool ?? false }
    private func integer(_ key: String) -> Int64? { (facts[key] as? NSNumber)?.int64Value }

    static func shield(_ value: String?) -> AppleShieldRedFlag? {
        switch value {
        case "red_unknown_device": .unknownDevice
        case "red_mismatched_sender": .mismatchedSender
        default: nil
        }
    }

    static func uiState(_ value: String?) -> AppleSourceUIState {
        switch value {
        case "ready": .on
        case "limited": .limited
        case "needs_permission": .needsPermission
        case "restricted": .restricted
        default: .off
        }
    }

    func run() throws -> String {
        let source = AppleSource(rawValue: facts["source"] as? String ?? "")
        let file = switch source {
        case .calendar?: "fixtures/request.calendar.events.json"
        case .reminders?: "fixtures/request.reminders.list.json"
        case .contacts?: "fixtures/request.contacts.search.json"
        case nil: "fixtures/request.status.json"
        }
        let request = try AppleDeviceRequest.parse(try Pack.compactText(file))
        let content = flag("parses") ? try Pack.compactText(file) : #"{"v":1,"op":"notes.search"}"#
        let expiresAt = Double(request.expiresAtMillis)
        let now = Date(timeIntervalSince1970: (expiresAt - Double(integer("expires_in_ms") ?? 0)) / 1_000)

        var gate = AppleDeviceGate()
        var turnEnds = now.addingTimeInterval(OwnSendLog.window)
        if let age = integer("own_send_age_ms") {
            let sentAt = now.addingTimeInterval(-Double(age) / 1_000)
            turnEnds = sentAt.addingTimeInterval(OwnSendLog.window)
            gate.ownSends.record(ownerEventID: request.ownerEventID, roomID: request.roomID, assistantID: Self.sender,
                                 nonce: flag("nonce_matches") ? request.nonce : String(repeating: "0", count: 64),
                                 sentAt: sentAt)
        }
        if flag("id_seen") {
            _ = gate.replay.admit(requestID: request.id, ownerEventID: request.ownerEventID, turnExpiresAt: turnEnds, now: now)
        }
        let served = Int(integer("served_for_owner_event") ?? 0)
        var index = 0
        while gate.replay.servedCount(ownerEventID: request.ownerEventID) < served {
            index += 1
            _ = gate.replay.admit(requestID: "served-\(index)", ownerEventID: request.ownerEventID, turnExpiresAt: turnEnds,
                                  now: now)
        }

        let transport = AppleDeviceTransportFacts(
            isEncrypted: flag("encrypted"), attestedSenderID: Self.sender,
            senderDeviceID: flag("sender_device_present") ? Self.device : nil,
            shieldRedFlag: Self.shield(facts["shield_strict"] as? String))
        var sources: [AppleSource: AppleSourceUIState] = Dictionary(uniqueKeysWithValues: AppleSource.allCases.map { ($0, .on) })
        if let source { sources[source] = Self.uiState(facts["source_state"] as? String) }
        let context = AppleDeviceContextFacts(
            ownAssistantIDs: flag("sender_in_own_assistants") ? [Self.sender] : ["@stranger:atum.example"],
            provenRoomAssistantID: flag("room_proven_for_sender") ? Self.sender : "@stranger:atum.example",
            now: now, sceneIsActive: flag("scene_active"), sessionIsCurrent: flag("session_current"),
            sources: sources, aiConsentGranted: flag("ai_consent"))
        return switch gate.evaluate(content: content, transport: transport, context: context) {
        case .drop: "drop"
        case let .respond(_, status): "respond:\(status.rawValue)"
        case .execute: "execute"
        }
    }
}

// MARK: - The vendored pack

private enum Pack {
    struct Fixture {
        var file: String
        var message: String?
        var machine: String?
        var accept: Bool
    }

    static func root() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "apple-device-v1", withExtension: nil, subdirectory: "Fixtures"))
    }

    /// A pack file's exact bytes; `contract.json` is stored as base64.
    static func data(_ name: String) throws -> Data {
        if name == "contract.json" {
            let text = try Data(contentsOf: root().appendingPathComponent("contract.json.base64"))
            return try XCTUnwrap(Data(base64Encoded: text, options: .ignoreUnknownCharacters))
        }
        return try Data(contentsOf: root().appendingPathComponent(name))
    }

    static func contract() throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data("contract.json")) as? [String: Any])
    }

    static func fixtures() throws -> [Fixture] {
        try XCTUnwrap(try contract()["fixtures"] as? [[String: Any]]).map {
            Fixture(file: try XCTUnwrap($0["file"] as? String), message: $0["message"] as? String,
                    machine: $0["machine"] as? String, accept: $0["expect"] as? String == "accept")
        }
    }

    static func json(_ file: String) throws -> Any {
        try JSONSerialization.jsonObject(with: data(file), options: [.fragmentsAllowed])
    }

    static func object(_ file: String) throws -> [String: Any] {
        try XCTUnwrap(try json(file) as? [String: Any])
    }

    /// The wire form: compact, sorted keys, unescaped slashes (README §2).
    static func compactText(_ file: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: try json(file),
                                                    options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
}

// MARK: - The pack's generic checker, in Swift

/// A port of the pack checkers' rules (`spec/_tools/contract_pack.{py,mjs}`
/// semantics as documented in the pack README): `ref`, `anyOf`, `const`,
/// `enum`, the five types with `min`/`max` (code points for strings),
/// full-match `pattern`, real instants and dates, closed objects,
/// `minProperties`, `unique` arrays, `maxEncodedBytes` over the compact
/// sorted-key UTF-8 form, refused names per direction at any depth, the
/// pack invariants, and legal state-machine sequences.
private struct ContractChecker {
    let contract: [String: Any]
    let types: [String: Any]

    init(contract: [String: Any]) throws {
        self.contract = contract
        types = try XCTUnwrap(contract["types"] as? [String: Any])
    }

    func accepts(_ message: String, _ value: Any) -> Bool {
        guard let messages = contract["messages"] as? [String: Any],
              let entry = messages[message] as? [String: Any],
              let schema = entry["schema"] as? [String: Any],
              let direction = entry["direction"] as? String,
              let directions = contract["directions"] as? [String: Any],
              let rules = directions[direction] as? [String: Any],
              let forbidden = rules["forbidden_fields"] as? [String] else { return false }
        guard valid(schema, value) else { return false }
        guard Set(forbidden).isDisjoint(with: Self.keys(value)) else { return false }
        return invariantsHold(message, value)
    }

    func machineAccepts(_ name: String, _ value: Any) -> Bool {
        guard let machines = contract["state_machines"] as? [String: Any],
              let machine = machines[name] as? [String: Any],
              let initial = machine["initial"] as? [String], let terminal = machine["terminal"] as? [String],
              let transitions = machine["transitions"] as? [[String]],
              let steps = (value as? [String: Any])?["steps"] as? [[String: String]],
              let first = steps.first?["from"], initial.contains(first) else { return false }
        let legal = Set(transitions)
        var current = first
        for step in steps {
            guard let from = step["from"], let to = step["to"], let event = step["event"], from == current,
                  !terminal.contains(current), legal.contains([from, to, event]) else { return false }
            current = to
        }
        return terminal.contains(current)
    }

    // MARK: Schema

    private func valid(_ schema: [String: Any], _ value: Any) -> Bool {
        if let name = schema["ref"] as? String {
            guard let target = types[name] as? [String: Any], valid(target, value) else { return false }
            if name == "instant" { return Self.realInstant(value as? String ?? "") }
            if name == "date" { return AppleLocalDate(wire: value as? String ?? "") != nil }
            return true
        }
        if let options = schema["anyOf"] as? [[String: Any]], !options.contains(where: { valid($0, value) }) { return false }
        if let constant = schema["const"] {
            if Self.isBool(constant) {
                guard Self.isBool(value), (value as? Bool) == (constant as? Bool) else { return false }
            } else if let text = constant as? String {
                guard (value as? String) == text else { return false }
            } else if let number = Self.integer(constant) {
                guard Self.integer(value) == number else { return false }
            } else { return false }
        }
        if let choices = schema["enum"] as? [String] {
            guard let text = value as? String, choices.contains(text) else { return false }
        }
        switch schema["type"] as? String {
        case "null"?: return value is NSNull
        case "boolean"?: return Self.isBool(value)
        case "integer"?:
            guard let number = Self.integer(value) else { return false }
            return bounds(schema, number)
        case "string"?:
            guard let text = value as? String, bounds(schema, Int64(text.unicodeScalars.count)) else { return false }
            if let pattern = schema["pattern"] as? String { return Self.fullMatch(pattern, text) }
            return true
        case "array"?:
            guard let items = value as? [Any], bounds(schema, Int64(items.count)) else { return false }
            if schema["unique"] as? Bool == true, Set(items.map(Self.canonical)).count != items.count { return false }
            guard let item = schema["items"] as? [String: Any] else { return true }
            return items.allSatisfy { valid(item, $0) }
        case "object"?:
            guard let object = value as? [String: Any] else { return false }
            let required = schema["required"] as? [String: Any] ?? [:]
            let optional = schema["optional"] as? [String: Any] ?? [:]
            guard required.keys.allSatisfy({ object[$0] != nil }) else { return false }
            for (key, field) in object {
                if let rule = (required[key] ?? optional[key]) as? [String: Any] {
                    guard valid(rule, field) else { return false }
                } else if schema["additional"] as? Bool == false {
                    return false
                }
            }
            if let least = schema["minProperties"] as? Int, object.count < least { return false }
            if let cap = schema["maxEncodedBytes"] as? Int, Self.canonical(object).utf8.count > cap { return false }
            return true
        default:
            return true
        }
    }

    private func bounds(_ schema: [String: Any], _ value: Int64) -> Bool {
        if let least = (schema["min"] as? NSNumber)?.int64Value, value < least { return false }
        if let most = (schema["max"] as? NSNumber)?.int64Value, value > most { return false }
        return true
    }

    // MARK: Invariants

    private func invariantsHold(_ message: String, _ value: Any) -> Bool {
        for invariant in contract["invariants"] as? [[String: Any]] ?? [] where invariant["message"] as? String == message {
            guard let when = invariant["when"] as? [String: Any], let whenPath = when["path"] as? String,
                  let current = Self.lookup(value, whenPath), let equals = when["equals"],
                  Self.canonical(current) == Self.canonical(equals) else { continue }
            guard let left = Self.lookup(value, invariant["left"] as? String ?? ""),
                  let right = Self.lookup(value, invariant["right"] as? String ?? "") else { return false }
            let same = Self.canonical(left) == Self.canonical(right)
            if invariant["op"] as? String == "same", !same { return false }
            if invariant["op"] as? String == "not_same", same { return false }
        }
        return true
    }

    // MARK: Values

    private static func lookup(_ value: Any, _ path: String) -> Any? {
        var current: Any? = value
        for part in path.split(separator: ".") {
            current = (current as? [String: Any])?[String(part)]
        }
        return current
    }

    private static func keys(_ value: Any) -> Set<String> {
        if let object = value as? [String: Any] {
            return object.reduce(into: Set(object.keys)) { $0.formUnion(keys($1.value)) }
        }
        if let array = value as? [Any] { return array.reduce(into: Set<String>()) { $0.formUnion(keys($1)) } }
        return []
    }

    static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func integer(_ value: Any) -> Int64? {
        guard let number = value as? NSNumber, !isBool(number), !CFNumberIsFloatType(number) else { return nil }
        return number.int64Value
    }

    static func canonical(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value,
                                                     options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func fullMatch(_ pattern: String, _ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: "\\A(?:\(pattern))\\z") else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The instant pattern bounds the clock fields; the calendar day must exist.
    static func realInstant(_ text: String) -> Bool {
        AppleLocalDate(wire: String(text.prefix(10))) != nil && AppleWireTime.instant(text) != nil
    }
}
