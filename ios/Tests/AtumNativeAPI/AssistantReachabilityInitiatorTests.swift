import Foundation
import XCTest
@testable import AtumChat
@testable import AtumNativeAPI

final class AssistantReachabilityInitiatorTests: XCTestCase {
    private let bobMXID = "@bob:chat.atumplatform.com"
    private let room1 = "!room01:chat.atumplatform.com"
    private let room2 = "!room02:chat.atumplatform.com"

    override func tearDown() {
        StubURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    @MainActor
    private func makeClient(
        authCounter: AuthCounter? = nil,
        onAuthenticationFailure: @escaping NativeDomainClient.AuthenticationFailureObserver = { _ in }
    ) -> NativeDomainClient {
        NativeDomainClient(
            testAuthorization: { forceRefresh in
                authCounter?.record(forceRefresh: forceRefresh)
                return forceRefresh ? "bearer-token-refreshed" : "bearer-token-1"
            },
            protocolClasses: [StubURLProtocol.self],
            onAuthenticationFailure: onAuthenticationFailure
        )
    }

    private func jsonStub(
        _ object: Any,
        status: Int = 200,
        headers: [String: String] = [:]
    ) -> StubURLProtocol.Reply {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        var merged = ["Content-Type": "application/json"]
        for (k, v) in headers { merged[k] = v }
        return .init(status: status, headers: merged, body: data)
    }

    private func validResponseJSON(
        room: String? = nil,
        state: String = "active",
        sessionId: Any? = NSNull(),
        ownerMxid: String? = nil,
        ownerDisplayName: String = "Bob",
        assistantDisplayName: String = "Bob’s Assistant",
        kind: String = "assistant",
        reused: Bool? = true
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "room": room ?? room1,
            "state": state,
            "attribution": [
                "ownerMxid": ownerMxid ?? bobMXID,
                "ownerDisplayName": ownerDisplayName,
                "assistantDisplayName": assistantDisplayName,
                "kind": kind,
            ],
        ]
        if let sessionId {
            payload["sessionId"] = sessionId
        }
        if let reused {
            payload["reused"] = reused
        }
        return payload
    }

    // MARK: - 1. Allowlist Enforcement & Pre-Network Validation

