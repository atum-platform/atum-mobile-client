import Foundation
import XCTest
@testable import AtumNativeAPI

final class GoogleConnectionsAndProposalsTests: XCTestCase {

    // MARK: - B-S1: Forward-Compatible AccountConnections + Google Projection

    func testAccountConnectionsDecodesGBrainUnknownCloudIDsAndExtraFieldsAlongsideKnownRows() throws {
        let payload = Data("""
        {
          "profile": "atum.account-connections/1",
          "futureRegistryFlag": true,
          "connections": [
            {
              "id": "codex",
              "kind": "plan",
              "provider": "codex",
              "custody": "device",
              "status": "connected",
              "devices": [
                {
                  "deviceServiceId": "11111111-1111-4111-8111-11111111abcd",
                  "displayName": "MacBook Pro",
                  "status": "connected",
                  "observedAt": 1795000000000,
                  "futureDeviceMeta": "ok"
                }
              ],
              "models": [
                {
                  "id": "gpt-6",
                  "displayName": "GPT-6",
                  "futureModelFlag": 1
                }
              ],
              "reach": { "chat": "relay", "work": "native", "agents": "all", "futureReach": true },
              "futurePlanKey": "ignored"
            },
            {
              "id": "google",
              "kind": "integration",
              "provider": "google",
              "custody": "cloud",
              "status": "needs_attention",
              "reach": { "chat": "direct", "work": "none", "agents": "all" },
              "services": ["gmail", "calendar"],
              "reason": "token_expired"
            },
            {
              "id": "drive",
              "kind": "integration",
              "provider": "drive",
              "custody": "cloud",
              "status": "connected",
              "reach": { "chat": "direct", "work": "none", "agents": "all" }
            },
            {
              "id": "gbrain",
              "kind": "integration",
              "provider": "gbrain",
              "custody": "cloud",
              "status": "connected",
              "reach": { "chat": "direct", "work": "none", "agents": "all" },
              "syncHealth": "healthy"
            },
            {
              "id": "knowledge:vault-alpha",
              "kind": "memory",
              "provider": "knowledge:vault-alpha",
              "custody": "cloud",
              "status": "not_connected",
              "reach": { "chat": "none", "work": "none", "agents": "all" }
            }
          ]
        }
        """.utf8)

        let decoded = try NativeAPI.decode(AccountConnections.self, from: payload)
        XCTAssertEqual(decoded.connections.map(\.id), [
            "codex", "google", "drive", "gbrain", "knowledge:vault-alpha"
        ])
        XCTAssertEqual(decoded.connections[0].plan, .codex)
        XCTAssertEqual(decoded.connections[3].id, "gbrain")
        XCTAssertEqual(decoded.connections[3].kind, .integration)
        XCTAssertEqual(decoded.connections[3].status, .connected)
        XCTAssertEqual(decoded.connections[4].id, "knowledge:vault-alpha")
        XCTAssertEqual(decoded.connections[4].kind, .unknown)

        // Existing security invariants remain strictly enforced:
        // credential fields rejected at any nesting level, uppercase home_hub rejected, provider mismatch rejected.
        let withSecret = Data("""
        {"profile":"atum.account-connections/1","connections":[
          {"id":"gbrain","kind":"integration","provider":"gbrain","custody":"cloud","status":"connected",
           "reach":{"chat":"direct","work":"none","agents":"all"},"accessToken":"nope"}
        ]}
        """.utf8)
        XCTAssertThrowsError(try NativeAPI.decode(AccountConnections.self, from: withSecret))

        let badID = Data("""
        {"profile":"atum.account-connections/1","connections":[
          {"id":"../gbrain","kind":"integration","provider":"../gbrain","custody":"cloud","status":"connected",
           "reach":{"chat":"direct","work":"none","agents":"all"}}
        ]}
        """.utf8)
        XCTAssertThrowsError(try NativeAPI.decode(AccountConnections.self, from: badID))

        for id in ["app:a", "app:Upper", "app:a_b", "home_hub:bad_slug", "home_hub:", "codex", "claude-plan"] {
            let bad = String(decoding: badID, as: UTF8.self).replacingOccurrences(of: "../gbrain", with: id)
            XCTAssertThrowsError(try NativeAPI.decode(AccountConnections.self, from: Data(bad.utf8)), id)
        }

        // Google projection helpers on AccountConnectionsView.
        let googleRow = AccountConnectionsView.googleRow(decoded)
        XCTAssertEqual(googleRow, AccountGoogleRow(status: .needsAttention, presentInRegistry: true))
        XCTAssertEqual(googleRow?.needsAttention, true)
        XCTAssertEqual(googleRow?.offersConnect, true)
        XCTAssertEqual(googleRow?.isConnected, false)
        XCTAssertFalse(AccountConnectionsView.googleConnected(decoded))
        XCTAssertEqual(AccountConnectionsView.googleLine(.connected), AccountConnectionsCopy.inCloud)
        XCTAssertEqual(AccountConnectionsView.googleLine(.needsAttention), AccountConnectionsCopy.line(.needsAttention))
        XCTAssertEqual(AccountConnectionsView.googleLine(.notConnected), AccountConnectionsCopy.notConnected)
        XCTAssertNil(AccountConnectionsView.googleRow(nil))

        let withoutGoogle = AccountConnections(connections: [
            AccountConnection(id: "gbrain", kind: .integration, status: .connected)
        ])
        XCTAssertEqual(AccountConnectionsView.googleRow(withoutGoogle),
                       AccountGoogleRow(status: .notConnected, presentInRegistry: false))
    }

    // MARK: - GoogleConnection Contract, Validation, Redaction & Store

