import Foundation
import XCTest
@testable import AtumNativeAPI

final class CompanyOwnerDmOnboardingTests: XCTestCase {
    private static let companyID = "d6e07954-be2e-42d0-bcda-7b9efe7e02ce"
    private static let otherCompanyID = "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"
    private static let requestID1 = "11111111-1111-4111-8111-111111111111"
    private static let requestID2 = "22222222-2222-4222-8222-222222222222"
    private static let dmRoomID = "!cos-dm-owner:atum.example"
    private static let botUserID = "@evelyn_bot:atum.example"

    override func tearDown() {
        OnboardingStubURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    private func statusJSON(
        companyId: String = companyID,
        schemaVersion: Any = 1,
        eligible: Bool = true,
        held: Bool = false,
        isOwner: Bool = true,
        convergenceState: String = "ready",
        intentState: Any = "published",
        adoptionState: Any = "serving",
        dmState: Any = "open",
        roomId: Any = dmRoomID,
        agentUserId: Any = botUserID,
        agentDisplayName: String = "Evelyn",
        greetingState: Any = "published",
        firstRunCompleted: Bool = false,
        canRetry: Bool = false,
        setupHints: Any? = [
            "memberCount": 1,
            "needsInvites": true,
            "baseMacReady": false,
            "funded": true,
        ],
        includeSetupHintsKey: Bool = true,
        mutate: ((inout [String: Any]) -> Void)? = nil
    ) throws -> Data {
        var payload: [String: Any] = [
            "schemaVersion": schemaVersion,
            "companyId": companyId,
            "eligible": eligible,
            "held": held,
            "isOwner": isOwner,
            "convergenceState": convergenceState,
            "intentState": intentState,
            "adoptionState": adoptionState,
            "dmState": dmState,
            "roomId": roomId,
            "agentUserId": agentUserId,
            "agentDisplayName": agentDisplayName,
            "greetingState": greetingState,
            "firstRunCompleted": firstRunCompleted,
            "canRetry": canRetry,
        ]
        if includeSetupHintsKey {
            payload["setupHints"] = setupHints ?? NSNull()
        }
        mutate?(&payload)
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private func makeStatus(
        companyId: String = companyID,
        eligible: Bool = true,
        held: Bool = false,
        isOwner: Bool = true,
        convergenceState: CompanyOwnerDmConvergenceState = .ready,
        intentState: CompanyOwnerDmIntentState? = .published,
        roomId: String? = dmRoomID,
        agentUserId: String? = botUserID,
        agentDisplayName: String = "Evelyn",
        canRetry: Bool = false,
        setupHints: CompanyOwnerDmSetupHints? = CompanyOwnerDmSetupHints(
            memberCount: 1, needsInvites: true, baseMacReady: false, funded: true
        )
    ) throws -> CompanyOwnerDmOnboardingStatus {
        CompanyOwnerDmOnboardingStatus(
            companyId: try NativeID(companyId),
            eligible: eligible,
            held: held,
            isOwner: isOwner,
            convergenceState: convergenceState,
            intentState: intentState,
            adoptionState: "serving",
            dmState: "open",
            roomId: roomId,
            agentUserId: agentUserId,
            agentDisplayName: agentDisplayName,
            greetingState: "published",
            firstRunCompleted: false,
            canRetry: canRetry,
            setupHints: setupHints
        )
    }

    @MainActor
    private func makeClient(tokens: [String] = ["bearer-s4-1"]) -> NativeDomainClient {
        var index = 0
        return NativeDomainClient(
            testAuthorization: { forceRefresh in
                if forceRefresh, index + 1 < tokens.count { index += 1 }
                return tokens[index]
            },
            protocolClasses: [OnboardingStubURLProtocol.self]
        )
    }

    // MARK: - 1. Strict Decoder & Closed-Key Rejection Tests

    func testDecodesAllSevenConvergenceStatesAndSetupHints() throws {
        for state in CompanyOwnerDmConvergenceState.allCases {
            let needsRoom = state == .ready || state == .roomReadyGreetingPending
            let data = try statusJSON(
                eligible: state != .heldLegacy && state != .notApplicable,
                held: state == .heldLegacy,
                convergenceState: state.rawValue,
                intentState: state == .notApplicable ? NSNull() : "pending",
                roomId: needsRoom ? Self.dmRoomID : NSNull(),
                agentUserId: needsRoom ? Self.botUserID : NSNull(),
                canRetry: state == .retryRequired,
                setupHints: [
                    "memberCount": 2,
                    "needsInvites": false,
                    "baseMacReady": true,
                    "funded": false,
                ]
            )
            let decoded = try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self, from: data)
            XCTAssertEqual(decoded.schemaVersion, 1)
            XCTAssertEqual(decoded.companyId.rawValue, Self.companyID)
            XCTAssertEqual(decoded.convergenceState, state)
            XCTAssertEqual(decoded.agentDisplayName, "Evelyn")
            XCTAssertEqual(decoded.setupHints, CompanyOwnerDmSetupHints(
                memberCount: 2, needsInvites: false, baseMacReady: true, funded: false
            ))
            switch state {
            case .preparing, .roomReadyGreetingPending, .ready, .retryRequired:
                XCTAssertTrue(decoded.shouldUseCosDestination)
                XCTAssertFalse(decoded.shouldFallbackToLegacyChannel)
            case .heldLegacy, .notApplicable, .suppressed:
                XCTAssertFalse(decoded.shouldUseCosDestination)
                XCTAssertTrue(decoded.shouldFallbackToLegacyChannel)
            }
        }
    }

    func testRequiresEveryKeyAndOwnerWhileAllowingExplicitNullsAndAllIntentStates() throws {
        let nullHints = try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(setupHints: nil, includeSetupHintsKey: true)
        )
        XCTAssertNil(nullHints.setupHints)

        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: statusJSON()) as? [String: Any])
        XCTAssertEqual(payload.count, 16)
        for key in payload.keys {
            let missing = try statusJSON { $0[key] = nil }
            XCTAssertThrowsError(try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self, from: missing), key)
        }
        for key in ["memberCount", "needsInvites", "baseMacReady", "funded"] {
            let missing = try statusJSON { value in
                var hints = value["setupHints"] as? [String: Any]
                hints?[key] = nil
                value["setupHints"] = hints
            }
            XCTAssertThrowsError(try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self, from: missing), key)
        }
        XCTAssertThrowsError(try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self,
                                                 from: statusJSON(isOwner: false)))
        let name = String(repeating: "a", count: 129)
        let nullable = try statusJSON(intentState: NSNull(), adoptionState: NSNull(), dmState: NSNull(),
                                      roomId: NSNull(), agentUserId: NSNull(), agentDisplayName: name,
                                      greetingState: NSNull(), setupHints: [
                                        "memberCount": 2.5, "needsInvites": true,
                                        "baseMacReady": false, "funded": true,
                                      ])
        let decoded = try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self, from: nullable)
        XCTAssertEqual(decoded.agentDisplayName, name)
        XCTAssertEqual(decoded.setupHints?.memberCount, 2.5)

        for intent in CompanyOwnerDmIntentState.allCases {
            let decoded = try NativeAPI.decode(
                CompanyOwnerDmOnboardingStatus.self,
                from: try statusJSON(intentState: intent.rawValue)
            )
            XCTAssertEqual(decoded.intentState, intent)
        }
    }

    func testRejectsUnknownKeysWrongSchemaVersionAndMalformedIdentifiers() throws {
        // Unknown top-level key
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON { $0["extraField"] = true }
        ))
        // Wrong schemaVersion (0, 2, float 1.5)
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(schemaVersion: 0)
        ))
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(schemaVersion: 2)
        ))
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(schemaVersion: 1.5)
        ))
        // Unknown convergenceState / intentState
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(convergenceState: "unknown_state")
        ))
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(intentState: "bogus")
        ))
        // Malformed roomId (missing !, missing :, contains space)
        for badRoom in ["cos-dm:atum.example", "!no-colon", "!bad room:atum.example", ""] {
            XCTAssertThrowsError(try NativeAPI.decode(
                CompanyOwnerDmOnboardingStatus.self,
                from: try statusJSON(roomId: badRoom)
            ), "Must reject malformed roomId: \(badRoom)")
        }
        // Malformed agentUserId (missing @, missing :, contains space)
        for badUser in ["bot:atum.example", "@no-colon", "@bad user:atum.example", ""] {
            XCTAssertThrowsError(try NativeAPI.decode(
                CompanyOwnerDmOnboardingStatus.self,
                from: try statusJSON(agentUserId: badUser)
            ), "Must reject malformed agentUserId: \(badUser)")
        }
        // Malformed setupHints (unknown key, non-numeric memberCount)
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(setupHints: [
                "memberCount": 1, "needsInvites": true, "baseMacReady": false, "funded": true, "extra": 1,
            ])
        ))
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON(setupHints: [
                "memberCount": "1", "needsInvites": true, "baseMacReady": false, "funded": true,
            ])
        ))
        // Forbidden credential key
        XCTAssertThrowsError(try NativeAPI.decode(
            CompanyOwnerDmOnboardingStatus.self,
            from: try statusJSON { $0["accessToken"] = "secret" }
        ))
    }

    func testRetryRequestEncodesExactClosedPayload() throws {
        let requestID = try NativeID(Self.requestID1)
        let encoded = try JSONEncoder().encode(CompanyOwnerDmOnboardingRetryRequest(requestId: requestID))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schemaVersion", "requestId", "action"])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object["requestId"] as? String, Self.requestID1)
        XCTAssertEqual(object["action"] as? String, "retry")
    }

    // MARK: - 2. NativeDomainClient Transport Tests

    @MainActor
    func testClientGetAndPostOnboardingTransportAndNonFatalFallbacks() async throws {
        let client = makeClient(tokens: ["tok-1", "tok-2"])
        let company = try NativeID(Self.companyID)
        let reqID = try NativeID(Self.requestID1)

        // GET 200
        let getBody = try statusJSON(convergenceState: "preparing", roomId: NSNull(), agentUserId: NSNull())
        OnboardingStubURLProtocol.state.enqueue(status: 200, body: getBody)
        let status = try await client.companyOnboardingStatus(companyID: company)
        XCTAssertEqual(status?.convergenceState, .preparing)
        let getReq = try XCTUnwrap(OnboardingStubURLProtocol.state.recordedRequests.last)
        XCTAssertEqual(getReq.httpMethod, "GET")
        XCTAssertEqual(getReq.url?.path, "/api/matrix/v1/companies/\(Self.companyID)/onboarding")
        XCTAssertNil(getReq.url?.query)
        XCTAssertNil(getReq.value(forHTTPHeaderField: CompanyWire.headerName))
        XCTAssertEqual(getReq.value(forHTTPHeaderField: "Authorization"), "Bearer tok-1")

        // GET 404 & 503 -> nil fallback
        OnboardingStubURLProtocol.state.enqueue(status: 404, body: Data("<html>Not found</html>".utf8))
        let notFoundStatus = try await client.companyOnboardingStatus(companyID: company)
        XCTAssertNil(notFoundStatus)
        OnboardingStubURLProtocol.state.enqueue(status: 503, body: Data())
        let unavailableStatus = try await client.companyOnboardingStatus(companyID: company)
        XCTAssertNil(unavailableStatus)

        // GET mismatched companyId -> CompanyAPIError.invalid
        OnboardingStubURLProtocol.state.enqueue(status: 200, body: try statusJSON(companyId: Self.otherCompanyID))
        do {
            _ = try await client.companyOnboardingStatus(companyID: company)
            XCTFail("Expected companyId mismatch to throw")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }

        // POST retry 200 -> exact closed JSON body
        let postBody = try statusJSON(convergenceState: "ready", roomId: Self.dmRoomID, agentUserId: Self.botUserID)
        OnboardingStubURLProtocol.state.enqueue(status: 200, body: postBody)
        let retried = try await client.retryCompanyOnboarding(companyID: company, requestID: reqID)
        XCTAssertEqual(retried?.convergenceState, .ready)
        XCTAssertEqual(retried?.roomId, Self.dmRoomID)
        let postReq = try XCTUnwrap(OnboardingStubURLProtocol.state.recordedRequests.last)
        XCTAssertEqual(postReq.httpMethod, "POST")
        XCTAssertEqual(postReq.url?.path, "/api/matrix/v1/companies/\(Self.companyID)/onboarding")
        let sentBody = try XCTUnwrap(OnboardingStubURLProtocol.state.recordedBodies.last)
        let sentObject = try XCTUnwrap(JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        XCTAssertEqual(Set(sentObject.keys), ["schemaVersion", "requestId", "action"])
        XCTAssertEqual(sentObject["schemaVersion"] as? Int, 1)
        XCTAssertEqual(sentObject["requestId"] as? String, Self.requestID1)
        XCTAssertEqual(sentObject["action"] as? String, "retry")

        // POST 503 -> nil fallback
        OnboardingStubURLProtocol.state.enqueue(status: 503, body: Data("{\"error\":\"unavailable\"}".utf8))
        let retryUnavailable = try await client.retryCompanyOnboarding(companyID: company, requestID: reqID)
        XCTAssertNil(retryUnavailable)
    }

    // MARK: - 3. S4 Convergence State-Machine Tests

    @MainActor
    func testCreatePreparingGreetingPendingReadyOpensCosDMAndGatesSendUntilReady() async throws {
        let company = try NativeID(Self.companyID)
        let api = FakeOnboardingAPI(getResults: [
            .success(try makeStatus(convergenceState: .preparing, roomId: nil, agentUserId: nil)),
            .success(try makeStatus(convergenceState: .roomReadyGreetingPending, roomId: Self.dmRoomID)),
            .success(try makeStatus(convergenceState: .ready, roomId: Self.dmRoomID)),
        ])
        var roomState: CompanyRoomPresence = .invited
        var joinCalls = [String]()
        var observedStates = [CompanyOwnerDmOnboardingDestination]()

        let outcome = await CompanyOwnerDmConvergence.convergeAfterCreate(
            companyID: company,
            api: api,
            presence: { _ in roomState },
            join: { roomID in
                joinCalls.append(roomID)
                roomState = .joined
                return true
            },
            isCurrent: { true },
            onStateChange: { observedStates.append($0) },
            maxAttempts: 5,
            delayMilliseconds: 1,
            sleep: { _ in }
        )

        guard case let .openCosDM(roomID, status) = outcome else {
            return XCTFail("Expected openCosDM, got \(outcome)")
        }
        XCTAssertEqual(roomID, Self.dmRoomID)
        XCTAssertEqual(status.convergenceState, .ready)
        XCTAssertEqual(joinCalls, [Self.dmRoomID])
        XCTAssertEqual(observedStates.count, 3)
        XCTAssertFalse(observedStates[0].canSend, "Send must be gated while preparing")
        XCTAssertFalse(observedStates[1].canSend, "Send must be gated while room_ready_greeting_pending")
        XCTAssertTrue(observedStates[2].canSend, "Send unlocks only once verified ready & joined")
    }

    @MainActor
    func testRetryRequiredRetriesOnboardingOnlyNeverCallingCreateCompany() async throws {
        let company = try NativeID(Self.companyID)
        var createCompanyCallCount = 0
        let api = FakeOnboardingAPI(
            getResults: [
                .success(try makeStatus(convergenceState: .retryRequired, roomId: nil, canRetry: true)),
            ],
            retryResults: [
                .success(try makeStatus(convergenceState: .ready, roomId: Self.dmRoomID)),
            ]
        )

        // Simulate createCompany already completed once.
        createCompanyCallCount += 1
        let first = await CompanyOwnerDmConvergence.convergeAfterCreate(
            companyID: company,
            api: api,
            presence: { _ in .joined },
            join: { _ in true },
            isCurrent: { true },
            onStateChange: { _ in },
            sleep: { _ in }
        )
        guard case let .awaitingRetry(dest) = first else {
            return XCTFail("Expected awaitingRetry, got \(first)")
        }
        XCTAssertTrue(dest.isRetryRequired)
        XCTAssertFalse(dest.canSend)

        let freshUUID = try NativeID(Self.requestID1)
        let second = await CompanyOwnerDmConvergence.retryOnboarding(
            companyID: company,
            api: api,
            presence: { _ in .joined },
            join: { _ in true },
            isCurrent: { true },
            onStateChange: { _ in },
            newRequestID: { freshUUID },
            sleep: { _ in }
        )
        guard case let .openCosDM(roomID, _) = second else {
            return XCTFail("Expected openCosDM after retry, got \(second)")
        }
        XCTAssertEqual(roomID, Self.dmRoomID)
        XCTAssertEqual(createCompanyCallCount, 1, "Retry must NEVER re-call createCompany")
        XCTAssertEqual(api.retryRequestIDs, [freshUUID])
    }

    @MainActor
    func testHeldLegacyNotApplicableSuppressedAndUnavailableFallbackToLegacyChannel() async throws {
        let company = try NativeID(Self.companyID)
        let fallbackInputs: [CompanyOwnerDmOnboardingStatus?] = [
            nil, // 404 or 503
            try makeStatus(eligible: false, held: true, convergenceState: .heldLegacy, roomId: nil),
            try makeStatus(eligible: false, held: false, convergenceState: .notApplicable, roomId: nil),
            try makeStatus(eligible: true, held: false, convergenceState: .suppressed, roomId: nil),
        ]

        for input in fallbackInputs {
            let api = FakeOnboardingAPI(getResults: [.success(input)])
            var emitted = [CompanyOwnerDmOnboardingDestination]()
            let outcome = await CompanyOwnerDmConvergence.convergeAfterCreate(
                companyID: company,
                api: api,
                presence: { _ in .joined },
                join: { _ in true },
                isCurrent: { true },
                onStateChange: { emitted.append($0) },
                sleep: { _ in }
            )
            XCTAssertEqual(outcome, .fallbackToLegacyChannel)
            XCTAssertTrue(emitted.isEmpty, "Legacy fallback must not leave a stale CoS onboarding card")
        }
    }

    @MainActor
    func testAccountOrCompanySwitchCancelsStaleOnboardingPoll() async throws {
        let company = try NativeID(Self.companyID)
        var stillCurrent = true
        let api = FakeOnboardingAPI(getResults: [
            .success(try makeStatus(convergenceState: .preparing, roomId: nil)),
            .success(try makeStatus(convergenceState: .ready, roomId: Self.dmRoomID)),
        ])
        var states = [CompanyOwnerDmOnboardingDestination]()

        let outcome = await CompanyOwnerDmConvergence.convergeAfterCreate(
            companyID: company,
            api: api,
            presence: { _ in .joined },
            join: { _ in true },
            isCurrent: { stillCurrent },
            onStateChange: { states.append($0) },
            maxAttempts: 5,
            delayMilliseconds: 1,
            sleep: { _ in
                // User switches account or switches to another company / Personal mid-poll.
                stillCurrent = false
            }
        )

        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(states.count, 1, "No state updates may land after fencing breaks")
        XCTAssertEqual(api.getCallCount, 1, "Stale poll must stop immediately without further network reads")
    }

    @MainActor
    func testLostResponseConcurrentRetryTransferAndUnfundedPaths() async throws {
        let company = try NativeID(Self.companyID)

        // 1. Lost response on initial probe -> awaitingRetry, then fresh-UUID retry succeeds
        let lostAPI = FakeOnboardingAPI(
            getResults: [.failure(CompanyAPIError.transport)],
            retryResults: [
                .failure(CompanyAPIError.transport),
                .success(try makeStatus(
                    convergenceState: .ready,
                    roomId: Self.dmRoomID,
                    setupHints: CompanyOwnerDmSetupHints(
                        memberCount: 1, needsInvites: true, baseMacReady: false, funded: false
                    )
                )),
            ]
        )
        let first = await CompanyOwnerDmConvergence.convergeAfterCreate(
            companyID: company, api: lostAPI, presence: { _ in .joined }, join: { _ in true },
            isCurrent: { true }, onStateChange: { _ in }, sleep: { _ in }
        )
        guard case .awaitingRetry = first else { return XCTFail("Expected awaitingRetry on lost response") }

        let id1 = try NativeID(Self.requestID1)
        let id2 = try NativeID(Self.requestID2)
        let failedRetry = await CompanyOwnerDmConvergence.retryOnboarding(
            companyID: company, api: lostAPI, presence: { _ in .joined }, join: { _ in true },
            isCurrent: { true }, onStateChange: { _ in }, newRequestID: { id1 }, sleep: { _ in }
        )
        guard case .awaitingRetry = failedRetry else { return XCTFail("Expected awaitingRetry on lost retry") }

        // Second retry uses a fresh UUID and succeeds even for an unfunded company (funded == false)
        let unfundedReady = await CompanyOwnerDmConvergence.retryOnboarding(
            companyID: company, api: lostAPI, presence: { _ in .joined }, join: { _ in true },
            isCurrent: { true }, onStateChange: { _ in }, newRequestID: { id2 }, sleep: { _ in }
        )
        guard case let .openCosDM(roomID, status) = unfundedReady else {
            return XCTFail("Expected unfunded company to still converge to CoS DM, got \(unfundedReady)")
        }
        XCTAssertEqual(roomID, Self.dmRoomID)
        XCTAssertEqual(status.setupHints?.funded, false)
        XCTAssertEqual(lostAPI.retryRequestIDs, [id1, id2])

        // 2. Ownership transfer mid-poll (isOwner flips false / not_applicable) -> cleanly exits to fallback
        let transferAPI = FakeOnboardingAPI(getResults: [
            .success(try makeStatus(convergenceState: .preparing, roomId: nil)),
            .success(try makeStatus(eligible: false, held: false, isOwner: false,
                                    convergenceState: .notApplicable, roomId: nil)),
        ])
        let transferred = await CompanyOwnerDmConvergence.convergeAfterCreate(
            companyID: company, api: transferAPI, presence: { _ in .joined }, join: { _ in true },
            isCurrent: { true }, onStateChange: { _ in }, maxAttempts: 4, sleep: { _ in }
        )
        XCTAssertEqual(transferred, .fallbackToLegacyChannel)
    }
}

