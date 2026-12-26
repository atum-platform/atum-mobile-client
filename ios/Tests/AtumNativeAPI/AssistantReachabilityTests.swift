import Foundation
import Observation
import XCTest
@testable import AtumChat
@testable import AtumNativeAPI

@available(macOS 14.0, *)
final class AssistantReachabilityTests: XCTestCase {
    private let assistantA = try! NativeID("11111111-1111-4111-8111-1111111111a1")
    private let assistantB = try! NativeID("22222222-2222-4222-8222-2222222222b2")
    private let session1 = try! NativeID("33333333-3333-4333-8333-3333333333c3")
    private let session2 = try! NativeID("44444444-4444-4444-8444-4444444444d4")
    private let visitorPrincipal = try! NativeID("55555555-5555-4555-8555-5555555555e5")
    private let guestContactID = try! NativeID("66666666-6666-4666-8666-6666666666f6")
    private let aliceMXID = "@alice:chat.example"
    private let bobMXID = "@bob:chat.example"
    private let room1 = "!room01:chat.example"
    private let room2 = "!room02:chat.example"

    override func tearDown() {
        ReachabilityURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Helpers

    @MainActor
    private func makeClient() -> NativeDomainClient {
        NativeDomainClient(
            testAuthorization: { forceRefresh in
                forceRefresh ? "bearer-token-refreshed" : "bearer-token-1"
            },
            protocolClasses: [ReachabilityURLProtocol.self]
        )
    }

    private func jsonResponse(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> ReachabilityStubResponse {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        var allHeaders = ["Content-Type": "application/json"]
        for (k, v) in headers { allHeaders[k] = v }
        return ReachabilityStubResponse(status: status, headers: allHeaders, body: data)
    }

    private func fullPolicyJSON(
        audienceMode: String = "friends",
        contactsReach: Bool = true,
        contactMonthlyMicroUsd: Int = 500_000,
        contactsMonthlyBudgetMicroUsd: Int = 10_000_000,
        contactsAllocatedMicroUsd: Int = 500_000,
        contactsSpendMicroUsd: Int = 120_000,
        revision: Int = 3
    ) -> [String: Any] {
        [
            "audienceMode": audienceMode,
            "publicDiscoverable": false,
            "publicBio": "Friendly assistant",
            "publicGreeting": NSNull(),
            "strangerMonthlyMicroUsd": 2_000_000,
            "strangerDailyTurns": 5,
            "strangerMaxMonthlyVisitors": 50,
            "payerMode": "owner_capped",
            "fundingReady": true,
            "contactsReach": contactsReach,
            "contactMonthlyMicroUsd": contactMonthlyMicroUsd,
            "contactsMonthlyBudgetMicroUsd": contactsMonthlyBudgetMicroUsd,
            "contactsAllocatedMicroUsd": contactsAllocatedMicroUsd,
            "contactsSpendMicroUsd": contactsSpendMicroUsd,
            "revision": revision,
        ]
    }

    private func legacyPolicyJSON(audienceMode: String = "only_me", revision: Int = 0) -> [String: Any] {
        [
            "audienceMode": audienceMode,
            "publicDiscoverable": false,
            "publicBio": NSNull(),
            "publicGreeting": NSNull(),
            "strangerMonthlyMicroUsd": 0,
            "strangerDailyTurns": 5,
            "strangerMaxMonthlyVisitors": 50,
            "payerMode": "owner_capped",
            "fundingReady": true,
            "revision": revision,
        ]
    }

    // MARK: - 1. Access Policy Routes (GET & PUT)

    @MainActor
    func testReachabilityRoutesUseTheActivePrincipalInsteadOfTheRosterRowID() async throws {
        let row: [String: Any] = [
            "id": assistantA.rawValue, "principal": assistantB.rawValue, "identity_id": NSNull(),
            "display_name": "Assistant", "slug": NSNull(), "avatar_url": NSNull(), "is_default": true,
            "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "active", "matrixUser": "@agent-abc:chat.example"
        ]
        let roster = try NativeAPI.decode(AgentsResponse.self, from: JSONSerialization.data(withJSONObject: [row]))
        let agent = try XCTUnwrap(roster.agents.first)
        let principal = try XCTUnwrap(AssistantReachabilityContract.routePrincipal(for: agent))
        ReachabilityURLProtocol.state.enqueue(jsonResponse(fullPolicyJSON()))
        _ = try await makeClient().readAssistantAccessPolicy(assistantID: principal)
        XCTAssertEqual(ReachabilityURLProtocol.state.capturedRequests.first?.url?.path,
                       "/api/matrix/v1/agents/\(assistantB.rawValue)/access-policy")
        let retired = try XCTUnwrap(roster.retiring([agent.id]).agents.first)
        XCTAssertNil(AssistantReachabilityContract.routePrincipal(for: retired))
    }

    @MainActor
    func testAccessPolicyGetFullAndLegacyWireShapes() async throws {
        let client = makeClient()
        ReachabilityURLProtocol.state.enqueue(jsonResponse(fullPolicyJSON()))

        let full = try await client.readAssistantAccessPolicy(assistantID: assistantA)
        XCTAssertEqual(full.audienceMode, .friends)
        XCTAssertTrue(full.contactsReachSupported)
        XCTAssertTrue(full.contactsReach)
        XCTAssertTrue(full.effectiveContactsReach)
        XCTAssertEqual(full.contactMonthlyMicroUsd, 500_000)
        XCTAssertEqual(full.contactsMonthlyBudgetMicroUsd, 10_000_000)
        XCTAssertEqual(full.contactsAllocatedMicroUsd, 500_000)
        XCTAssertEqual(full.contactsSpendMicroUsd, 120_000)
        XCTAssertEqual(full.revision, 3)

        let req1 = try XCTUnwrap(ReachabilityURLProtocol.state.capturedRequests.first)
        XCTAssertEqual(req1.httpMethod, "GET")
        XCTAssertEqual(req1.url?.absoluteString,
                       "https://api.atumplatform.com/api/matrix/v1/agents/\(assistantA.rawValue)/access-policy")
        XCTAssertNil(req1.url?.query)
        XCTAssertEqual(req1.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")

        // Legacy Shell payload (reach flag off -> five contacts* fields omitted) must fail closed.
        ReachabilityURLProtocol.state.enqueue(jsonResponse(legacyPolicyJSON(audienceMode: "friends", revision: 1)))
        let legacy = try await client.readAssistantAccessPolicy(assistantID: assistantA)
        XCTAssertFalse(legacy.contactsReachSupported)
        XCTAssertFalse(legacy.contactsReach)
        XCTAssertFalse(legacy.effectiveContactsReach)
        XCTAssertEqual(legacy.contactMonthlyMicroUsd, AssistantReachabilityContract.defaultContactMonthlyMicroUsd)
        XCTAssertEqual(legacy.contactsMonthlyBudgetMicroUsd, AssistantReachabilityContract.defaultContactsMonthlyBudgetMicroUsd)
    }

    @MainActor
    func testTurningOffContactReachPreservesOtherAccessAndNeverClaimsOnlyMe() async throws {
        let cases: [(AssistantAudienceMode, ContactsDiscoveryReachPendingCopy.Key)] = [
            (.friends, .reachTurnOffConfirmBody),
            (.anyoneRequests, .policyModeAnyoneRequestsHelp),
            (.anyoneFrontDesk, .policyModeAnyoneOpenHelp)
        ]
        for (mode, subtitle) in cases {
            let store = AssistantReachabilityStore()
            store.bind(owner: "owner", assistantID: assistantA, api: makeClient())
            ReachabilityURLProtocol.state.enqueue(jsonResponse(fullPolicyJSON(audienceMode: mode.rawValue)))
            await store.refreshPolicy()
            XCTAssertEqual(store.policy?.effectiveContactsReach, true)

            ReachabilityURLProtocol.state.enqueue(jsonResponse(fullPolicyJSON(
                audienceMode: mode.rawValue, contactsReach: false, revision: 4
            )))
            try await store.setContactsReach(enabled: false)
            let request = try XCTUnwrap(ReachabilityURLProtocol.state.capturedRequests.last)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any])
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(body["contactsReach"] as? Bool, false)
            XCTAssertEqual(body["audienceMode"] as? String, mode.rawValue)
            guard case let .ready(model) = store.presentationReachSection else {
                return XCTFail("Missing reach section for \(mode)")
            }
            XCTAssertFalse(model.isToggleOn)
            XCTAssertEqual(model.toggleSubtitle.key, subtitle)
        }
    }

    @MainActor
    func testAccessPolicyPutSendsExactMethodAndStrictAllowedKeys() async throws {
        let client = makeClient()
        ReachabilityURLProtocol.state.enqueue(jsonResponse(fullPolicyJSON(revision: 4)))

        let request = try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 3,
            audienceMode: .friends,
            publicDiscoverable: false,
            publicBio: .set("  Helpful bio  "),
            publicGreeting: .clear,
            contactsReach: true,
            contactMonthlyMicroUsd: 500_000,
            contactsMonthlyBudgetMicroUsd: 10_000_000
        )
        let updated = try await client.updateAssistantAccessPolicy(assistantID: assistantA, request)
        XCTAssertEqual(updated.revision, 4)

        let captured = try XCTUnwrap(ReachabilityURLProtocol.state.capturedRequests.last)
        XCTAssertEqual(captured.httpMethod, "PUT")
        XCTAssertEqual(captured.url?.path, "/api/matrix/v1/agents/\(assistantA.rawValue)/access-policy")
        let bodyObj = try XCTUnwrap(JSONSerialization.jsonObject(with: captured.bodyData) as? [String: Any])
        XCTAssertEqual(bodyObj["expectedRevision"] as? Int, 3)
        XCTAssertEqual(bodyObj["audienceMode"] as? String, "friends")
        XCTAssertEqual(bodyObj["publicBio"] as? String, "Helpful bio")
        XCTAssertTrue(bodyObj["publicGreeting"] is NSNull)
        XCTAssertEqual(bodyObj["contactsReach"] as? Bool, true)
        XCTAssertEqual(bodyObj["contactMonthlyMicroUsd"] as? Int, 500_000)
        XCTAssertEqual(bodyObj["contactsMonthlyBudgetMicroUsd"] as? Int, 10_000_000)
        XCTAssertNil(bodyObj["strangerMonthlyMicroUsd"])

        // When reach fields are nil (legacy deployment), they are omitted completely.
        let legacyReq = try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 4,
            audienceMode: .onlyMe
        )
        let encodedLegacy = try AssistantReachabilityWire.encode(legacyReq)
        let legacyObj = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedLegacy) as? [String: Any])
        XCTAssertEqual(Set(legacyObj.keys), ["expectedRevision", "audienceMode"])
    }

    // MARK: - 2. Contact Blocks, Block & Unblock Routes

    @MainActor
    func testContactBlocksListBlockAndUnblockRoutes() async throws {
        let client = makeClient()

        // GET contacts/blocks
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "blocks": [
                [
                    "visitorMxid": aliceMXID,
                    "visitorPrincipal": visitorPrincipal.rawValue,
                    "blockAllAssistants": false,
                    "blockedAt": "2026-12-13T10:00:00.000Z",
                ]
            ]
        ]))
        let listed = try await client.listAssistantContactBlocks(assistantID: assistantA)
        XCTAssertEqual(listed.blocks.count, 1)
        XCTAssertEqual(listed.blocks[0].visitorMxid, aliceMXID)
        XCTAssertEqual(listed.blocks[0].visitorPrincipal, visitorPrincipal)
        XCTAssertFalse(listed.blocks[0].blockAllAssistants)

        // POST contacts/block
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "blocked": true,
            "visitorMxid": aliceMXID,
            "blockAllAssistants": true,
            "roomsRevoked": 1,
            "roomsTotal": 2,
        ]))
        let blockResp = try await client.blockAssistantContact(
            assistantID: assistantA,
            AssistantContactBlockRequest(visitorMxid: aliceMXID, blockAllAssistants: true, leaveRoom: true)
        )
        XCTAssertTrue(blockResp.blocked)
        XCTAssertTrue(blockResp.blockAllAssistants)
        XCTAssertEqual(blockResp.roomsRevoked, 1)
        XCTAssertEqual(blockResp.roomsTotal, 2)

        // POST contacts/unblock (residual global block when unblockAllAssistants == false)
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "blocked": true,
            "unblocked": false,
            "visitorMxid": aliceMXID,
            "blockedAllAssistants": true,
            "clearedRows": 1,
        ]))
        let partialUnblock = try await client.unblockAssistantContact(
            assistantID: assistantA,
            AssistantContactUnblockRequest(visitorMxid: aliceMXID, unblockAllAssistants: false)
        )
        XCTAssertTrue(partialUnblock.blocked)
        XCTAssertFalse(partialUnblock.unblocked)
        XCTAssertTrue(partialUnblock.blockedAllAssistants)

        // POST contacts/unblock (global)
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "blocked": false,
            "unblocked": true,
            "visitorMxid": aliceMXID,
            "blockedAllAssistants": false,
            "clearedRows": 1,
        ]))
        let fullUnblock = try await client.unblockAssistantContact(
            assistantID: assistantA,
            AssistantContactUnblockRequest(visitorMxid: aliceMXID, unblockAllAssistants: true)
        )
        XCTAssertFalse(fullUnblock.blocked)
        XCTAssertTrue(fullUnblock.unblocked)

        let methodsAndPaths = ReachabilityURLProtocol.state.capturedRequests.map {
            "\($0.httpMethod ?? "") \($0.url?.path ?? "")"
        }
        XCTAssertEqual(methodsAndPaths, [
            "GET /api/matrix/v1/agents/\(assistantA.rawValue)/contacts/blocks",
            "POST /api/matrix/v1/agents/\(assistantA.rawValue)/contacts/block",
            "POST /api/matrix/v1/agents/\(assistantA.rawValue)/contacts/unblock",
            "POST /api/matrix/v1/agents/\(assistantA.rawValue)/contacts/unblock",
        ])
    }

    // MARK: - 3. Strangers List, Approve/Promote, Block & Unblock Routes

    @MainActor
    func testStrangersRoutesPayloadsAndResponses() async throws {
        let client = makeClient()

        // GET strangers
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "sessions": [
                [
                    "id": session1.rawValue,
                    "visitorMxid": aliceMXID,
                    "visitorDisplayName": "Alice",
                    "room": room1,
                    "state": "pending_approval",
                    "introNote": "Hi there",
                    "dailyTurnsLimit": 5,
                    "revision": 1,
                    "createdAt": "2026-12-13T10:00:00+00:00",
                    "lastActivityAt": "2026-12-13T10:05:00+00:00",
                    "revokedAt": NSNull(),
                ]
            ],
            "blocked": [
                [
                    "id": session2.rawValue,
                    "agent": NSNull(),
                    "scope": "all_assistants",
                    "visitorMxid": bobMXID,
                    "visitorDisplayName": "Bob",
                    "createdAt": "2026-12-13T09:00:00+00:00",
                ]
            ],
            "monthlySpendMicroUsd": 250_000,
            "monthlyCapMicroUsd": 5_000_000,
        ]))
        let list = try await client.listAssistantStrangers(assistantID: assistantA)
        XCTAssertEqual(list.sessions.count, 1)
        XCTAssertEqual(list.sessions[0].state, .pendingApproval)
        XCTAssertEqual(list.blocked.count, 1)
        XCTAssertEqual(list.blocked[0].scope, .allAssistants)
        XCTAssertEqual(list.monthlySpendMicroUsd, 250_000)

        // POST strangers/{sessionId}/approve (plain)
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "session": [
                "id": session1.rawValue,
                "visitorMxid": aliceMXID,
                "room": room1,
                "state": "active",
                "dailyTurnsLimit": 5,
                "revision": 2,
            ],
            "promotedToGuest": false,
            "guestContact": NSNull(),
        ]))
        let plainApprove = try await client.approveAssistantStranger(
            assistantID: assistantA,
            sessionID: session1,
            AssistantStrangerApproveRequest(promoteToGuest: false)
        )
        XCTAssertEqual(plainApprove.session.state, .active)
        XCTAssertFalse(plainApprove.promotedToGuest)
        XCTAssertNil(plainApprove.guestContact)
        let plainBody = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try XCTUnwrap(ReachabilityURLProtocol.state.capturedRequests.last).bodyData
        ) as? [String: Any])
        XCTAssertEqual(Set(plainBody.keys), ["promoteToGuest"])

        // POST strangers/{sessionId}/approve (promoteToGuest == true)
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "session": [
                "id": session1.rawValue,
                "visitorMxid": aliceMXID,
                "room": room1,
                "state": "promoted_guest",
                "dailyTurnsLimit": 5,
                "revision": 3,
            ],
            "promotedToGuest": true,
            "guestContact": [
                "id": guestContactID.rawValue,
                "owner": assistantA.rawValue,
                "agent": assistantA.rawValue,
                "mxid": aliceMXID,
                "room": room1,
                "enabled": true,
                "monthly_micro_usd": 500_000,
                "revision": 1,
            ],
        ]))
        let promoted = try await client.approveAssistantStranger(
            assistantID: assistantA,
            sessionID: session1,
            AssistantStrangerApproveRequest(promoteToGuest: true, monthlyMicroUsd: 500_000)
        )
        XCTAssertTrue(promoted.promotedToGuest)
        XCTAssertEqual(promoted.session.state, .promotedGuest)
        XCTAssertEqual(promoted.guestContact?.monthlyMicroUsd, 500_000)

        // POST strangers/{sessionId}/block
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "session": [
                "id": session1.rawValue,
                "visitorMxid": aliceMXID,
                "room": room1,
                "state": "blocked",
                "revision": 4,
                "revokedAt": "2026-12-13T10:10:00+00:00",
            ],
            "blockAllAssistants": false,
            "matrixRevoked": true,
        ]))
        let blocked = try await client.blockAssistantStranger(
            assistantID: assistantA,
            sessionID: session1,
            AssistantStrangerBlockRequest(blockAllAssistants: false, leaveRoom: true)
        )
        XCTAssertEqual(blocked.session.state, .blocked)
        XCTAssertTrue(blocked.matrixRevoked)

        // POST strangers/{sessionId}/unblock (strict `{}` body)
        ReachabilityURLProtocol.state.enqueue(jsonResponse([
            "unblocked": true,
            "removedCount": 1,
            "sessionId": session1.rawValue,
            "visitorMxid": aliceMXID,
        ]))
        let unblocked = try await client.unblockAssistantStranger(assistantID: assistantA, sessionID: session1)
        XCTAssertTrue(unblocked.unblocked)
        XCTAssertEqual(unblocked.removedCount, 1)
        let unblockBody = String(decoding: try XCTUnwrap(ReachabilityURLProtocol.state.capturedRequests.last).bodyData, as: UTF8.self)
        XCTAssertEqual(unblockBody, "{}")
    }

    // MARK: - 4. Path Traversal, Injection, Non-Human MXID & Credential Rejection

    @MainActor
    func testPathSegmentValidationRejectsTraversalAndInjectionBeforeTransport() async {
        let client = makeClient()
        let badSegments = [
            "../other",
            "11111111-1111-4111-8111-1111111111a1/../../admin",
            "11111111-1111-4111-8111-1111111111a1%2f..",
            "11111111-1111-4111-8111-1111111111a1?foo=bar",
            "11111111-1111-4111-8111-1111111111a1#frag",
            "11111111-1111-4111-8111-1111111111A1", // uppercase rejected by NativeID
            "",
            "not-a-uuid",
        ]

        for bad in badSegments {
            do {
                _ = try await client.readAssistantAccessPolicy(assistantID: bad)
                XCTFail("Expected invalidRequest for assistantID=\(bad)")
            } catch let error as NativeDomainClientFailure {
                XCTAssertEqual(error, .invalidRequest, "assistantID=\(bad)")
            } catch {
                XCTFail("Unexpected error \(error) for assistantID=\(bad)")
            }

            do {
                _ = try await client.unblockAssistantStranger(assistantID: assistantA.rawValue, sessionID: bad)
                XCTFail("Expected invalidRequest for sessionID=\(bad)")
            } catch let error as NativeDomainClientFailure {
                XCTAssertEqual(error, .invalidRequest, "sessionID=\(bad)")
            } catch {
                XCTFail("Unexpected error \(error) for sessionID=\(bad)")
            }
        }
        XCTAssertTrue(ReachabilityURLProtocol.state.capturedRequests.isEmpty, "Zero network requests allowed on invalid IDs")
    }

    func testHumanMXIDValidationAndForbiddenCredentialFieldRejection() throws {
        XCTAssertTrue(AssistantReachabilityContract.isValidHumanMXID("@alice:chat.example"))
        XCTAssertFalse(AssistantReachabilityContract.isValidHumanMXID("@agent-0123456789abcdef0123:chat.example"))
        XCTAssertFalse(AssistantReachabilityContract.isValidHumanMXID("@AGENT-0123456789abcdef0123:chat.example"))
        XCTAssertFalse(AssistantReachabilityContract.isValidHumanMXID("@app-calendar:chat.example"))
        XCTAssertFalse(AssistantReachabilityContract.isValidHumanMXID("alice:chat.example"))
        XCTAssertFalse(AssistantReachabilityContract.isValidHumanMXID("@alice,bob:chat.example"))
        XCTAssertThrowsError(try AssistantContactBlockRequest(visitorMxid: "@agent-0123456789abcdef0123:chat.example"))

        // Forbidden credential fields inside additive server payload must fail decoding.
        var poisoned = fullPolicyJSON()
        poisoned["accessToken"] = "secret-should-fail"
        let data = try JSONSerialization.data(withJSONObject: poisoned)
        XCTAssertThrowsError(try AssistantReachabilityWire.decode(AssistantAccessPolicy.self, from: data))
    }

    // MARK: - 5. Refusal Decoding, Fail-Closed 404/403/503, 401 Refresh & Zero-PII Descriptions

    @MainActor
    func testEveryWireRefusalAndFailClosedStatusMapsCorrectly() async throws {
        let client = makeClient()

        // 404 HTML (older Shell) -> .disabled
        ReachabilityURLProtocol.state.enqueue(ReachabilityStubResponse(
            status: 404,
            headers: ["Content-Type": "text/html"],
            body: Data("<html>Not Found</html>".utf8)
        ))
        do {
            _ = try await client.readAssistantAccessPolicy(assistantID: assistantA)
            XCTFail("Expected disabled")
        } catch let error as AssistantReachabilityWireError {
            XCTAssertEqual(error, .disabled)
        }

        ReachabilityURLProtocol.state.enqueue(ReachabilityStubResponse(
            status: 403, headers: ["Content-Type": "text/html"], body: Data("Forbidden".utf8)))
        do {
            _ = try await client.readAssistantAccessPolicy(assistantID: assistantA)
            XCTFail("Expected denied")
        } catch let error as AssistantReachabilityWireError {
            XCTAssertEqual(error, .denied)
        }

        // 404 matrix_404 on feature read -> .disabled; on item mutation -> .notFound
        ReachabilityURLProtocol.state.enqueue(jsonResponse(["error": "matrix_404"], status: 404))
        do {
            _ = try await client.listAssistantStrangers(assistantID: assistantA)
            XCTFail("Expected disabled")
        } catch let error as AssistantReachabilityWireError {
            XCTAssertEqual(error, .disabled)
        }

        ReachabilityURLProtocol.state.enqueue(jsonResponse(["error": "matrix_404"], status: 404))
        do {
            _ = try await client.unblockAssistantStranger(assistantID: assistantA, sessionID: session1)
            XCTFail("Expected notFound")
        } catch let error as AssistantReachabilityWireError {
            XCTAssertEqual(error, .notFound)
        }

        // 403 refusals
        for (reason, expected): (String?, AssistantReachabilityWireError) in [
            (nil, .denied),
            ("public_discovery_unavailable", .publicDiscoveryUnavailable),
            ("public_agent_unavailable", .publicAgentUnavailable),
            ("friends_only", .friendsOnly),
        ] {
            var payload: [String: Any] = ["error": "matrix_403"]
            if let reason { payload["details"] = ["reason": reason] }
            let decoded = try AssistantReachabilityWireError.decode(
                status: 403,
                body: try JSONSerialization.data(withJSONObject: payload)
            )
            XCTAssertEqual(decoded, expected)
        }

        // 409 refusals including budget_below_allocated with allocatedMicroUsd
        let budgetErr = try AssistantReachabilityWireError.decode(
            status: 409,
            body: try JSONSerialization.data(withJSONObject: [
                "error": "matrix_409",
                "details": ["reason": "budget_below_allocated", "allocatedMicroUsd": 750_000],
            ])
        )
        XCTAssertEqual(budgetErr, .budgetBelowAllocated(allocatedMicroUsd: 750_000))
        XCTAssertFalse(budgetErr.description.contains("750000"), "Error description must never leak figures or PII")

        for (reason, expected): (String?, AssistantReachabilityWireError) in [
            (nil, .conflict),
            ("funding_required", .fundingRequired),
            ("stranger_funding_required", .strangerFundingRequired),
            ("assistant_not_ready", .assistantNotReady),
            ("payment_selection_required", .paymentSelectionRequired),
        ] {
            var payload: [String: Any] = ["error": "matrix_409"]
            if let reason { payload["details"] = ["reason": reason] }
            let decoded = try AssistantReachabilityWireError.decode(
                status: 409,
                body: try JSONSerialization.data(withJSONObject: payload)
            )
            XCTAssertEqual(decoded, expected)
        }

        // 429 refusals with Retry-After
        for (reason, expected): (String?, AssistantReachabilityWireError) in [
            ("contacts_budget_exhausted", .contactsBudgetExhausted(retryAfterSeconds: 1800)),
            ("public_agent_visitor_cap", .publicAgentVisitorCap(retryAfterSeconds: 1800)),
            ("rate_limited", .rateLimited(retryAfterSeconds: 1800)),
        ] {
            var payload: [String: Any] = ["error": "matrix_429"]
            if let reason { payload["details"] = ["reason": reason] }
            let decoded = try AssistantReachabilityWireError.decode(
                status: 429,
                headers: ["Retry-After": "1800"],
                body: try JSONSerialization.data(withJSONObject: payload)
            )
            XCTAssertEqual(decoded, expected)
        }

        // 503 flag-off / unavailable (both JSON and non-JSON)
        let u1 = try AssistantReachabilityWireError.decode(
            status: 503,
            body: try JSONSerialization.data(withJSONObject: ["error": "matrix_503"])
        )
        let u2 = try AssistantReachabilityWireError.decode(status: 503, body: Data("Service Unavailable".utf8))
        XCTAssertEqual(u1, .unavailable)
        XCTAssertEqual(u2, .unavailable)

        // 401 triggers single-flight bearer refresh and succeeds on retry
        ReachabilityURLProtocol.state.enqueue(jsonResponse(["error": "matrix_401"], status: 401))
        ReachabilityURLProtocol.state.enqueue(jsonResponse(fullPolicyJSON(revision: 9)))
        let refreshedPolicy = try await client.readAssistantAccessPolicy(assistantID: assistantA)
        XCTAssertEqual(refreshedPolicy.revision, 9)
        let lastTwo = ReachabilityURLProtocol.state.capturedRequests.suffix(2)
        XCTAssertEqual(lastTwo.first?.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
        XCTAssertEqual(lastTwo.last?.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-refreshed")
    }

    // MARK: - 6. Policy Draft & Approve Request Validation

    func testPolicyAndApproveRequestValidationInvariants() {
        XCTAssertThrowsError(try AssistantAccessPolicyUpdateRequest(expectedRevision: -1, audienceMode: .onlyMe)) { err in
            XCTAssertEqual(err as? AssistantAccessPolicyValidationError, .invalidRevision)
        }
        XCTAssertThrowsError(try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 0, audienceMode: .onlyMe, publicDiscoverable: true
        )) { err in
            XCTAssertEqual(err as? AssistantAccessPolicyValidationError, .discoverableRequiresNonPrivateMode)
        }
        XCTAssertThrowsError(try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 0, audienceMode: .onlyMe, contactsReach: true
        )) { err in
            XCTAssertEqual(err as? AssistantAccessPolicyValidationError, .contactsReachRequiresNonPrivateMode)
        }
        XCTAssertThrowsError(try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 0, audienceMode: .anyoneFrontDesk, strangerMonthlyMicroUsd: 0
        )) { err in
            XCTAssertEqual(err as? AssistantAccessPolicyValidationError, .frontDeskRequiresPositiveStrangerCap)
        }
        XCTAssertThrowsError(try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 0,
            audienceMode: .friends,
            contactsReach: true,
            contactMonthlyMicroUsd: 2_000_000,
            contactsMonthlyBudgetMicroUsd: 1_000_000
        )) { err in
            XCTAssertEqual(err as? AssistantAccessPolicyValidationError, .contactCapExceedsMonthlyBudget)
        }
        XCTAssertThrowsError(try AssistantAccessPolicyUpdateRequest(
            expectedRevision: 0,
            audienceMode: .friends,
            contactsReach: true,
            contactMonthlyMicroUsd: 0,
            contactsMonthlyBudgetMicroUsd: 10_000_000
        )) { err in
            XCTAssertEqual(err as? AssistantAccessPolicyValidationError, .contactCapRequiresPositiveWhenReachEnabled)
        }
        XCTAssertThrowsError(try AssistantStrangerApproveRequest(promoteToGuest: false, monthlyMicroUsd: 500_000))
        XCTAssertThrowsError(try AssistantStrangerApproveRequest(promoteToGuest: true, monthlyMicroUsd: nil))
        XCTAssertThrowsError(try AssistantStrangerApproveRequest(promoteToGuest: true, monthlyMicroUsd: 0))
    }

    // MARK: - 7. Store Fail-Closed States, Account/Assistant Switch Fencing & Concurrency Races

    @MainActor
    func testStoreFailClosedOnDisabledAndPreservesSnapshotOnTransientError() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        store.bind(owner: "owner-1", assistantID: assistantA, api: mock)

        // 404 -> .disabled (never fakes enabled or off)
        mock.policyReadHandler = { _ in throw AssistantReachabilityWireError.disabled }
        await store.refreshPolicy()
        XCTAssertEqual(store.policyState, .disabled)
        XCTAssertNil(store.policy)
        XCTAssertEqual(store.presentationReachSection, .hidden)

        // 403 denied -> .disabled
        mock.policyReadHandler = { _ in throw AssistantReachabilityWireError.denied }
        await store.refreshPolicy()
        XCTAssertEqual(store.policyState, .disabled)

        // 503 with no prior snapshot -> .unavailable (presentation shows read error, never "Off")
        mock.policyReadHandler = { _ in throw AssistantReachabilityWireError.unavailable }
        await store.refreshPolicy()
        XCTAssertEqual(store.policyState, .unavailable)
        XCTAssertEqual(store.presentationReachSection, .readError(banner: .reachReadErrorBanner))

        // Load real snapshot, then hit transient 503 -> preserves snapshot + marks stale!
        let loadedPolicy = try AssistantAccessPolicy(
            audienceMode: .friends,
            publicDiscoverable: false,
            publicBio: nil,
            publicGreeting: nil,
            strangerMonthlyMicroUsd: 0,
            strangerDailyTurns: 5,
            strangerMaxMonthlyVisitors: 50,
            fundingReady: true,
            contactsReachSupported: true,
            contactsReach: true,
            contactMonthlyMicroUsd: 500_000,
            contactsMonthlyBudgetMicroUsd: 10_000_000,
            contactsAllocatedMicroUsd: 1_500_000,
            contactsSpendMicroUsd: 250_000,
            revision: 2
        )
        mock.policyReadHandler = { _ in loadedPolicy }
        await store.refreshPolicy()
        XCTAssertEqual(store.policy, loadedPolicy)
        XCTAssertFalse(store.isPolicyStale)

        mock.policyReadHandler = { _ in throw AssistantReachabilityWireError.unavailable }
        await store.refreshPolicy()
        XCTAssertEqual(store.policy, loadedPolicy, "Transient failure must never blank loaded policy")
        XCTAssertTrue(store.isPolicyStale)
        XCTAssertEqual(store.lastPolicyError, .unavailable)

        // Client-side pre-validation prevents lowering budget below allocated
        do {
            _ = try await store.setContactsReach(enabled: true, contactMonthlyMicroUsd: 500_000, contactsMonthlyBudgetMicroUsd: 1_000_000)
            XCTFail("Expected contactsBudgetBelowAllocated")
        } catch let failure as AssistantReachabilityFailure {
            XCTAssertEqual(failure, .validation(.contactsBudgetBelowAllocated(allocatedMicroUsd: 1_500_000)))
            let mapped = AssistantReachabilityPresentation.RefusalReason(failure)
            XCTAssertEqual(mapped, .budgetBelowAllocated(allocatedMicroUsd: 1_500_000))
            let line = AssistantReachabilityPresentation.ownerReachError(try XCTUnwrap(mapped))
            XCTAssertTrue(line.resolve(locale: "en").contains("US$1.50"))
        }
    }

    @MainActor
    func testStoreAccountAndAssistantSwitchFencingDiscardsStaleInFlightWritesAndReads() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        store.bind(owner: "owner-A", assistantID: assistantA, api: mock)

        let gate = AsyncGate()
        let stalePolicy = try AssistantAccessPolicy(
            audienceMode: .friends,
            publicDiscoverable: false,
            publicBio: nil,
            publicGreeting: nil,
            strangerMonthlyMicroUsd: 0,
            strangerDailyTurns: 5,
            strangerMaxMonthlyVisitors: 50,
            fundingReady: true,
            contactsReachSupported: true,
            contactsReach: true,
            revision: 5
        )
        mock.policyReadHandler = { _ in
            await gate.wait()
            return stalePolicy
        }

        // Start policy refresh for (owner-A, assistantA)
        let readTask = Task { @MainActor in await store.refreshPolicy() }
        await gate.waitUntilArrived()

        // Switch assistant before read returns -> must wipe & fence!
        store.bind(owner: "owner-A", assistantID: assistantB, api: mock)
        XCTAssertEqual(store.policyState, .idle)
        XCTAssertNil(store.policy)

        await gate.releaseAll()
        await readTask.value
        XCTAssertNil(store.policy, "Late read from assistantA must never leak into assistantB")
        XCTAssertEqual(store.policyState, .idle)

        // Now test switching account mid-mutation (blockContact) -> cancelled, zero state mutation!
        let writeGate = AsyncGate()
        mock.blockContactHandler = { _, req in
            await writeGate.wait()
            return try AssistantContactBlockResponse(
                visitorMxid: req.visitorMxid,
                blockAllAssistants: req.blockAllAssistants,
                roomsRevoked: 1,
                roomsTotal: 1
            )
        }
        let writeTask = Task { @MainActor () -> Result<AssistantContactBlockResponse, Error> in
            do {
                return .success(try await store.blockContact(visitorMxid: self.aliceMXID))
            } catch {
                return .failure(error)
            }
        }
        await writeGate.waitUntilArrived()
        XCTAssertTrue(store.inFlightContactMXIDs.contains(aliceMXID))

        // Sign out and sign in as owner-B (and also verify A -> nil -> A fencing)
        store.signOut()
        XCTAssertTrue(store.inFlightContactMXIDs.isEmpty)
        store.bind(owner: "owner-A", assistantID: assistantB, api: mock)

        await writeGate.releaseAll()
        let result = await writeTask.value
        if case let .failure(error) = result {
            XCTAssertEqual(error as? AssistantReachabilityFailure, .cancelled)
        } else {
            XCTFail("Expected stale mutation to be cancelled across sign-out/re-bind")
        }
        XCTAssertFalse(store.isContactBlocksStale, "Late write must not mark new session stale")
    }

    @MainActor
    func testStoreSingleFlightPreventsConcurrentPolicyContactAndStrangerRaces() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        store.bind(owner: "owner-1", assistantID: assistantA, api: mock)

        // 1. Concurrent policy save race
        let policyGate = AsyncGate()
        let updatedPolicy = try AssistantAccessPolicy(
            audienceMode: .friends,
            publicDiscoverable: false,
            publicBio: nil,
            publicGreeting: nil,
            strangerMonthlyMicroUsd: 0,
            strangerDailyTurns: 5,
            strangerMaxMonthlyVisitors: 50,
            fundingReady: true,
            contactsReachSupported: true,
            contactsReach: true,
            revision: 1
        )
        mock.policyUpdateHandler = { _, _ in
            await policyGate.wait()
            return updatedPolicy
        }
        let req = try AssistantAccessPolicyUpdateRequest(expectedRevision: 0, audienceMode: .friends, contactsReach: true)
        let p1 = Task { @MainActor in try await store.updatePolicy(req) }
        await policyGate.waitUntilArrived()
        XCTAssertTrue(store.isSavingPolicy)

        do {
            _ = try await store.updatePolicy(req)
            XCTFail("Expected mutationInFlight for overlapping policy write")
        } catch let failure as AssistantReachabilityFailure {
            XCTAssertEqual(failure, .mutationInFlight)
        }
        await policyGate.releaseAll()
        let saved = try await p1.value
        XCTAssertEqual(saved.revision, 1)
        XCTAssertFalse(store.isSavingPolicy)

        // 2. Concurrent block/unblock on SAME MXID rejected; DIFFERENT MXIDs allowed concurrently
        let blockGate = AsyncGate()
        mock.blockContactHandler = { _, req in
            if req.visitorMxid == self.aliceMXID {
                await blockGate.wait()
            }
            return try AssistantContactBlockResponse(
                visitorMxid: req.visitorMxid,
                blockAllAssistants: req.blockAllAssistants,
                roomsRevoked: 0,
                roomsTotal: 0
            )
        }
        let bAlice = Task { @MainActor in try await store.blockContact(visitorMxid: self.aliceMXID) }
        await blockGate.waitUntilArrived()

        // Same MXID unblock rejected while block is in flight
        do {
            _ = try await store.unblockContact(visitorMxid: aliceMXID)
            XCTFail("Expected mutationInFlight for same MXID")
        } catch let failure as AssistantReachabilityFailure {
            XCTAssertEqual(failure, .mutationInFlight)
        }

        // Different MXID succeeds concurrently
        let bBob = try await store.blockContact(visitorMxid: bobMXID)
        XCTAssertEqual(bBob.visitorMxid, bobMXID)

        await blockGate.releaseAll()
        _ = try await bAlice.value
        XCTAssertTrue(store.inFlightContactMXIDs.isEmpty)

        // 3. Concurrent stranger approve/block on SAME sessionID rejected
        let strangerGate = AsyncGate()
        mock.approveStrangerHandler = { _, sid, _ in
            await strangerGate.wait()
            return try AssistantStrangerApproveResponse(
                session: AssistantStrangerSessionMutationSummary(
                    id: sid, visitorMxid: self.aliceMXID, room: self.room1,
                    state: .active, dailyTurnsLimit: 5, revision: 2
                ),
                promotedToGuest: false,
                guestContact: nil
            )
        }
        let s1Task = Task { @MainActor in try await store.approveStranger(sessionID: self.session1) }
        await strangerGate.waitUntilArrived()
        do {
            _ = try await store.blockStranger(sessionID: session1)
            XCTFail("Expected mutationInFlight for overlapping stranger action")
        } catch let failure as AssistantReachabilityFailure {
            XCTAssertEqual(failure, .mutationInFlight)
        }
        await strangerGate.releaseAll()
        let approved = try await s1Task.value
        XCTAssertEqual(approved.session.state, .active)
        XCTAssertTrue(store.inFlightStrangerSessionIDs.isEmpty)
    }

    @MainActor
    func testRenewalRetiresWritesAndPreventsDispatchThroughTheOldClient() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        store.bind(owner: "owner", assistantID: assistantA, api: mock)
        let gate = AsyncGate()
        mock.policyUpdateHandler = { _, _ in
            await gate.wait()
            throw AssistantReachabilityWireError.fundingRequired
        }
        let request = try AssistantAccessPolicyUpdateRequest(expectedRevision: 0, audienceMode: .friends)
        let write = Task { try await store.updatePolicy(request) }
        await gate.waitUntilArrived()
        XCTAssertTrue(store.isSavingPolicy)
        XCTAssertEqual(mock.policyGate?(), true)
        store.setAPI(MockReachabilityAPI())
        XCTAssertFalse(store.isSavingPolicy)
        XCTAssertEqual(mock.policyGate?(), false)
        await gate.releaseAll()
        do { _ = try await write.value; XCTFail("Stale write was accepted") }
        catch { XCTAssertEqual(error as? AssistantReachabilityFailure, .cancelled) }
        XCTAssertNil(store.lastPolicyError)
    }

    @MainActor
    private func loadVisitor(_ store: AssistantReachabilityStore, _ mock: MockReachabilityAPI) async throws {
        let visitor = try AssistantStrangerSession(id: session1, visitorMxid: aliceMXID,
            visitorDisplayName: "Alice", room: room1, state: .active, introNote: nil,
            dailyTurnsLimit: 5, revision: 1, createdAt: "2026-12-13T10:00:00Z",
            lastActivityAt: "2026-12-13T10:00:00Z")
        mock.listStrangersHandler = { _ in
            try AssistantStrangersListResponse(sessions: [visitor], blocked: [],
                                               monthlySpendMicroUsd: 0, monthlyCapMicroUsd: 0)
        }
        await store.refreshStrangers()
    }

    @MainActor
    func testSafetyRejectsMismatchesAndRecoversWithoutReportingTwice() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        let safety = MockSafetyHandler()
        store.bind(owner: "owner", assistantID: assistantA, api: mock)
        store.setSafetyHandler(safety)
        try await loadVisitor(store, mock)
        for (room, visitor, id) in [(room2, aliceMXID, session1), (room1, bobMXID, session1), (room1, aliceMXID, session2)] {
            do {
                _ = try await store.performSafetyAction(roomID: room, visitorMxid: visitor, sessionID: id,
                                                       action: .reportOnly, reason: .spam)
                XCTFail("Mismatched session")
            } catch { XCTAssertEqual(error as? AssistantReachabilityFailure, .invalid) }
        }
        XCTAssertTrue(safety.reportedRooms.isEmpty)
        mock.blockStrangerHandler = { _, sid, _ in
            try AssistantStrangerBlockResponse(session: AssistantStrangerSessionMutationSummary(
                id: sid, visitorMxid: self.aliceMXID, room: self.room1, state: .blocked, revision: 2),
                blockAllAssistants: false, matrixRevoked: false)
        }
        safety.cannotLeave = true
        let partial = try await store.performSafetyAction(roomID: room1, visitorMxid: aliceMXID,
            sessionID: session1, action: .reportBlockAndLeave, reason: .spam)
        XCTAssertEqual(partial, .init(reported: true, blocked: true, leftRoom: false))
        XCTAssertEqual(store.presentationStrangersSections.blocked.count, 1)
        XCTAssertTrue(store.inFlightSafetyRoomIDs.isEmpty)
        safety.cannotLeave = false
        _ = try await store.performSafetyAction(roomID: room1, visitorMxid: aliceMXID,
                                                sessionID: session1, action: .leaveOnly)
        XCTAssertEqual(safety.reportedRooms, [room1])
        XCTAssertEqual(safety.leftRooms, [room1])
        mock.unblockStrangerHandler = { _, id in
            try AssistantStrangerUnblockResponse(removedCount: 1, sessionId: id, visitorMxid: self.aliceMXID)
        }
        let changed = XCTestExpectation(description: "Blocked section invalidated")
        let before = withObservationTracking {
            store.presentationStrangersSections.blocked.count
        } onChange: { changed.fulfill() }
        XCTAssertEqual(before, 1)
        _ = try await store.unblockStranger(sessionID: session1)
        let result = await XCTWaiter.fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(store.strangerSession(id: session1)?.state, .blocked)
        XCTAssertTrue(store.presentationStrangersSections.blocked.isEmpty)
        XCTAssertFalse(store.isContactBlocked(mxid: aliceMXID))
    }

    @MainActor
    func testVisitorBlockWithoutMatrixMembershipAndStaleList() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        store.bind(owner: "owner", assistantID: assistantA, api: mock)
        try await loadVisitor(store, mock)
        let stale = try XCTUnwrap(store.strangersSnapshot)
        let gate = AsyncGate()
        mock.listStrangersHandler = { _ in await gate.wait(); return stale }
        let read = Task { await store.refreshStrangers() }
        await gate.waitUntilArrived()
        mock.blockStrangerHandler = { _, sid, _ in
            try AssistantStrangerBlockResponse(session: AssistantStrangerSessionMutationSummary(
                id: sid, visitorMxid: self.aliceMXID, room: self.room1, state: .blocked, revision: 2),
                blockAllAssistants: false, matrixRevoked: false)
        }
        do {
            _ = try await store.performSafetyAction(roomID: room1, visitorMxid: aliceMXID,
                sessionID: session1, action: .reportBlockAndLeave, reason: .other)
            XCTFail("No report handler")
        } catch { XCTAssertEqual(error as? AssistantReachabilityFailure, .unavailable) }
        XCTAssertFalse(store.isContactBlocked(mxid: aliceMXID))
        let result = try await store.performSafetyAction(roomID: room1, visitorMxid: aliceMXID,
                                                        sessionID: session1, action: .blockOnly)
        XCTAssertEqual(result, .init(reported: false, blocked: true, leftRoom: false))
        await gate.releaseAll()
        await read.value
        XCTAssertTrue(store.isContactBlocked(mxid: aliceMXID))
        XCTAssertEqual(store.strangerSession(id: session1)?.state, .blocked)
        mock.policyReadHandler = { _ in throw AssistantReachabilityWireError.denied }
        await store.refreshPolicy()
        XCTAssertNil(store.strangersSnapshot)
        XCTAssertFalse(store.isContactBlocked(mxid: aliceMXID))
    }

    @MainActor
    func testAppReviewSafetyActionCoordinationReportBlockAndLeave() async throws {
        let store = AssistantReachabilityStore()
        let mock = MockReachabilityAPI()
        let safety = MockSafetyHandler()
        store.bind(owner: "owner-1", assistantID: assistantA, api: mock)
        store.setSafetyHandler(safety)
        try await loadVisitor(store, mock)

        mock.blockStrangerHandler = { _, sid, req in
            try AssistantStrangerBlockResponse(
                session: AssistantStrangerSessionMutationSummary(
                    id: sid, visitorMxid: self.aliceMXID, room: self.room1,
                    state: .blocked, revision: 2, revokedAt: "2026-12-13T10:15:00Z"
                ),
                blockAllAssistants: req.blockAllAssistants,
                matrixRevoked: true
            )
        }

        let result = try await store.performSafetyAction(
            roomID: room1,
            visitorMxid: aliceMXID,
            sessionID: session1,
            action: .reportBlockAndLeave,
            reason: .harassment,
            blockAllAssistants: true
        )
        XCTAssertEqual(result, AssistantSafetyActionResult(reported: true, blocked: true, leftRoom: true))
        XCTAssertEqual(safety.reportedRooms, [room1])
        XCTAssertEqual(safety.reportedReasons, [.harassment])
        XCTAssertEqual(safety.leftRooms, [room1])

        // Report action without reason fails validation immediately
        do {
            _ = try await store.performSafetyAction(
                roomID: room2,
                visitorMxid: bobMXID,
                action: .reportOnly,
                reason: nil
            )
            XCTFail("Expected invalid when report reason is missing")
        } catch let failure as AssistantReachabilityFailure {
            XCTAssertEqual(failure, .invalid)
        }
    }
}