    @MainActor
    func testGoogleConnectionStatusConnectDisconnectExactContractAnd401Refresh() async throws {
        GoogleCoreTestURLProtocol.reset()
        var authCalls: [Bool] = []
        let client = NativeDomainClient(
            testAuthorization: { forceRefresh in
                authCalls.append(forceRefresh)
                return forceRefresh ? "fixture-bearer-refreshed" : "fixture-bearer-initial"
            },
            protocolClasses: [GoogleCoreTestURLProtocol.self]
        )

        let statusJSON = Data("""
        {
          "profile": "atum.google-connection/1",
          "revision": 7,
          "state": "ready",
          "scopes": ["https://www.googleapis.com/auth/gmail.readonly", "https://www.googleapis.com/auth/calendar"],
          "approvedAgents": ["11111111-1111-4111-8111-111111111111"],
          "latchState": "open",
          "modelPolicy": { "mode": "google_protected", "providers": ["google"] },
          "connectedAt": 1791100800000,
          "googleEmail": "owner@example.com",
          "reason": null,
          "refusal": null,
          "additiveFutureField": "ignored"
        }
        """.utf8)

        let connectOperationID = UUID().uuidString.lowercased()
        let connectJSON = Data("""
        {
          "profile": "atum.google-connection/1",
          "state": "authorization_required",
          "operationId": "\(connectOperationID)",
          "authorizeUrl": "https://accounts.google.com/o/oauth2/v2/auth?client_id=cid&state=super_secret_state_value&code_challenge=xyz",
          "expiresAt": 1791101400000
        }
        """.utf8)

        let disconnectJSON = Data("""
        {
          "profile": "atum.google-connection/1",
          "state": "revoking",
          "operationId": "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a61",
          "revision": 8
        }
        """.utf8)

        // 1) Status: 401 -> single-flight refresh -> 200
        GoogleCoreTestURLProtocol.enqueue(status: 401, body: Data("{}".utf8))
        GoogleCoreTestURLProtocol.enqueue(status: 200, body: statusJSON)
        let status = try await client.googleConnectionStatus()
        XCTAssertEqual(status.profile, "atum.google-connection/1")
        XCTAssertEqual(status.revision, 7)
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(status.scopes.count, 2)
        XCTAssertEqual(status.approvedAgents, ["11111111-1111-4111-8111-111111111111"])
        XCTAssertEqual(status.latchState, .string("open"))
        XCTAssertEqual(status.modelPolicy?.objectValue?["mode"], .string("google_protected"))
        XCTAssertEqual(status.googleEmail, "owner@example.com")
        XCTAssertEqual(status.connectedAtDate, Date(timeIntervalSince1970: 1_791_100_800))
        XCTAssertFalse(status.description.contains("owner@example.com"))
        XCTAssertEqual(authCalls, [false, true])

        let statusReq = try XCTUnwrap(GoogleCoreTestURLProtocol.recorded.last)
        XCTAssertEqual(statusReq.method, "GET")
        XCTAssertEqual(statusReq.url.absoluteString, "https://api.atumplatform.com/api/matrix/v1/google/status")
        XCTAssertEqual(statusReq.headers["Authorization"], "Bearer fixture-bearer-refreshed")
        XCTAssertNil(statusReq.headers["Cookie"])
        XCTAssertNil(statusReq.headers["x-atum-principal"])
        XCTAssertNil(statusReq.headers["X-Atum-Host-Bridge-Contract"])

        // 2) Connect: exact JSON body with returnTo: "mobile" and lowercase UUID requestId
        GoogleCoreTestURLProtocol.reset()
        GoogleCoreTestURLProtocol.enqueue(status: 200, body: connectJSON)
        let connectRequestID = try NativeID("aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
        let auth = try await client.beginGoogleConnection(requestID: connectRequestID)
        XCTAssertEqual(auth.state, .authorizationRequired)
        XCTAssertEqual(auth.expiresAtDate, Date(timeIntervalSince1970: 1_791_101_400))
        XCTAssertEqual(auth.operationId, connectOperationID)
        XCTAssertEqual(auth.authorizeUrl.host, "accounts.google.com")
        // Secret redaction in description & debugDescription
        XCTAssertFalse(auth.description.contains("super_secret_state_value"))
        XCTAssertFalse(auth.debugDescription.contains("code_challenge"))
        XCTAssertTrue(auth.description.contains("https://accounts.google.com/o/oauth2/v2/auth?<redacted>"))

        let connectReq = try XCTUnwrap(GoogleCoreTestURLProtocol.recorded.first)
        XCTAssertEqual(connectReq.method, "POST")
        XCTAssertEqual(connectReq.url.absoluteString, "https://api.atumplatform.com/api/matrix/v1/google/connect")
        XCTAssertEqual(connectReq.headers["Authorization"], "Bearer fixture-bearer-initial")
        XCTAssertNil(connectReq.headers["Cookie"])
        XCTAssertNil(connectReq.headers["x-atum-principal"])
        let connectBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(connectReq.body)) as? [String: Any])
        XCTAssertEqual(Set(connectBody.keys), ["profile", "requestId", "returnTo"])
        XCTAssertEqual(connectBody["profile"] as? String, "atum.google-connection/1")
        XCTAssertEqual(connectBody["requestId"] as? String, "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
        XCTAssertEqual(connectBody["returnTo"] as? String, "mobile")

        // 3) Disconnect: exact JSON body with expectedRevision
        GoogleCoreTestURLProtocol.reset()
        GoogleCoreTestURLProtocol.enqueue(status: 200, body: disconnectJSON)
        let disconnectRequestID = try NativeID("12345678-1234-4123-8123-1234567890ab")
        let disconnected = try await client.disconnectGoogleConnection(requestID: disconnectRequestID,
                                                                       expectedRevision: 7)
        XCTAssertEqual(disconnected.state, .revoking)
        XCTAssertEqual(disconnected.operationId, "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a61")
        XCTAssertEqual(disconnected.revision, 8)

        let disconnectReq = try XCTUnwrap(GoogleCoreTestURLProtocol.recorded.first)
        XCTAssertEqual(disconnectReq.method, "POST")
        XCTAssertEqual(disconnectReq.url.absoluteString, "https://api.atumplatform.com/api/matrix/v1/google/disconnect")
        XCTAssertEqual(disconnectReq.headers["Authorization"], "Bearer fixture-bearer-initial")
        XCTAssertNil(disconnectReq.headers["Cookie"])
        XCTAssertNil(disconnectReq.headers["x-atum-principal"])
        let disconnectBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(disconnectReq.body)) as? [String: Any])
        XCTAssertEqual(Set(disconnectBody.keys), ["profile", "requestId", "expectedRevision"])
        XCTAssertEqual(disconnectBody["profile"] as? String, "atum.google-connection/1")
        XCTAssertEqual(disconnectBody["requestId"] as? String, "12345678-1234-4123-8123-1234567890ab")
        XCTAssertEqual(disconnectBody["expectedRevision"] as? Int, 7)
    }

    func testDisconnectRejectsWrongState() {
        let data = Data("""
        {"profile":"atum.google-connection/1","state":"ready",
         "operationId":"20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a61","revision":8}
        """.utf8)
        XCTAssertThrowsError(try NativeAPI.decode(GoogleDisconnectResponse.self, from: data))
    }

    func testGoogleConnectionForwardCompatibleStateAndAuthorizeAndCallbackURLValidation() throws {
        // Forward-compatible unknown state decodes cleanly
        let futureStatus = Data("""
        {
          "profile": "atum.google-connection/1",
          "revision": 12,
          "state": "migrating_scopes",
          "scopes": [],
          "approvedAgents": [],
          "latchState": null,
          "modelPolicy": null
        }
        """.utf8)
        let decoded = try NativeAPI.decode(GoogleConnectionStatus.self, from: futureStatus)
        XCTAssertEqual(decoded.state, .unknown("migrating_scopes"))
        XCTAssertEqual(decoded.state.rawValue, "migrating_scopes")

        // Strict authorizeUrl validation
        XCTAssertTrue(GoogleConnectionContract.isValidAuthorizeURL(
            URL(string: "https://accounts.google.com/o/oauth2/v2/auth?state=abc")!
        ))
        let rejectedAuthorizeURLs = [
            "https://accounts.google.com/other?state=abc",
            "https://accounts.google.com/o/oauth2/v2/auth",
            "https://accounts.google.com/o/oauth2/v2/auth?state=abc#fragment",
            "http://accounts.google.com/o/oauth2/v2/auth?state=abc",
            "https://user:pass" + "@accounts.google.com/o/oauth2/v2/auth",
            "https://accounts.google.com:8443/o/oauth2/v2/auth",
            "https://evil.example.com/o/oauth2/v2/auth",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "data:text/html,hello",
        ]
        for raw in rejectedAuthorizeURLs {
            if let url = URL(string: raw) {
                XCTAssertFalse(GoogleConnectionContract.isValidAuthorizeURL(url), "must reject \(raw)")
            }
            let json = Data("""
            {
              "profile": "atum.google-connection/1",
              "state": "authorization_required",
              "operationId": "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a62",
              "authorizeUrl": "\(raw)",
              "expiresAt": 1791101400000
            }
            """.utf8)
            XCTAssertThrowsError(try NativeAPI.decode(GoogleConnectAuthorization.self, from: json),
                                 "decoder must reject \(raw)")
        }

        // Strict callback URL validation (`atum://connections/google`)
        XCTAssertTrue(GoogleConnectionContract.isValidCallbackURL(URL(string: "atum://connections/google")!))
        XCTAssertFalse(GoogleConnectionContract.isValidCallbackURL(URL(string: "atum://connections/google?status=ok")!))
        let rejectedCallbackURLs = [
            "https://connections/google",
            "atum://other/google",
            "atum://connections/other",
            "atum://connections/google/extra",
            "atum://user@connections/google",
            "javascript:alert(1)",
        ]
        for raw in rejectedCallbackURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(GoogleConnectionContract.isValidCallbackURL(url), "must reject callback \(raw)")
        }
    }

    @MainActor
    func testGoogleConnectionStoreCallbackVerificationAndAccountResetFencing() async throws {
        guard #available(macOS 14.0, *) else { return }
        let api = StubGoogleConnectionAPI()
        let fixedRequestID = try NativeID("11111111-2222-4333-8444-555555555555")
        let store = GoogleConnectionStore(client: api, requestIDGenerator: { fixedRequestID })
        store.bindAccount("acct-1")

        let authURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth?state=secret123")!
        api.nextConnect = .success(try GoogleConnectAuthorization(
            operationId: "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a62",
            authorizeUrl: authURL,
            expiresAt: 1791101400000
        ))

        let returnedURL = try await store.beginConnect()
        XCTAssertEqual(returnedURL, authURL)
        XCTAssertEqual(api.lastConnectRequestID, fixedRequestID)
        XCTAssertEqual(store.pendingAuthorization?.operationId, "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a62")

        let operationID = try XCTUnwrap(store.pendingAuthorization?.operationId)
        // Reject invalid callback URL without polling /status
        do {
            _ = try await store.completeCallbackAndRefresh(url: URL(string: "https://evil.example.com/google")!, operationId: operationID)
            XCTFail("expected invalidCallbackURL")
        } catch {
            XCTAssertEqual(error as? GoogleConnectionFailure, .invalidCallbackURL)
        }
        XCTAssertEqual(api.statusCalls, 0)

        // Valid callback clears pendingAuthorization and polls /status
        let readyStatus = GoogleConnectionStatus(revision: 3, state: .ready, scopes: ["gmail.send"])
        api.nextStatus = .success(readyStatus)
        let refreshed = try await store.completeCallbackAndRefresh(url: URL(string: "atum://connections/google")!, operationId: operationID)
        XCTAssertEqual(refreshed, readyStatus)
        XCTAssertEqual(store.status, readyStatus)
        XCTAssertNil(store.pendingAuthorization)
        XCTAssertEqual(api.statusCalls, 1)

        let lateStatus = DelayedOutcome<GoogleConnectionStatus>()
        api.delayedStatus = lateStatus
        let oldRead = Task { await store.refresh() }
        await lateStatus.waitUntilStarted()
        // Disconnect uses loaded revision 3
        api.nextDisconnect = .success(GoogleDisconnectResponse(state: .revoking, operationId: "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a63", revision: 4))
        let disc = try await store.disconnect()
        XCTAssertEqual(disc.state, .revoking)
        XCTAssertEqual(api.lastDisconnectExpectedRevision, 3)

        lateStatus.resume(with: .success(readyStatus))
        let obsolete = await oldRead.value
        XCTAssertNil(obsolete)
        XCTAssertNil(store.status)
        XCTAssertFalse(store.isLoading)

        // Account reset fencing: late response from prior accountGeneration is discarded
        let delayed = DelayedOutcome<GoogleConnectionStatus>()
        api.delayedStatus = delayed
        let inFlightTask = Task { await store.refresh() }
        await delayed.waitUntilStarted()
        let oldGeneration = store.accountGeneration
        store.reset()
        XCTAssertNotEqual(store.accountGeneration, oldGeneration)
        XCTAssertNil(store.status)
        XCTAssertNil(store.activeAccountID)
        delayed.resume(with: .success(GoogleConnectionStatus(revision: 99, state: .ready)))
        let result = await inFlightTask.value
        XCTAssertNil(result)
        XCTAssertNil(store.status, "late response from pre-reset generation must be dropped")
    }

    @MainActor
    func testOAuthFencesOldOperationsAndOverlappingMutations() async throws {
        guard #available(macOS 14.0, *) else { return }
        let api = StubGoogleConnectionAPI()
        let store = GoogleConnectionStore(client: api)
        let unbound = await store.refresh()
        XCTAssertNil(unbound)
        store.bindAccount("first")
        let oldID = UUID().uuidString.lowercased()
        let newID = UUID().uuidString.lowercased()
        let url = try XCTUnwrap(URL(string: "https://accounts.google.com/o/oauth2/v2/auth?state=xyz"))
        let delayed = DelayedOutcome<GoogleConnectAuthorization>()
        api.delayedConnect = delayed
        let task = Task { try await store.beginConnect() }
        await delayed.waitUntilStarted()
        do {
            _ = try await store.disconnect(expectedRevision: 4)
            XCTFail("concurrent mutation")
        } catch { XCTAssertEqual(error as? GoogleConnectionFailure, .cancelled) }
        XCTAssertNil(api.lastDisconnectExpectedRevision)
        store.bindAccount("second")
        api.nextConnect = .success(try GoogleConnectAuthorization(operationId: newID, authorizeUrl: url, expiresAt: 1791101400000))
        _ = try await store.beginConnect()
        delayed.resume(with: .success(try GoogleConnectAuthorization(operationId: oldID, authorizeUrl: url, expiresAt: 1791101400000)))
        do {
            _ = try await task.value
            XCTFail("obsolete authorization")
        } catch { XCTAssertEqual(error as? GoogleConnectionFailure, .cancelled) }
        do {
            _ = try await store.completeCallbackAndRefresh(url: URL(string: "atum://connections/google")!, operationId: oldID)
            XCTFail("obsolete callback")
        } catch { XCTAssertEqual(error as? GoogleConnectionFailure, .cancelled) }
        XCTAssertEqual(store.pendingAuthorization?.operationId, newID)
        XCTAssertEqual(api.statusCalls, 0)
        XCTAssertFalse(store.isConnecting)
        XCTAssertFalse(store.isDisconnecting)
    }

    func testPartialDraftNeverBecomesAnApprovablePreview() throws {
        for field in [#""bcc": ["one@example.org", 42]"#, #""attachments": [{"filename": "hidden.pdf"}]"#,
                      #""forwarded": {"messageId":"missing-quote"}"#] {
            let draft = Data(#"{"to":["a@example.org"],"subject":"subject","body":"message",\#(field)}"#.utf8)
            XCTAssertEqual(try NativeAPI.decode(GoogleProposalDraft.self, from: draft).preview, .unknown(action: nil))
        }
    }

    // MARK: - GoogleProposals Contract, Path Injection, Header & Store

    @MainActor
    func testGoogleProposalsAll4RoutesMandateHostBridgeHeaderExactBodyAndRejectPathInjection() async throws {
        GoogleCoreTestURLProtocol.reset()
        let client = NativeDomainClient(
            testAuthorization: { _ in "fixture-owner-jwt" },
            protocolClasses: [GoogleCoreTestURLProtocol.self]
        )

        let digest1 = String(repeating: "a", count: 64)
        let digest2 = String(repeating: "b", count: 64)
        let digest3 = String(repeating: "c", count: 64)
        let proposal1 = "11111111-1111-4111-8111-111111111111"
        let proposal2 = "22222222-2222-4222-8222-222222222222"
        let proposal3 = "33333333-3333-4333-8333-333333333333"

        let listJSON = Data("""
        {
          "proposals": [
            {
              "proposalId": "\(proposal1)",
              "operationId": "\(proposal1)",
              "agent": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
              "room": "!room-alpha:example.invalid",
              "draft": {
                "to": ["alice@example.com"],
                "cc": ["bob@example.com"],
                "subject": "Quarterly Update",
                "body": "Hello team",
                "quote": "",
                "references": [],
                "attachments": [{ "filename": "report.pdf", "mimeType": "application/pdf", "size": 4096 }],
                "unknownExtraDraftField": { "nested": true }
              },
              "digest": "\(digest1)",
              "status": "awaiting_owner"
            },
            {
              "proposalId": "\(proposal2)",
              "operationId": "\(proposal2)",
              "agent": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
              "room": "!room-beta:example.invalid",
              "draft": {
                "action": "create_event",
                "sourceId": "cal-primary",
                "title": "Design Sync",
                "start": "2026-12-22T10:00:00Z",
                "end": "2026-12-22T11:00:00Z",
                "location": "Room A"
              },
              "digest": "\(digest2)",
              "status": "awaiting_owner"
            },
            {
              "proposalId": "\(proposal3)",
              "operationId": "\(proposal3)",
              "agent": null,
              "room": null,
              "source": "work",
              "draft": {
                "action": "future_google_docs_edit",
                "documentId": "doc-42",
                "nestedFlag": true
              },
              "digest": "\(digest3)",
              "status": "awaiting_owner"
            }
          ]
        }
        """.utf8)

        GoogleCoreTestURLProtocol.enqueue(status: 200, body: listJSON)
        let list = try await client.googleProposals()
        XCTAssertEqual(list.proposals.count, 3)

        // Verify structured email draft + extra field preserved
        if case let .email(email) = list.proposals[0].draft.preview {
            XCTAssertEqual(email.mode, .sendEmail)
            XCTAssertEqual(email.to, ["alice@example.com"])
            XCTAssertEqual(email.cc, ["bob@example.com"])
            XCTAssertEqual(email.subject, "Quarterly Update")
            XCTAssertEqual(email.attachments.count, 1)
        } else {
            XCTFail("expected structured email draft")
        }
        XCTAssertEqual(list.proposals[0].draft.rawFields["unknownExtraDraftField"]?.objectValue?["nested"], .bool(true))

        // Verify structured calendar event draft
        if case let .calendarEvent(event) = list.proposals[1].draft.preview {
            XCTAssertEqual(event.mode, .createEvent)
            XCTAssertEqual(event.title, "Design Sync")
            XCTAssertEqual(event.location, "Room A")
        } else {
            XCTFail("expected structured calendar event draft")
        }

        // Verify unknown draft falls back cleanly without crashing
        XCTAssertEqual(list.proposals[2].source, "work")
        XCTAssertNil(list.proposals[2].agent)
        XCTAssertEqual(list.proposals[2].draft.preview, .unknown(action: "future_google_docs_edit"))
        XCTAssertEqual(list.proposals[2].draft.rawFields["documentId"], .string("doc-42"))

        // Verify GET headers (mandatory X-Atum-Host-Bridge-Contract + Bearer, no query, no cookies)
        let getReq = try XCTUnwrap(GoogleCoreTestURLProtocol.recorded.last)
        XCTAssertEqual(getReq.method, "GET")
        XCTAssertEqual(getReq.url.absoluteString, "https://api.atumplatform.com/api/connections/google/proposals")
        XCTAssertEqual(getReq.headers["Authorization"], "Bearer fixture-owner-jwt")
        XCTAssertEqual(getReq.headers["X-Atum-Host-Bridge-Contract"], "atum.s2.host-bridge/1.0.0")
        XCTAssertNil(getReq.headers["Cookie"])

        // Verify delivered, approve, decline routes all send exact single-key {"digest":"<64-hex>"} + mandatory header
        GoogleCoreTestURLProtocol.reset()
        GoogleCoreTestURLProtocol.enqueue(
            status: 200,
            body: Data(#"{"proposalId":"\#(proposal1)","digest":"\#(digest1)","status":"delivered"}"#.utf8)
        )
        GoogleCoreTestURLProtocol.enqueue(
            status: 200,
            body: Data(#"{"proposalId":"\#(proposal1)","digest":"\#(digest1)","status":"confirmed"}"#.utf8)
        )
        GoogleCoreTestURLProtocol.enqueue(
            status: 200,
            body: Data(#"{"proposalId":"\#(proposal2)","digest":"\#(digest2)","status":"declined"}"#.utf8)
        )

        let deliveredReceipt = try await client.markGoogleProposalDelivered(proposalId: proposal1, digest: digest1)
        XCTAssertEqual(deliveredReceipt.status, .delivered)
        let approveReceipt = try await client.approveGoogleProposal(proposalId: proposal1, digest: digest1)
        XCTAssertEqual(approveReceipt.status, .confirmed)
        let declineReceipt = try await client.declineGoogleProposal(proposalId: proposal2, digest: digest2)
        XCTAssertEqual(declineReceipt.status, .declined)

        XCTAssertEqual(GoogleCoreTestURLProtocol.recorded.count, 3)
        let expectedActions: [(String, String, String)] = [
            ("/api/connections/google/proposals/\(proposal1)/delivered", digest1, "POST"),
            ("/api/connections/google/proposals/\(proposal1)/approve", digest1, "POST"),
            ("/api/connections/google/proposals/\(proposal2)/decline", digest2, "POST"),
        ]
        for (recorded, expected) in zip(GoogleCoreTestURLProtocol.recorded, expectedActions) {
            XCTAssertEqual(recorded.method, expected.2)
            XCTAssertEqual(recorded.url.path, expected.0)
            XCTAssertNil(recorded.url.query)
            XCTAssertNil(recorded.headers["Cookie"])
            XCTAssertNil(recorded.headers["x-atum-principal"])
            XCTAssertEqual(recorded.headers["X-Atum-Host-Bridge-Contract"], "atum.s2.host-bridge/1.0.0")
            XCTAssertEqual(recorded.headers["Authorization"], "Bearer fixture-owner-jwt")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(recorded.body)) as? [String: String])
            XCTAssertEqual(body, ["digest": expected.1], "must send exact single-key digest body")
        }

        // Path-injection & malformed-digest rejection BEFORE any network request
        GoogleCoreTestURLProtocol.reset()
        let maliciousIDs = [
            "",
            ".",
            "..",
            "../admin",
            "not-a-uuid",
            "abc/def",
            "abc\\def",
            "abc%2fdef",
            "abc?foo=bar",
            "abc#frag",
            "abc def",
        ]
        for badID in maliciousIDs {
            do {
                _ = try await client.approveGoogleProposal(proposalId: badID, digest: digest1)
                XCTFail("must reject malicious proposalId: \(badID)")
            } catch {
                XCTAssertEqual(error as? GoogleProposalsFailure, .invalidProposalID, "badID: \(badID)")
            }
        }
        for badDigest in ["", "short", String(repeating: "A", count: 64), String(repeating: "g", count: 64)] {
            do {
                _ = try await client.declineGoogleProposal(proposalId: proposal1, digest: badDigest)
                XCTFail("must reject bad digest: \(badDigest)")
            } catch {
                XCTAssertEqual(error as? GoogleProposalsFailure, .invalidDigest)
            }
        }
        XCTAssertEqual(GoogleCoreTestURLProtocol.recorded.count, 0, "invalid inputs must never touch network")

        for status in [404, 409] {
            GoogleCoreTestURLProtocol.enqueue(status: status, body: Data("gone".utf8), contentType: "text/plain")
            do {
                _ = try await client.approveGoogleProposal(proposalId: proposal1, digest: digest1)
                XCTFail("expected conflict")
            } catch {
                XCTAssertEqual(error as? GoogleProposalsFailure, .conflict(statusCode: status, reason: nil))
            }
        }

        // Redirect refusal enforced on proposals route
        GoogleCoreTestURLProtocol.reset()
        GoogleCoreTestURLProtocol.enqueueRedirect(to: URL(string: "https://evil.example.com/steal")!)
        do {
            _ = try await client.googleProposals()
            XCTFail("must refuse redirect")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .redirectRefused)
        }
    }

    @MainActor
    func testDeliveryConflictCannotOverwriteApprovalOrCrossAccounts() async throws {
        guard #available(macOS 14.0, *) else { return }
        let api = StubGoogleProposalsAPI()
        let store = GoogleProposalsStore(client: api)
        let rows = ["first", "second"].map { title in
            GoogleWriteProposal(proposalId: UUID().uuidString.lowercased(), operationId: UUID().uuidString.lowercased(),
                                agent: "agent", room: "!room:example.invalid",
                                draft: .init(action: nil, preview: .email(.init(to: ["a@example.org"], subject: title, body: "body"))),
                                digest: String(repeating: "a", count: 64))
        }
        api.nextList = .success(.init(proposals: rows))
        store.bindAccount("one")
        await store.refresh()
        let late = DelayedOutcome<GoogleProposalReceipt>()
        api.delayedDelivery = late
        let delivery = Task { await store.markDelivered(rows[0]) }
        await late.waitUntilStarted()
        _ = await store.approve(rows[0])
        late.resume(with: .failure(GoogleProposalsFailure.conflict(statusCode: 404, reason: nil)))
        let result = await delivery.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(store.resolvedProposals[rows[0].id], .confirmed)

        store.bindAccount("two")
        await store.refresh()
        let blocked = DelayedOutcome<GoogleProposalReceipt>()
        api.delayedDelivery = blocked
        let batch = Task { await store.markDeliveredForRoom(rows[0].room) }
        await blocked.waitUntilStarted()
        store.bindAccount("three")
        await store.refresh()
        blocked.resume(with: .success(.init(proposalId: rows[0].id, digest: rows[0].digest, status: .delivered)))
        await batch.value
        XCTAssertEqual(api.deliveredCalls.map { $0.0 }, [rows[0].id, rows[0].id])
        XCTAssertFalse(store.isDelivered(proposalId: rows[0].id))
    }

    @MainActor
    func testGoogleProposalsStoreRoomFilterIdempotentDeliveredDoubleTapDedup409ConflictAndResetFencing() async throws {
        guard #available(macOS 14.0, *) else { return }
        let api = StubGoogleProposalsAPI()
        let store = GoogleProposalsStore(client: api)
        store.bindAccount("acct-1")

        let digestA = String(repeating: "1", count: 64)
        let digestA2 = String(repeating: "2", count: 64)
        let digestB = String(repeating: "3", count: 64)
        let propA = GoogleWriteProposal(
            proposalId: "11111111-1111-4111-8111-111111111111",
            operationId: "11111111-1111-4111-8111-111111111111",
            agent: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
            room: "!room-1:example.invalid",
            draft: GoogleProposalDraft(action: nil, preview: .email(.init(to: ["a@example.org"], subject: "A", body: "B"))),
            digest: digestA
        )
        let propB = GoogleWriteProposal(
            proposalId: "22222222-2222-4222-8222-222222222222",
            operationId: "22222222-2222-4222-8222-222222222222",
            agent: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            room: "!room-2:example.invalid",
            draft: GoogleProposalDraft(action: "create_event", preview: .unknown(action: "create_event")),
            digest: digestB
        )

        api.nextList = .success(GoogleProposalsResponse(proposals: [propA, propB]))
        let loaded = await store.refresh()
        XCTAssertEqual(loaded?.count, 2)
        XCTAssertEqual(store.proposals(forRoom: "!room-1:example.invalid").map(\.proposalId), [propA.proposalId])
        XCTAssertEqual(store.proposals(forRoom: "!room-2:example.invalid").map(\.proposalId), [propB.proposalId])
        XCTAssertEqual(store.proposals(forRoom: "").count, 0)

        // Idempotent markDelivered: once per (proposalId, digest)
        let firstDeliver = await store.markDelivered(propA)
        guard case .delivered = firstDeliver else { return XCTFail("expected delivered") }
        XCTAssertTrue(store.isDelivered(proposalId: propA.proposalId))
        let secondDeliver = await store.markDelivered(propA)
        XCTAssertEqual(secondDeliver, .alreadyDelivered)
        XCTAssertEqual(api.deliveredCalls.count, 1)

        // If digest changes on refresh, new (proposalId, newDigest) is marked delivered once
        let propAUpdated = GoogleWriteProposal(
            proposalId: propA.proposalId,
            operationId: propA.operationId,
            agent: propA.agent,
            room: propA.room,
            draft: propA.draft,
            digest: digestA2
        )
        api.nextList = .success(GoogleProposalsResponse(proposals: [propAUpdated, propB]))
        _ = await store.refresh()
        let staleTap = await store.approve(propA)
        XCTAssertEqual(staleTap, .proposalNotFound)
        XCTAssertTrue(api.approveCalls.isEmpty)
        let updatedDeliver = await store.markDelivered(propAUpdated)
        guard case .delivered = updatedDeliver else { return XCTFail("expected delivered for new digest") }
        XCTAssertEqual(api.deliveredCalls.count, 2)

        // Double-tap approve/decline deduplication: second call while in-flight returns .alreadyInFlight
        let approveGate = DelayedOutcome<GoogleProposalReceipt>()
        api.delayedApprove = approveGate
        let firstTap = Task { await store.approve(propAUpdated) }
        await approveGate.waitUntilStarted()
        let secondTap = await store.approve(propAUpdated)
        let crossTap = await store.decline(propAUpdated)
        XCTAssertEqual(secondTap, .alreadyInFlight)
        XCTAssertEqual(crossTap, .alreadyInFlight)
        XCTAssertEqual(api.approveCalls.count, 1)
        XCTAssertEqual(api.declineCalls.count, 0)

        let olderList = DelayedOutcome<GoogleProposalsResponse>()
        api.delayedList = olderList
        let staleRead = Task { await store.refresh() }
        await olderList.waitUntilStarted()
        approveGate.resume(with: .success(GoogleProposalReceipt(
            proposalId: propA.proposalId,
            digest: digestA2,
            status: .confirmed
        )))
        let firstTapOutcome = await firstTap.value
        guard case .confirmed = firstTapOutcome else { return XCTFail("expected confirmed") }
        XCTAssertEqual(store.resolvedProposals[propA.proposalId], .confirmed)
        XCTAssertEqual(store.proposals.map(\.proposalId), [propB.proposalId])

        olderList.resume(with: .success(.init(proposals: [propAUpdated, propB])))
        let afterDecision = await staleRead.value
        XCTAssertEqual(afterDecision, [propB])
        let unsupported = await store.approve(propB)
        XCTAssertEqual(unsupported, .failed(.invalidRequest))
        XCTAssertEqual(api.approveCalls.count, 1)

        // 409 already-resolved / expired conflict handled cleanly
        api.nextDeclineError = .conflict(statusCode: 409, reason: "already_resolved")
        let conflictOutcome = await store.decline(propB)
        XCTAssertEqual(conflictOutcome, .conflict(statusCode: 409, reason: "already_resolved"))
        XCTAssertEqual(store.resolvedProposals[propB.proposalId], .conflict(statusCode: 409, reason: "already_resolved"))
        XCTAssertTrue(store.proposals.isEmpty)

        // A late conflict for the old digest cannot remove the replacement draft.
        store.bindAccount("acct-2")
        api.nextList = .success(.init(proposals: [propA]))
        await store.refresh()
        let oldApproval = DelayedOutcome<GoogleProposalReceipt>()
        api.delayedApprove = oldApproval
        let action = Task { await store.approve(propA) }
        await oldApproval.waitUntilStarted()
        api.nextList = .success(.init(proposals: [propAUpdated]))
        await store.refresh()
        oldApproval.resume(with: .failure(GoogleProposalsFailure.conflict(statusCode: 409, reason: nil)))
        let superseded = await action.value
        XCTAssertEqual(superseded, .cancelled)
        XCTAssertEqual(store.proposals, [propAUpdated])
        XCTAssertTrue(store.inFlightDecisions.isEmpty)
        XCTAssertTrue(store.resolvedProposals.isEmpty)

        // Account-reset fencing: late refresh response discarded after sign-out / account switch
        let delayedList = DelayedOutcome<GoogleProposalsResponse>()
        api.delayedList = delayedList
        let refreshTask = Task { await store.refresh() }
        await delayedList.waitUntilStarted()
        store.reset()
        delayedList.resume(with: .success(GoogleProposalsResponse(proposals: [propB])))
        let staleResult = await refreshTask.value
        XCTAssertNil(staleResult)
        XCTAssertTrue(store.proposals.isEmpty)
        XCTAssertTrue(store.resolvedProposals.isEmpty)
        XCTAssertNil(store.activeAccountID)
    }
}