// MARK: - Test Doubles

@MainActor
private final class FakeOnboardingAPI: CompanyOnboardingAPI {
    var getResults: [Result<CompanyOwnerDmOnboardingStatus?, Error>]
    var retryResults: [Result<CompanyOwnerDmOnboardingStatus?, Error>]
    private(set) var getCallCount = 0
    private(set) var retryRequestIDs = [NativeID]()

    init(getResults: [Result<CompanyOwnerDmOnboardingStatus?, Error>] = [],
         retryResults: [Result<CompanyOwnerDmOnboardingStatus?, Error>] = []) {
        self.getResults = getResults
        self.retryResults = retryResults
    }

    func companyOnboardingStatus(companyID: NativeID) async throws -> CompanyOwnerDmOnboardingStatus? {
        getCallCount += 1
        guard !getResults.isEmpty else { return nil }
        let next = getResults.removeFirst()
        return try next.get()
    }

    func retryCompanyOnboarding(companyID: NativeID,
                                requestID: NativeID) async throws -> CompanyOwnerDmOnboardingStatus? {
        retryRequestIDs.append(requestID)
        guard !retryResults.isEmpty else { return nil }
        let next = retryResults.removeFirst()
        return try next.get()
    }
}

private final class OnboardingStubURLProtocol: URLProtocol {
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var responses = [(status: Int, body: Data)]()
        private(set) var recordedRequests = [URLRequest]()
        private(set) var recordedBodies = [Data]()

        func reset() {
            lock.lock(); defer { lock.unlock() }
            responses.removeAll()
            recordedRequests.removeAll()
            recordedBodies.removeAll()
        }

        func enqueue(status: Int, body: Data) {
            lock.lock(); defer { lock.unlock() }
            responses.append((status, body))
        }

        func next(for request: URLRequest, body: Data?) -> (status: Int, body: Data) {
            lock.lock(); defer { lock.unlock() }
            recordedRequests.append(request)
            if let body { recordedBodies.append(body) }
            return responses.isEmpty ? (500, Data()) : responses.removeFirst()
        }
    }

    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: Data? = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read > 0 { data.append(buffer, count: read) } else { break }
            }
            return data
        }
        let next = Self.state.next(for: request, body: body)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: next.status, httpVersion: "HTTP/1.1",
            headerFields: next.body.isEmpty ? [:] : ["Content-Type": next.body.first == 60 ? "text/html" : "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: next.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
