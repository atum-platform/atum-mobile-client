import Foundation
import XCTest
@testable import AtumNativeAPI

/// `atum.work-route/1.5` (atum-platform PR #992, `spec/work-route/v1.5`): the
/// Mac the owner names rides the Work selection behind
/// `x-atum-work-selection-device: 1`, and the plan eligibility read carries
/// each plan's ranked `machines`. Design `mac-choice-1203` §1.3, §3.1.
@available(macOS 14.0, *)
@MainActor final class WorkMacChoiceTests: XCTestCase {
    private let agent = try! NativeID("7ad4a8b3-58fa-40b9-9f68-d595bbff618e")
    private let mini = try! NativeID("00000000-0000-4000-8000-0000000000d1")
    private let laptop = try! NativeID("00000000-0000-4000-8000-0000000000d2")
    private let pick = WorkModelSelection(plan: .claude, model: "claude-opus-5-5")!

    // MARK: Selection encode / decode

    func testReadKeepsTheNamedMacAndAbsentMeansAutomatic() throws {
        let named = try decode("""
            {"revision":5,"selection":{"provider":"atum-work","plan":"claude","model":"claude-opus-5-5",
            "deviceServiceId":"\(mini.rawValue)"}}
            """)
        XCTAssertEqual(named.selection, pick)
        XCTAssertEqual(named.deviceServiceID, mini)
        XCTAssertEqual(named.mac, .mac(mini))

        let automatic = try decode(#"{"revision":5,"selection":{"provider":"atum-work","plan":"claude","model":"claude-opus-5-5"}}"#)
        XCTAssertNil(automatic.deviceServiceID)
        XCTAssertEqual(automatic.mac, .automatic)

        let cleared = try decode(#"{"revision":6,"selection":null}"#)
        XCTAssertNil(cleared.deviceServiceID)
    }

    func testAMalformedMacIsRefusedNotTreatedAsAutomatic() {
        for device in [#"null"#, #""MAC-MINI""#, #"7"#, #""00000000-0000-4000-8000-0000000000D1""#] {
            let body = """
                {"revision":5,"selection":{"provider":"atum-work","plan":"claude","model":"claude-opus-5-5",
                "deviceServiceId":\(device)}}
                """
            XCTAssertThrowsError(try decode(body), device)
        }
    }

    func testTheWriteOmitsKeepsNullsAutomaticAndNamesAMac() throws {
        let keep = try body(WorkModelSelectionWriteRequest(agentPrincipal: agent, expectedRevision: 3,
                                                           selection: pick))
        XCTAssertEqual(keep, [
            "operation": "work_selection_set", "agentPrincipal": agent.rawValue, "expectedRevision": 3,
            "selection": ["provider": "atum-work", "plan": "claude", "model": "claude-opus-5-5"]
        ] as NSDictionary)

        let automatic = try body(WorkModelSelectionWriteRequest(agentPrincipal: agent, expectedRevision: 3,
                                                                selection: pick, mac: .automatic))
        let automaticSelection = try XCTUnwrap(automatic["selection"] as? [String: Any])
        XCTAssertTrue(automaticSelection["deviceServiceId"] is NSNull)
        XCTAssertEqual(Set(automaticSelection.keys), ["provider", "plan", "model", "deviceServiceId"])

        let effort = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        let named = try body(WorkModelSelectionWriteRequest(agentPrincipal: agent, expectedRevision: 3,
                                                            selection: effort, mac: .mac(laptop)))
        XCTAssertEqual(named["selection"] as? NSDictionary, [
            "provider": "atum-work", "plan": "claude", "model": "claude-opus-5-5", "effort": "high",
            "deviceServiceId": laptop.rawValue
        ] as NSDictionary)
    }

    func testTheReplyMustAnswerTheMacTheWriteNamed() throws {
        let stored = try reply(#"{"revision":4,"provider":"atum-work","plan":"claude","model":"claude-opus-5-5","deviceServiceId":"\#(mini.rawValue)"}"#)
        let bare = try reply(#"{"revision":4,"provider":"atum-work","plan":"claude","model":"claude-opus-5-5"}"#)
        func write(_ mac: WorkMacChoice?) -> WorkModelSelectionWriteRequest {
            .init(agentPrincipal: agent, expectedRevision: 3, selection: pick, mac: mac)
        }
        // A model pick keeps whatever Mac the server kept.
        XCTAssertTrue(stored.answers(write(nil)))
        XCTAssertTrue(bare.answers(write(nil)))
        XCTAssertEqual(stored.snapshot.deviceServiceID, mini)
        XCTAssertTrue(stored.answers(write(.mac(mini))))
        XCTAssertFalse(stored.answers(write(.mac(laptop))))
        XCTAssertFalse(stored.answers(write(.automatic)))
        XCTAssertTrue(bare.answers(write(.automatic)))
        XCTAssertFalse(bare.answers(write(.mac(mini))))
    }

    // MARK: Ranked machines on the eligibility read

    func testEligibilityCarriesRankedMachinesOnlyWhenSent() throws {
        let ranked = try eligibility(machines: [mini, laptop])
        XCTAssertEqual(ranked.plans.first?.machines, [mini, laptop])
        let older = try NativeAPI.decode(WorkPlanEligibilitySnapshot.self, from: Data(#"""
            {"plans":[{"plan":"claude","status":"selectable","models":[{"id":"claude-opus-5-5","displayName":"Claude Opus 5.5"}]}]}
            """#.utf8))
        XCTAssertNil(older.plans.first?.machines)

        XCTAssertThrowsError(try eligibility(machines: [mini, mini]))
        let many = try (0..<17).map { try NativeID(String(format: "00000000-0000-4000-8000-%012ld", $0)) }
        XCTAssertThrowsError(try eligibility(machines: many))
    }

    // MARK: The "Runs on" section

    func testRunsOnIsHiddenBelowTwoMacsOrWithoutARankedList() async {
        let one = picker(machines: [mini], facts: [fact(mini, "Mac mini", online: true)])
        await one.picker.reload()
        XCTAssertNil(one.picker.runsOn)
        XCTAssertEqual(one.picker.value?.planMachines[.claude]?.map(\.id), [mini], "Work rows still use the facts")

        let older = picker(machines: nil, facts: [])
        await older.picker.reload()
        XCTAssertNil(older.picker.runsOn)
    }

    func testRunsOnListsAutomaticFirstThenEachMacInPlatformOrder() async throws {
        let calls = picker(machines: [mini, laptop],
                           facts: [fact(laptop, "MacBook Pro", online: false), fact(mini, "Mac mini", online: true)])
        await calls.picker.reload()
        let runsOn = try XCTUnwrap(calls.picker.runsOn)
        XCTAssertEqual(runsOn.plan, .claude)
        XCTAssertEqual(runsOn.chosen, .automatic)
        XCTAssertEqual(runsOn.macs.map(\.id), [mini, laptop])
        XCTAssertEqual(runsOn.macs.map(\.asleep), [false, true])
        XCTAssertEqual(runsOn.macs.map(\.machine), [.macMini, .laptop])
        XCTAssertEqual(runsOn.now?.name, "Mac mini")
    }

    func testChoosingAnAsleepMacWritesItAndAutomaticWritesNull() async throws {
        let calls = picker(machines: [mini, laptop],
                           facts: [fact(mini, "Mac mini", online: true), fact(laptop, "MacBook Pro", online: false)])
        await calls.picker.reload()
        await calls.picker.chooseMac(.mac(laptop))
        XCTAssertEqual(calls.log.macWrites.map(\.mac), [.mac(laptop)])
        XCTAssertEqual(calls.log.macWrites.map(\.selection), [pick])
        XCTAssertEqual(calls.log.macWrites.map(\.revision), [2])
        XCTAssertEqual(calls.picker.runsOn?.chosen, .mac(laptop))
        XCTAssertEqual(calls.picker.value?.readySnapshot?.revision, 3)

        await calls.picker.chooseMac(.automatic)
        XCTAssertEqual(calls.log.macWrites.map(\.mac), [.mac(laptop), .automatic])
        XCTAssertEqual(calls.log.macWrites.last?.revision, 3)
        XCTAssertEqual(calls.picker.runsOn?.chosen, .automatic)
        XCTAssertTrue(calls.log.modelWrites.isEmpty, "a Mac choice never goes through the model-only write")
    }

    func testAMacOutsideTheRankedListIsNeverWritten() async throws {
        let calls = picker(machines: [mini, laptop], facts: [])
        await calls.picker.reload()
        let stranger = try NativeID("00000000-0000-4000-8000-0000000000ff")
        await calls.picker.chooseMac(.mac(stranger))
        await calls.picker.chooseMac(.automatic) // already Automatic
        XCTAssertTrue(calls.log.macWrites.isEmpty)
        // Facts not read yet: the ranked Macs still show, unnamed and asleep.
        XCTAssertEqual(calls.picker.runsOn?.macs.map(\.name), [nil, nil])
        XCTAssertEqual(calls.picker.runsOn?.macs.map(\.asleep), [true, true])
    }

    // MARK: Transport

    func testTheClientSendsTheDeviceHeaderOnReadsAndWrites() async throws {
        MacChoiceFixture.reset([
            .init(#"{"revision":2,"selection":{"provider":"atum-work","plan":"claude","model":"claude-opus-5-5","deviceServiceId":"\#(mini.rawValue)"}}"#),
            .init(#"{"plans":[{"plan":"claude","status":"selectable","models":[{"id":"claude-opus-5-5","displayName":"Claude Opus 5.5"}],"machines":["\#(mini.rawValue)","\#(laptop.rawValue)"]}]}"#),
            .init(#"{"revision":3,"provider":"atum-work","plan":"claude","model":"claude-opus-5-5"}"#),
        ])
        let client = NativeDomainClient(testAuthorization: { _ in "owner-fixture" },
                                        protocolClasses: [MacChoiceFixture.self])
        let read = try await client.workSelection(agentPrincipal: agent)
        XCTAssertEqual(read.deviceServiceID, mini)
        let plans = try await client.workPlanEligibility(agentPrincipal: agent)
        XCTAssertEqual(plans.plans.first?.machines, [mini, laptop])
        let result = try await client.setWorkSelection(agentPrincipal: agent, selection: pick, mac: .automatic,
                                                       expectedRevision: 2, isCurrent: { true })
        XCTAssertEqual(result, .saved(.init(revision: 3, selection: pick)))

        let requests = MacChoiceFixture.requests
        XCTAssertEqual(requests.map(\.deviceHeader), ["1", "1", "1"])
        XCTAssertEqual(requests.map(\.effortHeader), ["1", nil, nil])
        let selection = try XCTUnwrap(requests.last?.body?["selection"] as? [String: Any])
        XCTAssertTrue(selection["deviceServiceId"] is NSNull)
    }

    // MARK: Helpers

    private func decode(_ body: String) throws -> WorkModelSelectionSnapshot {
        try NativeAPI.decode(WorkModelSelectionSnapshot.self, from: Data(body.utf8))
    }

    private func reply(_ body: String) throws -> WorkModelSelectionWriteReply {
        try NativeAPI.decode(WorkModelSelectionWriteReply.self, from: Data(body.utf8))
    }

    private func body(_ request: WorkModelSelectionWriteRequest) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary)
    }

    private func eligibility(machines: [NativeID]?) throws -> WorkPlanEligibilitySnapshot {
        var row: [String: Any] = ["plan": "claude", "status": "selectable",
                                  "models": [["id": "claude-opus-5-5", "displayName": "Claude Opus 5.5"]]]
        if let machines { row["machines"] = machines.map(\.rawValue) }
        let data = try JSONSerialization.data(withJSONObject: ["plans": [row]])
        return try NativeAPI.decode(WorkPlanEligibilitySnapshot.self, from: data)
    }

    private func fact(_ id: NativeID, _ name: String, online: Bool) -> WorkPlanMachine {
        .init(id: id, plan: .claude, name: name, online: online, models: nil)
    }

    private final class Log {
        struct MacWrite { let selection: WorkModelSelection; let mac: WorkMacChoice; let revision: Int64 }
        var macWrites: [MacWrite] = []
        var modelWrites: [WorkModelSelection] = []
        var revision: Int64 = 2
        var device: NativeID?
    }

    private func picker(machines: [NativeID]?, facts: [WorkPlanMachine])
        -> (picker: PhoneModelPickerWorkSelection, log: Log) {
        let log = Log()
        let plans = try! eligibility(machines: machines)
        let pick = self.pick
        let picker = PhoneModelPickerWorkSelection(
            agentPrincipal: agent,
            readSelection: { _ in .init(revision: log.revision, selection: pick, deviceServiceID: log.device) },
            readEligibility: { _ in plans },
            writeSelection: { selection, _, _ in
                log.modelWrites.append(selection)
                return .conflict
            },
            writeMac: { selection, mac, revision, _ in
                log.macWrites.append(.init(selection: selection, mac: mac, revision: revision))
                log.revision = revision + 1
                log.device = mac.deviceServiceID
                return .saved(.init(revision: log.revision, selection: selection, deviceServiceID: log.device))
            },
            readMachines: { plan, _ in facts.filter { $0.plan == plan } },
            isCurrent: { true })
        return (picker, log)
    }
}

private final class MacChoiceFixture: URLProtocol, @unchecked Sendable {
    struct Reply {
        let body: Data
        init(_ body: String) { self.body = Data(body.utf8) }
    }

    struct Request {
        let deviceHeader: String?
        let effortHeader: String?
        let body: [String: Any]?
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var replies: [Reply] = []
    private nonisolated(unsafe) static var observed: [Request] = []
    static var requests: [Request] { lock.withLock { observed } }

    static func reset(_ replies: [Reply]) {
        lock.withLock {
            observed = []
            self.replies = replies
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let seen = Request(deviceHeader: request.value(forHTTPHeaderField: "X-Atum-Work-Selection-Device"),
                           effortHeader: request.value(forHTTPHeaderField: "X-Atum-Work-Selection-Effort"),
                           body: requestBody())
        let reply: Reply? = Self.lock.withLock {
            Self.observed.append(seen)
            return Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        }
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private func requestBody() -> [String: Any]? {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&bytes, maxLength: bytes.count)
                guard count > 0 else { break }
                data.append(bytes, count: count)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