    @MainActor
    func testPublicAgentStartAllowlistEnforcement() throws {
        let client = makeClient()
        let exactURL = try XCTUnwrap(URL(string: "https://api.atumplatform.com/api/matrix/v1/public-agents/start"))
        let validBody = Data("{\"ownerMxid\":\"@bob:chat.atumplatform.com\"}".utf8)

        // Exact POST with non-empty body is admitted.
        XCTAssertTrue(client.admitsPublicAgentStartRequest(url: exactURL, method: "POST", body: validBody))

        // Non-POST methods rejected.
        for method in ["GET", "PUT", "PATCH", "DELETE"] {
            XCTAssertFalse(
                client.admitsPublicAgentStartRequest(url: exactURL, method: method, body: method == "GET" ? nil : validBody),
                "Method \(method) must be rejected"
            )
        }

        // Nil or empty body rejected.
        XCTAssertFalse(client.admitsPublicAgentStartRequest(url: exactURL, method: "POST", body: nil))
        XCTAssertFalse(client.admitsPublicAgentStartRequest(url: exactURL, method: "POST", body: Data()))
        let oversized = Data(repeating: 32, count: AssistantReachabilityContract.maximumPublicAgentStartRequestBodyBytes + 1)
        XCTAssertFalse(client.admitsPublicAgentStartRequest(url: exactURL, method: "POST", body: oversized))

        // Query string, fragment, wrong scheme/host/port, or altered path rejected.
        let forbiddenURLs = [
            "https://api.atumplatform.com/api/matrix/v1/public-agents/start?ownerMxid=@bob:chat.atumplatform.com",
            "https://api.atumplatform.com/api/matrix/v1/public-agents/start?foo=bar",
            "https://api.atumplatform.com/api/matrix/v1/public-agents/start#frag",
            "http://api.atumplatform.com/api/matrix/v1/public-agents/start",
            "https://api.atumplatform.com:8443/api/matrix/v1/public-agents/start",
            "https://evil.example/api/matrix/v1/public-agents/start",
            "https://api.atumplatform.com/api/matrix/v1/public-agents/start/extra",
            "https://api.atumplatform.com/api/matrix/v1/public-agents/%73tart",
            "https://api.atumplatform.com/api/matrix/v1/public-agents/start/",
            "https://api.atumplatform.com/api/matrix/v1/public-agents",
        ]
        for raw in forbiddenURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                client.admitsPublicAgentStartRequest(url: url, method: "POST", body: validBody),
                "URL must be rejected: \(raw)"
            )
        }
    }

    @MainActor
    func testStartContactAssistantRejectsInvalidOwnerMxidBeforeNetwork() async {
        let authCounter = AuthCounter()
        let client = makeClient(authCounter: authCounter)

        let invalidMxids = [
            "",
            "   ",
            "bob:chat.atumplatform.com",
            "@bob",
            "@:chat.atumplatform.com",
            "@bob:",
            "@bob smith:chat.atumplatform.com",
            "@bob\n:chat.atumplatform.com",
            "@bob,alice:chat.atumplatform.com",
            "@bob:chat.atumplatform.com/other",
            "@bob:chat.atumplatform.com:invalid",
            "@bob\u{0}:chat.atumplatform.com",
            "@agent-0123456789abcdef0123:chat.atumplatform.com",
            "@AGENT-0123456789abcdef0123:chat.atumplatform.com",
            "@app-calendar:chat.atumplatform.com",
            "@" + String(repeating: "a", count: 300) + ":chat.atumplatform.com",
        ]
        for bad in invalidMxids {
            let result = await client.startContactAssistant(ownerMxid: bad)
            XCTAssertEqual(result, .failed(.invalidOwnerMxid), "Expected invalidOwnerMxid for \(bad)")
        }

        // Overlong introNote (> 500 scalars) also fails before network.
        let tooLongNote = String(repeating: "x", count: AssistantReachabilityContract.maxIntroNoteScalars + 1)
        let noteResult = await client.startContactAssistant(ownerMxid: bobMXID, introNote: tooLongNote)
        XCTAssertEqual(noteResult, .failed(.invalidOwnerMxid))

        XCTAssertTrue(StubURLProtocol.state.captured.isEmpty, "Zero network traffic allowed on invalid input")
        XCTAssertEqual(authCounter.totalCalls, 0, "Authorization must not run on invalid input")
    }

    @MainActor
    func testStartContactAssistantBlocksWhenIsCurrentIsFalseBeforeNetwork() async {
        let authCounter = AuthCounter()
        let client = makeClient(authCounter: authCounter)
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON()))

        let result = await client.startContactAssistant(ownerMxid: bobMXID, isCurrent: { false })
        XCTAssertEqual(result, .failed(.cancelled))
        XCTAssertTrue(StubURLProtocol.state.captured.isEmpty, "isCurrent == false must block before network")
        XCTAssertEqual(authCounter.totalCalls, 0, "isCurrent == false must block before authorization")
    }

    // MARK: - 2. 200 OK Decode & Strict Request Shape

    @MainActor
    func testStartContactAssistant200ActivePreparingReusedAndSessionIdShapes() async throws {
        let client = makeClient()

        // 1) state: "active", sessionId: null, reused: true
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(
            room: room1,
            state: "active",
            sessionId: NSNull(),
            reused: true
        )))
        let activeResult = await client.startContactAssistant(ownerMxid: bobMXID)
        guard case let .started(active) = activeResult else {
            return XCTFail("Expected .started, got \(activeResult)")
        }
        XCTAssertEqual(active.room, room1)
        XCTAssertEqual(active.state, .active)
        XCTAssertNil(active.sessionId)
        XCTAssertTrue(active.reused)
        XCTAssertEqual(active.attribution.ownerMxid, bobMXID)
        XCTAssertEqual(active.attribution.ownerDisplayName, "Bob")
        XCTAssertEqual(active.attribution.assistantDisplayName, "Bob’s Assistant")
        XCTAssertEqual(active.attribution.kind, "assistant")

        // Verify strict request shape and headers (no cookies, no x-atum-principal, no introNote key).
        let req1 = try XCTUnwrap(StubURLProtocol.state.captured.first)
        XCTAssertEqual(req1.httpMethod, "POST")
        XCTAssertEqual(req1.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/public-agents/start")
        XCTAssertNil(req1.url?.query)
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(req1.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(req1.value(forHTTPHeaderField: "x-atum-principal"))
        let bodyObj = try XCTUnwrap(JSONSerialization.jsonObject(with: req1.bodyData) as? [String: Any])
        XCTAssertEqual(Set(bodyObj.keys), ["ownerMxid"])
        XCTAssertEqual(bodyObj["ownerMxid"] as? String, bobMXID)

        // 2) state: "preparing", non-null sessionId, reused: false, with trimmed introNote
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(
            room: room2,
            state: "preparing",
            sessionId: "sess-12345",
            reused: false
        )))
        let preparingResult = await client.startContactAssistant(ownerMxid: bobMXID, introNote: "  Hello Bob’s assistant  ")
        guard case let .started(preparing) = preparingResult else {
            return XCTFail("Expected .started, got \(preparingResult)")
        }
        XCTAssertEqual(preparing.room, room2)
        XCTAssertEqual(preparing.state, .preparing)
        XCTAssertEqual(preparing.sessionId, "sess-12345")
        XCTAssertFalse(preparing.reused)

        let req2 = try XCTUnwrap(StubURLProtocol.state.captured.last)
        let bodyObj2 = try XCTUnwrap(JSONSerialization.jsonObject(with: req2.bodyData) as? [String: Any])
        XCTAssertEqual(Set(bodyObj2.keys), ["ownerMxid", "introNote"])
        XCTAssertEqual(bodyObj2["introNote"] as? String, "Hello Bob’s assistant")

        // 3) sessionId and reused omitted entirely on the wire
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(
            room: room1,
            state: "active",
            sessionId: nil,
            reused: nil
        )))
        let minimalResult = await client.startContactAssistant(ownerMxid: bobMXID, introNote: "   ")
        guard case let .started(minimal) = minimalResult else {
            return XCTFail("Expected .started, got \(minimalResult)")
        }
        XCTAssertNil(minimal.sessionId)
        XCTAssertFalse(minimal.reused)
        let req3 = try XCTUnwrap(StubURLProtocol.state.captured.last)
        let bodyObj3 = try XCTUnwrap(JSONSerialization.jsonObject(with: req3.bodyData) as? [String: Any])
        XCTAssertEqual(Set(bodyObj3.keys), ["ownerMxid"], "Whitespace-only introNote must be omitted")
    }

    // MARK: - 3. Malformed Payloads, Redirect Refusal & Network Failure

    @MainActor
    func testStartContactAssistantRejectsMalformedResponsesRedirectsAndNetworkErrors() async {
        let client = makeClient()

        // Bad room IDs (missing '!', missing ':', whitespace, empty) -> .malformed
        for badRoom in ["room1:chat.atumplatform.com", "!nocolon", "", "!bad room:chat.atumplatform.com"] {
            StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(room: badRoom)))
            let result = await client.startContactAssistant(ownerMxid: bobMXID)
            XCTAssertEqual(result, .failed(.malformed), "Expected .malformed for room=\(badRoom)")
        }

        // Non-JSON 200 OK -> .malformed
        StubURLProtocol.state.enqueue(.http(
            status: 200,
            headers: ["Content-Type": "text/html"],
            body: Data("<html>ok</html>".utf8)
        ))
        let htmlResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(htmlResult, .failed(.malformed))

        // Invalid state -> .malformed
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(state: "paused")))
        let badStateResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(badStateResult, .failed(.malformed))

        // Invalid attribution kind / non-human ownerMxid -> .malformed
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(kind: "human")))
        let badKindResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(badKindResult, .failed(.malformed))

        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(ownerMxid: "@agent-abc:chat.atumplatform.com")))
        let badOwnerResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(badOwnerResult, .failed(.malformed))

        // A valid response for a different person must never authorize a room join.
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(ownerMxid: carolMXID)))
        let wrongContact = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(wrongContact, .failed(.malformed))

        // Forbidden credential field inside additive response -> .malformed
        var poisoned = validResponseJSON()
        poisoned["accessToken"] = "secret-leak"
        StubURLProtocol.state.enqueue(jsonStub(poisoned))
        let poisonedResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(poisonedResult, .failed(.malformed))

        // 302 redirect -> refused (never followed) -> .malformed
        let redirectTarget = URL(string: "https://evil.example/steal")!
        StubURLProtocol.state.enqueue(.redirect(to: redirectTarget, status: 302))
        let redirectResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(redirectResult, .failed(.malformed))
        XCTAssertFalse(
            StubURLProtocol.state.captured.contains(where: { $0.url?.host == "evil.example" }),
            "Redirect target must never be contacted"
        )

        // Transport/network failure -> .network
        StubURLProtocol.state.enqueue(.transportError(URLError(.notConnectedToInternet)))
        let networkResult = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(networkResult, .failed(.network))
    }

    // MARK: - 4. 401 Single-Flight Refresh & Terminal Rejection

    @MainActor
    func testStartContactAssistant401SingleFlightRefreshAndTerminalRejection() async {
        var authFailures = 0
        let authCounter = AuthCounter()
        let client = makeClient(authCounter: authCounter) { _ in
            authFailures += 1
        }

        // Initial 401 -> single refresh -> 200 OK succeeds without terminal failure.
        StubURLProtocol.state.enqueue(jsonStub(["error": "matrix_401"], status: 401))
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON(room: room1, state: "active")))
        let recovered = await client.startContactAssistant(ownerMxid: bobMXID)
        guard case let .started(response) = recovered else {
            return XCTFail("Expected .started after 401 refresh, got \(recovered)")
        }
        XCTAssertEqual(response.room, room1)
        XCTAssertEqual(authFailures, 0)
        XCTAssertEqual(authCounter.refreshCalls, 1)
        let pair1 = StubURLProtocol.state.captured.suffix(2)
        XCTAssertEqual(pair1.first?.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
        XCTAssertEqual(pair1.last?.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-refreshed")

        // Terminal 401 (both initial and refreshed bearer rejected) -> .unauthorized + observer notified once.
        StubURLProtocol.state.enqueue(jsonStub(["error": "matrix_401"], status: 401))
        StubURLProtocol.state.enqueue(jsonStub(["error": "matrix_401"], status: 401))
        let terminal = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(terminal, .failed(.unauthorized))
        XCTAssertEqual(authFailures, 1)

        // Gate flipping false during 401 refresh cancels without sending retry or notifying terminal failure.
        var stillCurrent = true
        let gatedClient = NativeDomainClient(
            testAuthorization: { forceRefresh in
                if forceRefresh { stillCurrent = false }
                return forceRefresh ? "bearer-token-refreshed" : "bearer-token-1"
            },
            protocolClasses: [StubURLProtocol.self],
            onAuthenticationFailure: { _ in authFailures += 1 }
        )
        let countBefore = StubURLProtocol.state.captured.count
        StubURLProtocol.state.enqueue(jsonStub(["error": "matrix_401"], status: 401))
        StubURLProtocol.state.enqueue(jsonStub(validResponseJSON()))
        let gated = await gatedClient.startContactAssistant(ownerMxid: bobMXID, isCurrent: { stillCurrent })
        XCTAssertEqual(gated, .failed(.cancelled))
        XCTAssertEqual(StubURLProtocol.state.captured.count, countBefore + 1, "Retry must not fire once isCurrent flips false")
        XCTAssertEqual(authFailures, 1)
    }

    // MARK: - 5. Typed Error Mapping (403, 404, 429, 503, 5xx) & Copy Bridge

    @MainActor
    func testStartContactAssistantErrorMappingAndCopyBridge() async {
        let client = makeClient()

        // 403 across every refusal reason and plain 403 -> .notAllowed
        for reason in ["friends_only", "blocked", "invite_denied", "not_available", "public_agent_unavailable"] {
            StubURLProtocol.state.enqueue(jsonStub([
                "error": "matrix_403",
                "details": ["reason": reason],
            ], status: 403))
            let result = await client.startContactAssistant(ownerMxid: bobMXID)
            XCTAssertEqual(result, .failed(.notAllowed), "403 reason=\(reason) must map to .notAllowed")
        }
        StubURLProtocol.state.enqueue(.http(status: 403, headers: ["Content-Type": "text/plain"], body: Data("Forbidden".utf8)))
        let plain403 = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(plain403, .failed(.notAllowed))

        // 404 -> .noAssistantAvailable
        StubURLProtocol.state.enqueue(jsonStub(["error": "matrix_404", "details": ["reason": "not_found"]], status: 404))
        let notFoundJSON = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(notFoundJSON, .failed(.noAssistantAvailable))

        StubURLProtocol.state.enqueue(.http(status: 404, headers: ["Content-Type": "text/plain"], body: Data("Not Found".utf8)))
        let notFoundPlain = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(notFoundPlain, .failed(.noAssistantAvailable))

        // 429 with Retry-After (mixed case) and without Retry-After -> .rateLimited
        StubURLProtocol.state.enqueue(jsonStub(
            ["error": "matrix_429", "details": ["reason": "rate_limited"]],
            status: 429,
            headers: ["Retry-After": "45"]
        ))
        let rateLimitedWithHeader = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(rateLimitedWithHeader, .failed(.rateLimited(retryAfterSeconds: 45)))

        StubURLProtocol.state.enqueue(jsonStub(
            ["error": "matrix_429", "details": ["reason": "rate_limited"]],
            status: 429,
            headers: ["retry-after": "120"]
        ))
        let rateLimitedLowercase = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(rateLimitedLowercase, .failed(.rateLimited(retryAfterSeconds: 120)))

        StubURLProtocol.state.enqueue(jsonStub(
            ["error": "matrix_429", "details": ["reason": "rate_limited"]],
            status: 429
        ))
        let rateLimitedNoHeader = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(rateLimitedNoHeader, .failed(.rateLimited(retryAfterSeconds: nil)))

        // 503 / 5xx -> .unavailable
        StubURLProtocol.state.enqueue(jsonStub(["error": "matrix_503"], status: 503))
        let unavailable503 = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(unavailable503, .failed(.unavailable))

        StubURLProtocol.state.enqueue(.http(status: 502, headers: ["Content-Type": "text/html"], body: Data("Bad Gateway".utf8)))
        let unavailable502 = await client.startContactAssistant(ownerMxid: bobMXID)
        XCTAssertEqual(unavailable502, .failed(.unavailable))

        // Copy bridge & zero-PII description invariants
        XCTAssertNil(PublicAgentStartFailure.cancelled.copyKey)
        XCTAssertNil(PublicAgentStartFailure.cancelled.localizedMessage(locale: "en"))
        XCTAssertEqual(PublicAgentStartFailure.unauthorized.copyKey, .errorSignInRequired)
        XCTAssertEqual(PublicAgentStartFailure.notAllowed.copyKey, .errorNotAllowed)
        XCTAssertEqual(PublicAgentStartFailure.noAssistantAvailable.copyKey, .errorNoAssistantAvailable)
        XCTAssertEqual(PublicAgentStartFailure.rateLimited(retryAfterSeconds: 90).copyKey, .errorRateLimited)
        XCTAssertEqual(PublicAgentStartFailure.unavailable.copyKey, .errorUnavailable)
        XCTAssertEqual(PublicAgentStartFailure.network.copyKey, .errorUnavailable)
        XCTAssertEqual(PublicAgentStartFailure.malformed.copyKey, .errorUnavailable)
        XCTAssertEqual(PublicAgentStartFailure.invalidOwnerMxid.copyKey, .errorUnavailable)

        let rateErr = PublicAgentStartFailure.rateLimited(retryAfterSeconds: 90)
        XCTAssertFalse(rateErr.description.contains("90"))
        for locale in ContactAssistantInitiatorCopy.locales {
            XCTAssertFalse((PublicAgentStartFailure.notAllowed.localizedMessage(locale: locale) ?? "").isEmpty)
            XCTAssertFalse((PublicAgentStartFailure.noAssistantAvailable.localizedMessage(locale: locale) ?? "").isEmpty)
            XCTAssertFalse((rateErr.localizedMessage(locale: locale) ?? "").isEmpty)
            XCTAssertFalse((PublicAgentStartFailure.unavailable.localizedMessage(locale: locale) ?? "").isEmpty)
            XCTAssertFalse((PublicAgentStartFailure.unauthorized.localizedMessage(locale: locale) ?? "").isEmpty)
        }
    }

    // MARK: - Slice B: Personal Contacts card flow (`ContactAssistantInitiatorFlow`)

    private let ownMXID = "@me:chat.atumplatform.com"
    private let carolMXID = "@carol:chat.atumplatform.com"

    private func startedResponse(_ room: String, state: PublicAgentStartState = .active) throws -> PublicAgentStartResponse {
        try PublicAgentStartResponse(
            room: room, state: state,
            attribution: PublicAgentStartAttribution(ownerMxid: bobMXID, ownerDisplayName: "Bob",
                                                     assistantDisplayName: "Bob's assistant"))
    }

    func testFlowIsOfferedOnlyForSavedAtumPeopleOtherThanSelf() {
        typealias Flow = ContactAssistantInitiatorFlow
        XCTAssertTrue(Flow.isOffered(subject: bobMXID, ownUserID: ownMXID, isSavedContact: true,
                                     subjectUnavailable: false, hasAction: true))
        // Self, unknown own account, unsaved (Add contact search), unavailable subject, no action.
        XCTAssertFalse(Flow.isOffered(subject: ownMXID, ownUserID: ownMXID, isSavedContact: true,
                                      subjectUnavailable: false, hasAction: true))
        XCTAssertFalse(Flow.isOffered(subject: bobMXID, ownUserID: nil, isSavedContact: true,
                                      subjectUnavailable: false, hasAction: true))
        XCTAssertFalse(Flow.isOffered(subject: bobMXID, ownUserID: "", isSavedContact: true,
                                      subjectUnavailable: false, hasAction: true))
        XCTAssertFalse(Flow.isOffered(subject: bobMXID, ownUserID: ownMXID, isSavedContact: false,
                                      subjectUnavailable: false, hasAction: true))
        XCTAssertFalse(Flow.isOffered(subject: bobMXID, ownUserID: ownMXID, isSavedContact: true,
                                      subjectUnavailable: true, hasAction: true))
        XCTAssertFalse(Flow.isOffered(subject: bobMXID, ownUserID: ownMXID, isSavedContact: true,
                                      subjectUnavailable: false, hasAction: false))
        // No valid human Matrix ID: empty, phone-only, agent/app accounts.
        for subject in ["", "+84901234567", "bob", "@agent-x:chat.atumplatform.com",
                        "@app-y:chat.atumplatform.com", "@bob chat.atumplatform.com"] {
            XCTAssertFalse(Flow.isOffered(subject: subject, ownUserID: ownMXID, isSavedContact: true,
                                          subjectUnavailable: false, hasAction: true), subject)
        }
    }

    func testFlowOpeningPreparingAndStartedOpensRoom() throws {
        var flow = ContactAssistantInitiatorFlow()
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertNil(flow.statusKey)
        let ticket = try XCTUnwrap(flow.begin(subject: bobMXID))
        XCTAssertTrue(flow.isInFlight)
        XCTAssertEqual(flow.statusKey, .openingAssistantChat)
        flow.accepted(ticket)
        XCTAssertEqual(flow.phase, .preparing)
        XCTAssertEqual(flow.statusKey, .preparingAssistantChat)
        let settled = flow.settle(.started(try startedResponse(room1, state: .preparing)),
                                  ticket: ticket, currentSubject: bobMXID)
        XCTAssertEqual(settled, .open(roomID: room1))
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertFalse(flow.isInFlight)
    }

    func testFlowDoubleTapIsIgnoredWhileInFlight() throws {
        var flow = ContactAssistantInitiatorFlow()
        let first = try XCTUnwrap(flow.begin(subject: bobMXID))
        XCTAssertNil(flow.begin(subject: bobMXID))
        XCTAssertNil(flow.begin(subject: carolMXID))
        XCTAssertEqual(flow.settle(.failed(.unavailable), ticket: first, currentSubject: bobMXID), .showError)
        XCTAssertNotNil(flow.begin(subject: bobMXID), "a settled attempt frees the action again")
    }

    func testFlowDropsLateResultsAfterContactSwitchOrDismiss() throws {
        var flow = ContactAssistantInitiatorFlow()
        // Dismiss / contact switch resets: the old ticket's answer is dropped.
        let stale = try XCTUnwrap(flow.begin(subject: bobMXID))
        flow.reset()
        XCTAssertEqual(flow.phase, .idle)
        flow.accepted(stale)
        XCTAssertEqual(flow.phase, .idle, "a stale accept never shows Preparing")
        XCTAssertEqual(flow.settle(.started(try startedResponse(room1)), ticket: stale, currentSubject: bobMXID), .ignored)
        XCTAssertEqual(flow.settle(.failed(.notAllowed), ticket: stale, currentSubject: bobMXID), .ignored)
        XCTAssertEqual(flow.phase, .idle)

        // A newer attempt is not settled by the old ticket.
        let fresh = try XCTUnwrap(flow.begin(subject: carolMXID))
        XCTAssertEqual(flow.settle(.started(try startedResponse(room1)), ticket: stale, currentSubject: carolMXID), .ignored)
        XCTAssertTrue(flow.isInFlight)

        // The card now shows another person: the answer is dropped quietly.
        XCTAssertEqual(flow.settle(.started(try startedResponse(room2)), ticket: fresh, currentSubject: bobMXID), .ignored)
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertFalse(flow.isInFlight)
    }

    func testFlowShowsCalmErrorsNeverCancelledAndClearsOnRetryOrDismiss() throws {
        let cases: [(PublicAgentStartFailure, ContactAssistantInitiatorCopy.Key)] = [
            (.notAllowed, .errorNotAllowed),
            (.noAssistantAvailable, .errorNoAssistantAvailable),
            (.rateLimited(retryAfterSeconds: 30), .errorRateLimited),
            (.unavailable, .errorUnavailable),
            (.unauthorized, .errorSignInRequired),
            (.network, .errorUnavailable),
            (.malformed, .errorUnavailable),
        ]
        for (failure, key) in cases {
            var flow = ContactAssistantInitiatorFlow()
            let ticket = try XCTUnwrap(flow.begin(subject: bobMXID))
            XCTAssertEqual(flow.settle(.failed(failure), ticket: ticket, currentSubject: bobMXID), .showError)
            XCTAssertEqual(flow.errorKey, key)
            XCTAssertNil(flow.statusKey)
            for locale in ContactAssistantInitiatorCopy.locales {
                let message = try XCTUnwrap(flow.errorMessage(locale: locale))
                XCTAssertFalse(message.isEmpty)
                for raw in ["401", "403", "404", "429", "503", "30", "PublicAgentStartFailure"] {
                    XCTAssertFalse(message.contains(raw), "\(locale) \(failure): \(message)")
                }
            }
            // Retry clears the error while the new attempt runs.
            _ = try XCTUnwrap(flow.begin(subject: bobMXID))
            XCTAssertNil(flow.errorKey)
            XCTAssertEqual(flow.statusKey, .openingAssistantChat)
            // Dismiss clears everything.
            flow.reset()
            XCTAssertNil(flow.errorKey)
            XCTAssertEqual(flow.phase, .idle)
        }

        var flow = ContactAssistantInitiatorFlow()
        let ticket = try XCTUnwrap(flow.begin(subject: bobMXID))
        XCTAssertEqual(flow.settle(.failed(.cancelled), ticket: ticket, currentSubject: bobMXID), .ignored)
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertNil(flow.errorKey)
        XCTAssertNil(flow.errorMessage(locale: "en"))
    }
}

// MARK: - Test Doubles

@MainActor
private final class AuthCounter {
    private(set) var totalCalls = 0
    private(set) var refreshCalls = 0

    func record(forceRefresh: Bool) {
        totalCalls += 1
        if forceRefresh { refreshCalls += 1 }
    }
}

private extension StubURLProtocol.Reply {
    static func http(status: Int, headers: [String: String], body: Data) -> Self {
        .init(status: status, headers: headers, chunks: body.isEmpty ? [] : [body])
    }
    static func redirect(to target: URL, status: Int) -> Self {
        .init(redirect: target, redirectStatus: status, redirectMethod: "GET")
    }
    static func transportError(_ error: any Error) -> Self {
        .init(error: error)
    }
}
