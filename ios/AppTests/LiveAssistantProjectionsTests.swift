import Foundation
import os
import XCTest
@testable import AtumMobile
@testable import AtumNativeAPI

@MainActor final class LiveAssistantProjectionsTests: XCTestCase {
    func testUnsignedAppDoesNotExposeAssistantProjections() async {
        let model = LiveAppModel(domainClient: makeClient(token: "fixture-owner"))
        await model.loadAssistantPlace(roomID: "!missing:example.com")
        XCTAssertNil(model.assistantPlace(roomID: "!missing:example.com"))
    }

    func testPlaceCombinesOwnerWorkSelectionAndMacsAndMakesZeroAssistantPetCalls() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let projections = LiveAssistantProjections()
        let client = makeClient(token: "fixture-owner")
        let current: NativeDispatchGate = { true }
        XCTAssertNil(projections.place(for: assistant))
        await projections.loadPlace(for: assistant, client: client, accountID: "@owner:example.com", isCurrent: current)
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "MacBook Air", machine: .laptop, online: true))
        await projections.loadPlace(for: assistant, client: client, accountID: "@owner:example.com", isCurrent: current)

        let requests = AssistantProjectionProtocol.requests
        XCTAssertEqual(requests.map(\.operation), ["owner", "work_selection_read", "work_subscription_read"])
        XCTAssertTrue(requests.allSatisfy { $0.operation != "pet" && $0.operation != "pets" })
        XCTAssertTrue(requests.allSatisfy { !$0.path.hasSuffix("/pet") && !$0.path.hasSuffix("/pets") })
        XCTAssertTrue(requests.allSatisfy { $0.authorization == "Bearer fixture-owner" })
        XCTAssertEqual(requests.first(where: { $0.operation == "work_subscription_read" })?.provider, "codex")
        projections.retire()
        XCTAssertNil(projections.place(for: assistant))
    }

    func testAConfirmedCloudPickReplacesWorkEvenWhenItsReadStillLags() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let projections = LiveAssistantProjections()
        let client = makeClient(token: "fixture-owner")
        let current: NativeDispatchGate = { true }
        let owner = "@owner:example.com"
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current)
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "MacBook Air", machine: .laptop, online: true))
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current,
                                    update: .work(.init(revision: 2, selection: nil)))
        XCTAssertEqual(projections.place(for: assistant), .cloud)
        XCTAssertEqual(AssistantProjectionProtocol.requests.map(\.operation).last, "owner")
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current, refresh: true)
        XCTAssertEqual(projections.place(for: assistant), .cloud)
    }

    func testACommittedMoveReplacesThePreviousExecutorWithTheMacHome() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let projections = LiveAssistantProjections()
        let client = makeClient(token: "move-owner")
        let current: NativeDispatchGate = { true }
        let owner = "@owner:example.com"
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current)
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "MacBook Air", machine: .laptop, online: true))
        let move = try NativeAPI.decode(AgentHomeMoveProgress.self, from: Data("""
        {"profile":"atum.agent-home/2.4","ownerUserId":"\(owner)","agentPrincipal":"\(assistant.principal.rawValue)",
         "moveId":"00000000-0000-4000-8000-303617b97302","sequence":5,"source":{"kind":"cloud"},
         "target":\(AssistantProjectionProtocol.macHome),"updatedAtPlatform":1800000000000,"state":"ready",
         "baseMoveStatus":"committed","reason":null,"authoritativeHome":\(AssistantProjectionProtocol.macHome),
         "servingSigner":"mac_executor","modelApplication":"pending_next_turn","conversationOverridesCleared":true}
        """.utf8))
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current,
                                    update: .moved(move))
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "Mac mini", machine: .macMini, online: true))
        XCTAssertEqual(AssistantProjectionProtocol.requests.map(\.operation).last, "owner")
    }

    func testFailedFirstPlaceReadRemainsEligibleForForegroundRefresh() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let projections = LiveAssistantProjections()
        let client = makeClient(token: "retry-owner")
        let current: NativeDispatchGate = { true }
        let owner = "@owner:example.com"
        XCTAssertFalse(projections.didRequestPlace(for: assistant))
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current)
        XCTAssertNil(projections.place(for: assistant))
        XCTAssertTrue(projections.didRequestPlace(for: assistant))
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current, refresh: true)
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "MacBook Air", machine: .laptop, online: true))
    }

    func testTransientForegroundRefreshFailurePreservesLastKnownGoodMacBookPlaceAndTruthfullyAdoptsRealChange() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let projections = LiveAssistantProjections()
        let client = makeClient(token: "flaky-refresh")
        let current: NativeDispatchGate = { true }
        let owner = "@owner:example.com"

        // First read resolves MacBook Air.
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current)
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "MacBook Air", machine: .laptop, online: true))

        // Foreground refresh hits transient 503: last-known-good MacBook icon stays visible.
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current, refresh: true)
        XCTAssertEqual(projections.place(for: assistant), .mac(name: "MacBook Air", machine: .laptop, online: true))

        // Next authoritative refresh reports a real Mac -> Cloud transition: updates truthfully.
        await projections.loadPlace(for: assistant, client: client, accountID: owner, isCurrent: current, refresh: true)
        XCTAssertEqual(projections.place(for: assistant), .cloud)
    }

    func testColdLaunchHydratesPersistedMacBookGlyphAndStillRevalidatesTruthfully() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = NativeDisplaySnapshots.Scope(matrixUserID: "@owner:example.com", installationID: UUID())
        let snapshots = NativeDisplaySnapshots(root: root)
        let generation = snapshots.activate(scope)
        let displayRow = try XCTUnwrap(NativeDisplayAssistant(assistant))
        snapshots.saveRoster(.init(value: [displayRow], observedAt: Date()), in: generation)
        snapshots.setPlace(.init(value: .macLaptop, observedAt: Date()), for: displayRow.identity, in: generation)

        // Fresh cold-launch projections instance hydrates MacBook glyph synchronously on Frame 0.
        let cold = LiveAssistantProjections()
        cold.bindDisplayCache(snapshots, generation: generation)
        XCTAssertEqual(cold.place(forKey: displayRow.identity), .mac(name: nil, machine: .laptop, online: nil))
        XCTAssertEqual(cold.place(for: assistant), .mac(name: nil, machine: .laptop, online: nil))

        // Live read still executes (disk SWR never suppresses authoritative revalidation) and adopts real Cloud state.
        let client = makeClient(token: "cloud-owner")
        await cold.loadPlace(for: assistant, client: client, accountID: "@owner:example.com", isCurrent: { true })
        XCTAssertEqual(cold.place(for: assistant), .cloud)
        XCTAssertEqual(cold.cachedPlace(for: displayRow.identity)?.value, .cloud)
        await cold.loadPlace(for: assistant, client: makeClient(token: "withdrawn"),
                             accountID: "@owner:example.com", isCurrent: { true }, refresh: true)
        XCTAssertNil(cold.place(for: assistant))
        XCTAssertNil(snapshots.place(for: displayRow.identity, in: generation))
    }

    func testDiskOnlyPlaceCannotReappearAfterRemovalOrRetirement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshots = NativeDisplaySnapshots(root: root)
        let generation = snapshots.activate(.init(matrixUserID: "@owner:example.com", installationID: UUID()))
        let row = try XCTUnwrap(NativeDisplayAssistant(agent()))
        snapshots.saveRoster(.init(value: [row], observedAt: Date()), in: generation)
        let projections = LiveAssistantProjections()
        for retiring in [false, true] {
            snapshots.setPlace(.init(value: .macMini, observedAt: Date()), for: row.identity, in: generation)
            projections.bindDisplayCache(snapshots, generation: generation)
            XCTAssertNotNil(projections.place(forKey: row.identity))
            if retiring {
                projections.retire()
            } else {
                projections.reconcileAssistants([])
                XCTAssertNil(snapshots.place(for: row.identity, in: generation))
            }
            XCTAssertNil(projections.place(forKey: row.identity))
            projections.retire()
        }
    }

    private func makeClient(token: String) -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in token }, protocolClasses: [AssistantProjectionProtocol.self])
    }

    private func agent() throws -> AgentsResponse.Agent {
        try NativeAPI.decode(AgentsResponse.Agent.self, from: Data("""
        {"id":"4a7a6b2d-9b1c-41f5-8e3a-5a2f8ea32d06","identity_id":null,
         "principal":"\(AssistantProjectionProtocol.principal)","display_name":"Fixture","slug":null,
         "avatar_url":null,"is_default":true,"lifecycle_revision":1,"identity_revision":1,
         "definition_revision":1,"status":"active","answering":"cloud","matrixUser":"@agent:example.com"}
        """.utf8))
    }
}