// MARK: - Test Doubles

private struct ReachabilityStubResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

private struct CapturedRequest: Sendable {
    let url: URL?
    let httpMethod: String?
    let headers: [String: String]
    let bodyData: Data

    func value(forHTTPHeaderField name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

private final class ReachabilityProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [ReachabilityStubResponse] = []
    private var captured: [CapturedRequest] = []

    var capturedRequests: [CapturedRequest] {
        lock.withLock { captured }
    }

    func enqueue(_ response: ReachabilityStubResponse) {
        lock.withLock { queue.append(response) }
    }

    func recordAndDequeue(_ request: URLRequest) -> ReachabilityStubResponse {
        let body: Data
        if let direct = request.httpBody {
            body = direct
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&chunk, maxLength: chunk.count)
                if n > 0 { buffer.append(chunk, count: n) } else { break }
            }
            body = buffer
        } else {
            body = Data()
        }
        let item = CapturedRequest(
            url: request.url,
            httpMethod: request.httpMethod,
            headers: request.allHTTPHeaderFields ?? [:],
            bodyData: body
        )
        return lock.withLock {
            captured.append(item)
            if queue.isEmpty {
                return ReachabilityStubResponse(status: 503, headers: ["Content-Type": "application/json"],
                                                body: Data("{\"error\":\"matrix_503\"}".utf8))
            }
            return queue.removeFirst()
        }
    }

    func reset() {
        lock.withLock {
            queue.removeAll()
            captured.removeAll()
        }
    }
}