// MARK: - Test Doubles

private final class DelayedOutcome<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var resultWaiter: CheckedContinuation<Result<T, any Error>, Never>?
    private var bufferedResult: Result<T, any Error>?

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let alreadyStarted: Bool = lock.withLock {
                if started { return true }
                startedWaiter = continuation
                return false
            }
            if alreadyStarted { continuation.resume() }
        }
    }

    func waitForResult() async throws -> T {
        let result: Result<T, any Error> = await withCheckedContinuation { continuation in
            let immediate: (CheckedContinuation<Void, Never>?, Result<T, any Error>?) = lock.withLock {
                started = true
                let sw = startedWaiter
                startedWaiter = nil
                if let buffered = bufferedResult {
                    bufferedResult = nil
                    return (sw, buffered)
                }
                resultWaiter = continuation
                return (sw, nil)
            }
            immediate.0?.resume()
            if let buffered = immediate.1 {
                continuation.resume(with: .success(buffered))
            }
        }
        return try result.get()
    }

    func resume(with result: Result<T, any Error>) {
        let waiter: CheckedContinuation<Result<T, any Error>, Never>? = lock.withLock {
            if let w = resultWaiter {
                resultWaiter = nil
                return w
            }
            bufferedResult = result
            return nil
        }
        waiter?.resume(with: .success(result))
    }
}