private final class AssistantProjectionProtocol: URLProtocol, @unchecked Sendable {
    struct Read: Sendable {
        let operation: String
        let path: String
        let authorization: String?
        let provider: String?
    }

    static let principal = "550a5b7a-acdc-4a31-89c8-33af4d6cf12e"
    private static let homeDevice = "00000000-0000-4000-8000-b454f82c5857"
    static let macHome = """
    {"kind":"mac","deviceServiceId":"\(homeDevice)"}
    """
    private static let captured = OSAllocatedUnfairLock(initialState: [Read]())

    static var requests: [Read] { captured.withLock { $0 } }
    static func reset() { captured.withLock { $0.removeAll() } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let fields = requestFields()
        let operation = fields["operation"] ?? url.lastPathComponent
        let token = request.value(forHTTPHeaderField: "Authorization")
        let operationCount = Self.captured.withLock { reads in
            reads.append(Read(operation: operation, path: url.path, authorization: token, provider: fields["provider"]))
            return reads.filter { $0.operation == operation }.count
        }

        let response: (status: Int, body: String)
        switch operation {
        case "work_selection_read" where token == "Bearer retry-owner" && operationCount == 1:
            response = (503, "{}")
        case "work_selection_read" where token == "Bearer flaky-refresh" && operationCount == 2:
            response = (503, "{}")
        case "work_selection_read" where token == "Bearer flaky-refresh" && operationCount >= 3:
            response = (200, #"{"revision":2,"selection":null}"#)
        case "work_selection_read" where token == "Bearer cloud-owner":
            response = (200, #"{"revision":2,"selection":null}"#)
        case "work_selection_read":
            response = (200, #"{"revision":1,"selection":{"provider":"atum-work","plan":"codex","model":"fixture-model"}}"#)
        case "owner" where token == "Bearer withdrawn":
            response = (403, #"{"error":"matrix_403"}"#)
        case "owner":
            let location = token == "Bearer move-owner" && operationCount > 1
                ? Self.macHome : #"{"kind":"cloud"}"#
            response = (200, """
                {"profile":"atum.agent-home/2.4","ownerUserId":"@owner:example.com","agentPrincipal":"\(Self.principal)",
                 "meta":{"requestId":"00000000-0000-4000-8000-f1d11edf5c5c","commandId":"00000000-0000-4000-8000-fbfe405ca65f",
                  "signer":"platform_controller","signerKeyId":"\(String(repeating: "A", count: 43))","sequence":12,
                  "issuedAt":1800000000000,"expiresAt":1800000015000,"nonce":"\(String(repeating: "C", count: 43))",
                  "signature":"\(String(repeating: "B", count: 86))"},
                 "placement":{"ownerUserId":"@owner:example.com","agentPrincipal":"\(Self.principal)",
                  "homeId":"00000000-0000-4000-8000-e8d95748107a","location":\(location),"homeEpoch":4,"activeMove":null},
                 "currentHomeReachability":{"state":"reachable","lastSeenAtPlatform":1800000000000},
                 "eligibleDevices":[{"deviceServiceId":"\(Self.homeDevice)","displayName":"Mac mini","eligibility":"ready"}],
                 "moveCapability":{"state":"available","profile":"atum.agent-home/2.4"},"observedAtPlatform":1800000000000}
                """)
        case "work_subscription_read":
            response = (200, """
                {"consent":{"provider":"codex","state":"off","devices":[]},"facts":[
                 {"deviceServiceId":"d143b735-587c-4b3d-a3cd-fd842e92ed40","provider":"codex",
                  "status":"connected","displayName":"MacBook Air","models":[{"id":"fixture-model"}]},
                 {"deviceServiceId":"d143b735-587c-4b3d-a3cd-fd842e92ed41","provider":"codex",
                  "status":"connected","displayName":"Mac mini","models":[{"id":"different-model"}]}]}
                """)
        default:
            response = (404, "{}")
        }

        var headers = ["Content-Type": "application/json"]
        if operation == "owner", response.status == 200 {
            headers[AgentHomeContract.wireHeader] = AgentHomeContract.profile
        }
        guard let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: nil,
                                         headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestFields() -> [String: String] {
        if let body = request.httpBody {
            return (try? JSONDecoder().decode([String: String].self, from: body)) ?? [:]
        }
        guard let stream = request.httpBodyStream else { return [:] }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            body.append(contentsOf: buffer.prefix(count))
        }
        return (try? JSONDecoder().decode([String: String].self, from: body)) ?? [:]
    }
}