private final class ReachabilityURLProtocol: URLProtocol {
    static let state = ReachabilityProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let stub = Self.state.recordAndDequeue(request)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !stub.body.isEmpty {
            client?.urlProtocol(self, didLoad: stub.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class MockReachabilityAPI: AssistantReachabilityAPI {
    var policyReadHandler: ((NativeID) async throws -> AssistantAccessPolicy)?
    var policyGate: NativeDispatchGate?
    var policyUpdateHandler: ((NativeID, AssistantAccessPolicyUpdateRequest) async throws -> AssistantAccessPolicy)?
    var listBlocksHandler: ((NativeID) async throws -> AssistantContactBlocksResponse)?
    var blockContactHandler: ((NativeID, AssistantContactBlockRequest) async throws -> AssistantContactBlockResponse)?
    var unblockContactHandler: ((NativeID, AssistantContactUnblockRequest) async throws -> AssistantContactUnblockResponse)?
    var listStrangersHandler: ((NativeID) async throws -> AssistantStrangersListResponse)?
    var approveStrangerHandler: ((NativeID, NativeID, AssistantStrangerApproveRequest) async throws -> AssistantStrangerApproveResponse)?
    var blockStrangerHandler: ((NativeID, NativeID, AssistantStrangerBlockRequest) async throws -> AssistantStrangerBlockResponse)?
    var unblockStrangerHandler: ((NativeID, NativeID) async throws -> AssistantStrangerUnblockResponse)?

    func readAssistantAccessPolicy(assistantID: NativeID) async throws -> AssistantAccessPolicy {
        guard let handler = policyReadHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID)
    }

    func updateAssistantAccessPolicy(assistantID: NativeID,
                                     _ request: AssistantAccessPolicyUpdateRequest,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> AssistantAccessPolicy {
        policyGate = isCurrent
        guard let handler = policyUpdateHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, request)
    }

    func listAssistantContactBlocks(assistantID: NativeID) async throws -> AssistantContactBlocksResponse {
        guard let handler = listBlocksHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID)
    }

    func blockAssistantContact(assistantID: NativeID,
                               _ request: AssistantContactBlockRequest,
                               isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactBlockResponse {
        guard let handler = blockContactHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, request)
    }

    func unblockAssistantContact(assistantID: NativeID,
                                 _ request: AssistantContactUnblockRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactUnblockResponse {
        guard let handler = unblockContactHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, request)
    }

    func listAssistantStrangers(assistantID: NativeID) async throws -> AssistantStrangersListResponse {
        guard let handler = listStrangersHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID)
    }