@MainActor
private final class StubGoogleConnectionAPI: GoogleConnectionAPI {
    var statusCalls = 0
    var lastConnectRequestID: NativeID?
    var lastDisconnectExpectedRevision: Int?
    var nextStatus: Result<GoogleConnectionStatus, any Error> = .success(GoogleConnectionStatus(revision: 0, state: .disconnected))
    var nextConnect: Result<GoogleConnectAuthorization, any Error>?
    var nextDisconnect: Result<GoogleDisconnectResponse, any Error>?
    var delayedStatus: DelayedOutcome<GoogleConnectionStatus>?
    var delayedConnect: DelayedOutcome<GoogleConnectAuthorization>?

    func googleConnectionStatus(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectionStatus {
        statusCalls += 1
        if let delayed = delayedStatus {
            delayedStatus = nil
            return try await delayed.waitForResult()
        }
        return try nextStatus.get()
    }

    func beginGoogleConnection(requestID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectAuthorization {
        lastConnectRequestID = requestID
        if let delayed = delayedConnect {
            delayedConnect = nil
            return try await delayed.waitForResult()
        }
        return try nextConnect!.get()
    }

    func disconnectGoogleConnection(requestID: NativeID,
                                    expectedRevision: Int,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> GoogleDisconnectResponse {
        lastDisconnectExpectedRevision = expectedRevision
        return try nextDisconnect!.get()
    }
}

@MainActor
private final class StubGoogleProposalsAPI: GoogleProposalsAPI {
    var nextList: Result<GoogleProposalsResponse, any Error> = .success(GoogleProposalsResponse(proposals: []))
    var delayedList: DelayedOutcome<GoogleProposalsResponse>?
    var delayedDelivery: DelayedOutcome<GoogleProposalReceipt>?
    var delayedApprove: DelayedOutcome<GoogleProposalReceipt>?
    var nextDeclineError: GoogleProposalsFailure?

    var deliveredCalls: [(String, String)] = []
    var approveCalls: [(String, String)] = []
    var declineCalls: [(String, String)] = []

    func googleProposals(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalsResponse {
        if let delayed = delayedList {
            delayedList = nil
            return try await delayed.waitForResult()
        }
        return try nextList.get()
    }

    func markGoogleProposalDelivered(proposalId: String,
                                     digest: String,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        deliveredCalls.append((proposalId, digest))
        if let delayed = delayedDelivery {
            delayedDelivery = nil
            return try await delayed.waitForResult()
        }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .delivered)
    }

    func approveGoogleProposal(proposalId: String,
                               digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        approveCalls.append((proposalId, digest))
        if let delayed = delayedApprove {
            delayedApprove = nil
            return try await delayed.waitForResult()
        }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .confirmed)
    }

    func declineGoogleProposal(proposalId: String,
                               digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        declineCalls.append((proposalId, digest))
        if let err = nextDeclineError {
            nextDeclineError = nil
            throw err
        }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .declined)
    }
}

private final class GoogleCoreTestURLProtocol: URLProtocol {
    struct RecordedRequest: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data?
    }

