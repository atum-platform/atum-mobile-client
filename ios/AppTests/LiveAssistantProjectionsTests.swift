import Foundation
import os
import XCTest
@testable import AtumMobile
@testable import AtumNativeAPI

@MainActor final class LiveAssistantProjectionsTests: XCTestCase {
    func testUnsignedAppDoesNotExposeAssistantProjections() async {
        let model = LiveAppModel(domainClient: makeClient(token: "fixture-owner"))
        XCTAssertNil(model.assistantPet(roomID: "!missing:example.com"))
        await model.loadAssistantPlace(roomID: "!missing:example.com")
        XCTAssertNil(model.assistantPlace(roomID: "!missing:example.com"))
    }

    func testPetReaderUsesTheAccountClientAndIsRetiredWhenTheScopeEnds() async throws {
        AssistantProjectionProtocol.reset()
        let assistant = try agent()
        let projections = LiveAssistantProjections()
        let client = makeClient(token: "first-owner")
        let reader = projections.pet(for: assistant, client: client, isCurrent: { true })
        XCTAssertTrue(projections.pet(for: assistant, client: client, isCurrent: { true }) === reader)
        await reader.refresh()
        XCTAssertEqual(reader.value?.companion?.id, .bundled(slug: "cookie"))

        projections.retire()
        XCTAssertNil(reader.value)
        let other = projections.pet(for: assistant, client: makeClient(token: "next-owner"), isCurrent: { true })
        XCTAssertFalse(other === reader)
        XCTAssertNil(other.value)
        await other.refresh()
        XCTAssertEqual(other.value?.companion?.id, .bundled(slug: "mochi"))
        XCTAssertEqual(AssistantProjectionProtocol.requests.map(\.operation), ["pet", "pet"])
        XCTAssertEqual(AssistantProjectionProtocol.requests.map(\.authorization), ["Bearer first-owner", "Bearer next-owner"])
    }

    func testPlaceCombinesOwnerWorkSelectionAndMacsAndSharesTheLoadedValue() async throws {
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
        XCTAssertEqual(Set(requests.map(\.operation)), ["owner", "work_selection_read", "work_plan_eligibility_read", "work_subscription_read"])
        XCTAssertEqual(requests.count, 4)
        XCTAssertTrue(requests.allSatisfy { $0.authorization == "Bearer fixture-owner" })
        XCTAssertEqual(requests.first(where: { $0.operation == "work_subscription_read" })?.provider, "codex")
        projections.retire()
        XCTAssertNil(projections.place(for: assistant))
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
        let authorization: String?
        let provider: String?
    }

    static let principal = "550a5b7a-acdc-4a31-89c8-33af4d6cf12e"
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
        Self.captured.withLock { $0.append(Read(operation: operation, authorization: token, provider: fields["provider"])) }

        let response: (status: Int, body: String)
        switch operation {
        case "pet":
            let slug = token == "Bearer first-owner" ? "cookie" : "mochi"
            response = (200, """
                {"agent":"\(Self.principal)","revision":1,
                 "pet":{"ref":{"kind":"bundled","slug":"\(slug)"},"enabled":true,"scale":1}}
                """)
        case "work_selection_read":
            response = (200, #"{"revision":1,"selection":{"provider":"atum-work","plan":"codex","model":"fixture-model"}}"#)
        case "work_plan_eligibility_read":
            response = (200, #"{"plans":[{"plan":"codex","status":"selectable","models":[{"id":"fixture-model","displayName":"Fixture"}]}]}"#)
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

        guard let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: nil,
                                         headerFields: ["Content-Type": "application/json"]) else {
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