    func approveAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  _ request: AssistantStrangerApproveRequest,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerApproveResponse {
        guard let handler = approveStrangerHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, sessionID, request)
    }

    func blockAssistantStranger(assistantID: NativeID,
                                sessionID: NativeID,
                                _ request: AssistantStrangerBlockRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerBlockResponse {
        guard let handler = blockStrangerHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, sessionID, request)
    }

    func unblockAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerUnblockResponse {
        guard let handler = unblockStrangerHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, sessionID)
    }
}

@MainActor
private final class MockSafetyHandler: AssistantSafetyActionHandler {
    var reportedRooms: [String] = []
    var reportedReasons: [AssistantSafetyReportReason] = []
    var leftRooms: [String] = []
    var cannotLeave = false

    func submitStrangerReport(roomID: String, visitorMxid: String, reason: AssistantSafetyReportReason) async throws {
        reportedRooms.append(roomID)
        reportedReasons.append(reason)
    }

    func leaveStrangerRoom(roomID: String) async throws {
        if cannotLeave { throw AssistantReachabilityFailure.unavailable }
        leftRooms.append(roomID)
    }
}

private actor AsyncGate {
    private var arrived = false
    private var released = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        arrived = true
        for c in arrivalWaiters { c.resume() }
        arrivalWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { c in releaseWaiters.append(c) }
    }

    func waitUntilArrived() async {
        if arrived { return }
        await withCheckedContinuation { c in arrivalWaiters.append(c) }
    }

    func releaseAll() {
        released = true
        for c in releaseWaiters { c.resume() }
        releaseWaiters.removeAll()
    }
}