    enum QueuedResponse: Sendable {
        case http(status: Int, body: Data, contentType: String)
        case redirect(URL)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var queue: [QueuedResponse] = []
    nonisolated(unsafe) private static var _recorded: [RecordedRequest] = []

    static var recorded: [RecordedRequest] { lock.withLock { _recorded } }

    static func reset() {
        lock.withLock {
            queue.removeAll()
            _recorded.removeAll()
        }
    }

    static func enqueue(status: Int, body: Data, contentType: String = "application/json") {
        lock.withLock { queue.append(.http(status: status, body: body, contentType: contentType)) }
    }

    static func enqueueRedirect(to location: URL) {
        lock.withLock { queue.append(.redirect(location)) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let entry = RecordedRequest(
            method: request.httpMethod ?? "",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.readBody(from: request)
        )
        let next: QueuedResponse? = Self.lock.withLock {
            Self._recorded.append(entry)
            return Self.queue.isEmpty ? nil : Self.queue.removeFirst()
        }
        guard let next else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        switch next {
        case let .http(status, body, contentType):
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": contentType]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(location):
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: location), redirectResponse: response)
        }
    }

    override func stopLoading() {}

    private static func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

extension GoogleConnectionsAndProposalsTests {
    @MainActor
    func testRetiredGoogleRequestDoesNotReportAuthorizationFailure() async {
        @MainActor final class Session {
            var current = true
            var reports = 0
        }
        let session = Session()
        let client = NativeDomainClient(testAuthorization: { _ in
            await Task.yield()
            session.current = false
            throw NativeDomainClientFailure.authenticationRefused
        }, protocolClasses: [], onAuthenticationFailure: { _ in session.reports += 1 })
        do {
            _ = try await client.googleConnectionStatus(isCurrent: { session.current })
            XCTFail("Expected authorization failure")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .authenticationRefused)
        }
        XCTAssertFalse(session.current)
        XCTAssertEqual(session.reports, 0)
    }
}
