import Foundation
import XCTest
@testable import AtumNativeAPI
import AtumPrototype
import AtumChat

@MainActor final class NativeDomainClientTests: XCTestCase {
    override func tearDown() {
        NativeDomainProtocol.state.reset()
        super.tearDown()
    }

    private func fixtures() throws -> NativeAPIFixtures { try NativeAPIFixtures() }

    private func client(_ authorization: TestAuthorization) -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { forceRefresh in
            try authorization.token(forceRefresh: forceRefresh)
        }, protocolClasses: [NativeDomainProtocol.self])
    }

    func testCompanyTurnAgentReadMatchesTheRequestedCompany() async throws {
        let company = try NativeID("11111111-1111-4111-8111-a11111111111")
        let foreign = try NativeID("22222222-2222-4222-8222-a22222222222")
        let agent = "@fixture-agent:example.test"
        let answer = Data("""
        {"schemaVersion":1,"companyId":"\(company.rawValue)",
         "agent":{"principal":"\(agentPrincipal)","userId":"\(agent)","displayName":"Chief of Staff"},
         "enabled":true,"revision":1,"state":"ready","canManage":false}
        """.utf8)
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.value(forHTTPHeaderField: CompanyWire.headerName))
            let route = request.url?.path ?? ""
            XCTAssertTrue([company, foreign].contains { route == "/api/matrix/v1/companies/\($0.rawValue)/ai" })
            return .json(answer)
        }
        let client = client(TestAuthorization(first: "synthetic-company-view"))
        let identity = try await client.companyChannelAgent(companyID: company)
        XCTAssertEqual(identity.userID, agent)
        XCTAssertEqual(identity.principal.rawValue, agentPrincipal)
        do {
            _ = try await client.companyChannelAgent(companyID: foreign)
            XCTFail("A mismatched company cannot prove a channel agent")
        } catch NativeDomainClientFailure.invalidResponse {}
    }

    private func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count >= 0 else { return nil }
            if count == 0 { break }
            result.append(bytes, count: count)
        }
        return result
    }

    private func appCatalogBody() -> Data {
        Data("""
        {
          "profile":"atum.app-catalog/1",
          "apps":[{
            "app":"moon",
            "app_id":"00000000-0000-4000-8000-bd7662a5eeb4",
            "app_version_id":"00000000-0000-4000-8000-b454f82c5857",
            "name":{"en":"Moon"},
            "subtitle":{"en":"Plan with clarity"},
            "description":null,
            "icon":{"url":"https://cdn.atumplatform.com/apps/moon.png","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
            "accent":"#AABBCC",
            "affiliation":"first_party",
            "verified":true,
            "verification":"official",
            "availability":"available",
            "roster_default":true,
            "roster_order":0,
            "supported_modes":["direct","shared_group"],
            "matrix_room_context":"addressed_only",
            "has_surface":true,
            "link":{"mode":"none","state":"never_linked"},
            "bot":{
              "v":1,
              "user_id":"@app-moon:atumplatform.com",
              "handle":"moon_bot",
              "display_name":"Moon",
              "avatar":{"url":"https://cdn.atumplatform.com/apps/moon-bot.png","sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
              "device_generation":1,
              "device":{"device_id":"MOON.1","ed25519":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","curve25519":"BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"},
              "state":"active",
              "groups":true,
              "consent":"accepted",
              "disclosure_version":1,
              "open_route_id":"open",
              "open_shared_memory":false,
              "purchase_route_id":"purchase"
            }
          }]
        }
        """.utf8)
    }

    private func absentShortcuts(_ apps: [AppDescriptor])
        -> [AppCatalogID: MobileAppShortcutState] {
        Dictionary(uniqueKeysWithValues: apps.map { ($0.appID, .absent) })
    }

    private func rosterCatalog(moonDefault: Bool = true, moonOrder: Int = 0,
                               comingSoonDefault: Bool = true, comingSoonOrder: Int = 6,
                               moonState: Any? = "available") throws -> AppCatalogResponse {
        let body = appCatalogBody()
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        var apps = value["apps"] as! [[String: Any]]
        apps[0]["roster_default"] = moonDefault
        apps[0]["roster_order"] = moonOrder
        if let moonState { apps[0]["roster_state"] = moonState }

        var vneid = apps[0]
        vneid["app"] = "vneid"
        vneid["app_id"] = "00000000-0000-4000-8000-b454f82c5857"
        vneid["app_version_id"] = "00000000-0000-4000-8000-f6222a1106ee"
        vneid["availability"] = "unavailable"
        vneid["roster_default"] = comingSoonDefault
        vneid["roster_order"] = comingSoonOrder
        vneid["roster_state"] = "coming_soon"
        vneid["has_surface"] = false
        vneid["link"] = ["mode": "none", "state": "never_linked"]
        vneid["bot"] = NSNull()
        apps.append(vneid)
        value["apps"] = apps
        return try NativeAPI.decode(
            AppCatalogResponse.self,
            from: JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        )
    }

    private func storeCatalogBody() -> Data {
        Data("""
        {
          "items":[{
            "itemId":"skill/official/decision-journal",
            "kind":"skill",
            "title":{"vi":"Nhật ký quyết định","en":"Decision journal"},
            "summary":{"vi":"Ghi lại quyết định rõ ràng","en":"Make decisions clear"},
            "description":{"vi":"Một kỹ năng riêng tư cho các ghi chú quyết định.","en":"A private skill for decision notes."},
            "tryPrompt":{"vi":"Giúp tôi bắt đầu nhật ký quyết định","en":"Help me start a decision journal"},
            "needs":["matrix"],
            "glyph":"✦",
            "accent":"#AABBCC",
            "featured":true,
            "sortOrder":0,
            "offer":{"id":"00000000-0000-4000-8000-f6222a1106ee","version":1,"priceMicroProtons":0,"scope":"account","billingInterval":"one_time","delivery":"bundled"}
          }]
        }
        """.utf8)
    }

    private let agentID = "00000000-0000-4000-8000-bcd314ea4ab5"
    private let agentPrincipal = "00000000-0000-4000-8000-123671cefaf3"

    private func agentRecord(definitionRevision: Int = 1, identityRevision: Int = 1,
                             matrixUser: Bool = false) -> [String: Any] {
        var value: [String: Any] = [
            "id": agentID,
            "identity_id": "00000000-0000-4000-8000-b29b9b97a5cc",
            "display_name": "Alfred",
            "slug": NSNull(),
            "avatar": "",
            "avatar_url": NSNull(),
            "is_default": false,
            "lifecycle_revision": 1,
            "identity_revision": identityRevision,
            "definition_revision": definitionRevision,
            "status": "active",
            "principal": agentPrincipal,
        ]
        if matrixUser { value["matrixUser"] = "@agent-alfred:atum.test" }
        return value
    }

    private func agentDefinitionBody(soul: String, definitionRevision: Int = 1,
                                     identityRevision: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "assistant": agentRecord(definitionRevision: definitionRevision,
                                     identityRevision: identityRevision),
            "definition": [
                "schema_version": 1,
                "soul": soul,
                "model_alias": "binh-minh",
                "reasoning": NSNull(),
                "skills": [],
            ],
            "definition_revision": definitionRevision,
            "identity_revision": identityRevision,
        ], options: .sortedKeys)
    }

    private func managedModelBody(revision: Int = 1,
                                  effort: String = "medium",
                                  digest: String = String(repeating: "a", count: 64)) throws -> Data {
        return try JSONSerialization.data(withJSONObject: [
            "profile": "atum.model-choice/1.1",
            "agentPrincipal": agentPrincipal,
            "revision": revision,
            "source": revision == 0 ? "default" : "saved",
            "policyVersion": "2026-10-13.1",
            "policyDigest": digest,
            "choice": ["v": 2, "source": "atum", "model": "sonnet", "effort": effort],
            "models": [[
                "alias": "sonnet",
                "displayName": "Anthropic Claude Sonnet 5.5",
                "providerModel": "anthropic/claude-sonnet-5.5",
                "contextBudget": 120_000,
                "outputBudget": 16_384,
                "efforts": ["low", "medium", "high"],
                "defaultEffort": "high",
                "cost": [
                    "currency": "USD", "inputPerMtok": "2.00", "outputPerMtok": "10.00",
                    "maxTurnMicroProtons": 19_626_624_000,
                ],
                "eligibility": ["state": "ready"],
                "inputModalities": ["text", "image", "file"],
                "supportsTools": true,
            ]],
            "runtimes": [["runtime": "cloud"]],
            "grant": [
                "profile": "atum.model-grant/1", "state": "active", "alias": "sonnet",
                "model": "sonnet", "effort": effort, "policyDigest": digest,
                "contextBudget": 120_000, "outputBudget": 16_384,
                "maxTurnMicroProtons": 19_626_624_000,
            ],
        ], options: .sortedKeys)
    }

    private func managedModelDestinationsBody(revision: Int = 3,
                                              cloudModel: String = "nguyet-thuc") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "profile": "atum.model-choice/1.3",
            "agentPrincipal": agentPrincipal,
            "revision": revision,
            "policyDigest": "489e82bcce6008fd0cae824623b3e323bf7a8820a18e34bf8bab815f7999d7a0",
            "recommended": ["source": "atum", "model": "nguyet-thuc", "effort": "medium"],
            "choices": [
                ["destination": "cloud", "source": "atum", "model": cloudModel, "effort": "medium"],
                ["destination": "mac:mini-b", "source": "atum", "model": "nhat-thuc", "effort": "medium"],
            ],
            "dailyCap": ["dailyProtons": 200_000, "timeZone": "Asia/Ho_Chi_Minh",
                         "warningPercent": 80, "counts": "atum_billed_only"],
            "spend": ["day": "2026-10-20", "usedProtons": 42_000,
                      "state": "normal", "notice": "none"],
        ], options: .sortedKeys)
    }

    private func agentPresentationBody(title: Any = NSNull(), identityRevision: Int = 3,
                                       shape: String = "spark", color: String = "violet") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "profile": "atum.agent-presentation/1",
            "assistant_id": agentID,
            "assistant_principal": agentPrincipal,
            "title": title,
            "mark": ["shape": shape, "color": color],
            "default_mark": ["shape": "circle", "color": "blue"],
            "avatar_url": NSNull(),
            "identity_revision": identityRevision,
        ], options: .sortedKeys)
    }

    private func routineRecord(revision: Int = 3, enabled: Bool = true) -> [String: Any] {
        [
            "id": "00000000-0000-4000-8000-736e81c7ee66",
            "title": "Morning brief", "instruction": "Summarize my priorities.",
            "schedule": ["kind": "daily", "hour": 8, "minute": 30],
            "timezone": "Asia/Ho_Chi_Minh", "enabled": enabled,
            "notifications": true, "revision": revision,
            "nextRunAt": enabled ? 1_800_003_600_000 : NSNull(), "lastRun": NSNull(),
        ]
    }

    private func agentRoutinesBody(revision: Int = 3, enabled: Bool = true) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "profile": "atum.agent-routines/1", "assistantId": agentID,
            "assistantPrincipal": agentPrincipal, "serverTime": 1_800_000_000_000, "legacyState": "clear",
            "routines": [routineRecord(revision: revision, enabled: enabled)],
        ], options: .sortedKeys)
    }

    func testPrivateCosUsesOnlyExactAuthenticatedReadRoutesAndRefreshes401() async throws {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "company-private-cos", withExtension: nil))
        let capability = try Data(contentsOf: directory.appendingPathComponent("v1.3-capability.response.json"))
        let view = try Data(contentsOf: directory.appendingPathComponent("v1-lazy-first-open.preparing.response.json"))
        let company = try NativeID("a1000000-0000-4000-8000-000000000001")
        var calls = 0
        NativeDomainProtocol.state.handler = { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertTrue((self.body(of: request) ?? Data()).isEmpty)
            if calls == 1 { return .init(status: 401, chunks: [Data("{\"error\":\"matrix_401\"}".utf8)]) }
            return .json(request.url?.path.hasSuffix("/controller/company-private-cos") == true ? capability : view)
        }
        let auth = TestAuthorization(first: "synthetic-old", refreshed: "synthetic-new")
        let api = client(auth)
        _ = try await api.companyPrivateCosCapability()
        let binding = try await api.companyPrivateCosView(companyID: company)
        XCTAssertEqual(binding.binding?.roomId,
                       "!private-cos-a:atum.example")
        XCTAssertEqual(auth.refreshCalls, 1)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path }, [
            "/api/matrix/v1/cloud/controller/company-private-cos",
            "/api/matrix/v1/cloud/controller/company-private-cos",
            "/api/matrix/v1/companies/" + company.rawValue + "/private-cos",
        ])
        XCTAssertEqual(NativeDomainProtocol.state.requests.prefix(2).map {
            $0.value(forHTTPHeaderField: "Authorization")
        }, ["Bearer synthetic-old", "Bearer synthetic-new"])
    }

    func testPrivateCosEnsurePostsTheFrozenBodyAndAcceptsTheAsyncPreparingAnswer() async throws {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "company-private-cos", withExtension: nil))
        let accepted = try Data(contentsOf: directory.appendingPathComponent("v1.1-ensure-accepted.response.json"))
        let company = try NativeID("37700000-0000-4000-8000-000000000001")
        let requestID = try NativeID("a7000000-0000-4000-8000-000000000001")
        var sent: Data?
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
            sent = self.body(of: request)
            return .init(status: 202, chunks: [accepted])
        }
        let api = client(TestAuthorization(first: "synthetic-old", refreshed: "synthetic-new"))
        let view = try await api.ensureCompanyPrivateCos(
            companyID: company, request: CompanyPrivateCosEnsureRequest(requestId: requestID, trigger: .dmOpen))
        XCTAssertEqual(view.state, "preparing")
        XCTAssertNil(view.binding)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path },
                       ["/api/matrix/v1/companies/" + company.rawValue + "/private-cos"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent)) as? [String: AnyHashable])
        XCTAssertEqual(body, ["schemaVersion": 1, "requestId": requestID.rawValue, "action": "ensure",
                              "trigger": "dm_open"])
    }

    func testPrivateCosRefusesWrongCompanyForbiddenAbsentAndOversizeWithoutRetry() async throws {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "company-private-cos", withExtension: nil))
        let view = try Data(contentsOf: directory.appendingPathComponent("v1-lazy-first-open.preparing.response.json"))
        let company = try NativeID("a1000000-0000-4000-8000-000000000002")
        let api = client(TestAuthorization(first: "synthetic-token"))
        NativeDomainProtocol.state.handler = { _ in .json(view) }
        do { _ = try await api.companyPrivateCosView(companyID: company); XCTFail("wrong company admitted") }
        catch { }
        for status in [403, 404, 503] {
            NativeDomainProtocol.state.reset()
            NativeDomainProtocol.state.handler = { _ in
                .init(status: status, chunks: [Data("{\"schemaVersion\":1,\"error\":{\"code\":\"denied\"}}".utf8)])
            }
            do { _ = try await api.companyPrivateCosView(companyID: company); XCTFail("refusal admitted") }
            catch { }
            XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
        }
        NativeDomainProtocol.state.reset()
        NativeDomainProtocol.state.handler = { _ in .json(Data(repeating: 32, count: 262_145)) }
        do { _ = try await api.companyPrivateCosView(companyID: company); XCTFail("unbounded view admitted") }
        catch { }
    }

    func testOfficialAccountsUsesTheOneExactNativeRoute() async throws {
        let founder = "@synthetic-user-0017:example.invalid"
        let response = Data("""
        {"profile":"atum.official-accounts/1",
         "founder":{"user_id":"\(founder)","updates_room_id":"!updates:example.invalid"},
         "accounts":[{"user_id":"\(founder)","tier":"official","role":"founder","handle":"founder",
                      "roster_default":true,"roster_order":0,"roster_state":"available"}]}
        """.utf8)

        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/official-accounts")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                           "Bearer p2-official-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-principal"))
            XCTAssertTrue((self.body(of: request) ?? Data()).isEmpty)
            return .json(response)
        }

        let parsed = try await client(TestAuthorization(first: "p2-official-token"))
            .officialAccounts()
        XCTAssertEqual(parsed.founder?.userID, founder)
        XCTAssertEqual(parsed.accounts.count, 1)
        XCTAssertEqual(parsed.accounts[0].tier, .official)
        XCTAssertEqual(parsed.accounts[0].role, .founder)
        XCTAssertEqual(parsed.founderHandle, "founder")
        XCTAssertEqual(parsed.founderRoster,
                       OfficialFounderRoster(defaultVisible: true, order: 0, state: .available))
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testReadURLsQueryHeadersAndStrictDecoding() async throws {
        let fixture = try fixtures()
        let authorization = TestAuthorization(first: "p2-read-token")
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: "api.atumplatform.com", .path: "/", .name: "ambient", .value: "must-not-send", .secure: "TRUE"
        ]))
        HTTPCookieStorage.shared.setCookie(cookie)
        defer { HTTPCookieStorage.shared.deleteCookie(cookie) }
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-read-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-principal"))
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Wallet-Projection"),
                           request.url?.path == "/api/matrix/v1/wallet" ? "1.4" : nil)
            switch request.url?.path {
            case "/api/matrix/v1/agents": return .json(try! fixture.data("agents.response.json"))
            case "/api/matrix/v1/apps": return .json(self.appCatalogBody())
            case "/api/matrix/v1/store/catalog": return .json(self.storeCatalogBody())
            case "/api/matrix/v1/wallet":
                let wallet = #"{"unit":"micro_proton","balances":{"available":25,"paid":25,"earned":0,"promo":0,"held":0},"allowance":null,"checkoutOpen":false,"spendableMicroProtons":20,"unbilledMicroProtons":5}"#
                return .init(headers: ["Content-Type": "Application/JSON; charset=utf-8"],
                             chunks: [Data(wallet.utf8)])
            case "/api/matrix/v1/wallet/history": return .json(try! fixture.data("wallet-history.response.json"))
            case "/api/matrix/v1/aliases/lookup":
                XCTAssertEqual(request.url?.query, "handle=lan_anh")
                return .json(try! fixture.data("alias-lookup-assigned.response.json"))
            default: XCTFail("Unexpected native endpoint"); return .init(status: 404, chunks: [Data("{}".utf8)])
            }
        }

        let value = client(authorization)
        let agents = try await value.agents()
        let apps = try await value.apps()
        let store = try await value.storeCatalog()
        let wallet = try await value.wallet()
        let history = try await value.walletHistory(limit: 100, before: "cursor_20261008-01")
        let alias = try await value.aliasLookup(handle: NativeHandle("lan_anh"))
        XCTAssertFalse(agents.agents.isEmpty)
        XCTAssertEqual(apps.apps.first?.app, "moon")
        XCTAssertEqual(apps.apps.first?.bot?.userID.rawValue, "@app-moon:atumplatform.com")
        XCTAssertEqual(store.items.first?.itemID, "skill/official/decision-journal")
        XCTAssertEqual(store.items.first?.title.localized(locale: "en"), "Decision journal")
        XCTAssertEqual(wallet.displayMicroProtons, 20)
        XCTAssertEqual(wallet.balances.available, 25)
        XCTAssertFalse(history.entries.isEmpty)
        XCTAssertEqual(alias.humanMessageTarget?.rawValue, "@user-0123456789abcdef0123456789abcdef:atum.test")
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.absoluteString }, [
            "https://api.atumplatform.com/api/matrix/v1/agents",
            "https://api.atumplatform.com/api/matrix/v1/apps",
            "https://api.atumplatform.com/api/matrix/v1/store/catalog",
            "https://api.atumplatform.com/api/matrix/v1/wallet",
            "https://api.atumplatform.com/api/matrix/v1/wallet/history?limit=100&before=cursor_20261008-01",
            "https://api.atumplatform.com/api/matrix/v1/aliases/lookup?handle=lan_anh"
        ])

        do { _ = try await value.walletHistory(limit: 0); XCTFail("Invalid limit accepted") }
        catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .invalidRequest) }
        do { _ = try await value.walletHistory(before: "not/a/cursor"); XCTFail("Invalid cursor accepted") }
        catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .invalidRequest) }
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 6)
    }

    private func bootstrapBody() -> Data {
        Data("""
        {"agentPrincipal":"00000000-0000-4000-8000-123671cefaf3","matrixUser":"@agent-0123456789abcdef0123:atum.test","starter":{"state":"granted","amount":1}}
        """.utf8)
    }

    private func requestBody(_ request: URLRequest) -> String {
        String(decoding: body(of: request) ?? Data(), as: UTF8.self)
    }

    func testSignInPlacementSendsTheDisclosureVersionAndRetriesARefusedBodyOnce() async throws {
        NativeDomainProtocol.state.handler = { request in
            switch request.url?.path {
            case "/api/matrix/v1/cloud/disclosure":
                XCTAssertEqual(request.httpMethod, "GET")
                return .json(Data("{\"kind\":\"cloud\",\"version\":3}".utf8))
            case "/api/matrix/v1/assistant":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                if self.requestBody(request) == "{\"disclosureVersion\":3}" {
                    return .init(status: 400, chunks: [Data("{\"error\":\"matrix_400\"}".utf8)])
                }
                XCTAssertEqual(self.requestBody(request), "{}")
                return .json(self.bootstrapBody())
            default:
                XCTFail("Unexpected native endpoint")
                return .init(status: 404, chunks: [Data("{}".utf8)])
            }
        }

        let value = client(TestAuthorization(first: "p1-placement-token"))
        let version = await value.cloudDisclosureVersion()
        XCTAssertEqual(version, 3)
        try await value.ensureAssistant(disclosureVersion: version)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path }, [
            "/api/matrix/v1/cloud/disclosure",
            "/api/matrix/v1/assistant",
            "/api/matrix/v1/assistant"
        ], "the versioned body is refused once, then the empty body provisions")
    }

    func testSignInPlacementUsesTheEmptyBodyWhenTheDisclosureReadFails() async throws {
        var posts = 0
        NativeDomainProtocol.state.handler = { request in
            switch request.url?.path {
            case "/api/matrix/v1/cloud/disclosure":
                return .init(status: 503, chunks: [Data("{\"error\":\"matrix_503\"}".utf8)])
            case "/api/matrix/v1/assistant":
                posts += 1
                XCTAssertEqual(self.requestBody(request), "{}")
                return .json(self.bootstrapBody())
            default:
                XCTFail("Unexpected native endpoint")
                return .init(status: 404, chunks: [Data("{}".utf8)])
            }
        }

        let value = client(TestAuthorization(first: "p1-placement-token"))
        let version = await value.cloudDisclosureVersion()
        XCTAssertNil(version, "an unavailable disclosure keeps the Mac-first body")
        try await value.ensureAssistant(disclosureVersion: version)
        XCTAssertEqual(posts, 1)
    }

    func testSignInPlacementRetriesAVersionedBodyRefusedWith422() async throws {
        var bodies: [String] = []
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/assistant")
            XCTAssertEqual(request.value(forHTTPHeaderField: OwnerTimeZoneContract.requestHeader),
                           "America/Los_Angeles")
            bodies.append(self.requestBody(request))
            if bodies.count == 1 { return .init(status: 422, chunks: [Data("{\"error\":\"matrix_400\"}".utf8)]) }
            return .json(self.bootstrapBody())
        }

        try await client(TestAuthorization(first: "p1-placement-token"))
            .ensureAssistant(disclosureVersion: 7, timeZone: "America/Los_Angeles")
        XCTAssertEqual(bodies, ["{\"disclosureVersion\":7}", "{}"])
    }

    func testSignInPlacementStopsAfterOneEmptyBodyRetryAndSurfacesTheRefusal() async throws {
        var bodies: [String] = []
        NativeDomainProtocol.state.handler = { request in
            bodies.append(self.requestBody(request))
            return .init(status: 400, chunks: [Data("{\"error\":\"matrix_400\"}".utf8)])
        }

        do {
            try await client(TestAuthorization(first: "p1-placement-token"))
                .ensureAssistant(disclosureVersion: 1)
            XCTFail("A refused placement was accepted")
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure else { return XCTFail("Unexpected failure \(failure)") }
            XCTAssertEqual(http.response.error, .badRequest)
        }
        XCTAssertLessThanOrEqual(bodies.count, 2, "at most one empty-body retry")
        XCTAssertEqual(bodies.first, "{\"disclosureVersion\":1}")
    }

    func testSignInPlacementRefreshesTheGrantOnceOn401() async throws {
        var bodies: [String] = []
        NativeDomainProtocol.state.handler = { request in
            bodies.append(self.requestBody(request))
            if bodies.count == 1 { return .init(status: 401, chunks: [Data("{\"error\":\"matrix_401\"}".utf8)]) }
            return .json(self.bootstrapBody())
        }

        let authorization = TestAuthorization(first: "p1-placement-old", refreshed: "p1-placement-new")
        try await client(authorization).ensureAssistant(disclosureVersion: nil,
                                                       timeZone: "America/Los_Angeles")
        XCTAssertEqual(bodies, ["{}", "{}"], "the body is replayed unchanged")
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Authorization") }, [
            "Bearer p1-placement-old", "Bearer p1-placement-new"
        ])
        XCTAssertEqual(authorization.refreshCalls, 1)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map {
            $0.value(forHTTPHeaderField: OwnerTimeZoneContract.requestHeader)
        }, ["America/Los_Angeles", "America/Los_Angeles"])
    }

    func testSignInPlacementOmitsInvalidTimeZoneInsteadOfInventingOne() async throws {
        NativeDomainProtocol.state.handler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: OwnerTimeZoneContract.requestHeader))
            return .json(self.bootstrapBody())
        }
        try await client(TestAuthorization(first: "p1-placement-token"))
            .ensureAssistant(disclosureVersion: 1, timeZone: "not a time zone")
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testSignInPlacementValidatesTheProvisioningReplyShape() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .json(Data("{\"agentPrincipal\":\"not-a-uuid\",\"matrixUser\":\"@agent-0123456789abcdef0123:atum.test\"}".utf8))
        }
        do {
            try await client(TestAuthorization(first: "p1-placement-token"))
                .ensureAssistant(disclosureVersion: nil)
            XCTFail("A malformed provisioning reply was accepted")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }

    func testStoreCatalogValidatesBoundedListingAndOfferMetadata() throws {
        let body = storeCatalogBody()
        let catalog = try NativeAPI.decode(StoreCatalogResponse.self, from: body)
        let item = try XCTUnwrap(catalog.items.first)
        XCTAssertEqual(item.kind, .skill)
        XCTAssertEqual(item.summary.localized(locale: "fr"), "Make decisions clear")
        XCTAssertEqual(item.offer?.billingInterval, .oneTime)
        XCTAssertNil(item.offer?.renewalPriceMicroProtons)

        func edited(_ mutate: (inout [String: Any]) -> Void) throws -> Data {
            var value = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            mutate(&value)
            return try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        }

        let additive = try edited { root in
            var items = root["items"] as! [[String: Any]]
            items[0]["ownership"] = ["state": "available", "source": NSNull(), "assistantIds": [], "until": NSNull()]
            items[0]["future_presentation"] = ["badge": "new"]
            root["items"] = items
        }
        XCTAssertNoThrow(try NativeAPI.decode(StoreCatalogResponse.self, from: additive))

        let duplicate = try edited { root in
            var items = root["items"] as! [[String: Any]]
            items.append(items[0])
            root["items"] = items
        }
        XCTAssertThrowsError(try NativeAPI.decode(StoreCatalogResponse.self, from: duplicate))

        let invalidItem = try edited { root in
            var items = root["items"] as! [[String: Any]]
            items[0]["itemId"] = "skill/invalid url https://example.com"
            root["items"] = items
        }
        XCTAssertThrowsError(try NativeAPI.decode(StoreCatalogResponse.self, from: invalidItem))

        let invalidOffer = try edited { root in
            var items = root["items"] as! [[String: Any]]
            var offer = items[0]["offer"] as! [String: Any]
            offer["renewalPriceMicroProtons"] = 1
            items[0]["offer"] = offer
            root["items"] = items
        }
        XCTAssertThrowsError(try NativeAPI.decode(StoreCatalogResponse.self, from: invalidOffer))

        let missingVietnamese = try edited { root in
            var items = root["items"] as! [[String: Any]]
            items[0]["title"] = ["en": "Decision journal"]
            root["items"] = items
        }
        XCTAssertThrowsError(try NativeAPI.decode(StoreCatalogResponse.self, from: missingVietnamese))

        let tooMany = try edited { root in
            let item = (root["items"] as! [[String: Any]])[0]
            root["items"] = Array(repeating: item, count: 1_001)
        }
        XCTAssertThrowsError(try NativeAPI.decode(StoreCatalogResponse.self, from: tooMany))
    }

    func testStoreCatalogUsesTheSameBounded401Refresh() async throws {
        let authorization = TestAuthorization(first: "p2-store-old", refreshed: "p2-store-new")
        var requestCount = 0
        NativeDomainProtocol.state.handler = { request in
            requestCount += 1
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/store/catalog")
            if requestCount == 1 { return .init(status: 401, chunks: [Data("{\"error\":\"matrix_401\"}".utf8)]) }
            return .json(self.storeCatalogBody())
        }

        let catalog = try await client(authorization).storeCatalog()
        XCTAssertEqual(catalog.items.count, 1)
        XCTAssertEqual(authorization.normalCalls, 1)
        XCTAssertEqual(authorization.refreshCalls, 1)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Authorization") }, [
            "Bearer p2-store-old", "Bearer p2-store-new"
        ])
    }

    func testAliasLookupRejectsAResponseForAnotherHandle() async throws {
        let fixture = try fixtures()
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/aliases/lookup?handle=lan")
            return .json(try! fixture.data("alias-lookup-assigned.response.json"))
        }
        do {
            _ = try await client(TestAuthorization(first: "p2-alias-token"))
                .aliasLookup(handle: NativeHandle("lan"))
            XCTFail("Mismatched directory response accepted")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }

    func testAliasSearchPostsOnlyNormalizedEmailToTheApprovedRoute() async throws {
        let target = "@person:example.test"
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/aliases/search")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alias-search-test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let payload = try! JSONDecoder().decode([String: String].self, from: XCTUnwrap(self.body(of: request)))
            XCTAssertEqual(payload, ["email": "person+tag@example.test"])
            return .json(Data("{\"matrixUser\":\"\(target)\"}".utf8))
        }
        let value = client(TestAuthorization(first: "alias-search-test"))
        let found = try await value.aliasSearch(email: " \tPERSON+Tag@EXAMPLE.TEST\n")
        XCTAssertEqual(found.matrixUser?.rawValue, target)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testAliasSearchRequiresAValidMatrixUserOrExplicitNull() async throws {
        let value = client(TestAuthorization(first: "alias-search-test"))
        let email = String(repeating: "a", count: 254 - "@example.test".count) + "@example.test"
        for body in [#"{"matrixUser":null}"#, #"{"kind":"search","matrixUser":null}"#] {
            NativeDomainProtocol.state.handler = { _ in .json(Data(body.utf8)) }
            let miss = try await value.aliasSearch(email: email)
            XCTAssertNil(miss.matrixUser)
        }
        for body in ["{}", #"{"matrixUser":"person:example.test"}"#, #"{"kind":"lookup","matrixUser":null}"#] {
            NativeDomainProtocol.state.handler = { _ in .json(Data(body.utf8)) }
            do {
                _ = try await value.aliasSearch(email: email)
                XCTFail("Invalid alias search response was accepted")
            } catch NativeDomainClientFailure.invalidResponse {}
        }
    }

    func testAliasSearchRejectsInvalidEmailsBeforeAuthorization() async throws {
        let authorization = TestAuthorization(first: "alias-search-test")
        let value = client(authorization)
        let invalid = ["", "person", "person@example", "@person@example.test", "person@@example.test",
                       "person@exa mple.test", "person@example.test\nother", "person@example.",
                       String(repeating: "a", count: 255 - "@example.test".count) + "@example.test",
                       String(repeating: "🧪", count: 127) + "@example.test"]
        for email in invalid {
            do {
                _ = try await value.aliasSearch(email: email)
                XCTFail("Invalid email was sent")
            } catch NativeDomainClientFailure.invalidRequest {}
        }
        XCTAssertEqual(authorization.normalCalls, 0)
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    func testAliasSearchUsesTheSharedTypedHTTPFailures() async throws {
        let authorization = TestAuthorization(first: "alias-search-test", refreshed: "alias-search-refreshed")
        let value = client(authorization)
        let codes: [NativeErrorResponse.Code] = [.badRequest, .unauthenticated, .denied,
                                                  .notFound, .conflict, .rateLimited]
        for code in codes {
            NativeDomainProtocol.state.handler = { _ in
                .init(status: code.status, headers: ["Content-Type": "application/json", "Retry-After": "120"],
                      chunks: [Data("{\"error\":\"\(code.rawValue)\"}".utf8)])
            }
            do {
                _ = try await value.aliasSearch(email: "person@example.test")
                XCTFail("Failure status accepted: \(code.status)")
            } catch NativeDomainClientFailure.http(let failure) {
                XCTAssertEqual(failure.response.error, code)
                XCTAssertEqual(failure.retryAfterSeconds, code == .rateLimited ? 120 : nil)
            }
        }
        XCTAssertEqual(authorization.refreshCalls, 1)
    }

    func testAgentCreateAndDefinitionWritesUseOnlyExactTypedRoutes() async throws {
        let authorization = TestAuthorization(first: "p2-agent-token")
        let value = client(authorization)
        var step = 0
        NativeDomainProtocol.state.handler = { request in
            step += 1
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-agent-token")
            switch step {
            case 1:
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let data = try! XCTUnwrap(self.body(of: request))
                let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(body["requestId"] as? String, "00000000-0000-4000-8000-c9ead89f3604")
                XCTAssertEqual(body["displayName"] as? String, "Alfred")
                return .json(try! JSONSerialization.data(withJSONObject: self.agentRecord(matrixUser: true)))
            case 2:
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/\(self.agentID)/definition")
                return .json(try! self.agentDefinitionBody(soul: "# Alfred\n\n## What you do\n\nPlans."))
            case 3:
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/\(self.agentID)/definition")
                let data = try! XCTUnwrap(self.body(of: request))
                let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["expected_definition_revision", "expected_identity_revision",
                                                 "display_name", "avatar", "definition"])
                XCTAssertEqual(body["expected_definition_revision"] as? Int, 1)
                let definition = body["definition"] as? [String: Any]
                XCTAssertEqual(definition?["soul"] as? String, "Be concise.")
                return .json(try! self.agentDefinitionBody(soul: "Be concise.", definitionRevision: 2))
            default:
                XCTFail("Unexpected request")
                return .init(status: 503, chunks: [Data("{}".utf8)])
            }
        }

        let created = try await value.createAgent(AgentCreateRequest(
            requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"),
            displayName: " Alfred "
        ))
        XCTAssertEqual(created.id.rawValue, agentID)
        let snapshot = try await value.agentDefinition(assistantID: NativeID(agentID))
        var definition = try XCTUnwrap(snapshot.definition)
        definition.soul = "Be concise."
        let written = try await value.writeAgentDefinition(
            assistantID: NativeID(agentID),
            value: try AgentDefinitionWrite(snapshot: snapshot, definition: definition)
        )
        XCTAssertEqual(written.definition?.soul, "Be concise.")
        XCTAssertEqual(written.definitionRevision, 2)
        XCTAssertEqual(step, 3)
    }

    func testAgentLifecycleCapabilityBeginAndResumeUseTheOneClosedRoute() async throws {
        let value = client(TestAuthorization(first: "p2-lifecycle-token"))
        let requestID = try NativeID("00000000-0000-4000-8000-f2e3447907ab")
        let enrollmentID = "00000000-0000-4000-8000-5a158f7e24f0"
        let executorID = "00000000-0000-4000-8000-ff5a7ca461b8"
        let roomID = "!assistant:atum.test"
        var step = 0
        NativeDomainProtocol.state.handler = { request in
            step += 1
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/lifecycle")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-lifecycle-token")
            if step == 1 {
                XCTAssertEqual(request.httpMethod, "GET")
                return .json(Data("""
                {"profile":"atum.agent-lifecycle/1","available":true,"disclosureVersion":1}
                """.utf8))
            }
            XCTAssertEqual(request.httpMethod, "POST")
            let data = try! XCTUnwrap(self.body(of: request))
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["requestId"] as? String, requestID.rawValue)
            if step == 2 {
                XCTAssertEqual(body["operation"] as? String, "begin")
                XCTAssertEqual(body["displayName"] as? String, "Alfred")
                XCTAssertEqual(body["ownerDevice"] as? String, "ATUM_IOS_DEVICE")
                XCTAssertEqual(body["disclosureVersion"] as? Int, 1)
            } else {
                XCTAssertEqual(Set(body.keys), ["operation", "requestId"])
                XCTAssertEqual(body["operation"] as? String, "resume")
            }
            var assistant = self.agentRecord(matrixUser: true)
            assistant["definition_revision"] = 1
            assistant["answering"] = "cloud"
            return .json(try! JSONSerialization.data(withJSONObject: [
                "profile": "atum.agent-lifecycle/1",
                "requestId": requestID.rawValue,
                "state": "ready",
                "assistant": assistant,
                "enrollment": [
                    "enrollmentId": enrollmentID,
                    "kind": "cloud",
                    "agentPrincipal": self.agentPrincipal,
                    "executorId": executorID,
                    "state": "active",
                    "trust": "trusted",
                    "conversationReady": true,
                ],
                "roomId": roomID,
            ]))
        }

        let capability = try await value.agentLifecycleCapability()
        XCTAssertTrue(capability.available)
        XCTAssertEqual(capability.disclosureVersion, 1)
        let begun = try await value.beginAgentLifecycle(try AgentLifecycleBegin(
            requestId: requestID, displayName: " Alfred ",
            ownerDevice: "ATUM_IOS_DEVICE", disclosureVersion: 1
        ))
        XCTAssertEqual(begun.state, .ready)
        XCTAssertEqual(begun.roomID, roomID)
        XCTAssertTrue(begun.enrollment?.conversationReady == true)
        let resumed = try await value.resumeAgentLifecycle(AgentLifecycleResume(requestId: requestID))
        XCTAssertEqual(resumed, begun)
        XCTAssertEqual(step, 3)
    }

    func testAgentLifecycleRefusesAFalseReadySnapshot() throws {
        func object(answering: String = "cloud", trust: String = "trusted") -> [String: Any] {
            var assistant = agentRecord(matrixUser: true)
            assistant["definition_revision"] = 1
            assistant["answering"] = answering
            return [
                "profile": "atum.agent-lifecycle/1",
                "requestId": "00000000-0000-4000-8000-f2e3447907ab",
                "state": "ready",
                "assistant": assistant,
                "enrollment": [
                    "enrollmentId": "00000000-0000-4000-8000-5a158f7e24f0",
                    "kind": "cloud", "agentPrincipal": agentPrincipal,
                    "executorId": "00000000-0000-4000-8000-ff5a7ca461b8",
                    "state": "active", "trust": trust, "conversationReady": true,
                ],
                "roomId": "!assistant:atum.test",
            ]
        }

        func body(_ object: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: object)
        }

        XCTAssertThrowsError(try NativeAPI.decode(
            AgentLifecycleSnapshot.self, from: body(object(answering: "local"))
        ))
        XCTAssertThrowsError(try NativeAPI.decode(
            AgentLifecycleSnapshot.self, from: body(object(trust: "pending"))
        ))

        var mismatchedPrincipal = object()
        var enrollment = try XCTUnwrap(mismatchedPrincipal["enrollment"] as? [String: Any])
        enrollment["agentPrincipal"] = "00000000-0000-4000-8000-3bb21d2d5e41"
        mismatchedPrincipal["enrollment"] = enrollment
        XCTAssertThrowsError(try NativeAPI.decode(
            AgentLifecycleSnapshot.self, from: body(mismatchedPrincipal)
        ))

        var unknownEnrollmentField = object()
        enrollment = try XCTUnwrap(unknownEnrollmentField["enrollment"] as? [String: Any])
        enrollment["unexpected"] = "not-allowed"
        unknownEnrollmentField["enrollment"] = enrollment
        XCTAssertThrowsError(try NativeAPI.decode(
            AgentLifecycleSnapshot.self, from: body(unknownEnrollmentField)
        ))
    }

    func testAgentNameRefusalIsTypedAndNeverTreatedAsAnHTTPBody() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 422, chunks: [Data("{\"error\":\"assistant_name_reserved\"}".utf8)])
        }
        do {
            _ = try await client(TestAuthorization(first: "p2-agent-token")).createAgent(
                AgentCreateRequest(requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"),
                                   displayName: "Moon")
            )
            XCTFail("Name refusal accepted")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .assistantName(.reserved))
        }
    }

    func testManagedModelReadAndWriteUsePrincipalFencedRoutes() async throws {
        let principal = try NativeID(agentPrincipal)
        let requestID = try NativeID("00000000-0000-4000-8000-27d9e39c4896")
        let value = client(TestAuthorization(first: "p2-model-token"))
        var step = 0
        NativeDomainProtocol.state.handler = { request in
            step += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-model-token")
            if step == 1 {
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/\(self.agentPrincipal)/models")
                return .json(try! self.managedModelBody())
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/\(self.agentPrincipal)/model-choice")
            let data = try! XCTUnwrap(self.body(of: request))
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["profile"] as? String, "atum.model-choice/1.1")
            XCTAssertEqual(body["requestId"] as? String, requestID.rawValue)
            XCTAssertEqual(body["expectedRevision"] as? Int, 1)
            XCTAssertEqual((body["choice"] as? [String: Any])?["effort"] as? String, "high")
            return .json(try! self.managedModelBody(revision: 2, effort: "high"))
        }

        let snapshot = try await value.managedModels(agentPrincipal: principal)
        XCTAssertEqual(snapshot.models.first?.displayName, "Anthropic Claude Sonnet 5.5")
        XCTAssertEqual(snapshot.choice.effort, .medium)
        let write = try ManagedModelWrite(requestId: requestID, snapshot: snapshot,
                                          model: "sonnet", effort: .high)
        let saved = try await value.writeManagedModel(agentPrincipal: principal, value: write)
        XCTAssertEqual(saved.revision, 2)
        XCTAssertEqual(saved.choice.effort, .high)
        XCTAssertEqual(step, 2)
    }

    func testManagedModelPolicyConflictRetriesTheSamePickUnderTheNewDigest() async throws {
        let principal = try NativeID(agentPrincipal)
        let requestID = ModelWriteRequests<NativeID>.freshID()
        let api = client(TestAuthorization(first: "p2-model-token"))
        let picker = ManagedModelPickerState<ManagedModelSnapshot>(revision: \.revision)
        let newDigest = String(repeating: "b", count: 64)
        var calls: [String] = []
        var firstBody: [String: Any]?
        NativeDomainProtocol.state.handler = { request in
            calls.append(request.httpMethod ?? "")
            switch calls.count {
            case 1: return .json(try! self.managedModelBody())
            case 2:
                firstBody = try! JSONSerialization.jsonObject(with: XCTUnwrap(self.body(of: request))) as? [String: Any]
                return .init(status: 409, chunks: [Data(#"{"error":"matrix_409","details":{"reason":"policy_changed"},"policyDigest":"\#(newDigest)"}"#.utf8)])
            case 3:
                return .json(try! self.managedModelBody(digest: newDigest))
            default:
                let retry = try! JSONSerialization.jsonObject(with: XCTUnwrap(self.body(of: request))) as! [String: Any]
                XCTAssertEqual(retry["expectedRevision"] as? Int, 1)
                XCTAssertEqual(retry["policyDigest"] as? String, newDigest)
                XCTAssertEqual(retry["choice"] as? [String: String], firstBody?["choice"] as? [String: String])
                XCTAssertEqual(firstBody?["requestId"] as? String, requestID.rawValue)
                XCTAssertNotEqual(firstBody?["policyDigest"] as? String, newDigest)
                XCTAssertNotEqual(retry["requestId"] as? String, requestID.rawValue)
                return .json(try! self.managedModelBody(revision: 2, effort: "high", digest: newDigest))
            }
        }
        let fetch = { try await api.managedModels(agentPrincipal: principal) }
        let initial = try await picker.read(isCurrent: { true }, fetch: fetch)
        let result = await picker.save(from: initial, choice: .offer(model: "sonnet", effort: .high),
                                       requestID: requestID, refreshAfterSecondConflict: false, isCurrent: { true }, fetch: fetch) { fence, id, isCurrent in
            let write = try ManagedModelWrite(requestId: id, snapshot: fence, model: "sonnet", effort: .high)
            return try await api.writeManagedModel(agentPrincipal: principal, value: write, isCurrent: isCurrent)
        }
        guard case let .saved(saved) = result else { return XCTFail("The fresh policy should save the pick") }
        XCTAssertEqual(saved.choice.effort, .high)
        XCTAssertEqual(saved.revision, 2)
        XCTAssertEqual(calls, ["GET", "PUT", "GET", "PUT"])
    }

    func testThinkingDoesNotRebaseAWriteOverAConcurrentWorkPick() async throws {
        let principal = try NativeID(agentPrincipal)
        let api = client(TestAuthorization(first: "p2-model-token"))
        let picker = ManagedModelPickerState<ManagedModelSnapshot>(revision: \.revision)
        var managedRevision = 4
        var attempts: [Int] = []
        var calls: [String] = []
        NativeDomainProtocol.state.handler = { request in
            calls.append(request.httpMethod ?? "")
            switch request.httpMethod {
            case "POST":
                return .json(Data(#"{"revision":4,"selection":null}"#.utf8))
            case "GET":
                return .json(try! self.managedModelBody(revision: managedRevision))
            default:
                let data = try! XCTUnwrap(self.body(of: request))
                let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                attempts.append(try! XCTUnwrap(body["expectedRevision"] as? Int))
                // Desktop picked Work between the phone read and the managed write.
                managedRevision = 5
                return .init(status: 409, chunks: [
                    Data(#"{"error":"matrix_409","details":{"reason":"revision_conflict"},"revision":5}"#.utf8)
                ])
            }
        }
        let work = try await api.workSelection(agentPrincipal: principal)
        let fetch = { try await api.managedModels(agentPrincipal: principal) }
        let initial = try await picker.read(isCurrent: { true }, fetch: fetch)
        let result = await picker.save(
            from: initial, choice: .offer(model: "sonnet", effort: .high),
            requestID: ModelWriteRequests<NativeID>.freshID(),
            refreshAfterSecondConflict: false, isCurrent: { true }, fetch: fetch
        ) { fence, id, isCurrent in
            let write = try ManagedModelWrite(requestId: id, snapshot: fence, model: "sonnet", effort: .high)
            return try await api.writeManagedModelEffort(agentPrincipal: principal, value: write,
                                                         work: work, isCurrent: isCurrent)
        }
        guard case let .refused(latest) = result else { return XCTFail("The Work revision should stop the retry") }
        XCTAssertEqual(latest?.revision, 5)
        XCTAssertEqual(attempts, [4])
        XCTAssertEqual(calls, ["POST", "GET", "PUT", "GET"])
    }

    func testSupersededDestinationRetryStopsBeforeTransportDispatch() async throws {
        let principal = try NativeID(agentPrincipal)
        let destination = try ManagedModelDestinationID("cloud")
        let initial = try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: managedModelDestinationsBody())
        let picker = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        let (retryAuthorizing, started) = AsyncStream<Void>.makeStream()
        let (resumeRetry, release) = AsyncStream<Void>.makeStream()
        var authorizationCalls = 0
        let api = NativeDomainClient(testAuthorization: { _ in
            authorizationCalls += 1
            if authorizationCalls == 3 {
                started.yield(())
                _ = await resumeRetry.first(where: { _ in true })
            }
            return "synthetic-model-token"
        }, protocolClasses: [NativeDomainProtocol.self])

        var putRevisions: [Int64] = []
        var putModels: [String] = []
        NativeDomainProtocol.state.handler = { request in
            if request.httpMethod == "GET" { return .json(try! self.managedModelDestinationsBody(revision: 4)) }
            let body = try! JSONSerialization.jsonObject(with: XCTUnwrap(self.body(of: request))) as! [String: Any]
            putRevisions.append(try! XCTUnwrap(body["expectedRevision"] as? Int64))
            putModels.append(try! XCTUnwrap((body["choice"] as? [String: Any])?["model"] as? String))
            if putRevisions.count == 1 {
                return .init(status: 409, chunks: [
                    Data(#"{"error":"matrix_409","details":{"reason":"revision_conflict"},"revision":4}"#.utf8)
                ])
            }
            return .json(try! self.managedModelDestinationsBody(revision: 5))
        }

        func pick(_ model: String) async -> ManagedModelPickerState<ManagedModelDestinationSnapshot>.SaveResult {
            await picker.save(from: initial, choice: .destination(destination, model: model),
                              requestID: ModelWriteRequests<NativeID>.freshID(), refreshAfterSecondConflict: true,
                              isCurrent: { true }, fetch: { try await api.managedModelDestinations(agentPrincipal: principal) }
            ) { fence, id, isCurrent in
                let write = try ManagedModelDestinationWrite(requestId: id, snapshot: fence,
                                                             destination: destination, model: model)
                return try await api.writeManagedModelDestination(agentPrincipal: principal, value: write,
                                                                  isCurrent: isCurrent)
            }
        }

        let older = Task {
            defer { started.finish() }
            return await pick("nhat-thuc")
        }
        guard await retryAuthorizing.first(where: { _ in true }) != nil else {
            return XCTFail("The conflict should start authorizing a retry")
        }
        let newer = await pick("nguyet-thuc")
        release.finish()
        guard case .failed = await older.value else { return XCTFail("The retry was superseded") }
        guard case let .saved(saved) = newer else { return XCTFail("The newer pick should save") }
        XCTAssertEqual(saved.revision, 5)
        XCTAssertEqual(putRevisions, [initial.revision, 4])
        XCTAssertEqual(putModels, ["nhat-thuc", "nguyet-thuc"])
    }

    func testDestinationRevisionConflictRetriesOnceAndKeepsTheFinalReadback() async throws {
        let principal = try NativeID(agentPrincipal)
        let requestID = ModelWriteRequests<NativeID>.freshID()
        let api = client(TestAuthorization(first: "p2-destination-token"))
        let picker = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        var calls: [String] = []
        var revisions: [Int] = []
        NativeDomainProtocol.state.handler = { request in
            calls.append(request.httpMethod ?? "")
            switch request.httpMethod {
            case "GET": return .json(try! self.managedModelDestinationsBody(revision: 3 + revisions.count))
            default:
                let body = try! JSONSerialization.jsonObject(with: XCTUnwrap(self.body(of: request))) as! [String: Any]
                revisions.append(try! XCTUnwrap(body["expectedRevision"] as? Int))
                return .init(status: 409, chunks: [Data(#"{"error":"matrix_409","details":{"reason":"revision_conflict"},"revision":\#(3 + revisions.count)}"#.utf8)])
            }
        }
        let fetch = { try await api.managedModelDestinations(agentPrincipal: principal) }
        let initial = try await picker.read(isCurrent: { true }, fetch: fetch)
        let model = "nhat-thuc"
        let destination = try ManagedModelDestinationID("cloud")
        let result = await picker.save(from: initial, choice: .destination(destination, model: model),
                                       requestID: requestID, refreshAfterSecondConflict: true, isCurrent: { true }, fetch: fetch) { fence, id, isCurrent in
            let write = try ManagedModelDestinationWrite(requestId: id, snapshot: fence,
                                                         destination: destination, model: model)
            return try await api.writeManagedModelDestination(agentPrincipal: principal, value: write,
                                                              isCurrent: isCurrent)
        }
        guard case let .refused(latest) = result else { return XCTFail("Two conflicts must end the attempt") }
        XCTAssertEqual(latest?.revision, 5)
        XCTAssertEqual(revisions, [3, 4])
        XCTAssertEqual(calls, ["GET", "PUT", "GET", "PUT", "GET"])
    }

    func testManagedModelDestinationReadAndWriteUseTheFrozenOwnerRoute() async throws {
        let principal = try NativeID(agentPrincipal)
        let requestID = try NativeID("00000000-0000-4000-8000-303617b97302")
        let value = client(TestAuthorization(first: "p2-destination-token"))
        var step = 0
        NativeDomainProtocol.state.handler = { request in
            step += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                           "Bearer p2-destination-token")
            XCTAssertEqual(request.url?.path,
                           "/api/matrix/v1/agents/\(self.agentPrincipal)/model-destinations")
            if step == 1 {
                XCTAssertEqual(request.httpMethod, "GET")
                return .json(try! self.managedModelDestinationsBody())
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            let data = try! XCTUnwrap(self.body(of: request))
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(body.keys),
                           ["profile", "requestId", "expectedRevision", "policyDigest", "choice"])
            XCTAssertEqual(body["profile"] as? String, "atum.model-choice/1.3")
            XCTAssertEqual(body["requestId"] as? String, requestID.rawValue)
            XCTAssertEqual(body["expectedRevision"] as? Int, 3)
            let choice = try! XCTUnwrap(body["choice"] as? [String: Any])
            XCTAssertEqual(Set(choice.keys), ["destination", "source", "model", "effort"])
            XCTAssertEqual(choice["destination"] as? String, "cloud")
            XCTAssertEqual(choice["source"] as? String, "atum")
            XCTAssertEqual(choice["model"] as? String, "nhat-thuc")
            XCTAssertEqual(choice["effort"] as? String, "medium")
            XCTAssertNil(body["token"])
            return .json(try! self.managedModelDestinationsBody(revision: 4,
                                                                cloudModel: "nhat-thuc"))
        }

        let snapshot = try await value.managedModelDestinations(agentPrincipal: principal)
        XCTAssertEqual(snapshot.revision, 3)
        XCTAssertEqual(snapshot.choices.count, 2)
        let write = try ManagedModelDestinationWrite(
            requestId: requestID, snapshot: snapshot,
            destination: ManagedModelDestinationID("cloud"), model: "nhat-thuc"
        )
        let saved = try await value.writeManagedModelDestination(agentPrincipal: principal,
                                                                 value: write)
        XCTAssertEqual(saved.revision, 4)
        XCTAssertEqual(saved.effectiveModel(for: try ManagedModelDestinationID("cloud")),
                       "nhat-thuc")
        XCTAssertEqual(step, 2)
    }

    /// The phone reads the same two account routes the desktop reads for a
    /// cloud assistant and writes a ChatGPT plan pick as 1.5 on the cloud.
    func testSubscriptionStatusReadsAndThePlanWriteUseTheDesktopRoutes() async throws {
        let principal = try NativeID(agentPrincipal)
        let requestID = try NativeID("00000000-0000-4000-8000-303617b97303")
        let value = client(TestAuthorization(first: "p2-subscription-token"))
        var paths: [String] = []
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-subscription-token")
            let path = request.url?.path ?? ""
            paths.append(request.httpMethod! + " " + path)
            switch path {
            case "/api/matrix/v1/chatgpt-relay":
                return .json(try! JSONSerialization.data(withJSONObject: [
                    "profile": "atum.chatgpt-relay/1", "revision": 2, "state": "enabled",
                    "deviceServiceId": "00000000-0000-4000-8000-0000000000d1", "selectedAt": 1_700_000_000,
                    "models": [["id": "gpt-6.1", "displayName": "GPT-6.1", "efforts": ["low", "medium", "high"],
                                "defaultEffort": "medium", "contextBudget": 200_000, "outputBudget": 32_000]],
                ]))
            case "/api/matrix/v1/provider-connections":
                return .json(try! JSONSerialization.data(withJSONObject: [
                    "profile": "atum.provider-connections/1", "revision": 1,
                    "connections": [["provider": "opencode_go", "state": "disconnected", "revision": 1,
                                     "models": [], "modelPolicy": "none"]],
                ]))
            case "/api/matrix/v1/agents/\(self.agentPrincipal)/model-destinations":
                if request.httpMethod == "GET" { return .json(try! self.managedModelDestinationsBody()) }
                XCTAssertEqual(request.httpMethod, "PUT")
                let data = try! XCTUnwrap(self.body(of: request))
                let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["profile", "requestId", "expectedRevision", "policyDigest", "choice"])
                XCTAssertEqual(body["profile"] as? String, "atum.model-choice/1.5")
                XCTAssertEqual(body["requestId"] as? String, requestID.rawValue)
                XCTAssertEqual(body["expectedRevision"] as? Int, 3)
                XCTAssertEqual(body["choice"] as? [String: String],
                               ["destination": "cloud", "source": "chatgpt_plan",
                                "model": "gpt-6.1", "effort": "medium"])
                var saved = try! XCTUnwrap(JSONSerialization.jsonObject(
                    with: self.managedModelDestinationsBody(revision: 4)) as? [String: Any])
                saved["profile"] = "atum.model-choice/1.5"
                saved["choices"] = [["destination": "cloud", "source": "chatgpt_plan",
                                     "model": "gpt-6.1", "effort": "medium"]]
                return .json(try! JSONSerialization.data(withJSONObject: saved))
            default:
                XCTFail("unexpected \(path)")
                return .json(Data("{}".utf8))
            }
        }

        let relay = try await value.chatGPTRelayStatus()
        XCTAssertEqual(relay.state, .enabled)
        XCTAssertEqual(relay.models.map(\.id), ["gpt-6.1"])
        let connections = try await value.providerConnectionsStatus()
        XCTAssertEqual(connections.state, .disconnected)
        let snapshot = try await value.managedModelDestinations(agentPrincipal: principal)
        let write = try ManagedModelSubscriptionWrite(requestId: requestID, snapshot: snapshot,
                                                      source: .chatGPTPlan, model: "gpt-6.1",
                                                      effort: XCTUnwrap(relay.models[0].writeEffort))
        let saved = try await value.writeManagedModelSubscription(agentPrincipal: principal, value: write)
        XCTAssertEqual(saved.revision, 4)
        XCTAssertEqual(saved.choice(for: try ManagedModelDestinationID("cloud"))?.source, .chatGPTPlan)
        XCTAssertEqual(paths, [
            "GET /api/matrix/v1/chatgpt-relay",
            "GET /api/matrix/v1/provider-connections",
            "GET /api/matrix/v1/agents/\(agentPrincipal)/model-destinations",
            "PUT /api/matrix/v1/agents/\(agentPrincipal)/model-destinations",
        ])
    }

    /// The training-off confirmation goes to the desktop's Shell route with
    /// the host-bridge contract header, the exact three-field body, and the
    /// desktop's answers: 200 current is confirmed, 409 is stale, anything
    /// else is unavailable. A 401 refreshes once and never confirms.
    func testChatGPTTrainingUsesTheDesktopShellRouteAndExactBody() async throws {
        let connection = "00000000-0000-4000-8000-0000000000c1"
        let authorization = TestAuthorization(first: "p2-training-token", refreshed: "p2-training-fresh")
        let value = client(authorization)
        var answers: [NativeDomainProtocol.Reply] = []
        var seen: [String] = []
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/connections/openai-codex/training-confirmation")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Host-Bridge-Contract"),
                           "atum.s2.host-bridge/1.0.0")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            seen.append(request.httpMethod! + " " + (request.value(forHTTPHeaderField: "Authorization") ?? ""))
            if request.httpMethod == "POST" {
                let data = try! XCTUnwrap(self.body(of: request))
                let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
                XCTAssertEqual(body, ["wordingVersion": "chatgpt-google-v1", "connectionId": connection,
                                      "transferWordingVersion": "chatgpt-google-transfer-v1"])
            } else {
                XCTAssertNil(self.body(of: request))
            }
            return answers.removeFirst()
        }
        func projection(current: Bool, wording: String?, for answered: String? = nil,
                        omitting missing: String? = nil) -> Data {
            let none: Any = NSNull()
            var object: [String: Any] = [
                "current": current,
                "wordingVersion": wording.map { $0 as Any } ?? none,
                "connectionId": answered ?? connection,
                "confirmedAt": current ? "2026-11-20T08:00:00.000Z" as Any : none,
                "revision": current ? 3 as Any : none,
            ]
            if let missing { object.removeValue(forKey: missing) }
            return try! JSONSerialization.data(withJSONObject: object)
        }

        answers = [.json(projection(current: false, wording: nil))]
        let read = try await value.chatGPTTraining()
        XCTAssertEqual(read, ChatGPTTrainingStatus(current: false, connectionID: connection, confirmedAt: nil))

        answers = [.json(projection(current: true, wording: "chatgpt-google-v1"))]
        guard case let .confirmed(status) = await value.confirmChatGPTTraining(connectionID: connection) else {
            return XCTFail("a current 200 is the confirmation")
        }
        XCTAssertTrue(status.current)
        XCTAssertNotNil(status.confirmedAt)
        XCTAssertEqual(status.consent, ChatGPTTrainingConsent(connectionID: connection, revision: 3))

        // A current 200 for another relay connection is not this press's confirmation.
        answers = [.json(projection(current: true, wording: "chatgpt-google-v1",
                                    for: "00000000-0000-4000-8000-0000000000c2"))]
        let otherConnection = await value.confirmChatGPTTraining(connectionID: connection)
        XCTAssertEqual(otherConnection, .unavailable)

        // A current 200 missing any part of its record is not a confirmation.
        for missing in ["connectionId", "confirmedAt", "revision"] {
            answers = [.json(projection(current: true, wording: "chatgpt-google-v1", omitting: missing))]
            let incomplete = await value.confirmChatGPTTraining(connectionID: connection)
            XCTAssertEqual(incomplete, .unavailable, "current without \(missing)")
        }

        answers = [.init(status: 409, chunks: [Data(#"{"state":"refused"}"#.utf8)])]
        let stale = await value.confirmChatGPTTraining(connectionID: connection)
        XCTAssertEqual(stale, .stale)

        // A 200 for another wording is not this build's confirmation.
        answers = [.json(projection(current: true, wording: "chatgpt-google-v2"))]
        let otherWording = await value.confirmChatGPTTraining(connectionID: connection)
        XCTAssertEqual(otherWording, .unavailable)

        answers = [.init(status: 503, chunks: [Data(#"{"state":"unavailable"}"#.utf8)])]
        let down = await value.confirmChatGPTTraining(connectionID: connection)
        XCTAssertEqual(down, .unavailable)

        // One refresh after a 401, then the answer stands.
        answers = [.init(status: 401, chunks: [Data(#"{"state":"refused"}"#.utf8)]),
                   .init(status: 401, chunks: [Data(#"{"state":"refused"}"#.utf8)])]
        let refused = await value.confirmChatGPTTraining(connectionID: connection)
        XCTAssertEqual(refused, .unavailable)
        XCTAssertEqual(authorization.refreshCalls, 1)

        // A failed read is never a confirmation: it throws.
        answers = [.init(status: 503, chunks: [Data(#"{"state":"unavailable"}"#.utf8)])]
        do {
            _ = try await value.chatGPTTraining()
            XCTFail("a 503 read must not return a status")
        } catch {}

        // A connection that is not a UUID never leaves the phone.
        let before = seen.count
        let malformed = await value.confirmChatGPTTraining(connectionID: "not-a-connection")
        XCTAssertEqual(malformed, .unavailable)
        XCTAssertEqual(seen.count, before)
        XCTAssertEqual(seen.first, "GET Bearer p2-training-token")
        XCTAssertEqual(seen.filter { $0 == "POST Bearer p2-training-fresh" }.count, 1)
    }

    func testRetiredChatGPTSelectionIsNotSentAfterAuthorizationRefresh() async throws {
        let principal = try NativeID(agentPrincipal)
        let snapshot = try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: managedModelDestinationsBody())
        let write = try ManagedModelSubscriptionWrite(
            requestId: ModelWriteRequests<NativeID>.freshID(), snapshot: snapshot,
            source: .chatGPTPlan, model: "gpt-6.1", effort: .medium
        )
        @MainActor final class Picker { var lifetime = ModelPickerLifetime() }
        let picker = Picker()
        let value = NativeDomainClient(testAuthorization: { forceRefresh in
            if forceRefresh {
                await Task.yield()
                picker.lifetime.retire()
            }
            return forceRefresh ? "p2-refreshed" : "p2-original"
        }, protocolClasses: [NativeDomainProtocol.self])
        var sent: [String] = []
        NativeDomainProtocol.state.handler = { request in
            sent.append(request.httpMethod ?? "")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-original")
            return .init(status: 401, chunks: [Data(#"{"error":"matrix_401"}"#.utf8)])
        }

        let confirmation = picker.lifetime.beginSelection()
        let result = await value.confirmChatGPTTraining(connectionID: "00000000-0000-4000-8000-0000000000c1") {
            picker.lifetime.isCurrent(confirmation)
        }
        XCTAssertEqual(result, .unavailable)
        XCTAssertFalse(picker.lifetime.isCurrent(confirmation))

        let pick = picker.lifetime.beginSelection()
        do {
            _ = try await value.writeManagedModelSubscription(agentPrincipal: principal, value: write) {
                picker.lifetime.isCurrent(pick)
            }
            XCTFail("A retired selection cannot replay its PUT")
        } catch NativeDomainClientFailure.cancelled {}
        XCTAssertFalse(picker.lifetime.isCurrent(pick))
        XCTAssertEqual(sent, ["POST", "PUT"])
    }

    func testAgentAvatarWriteBindsCanonicalTargetAndUsesBoundedImageBody() async throws {
        let target = try NativeID(agentPrincipal)
        let image = try AgentAvatarImage(type: .jpeg, data: Data([0xff, 0xd8, 0xff, 0xd9]))
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/\(self.agentID)/avatar")
            let data = try! XCTUnwrap(self.body(of: request))
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertTrue(body["originPrincipal"] is NSNull)
            XCTAssertEqual(body["targetPrincipal"] as? String, self.agentPrincipal)
            let avatar = body["avatar"] as? [String: Any]
            XCTAssertEqual(avatar?["type"] as? String, "image/jpeg")
            XCTAssertEqual(avatar?["base64"] as? String, "/9j/2Q==")
            return .json(try! self.agentDefinitionBody(soul: "Be concise."))
        }
        let result = try await client(TestAuthorization(first: "p2-avatar-token"))
            .writeAgentAvatar(assistantID: NativeID(agentID),
                              value: AgentAvatarWrite(targetPrincipal: target, avatar: image))
        XCTAssertEqual(result.assistant.principal, target)
    }

    func testAgentPresentationReadAndWriteUseRevisionFencedClosedBody() async throws {
        let assistantID = try NativeID(agentID)
        let value = client(TestAuthorization(first: "p2-presentation-token"))
        var step = 0
        NativeDomainProtocol.state.handler = { request in
            step += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                           "Bearer p2-presentation-token")
            XCTAssertEqual(request.url?.path,
                           "/api/matrix/v1/agents/\(self.agentID)/presentation")
            if step == 1 {
                XCTAssertEqual(request.httpMethod, "GET")
                return .json(try! self.agentPresentationBody())
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            let data = try! XCTUnwrap(self.body(of: request))
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["expected_identity_revision"] as? Int, 3)
            XCTAssertTrue(body["title"] is NSNull)
            XCTAssertEqual((body["mark"] as? [String: Any])?["shape"] as? String, "heart")
            XCTAssertEqual((body["mark"] as? [String: Any])?["color"] as? String, "coral")
            return .json(try! self.agentPresentationBody(identityRevision: 4,
                                                         shape: "heart", color: "coral"))
        }

        let snapshot = try await value.agentPresentation(assistantID: assistantID)
        XCTAssertEqual(snapshot.mark, AgentMark(shape: .spark, color: .violet))
        XCTAssertEqual(snapshot.defaultMark, AgentMark(shape: .circle, color: .blue))
        let write = try AgentPresentationWrite(snapshot: snapshot, title: "  ",
                                               mark: AgentMark(shape: .heart, color: .coral))
        let saved = try await value.writeAgentPresentation(assistantID: assistantID, value: write)
        XCTAssertEqual(saved.identityRevision, 4)
        XCTAssertNil(saved.title)
        XCTAssertEqual(step, 2)
    }

    func testAgentRoutineCRUDRunAndHistoryUseOnlyTypedRevisionFencedRoutes() async throws {
        let assistantID = try NativeID(agentID)
        let routineID = try NativeID("00000000-0000-4000-8000-736e81c7ee66")
        let requestID = try NativeID("00000000-0000-4000-8000-ab798b5c9eee")
        let value = client(TestAuthorization(first: "p2-routine-token"))
        var step = 0
        NativeDomainProtocol.state.handler = { request in
            step += 1
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer p2-routine-token")
            let base = "/api/matrix/v1/agents/\(self.agentID)/routines"
            if step == 1 {
                XCTAssertEqual(request.httpMethod, "GET"); XCTAssertEqual(request.url?.path, base)
                return .json(try! self.agentRoutinesBody())
            }
            if step == 5 {
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, base + "/\(routineID.rawValue)/runs")
                return .json(Data("""
                {"profile":"atum.agent-routine-runs/1","routineId":"\(routineID.rawValue)","runs":[]}
                """.utf8))
            }
            XCTAssertEqual(request.httpMethod, "POST"); XCTAssertEqual(request.url?.path, base)
            let data = try! XCTUnwrap(self.body(of: request))
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertNil(body["cron"]); XCTAssertNil(body["owner"])
            switch step {
            case 2:
                XCTAssertEqual(body["operation"] as? String, "create")
                XCTAssertEqual((body["schedule"] as? [String: Any])?["kind"] as? String, "daily")
            case 3:
                XCTAssertEqual(body["operation"] as? String, "update")
                XCTAssertEqual(body["expectedRevision"] as? Int, 3)
            case 4: XCTAssertEqual(body["operation"] as? String, "run")
            case 6:
                XCTAssertEqual(body["operation"] as? String, "delete")
                return .json(try! JSONSerialization.data(withJSONObject: [
                    "profile": "atum.agent-routines/1", "outcome": "deleted",
                    "routineId": routineID.rawValue, "revision": 3,
                ]))
            default: XCTFail("Unexpected routine step")
            }
            return .json(try! JSONSerialization.data(withJSONObject: [
                "profile": "atum.agent-routines/1", "routine": self.routineRecord(),
            ], options: .sortedKeys))
        }

        let snapshot = try await value.agentRoutines(assistantID: assistantID)
        let current = try XCTUnwrap(snapshot.routines.first)
        let create = try AgentRoutineCreate(requestId: requestID, title: current.title,
                                            instruction: current.instruction, schedule: current.schedule,
                                            timezone: current.timezone, enabled: true, notifications: true)
        let created = try await value.createAgentRoutine(assistantID: assistantID, value: create)
        XCTAssertEqual(created.id, routineID)
        let update = try AgentRoutineUpdate(requestId: requestID, routine: current, title: current.title,
                                            instruction: current.instruction, schedule: current.schedule,
                                            timezone: current.timezone, enabled: false, notifications: true)
        let updated = try await value.updateAgentRoutine(assistantID: assistantID, value: update)
        XCTAssertEqual(updated.id, routineID)
        let action = AgentRoutineAction(operation: .run, requestId: requestID, routine: current)
        let run = try await value.runAgentRoutine(assistantID: assistantID, value: action)
        XCTAssertEqual(run.id, routineID)
        let runs = try await value.agentRoutineRuns(assistantID: assistantID, routineID: routineID)
        XCTAssertTrue(runs.runs.isEmpty)
        try await value.deleteAgentRoutine(assistantID: assistantID,
                                           value: AgentRoutineAction(operation: .delete,
                                                                     requestId: requestID,
                                                                     routine: current))
        XCTAssertEqual(step, 6)
    }

    func testAppCatalogAcceptsOnlyKnownProfileAndSafePresentationExtensions() throws {
        let body = appCatalogBody()
        let catalog = try NativeAPI.decode(AppCatalogResponse.self, from: body)
        let app = try XCTUnwrap(catalog.apps.first)
        XCTAssertEqual(app.name.localized(locale: "vi", fallback: app.app), "Moon")
        XCTAssertEqual(app.verification, .official)
        XCTAssertEqual(app.matrixRoomContext, .addressedOnly)
        XCTAssertEqual(app.bot?.state, .active)
        XCTAssertEqual(
            app.displayAvatarCandidates.map(\.sha256),
            [String(repeating: "b", count: 64), String(repeating: "a", count: 64)],
            "the bot URL keeps its bot digest before the app-icon fallback"
        )
        XCTAssertEqual(
            app.displayAvatarCandidates.map(\.url.absoluteString),
            ["https://cdn.atumplatform.com/apps/moon-bot.png",
             "https://cdn.atumplatform.com/apps/moon.png"]
        )

        func edited(_ mutate: (inout [String: Any]) -> Void) throws -> Data {
            var value = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            mutate(&value)
            return try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        }

        let additive = try edited { root in
            var apps = root["apps"] as! [[String: Any]]
            apps[0]["future_presentation"] = ["card": "new"]
            apps[0]["verification"] = "future_tier"
            root["apps"] = apps
        }
        let future = try NativeAPI.decode(AppCatalogResponse.self, from: additive)
        XCTAssertNil(future.apps[0].verification)

        let wrongProfile = try edited { $0["profile"] = "atum.app-catalog/2" }
        XCTAssertThrowsError(try NativeAPI.decode(AppCatalogResponse.self, from: wrongProfile))

        let duplicate = try edited { root in
            var apps = root["apps"] as! [[String: Any]]
            apps.append(apps[0])
            root["apps"] = apps
        }
        XCTAssertThrowsError(try NativeAPI.decode(AppCatalogResponse.self, from: duplicate))

        let refusedIconURL = try edited { root in
            var apps = root["apps"] as! [[String: Any]]
            var icon = apps[0]["icon"] as! [String: Any]
            icon["url"] = "http://cdn.atumplatform.com/apps/moon.png#fragment"
            apps[0]["icon"] = icon
            root["apps"] = apps
        }
        XCTAssertThrowsError(try NativeAPI.decode(AppCatalogResponse.self, from: refusedIconURL))

        let hostlessIconURL = try edited { root in
            var apps = root["apps"] as! [[String: Any]]
            var icon = apps[0]["icon"] as! [String: Any]
            icon["url"] = "https:/apps/moon.png"
            apps[0]["icon"] = icon
            root["apps"] = apps
        }
        XCTAssertThrowsError(try NativeAPI.decode(AppCatalogResponse.self, from: hostlessIconURL))

        let oversizedRosterOrder = try edited { root in
            var apps = root["apps"] as! [[String: Any]]
            apps[0]["roster_order"] = 2_147_483_648
            root["apps"] = apps
        }
        XCTAssertThrowsError(try NativeAPI.decode(AppCatalogResponse.self, from: oversizedRosterOrder))

        let activeBotWithoutDevice = try edited { root in
            var apps = root["apps"] as! [[String: Any]]
            var bot = apps[0]["bot"] as! [String: Any]
            bot["device"] = NSNull()
            apps[0]["bot"] = bot
            root["apps"] = apps
        }
        XCTAssertThrowsError(try NativeAPI.decode(AppCatalogResponse.self, from: activeBotWithoutDevice))
    }

    func testAppAvatarCandidatesCoverEveryGenericDescriptorShape() throws {
        func descriptor(_ mutate: (inout [String: Any]) -> Void = { _ in }) throws
            -> AppDescriptor {
            var root = try XCTUnwrap(
                JSONSerialization.jsonObject(with: appCatalogBody()) as? [String: Any]
            )
            var apps = try XCTUnwrap(root["apps"] as? [[String: Any]])
            mutate(&apps[0])
            root["apps"] = apps
            return try NativeAPI.decode(
                AppCatalogResponse.self,
                from: JSONSerialization.data(withJSONObject: root, options: .sortedKeys)
            ).apps[0]
        }
        func pairs(_ app: AppDescriptor) -> [(String, String)] {
            AppAvatarCandidates.candidates(for: app).map {
                ($0.url.absoluteString, $0.sha256)
            }
        }

        let differing = try descriptor()
        XCTAssertEqual(pairs(differing).map { $0.0 }, [
            "https://cdn.atumplatform.com/apps/moon-bot.png",
            "https://cdn.atumplatform.com/apps/moon.png",
        ])
        XCTAssertEqual(pairs(differing).map { $0.1 }, [
            String(repeating: "b", count: 64),
            String(repeating: "a", count: 64),
        ], "each differing digest remains paired with its own URL")

        let deduplicated = try descriptor { app in
            let bot = app["bot"] as! [String: Any]
            app["icon"] = bot["avatar"]
        }
        XCTAssertEqual(AppAvatarCandidates.candidates(for: deduplicated).count, 1)

        let iconOnly = try descriptor { $0["bot"] = NSNull() }
        XCTAssertEqual(pairs(iconOnly).map { $0.0 },
                       ["https://cdn.atumplatform.com/apps/moon.png"])

        let botAvatarOnly = try descriptor { $0["icon"] = NSNull() }
        XCTAssertEqual(pairs(botAvatarOnly).map { $0.0 },
                       ["https://cdn.atumplatform.com/apps/moon-bot.png"])

        let unknownSlug = try descriptor { $0["app"] = "future-app" }
        XCTAssertEqual(pairs(unknownSlug).map { $0.0 }, pairs(differing).map { $0.0 },
                       "candidate selection never switches on a known slug")
        XCTAssertEqual(pairs(unknownSlug).map { $0.1 }, pairs(differing).map { $0.1 },
                       "candidate selection never switches on a known slug")
    }

    func testMobileTrustSASHistoryAndDefaultAppRosterPoliciesFailClosed() throws {
        XCTAssertFalse(MobileMatrixTrustPolicy.canSend(.unknown))
        XCTAssertFalse(MobileMatrixTrustPolicy.canSend(.unverified))
        XCTAssertTrue(MobileMatrixTrustPolicy.canSend(.verified))

        XCTAssertTrue(MobileMatrixSASPolicy.isComplete(format: .emoji, count: 7))
        XCTAssertFalse(MobileMatrixSASPolicy.isComplete(format: .emoji, count: 3))
        XCTAssertTrue(MobileMatrixSASPolicy.isComplete(format: .decimal, count: 3))
        XCTAssertFalse(MobileMatrixSASPolicy.isComplete(format: .decimal, count: 2))
        XCTAssertEqual(MobileMatrixSASPolicy.decimals(
            fromEmojiIndices: [0, 0, 0, 0, 0, 0, 0]
        ), [1_000, 1_000, 1_000])
        XCTAssertEqual(MobileMatrixSASPolicy.decimals(
            fromEmojiIndices: [63, 63, 63, 63, 63, 63, 63]
        ), [9_191, 9_191, 9_191])
        XCTAssertEqual(MobileMatrixSASPolicy.decimals(
            fromEmojiIndices: [0, 18, 13, 5, 25, 56, 38]
        ), [1_036, 4_349, 6_060])
        XCTAssertEqual(MobileMatrixSASPolicy.decimals(
            fromSASBytes: [0x01, 0x23, 0x45, 0x67, 0x89]
        ), [1_036, 4_349, 6_060])
        XCTAssertNil(MobileMatrixSASPolicy.decimals(
            fromSASBytes: [0x01, 0x23, 0x45, 0x67]
        ))
        XCTAssertNil(MobileMatrixSASPolicy.decimals(
            fromEmojiIndices: [0, 18, 13, 5, 25, 56]
        ))
        XCTAssertNil(MobileMatrixSASPolicy.decimals(
            fromEmojiIndices: [0, 18, 13, 5, 25, 56, 64]
        ))
        XCTAssertEqual(MobileMatrixSASPolicy.validatedDecimals([1_000, 4_349, 9_191]),
                       [1_000, 4_349, 9_191])
        XCTAssertNil(MobileMatrixSASPolicy.validatedDecimals([999, 4_349, 6_060]))
        XCTAssertNil(MobileMatrixSASPolicy.validatedDecimals([1_000, 4_349]))
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(MobileMatrixVerificationPolicy.requiresRefresh(
            expiresAt: now.addingTimeInterval(
                MobileMatrixVerificationPolicy.minimumSessionLifetimeSeconds
            ),
            now: now
        ))
        XCTAssertFalse(MobileMatrixVerificationPolicy.requiresRefresh(
            expiresAt: now.addingTimeInterval(
                MobileMatrixVerificationPolicy.minimumSessionLifetimeSeconds + 1
            ),
            now: now
        ))
        XCTAssertTrue(MobileMatrixVerificationPolicy.requiresRefresh(
            expiresAt: now.addingTimeInterval(-1),
            now: now
        ))
        XCTAssertEqual(MobileMatrixHistoryPolicy.initialPageCount, 4)
        XCTAssertEqual(MobileMatrixHistoryPolicy.initialPageSize, 50)
        XCTAssertEqual(MobileMatrixHistoryPolicy.maximumInitialEventCount, 200)
        XCTAssertEqual(MobileMatrixLeasePolicy.sdkLeaseMilliseconds, 500)
        XCTAssertGreaterThan(MobileMatrixLeasePolicy.reopenDelayMilliseconds,
                             MobileMatrixLeasePolicy.sdkLeaseMilliseconds)

        let catalog = try NativeAPI.decode(AppCatalogResponse.self, from: appCatalogBody())
        let app = try XCTUnwrap(catalog.apps.first)
        XCTAssertEqual(MobileAppRosterPolicy.defaultRows(
            from: catalog.apps, shortcuts: absentShortcuts(catalog.apps)
        ).map(\.app), ["moon"])
        XCTAssertTrue(MobileAppRosterPolicy.defaultRows(
            from: catalog.apps, excluding: [app.appID],
            shortcuts: absentShortcuts(catalog.apps)
        ).isEmpty)

        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: appCatalogBody()) as? [String: Any])
        var apps = value["apps"] as! [[String: Any]]
        apps[0]["bot"] = NSNull()
        apps[0]["availability"] = "unavailable"
        value["apps"] = apps
        let unavailable = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        let unavailableCatalog = try NativeAPI.decode(AppCatalogResponse.self, from: unavailable)
        XCTAssertTrue(MobileAppRosterPolicy.defaultRows(
            from: unavailableCatalog.apps,
            shortcuts: absentShortcuts(unavailableCatalog.apps)
        ).isEmpty)
    }

    func testRosterStateIsClosedLegacyAvailableAndComingSoonGrantsNothing() throws {
        let body = appCatalogBody()

        func edited(_ mutate: (inout [String: Any]) -> Void) throws -> Data {
            var value = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            var apps = value["apps"] as! [[String: Any]]
            mutate(&apps[0])
            value["apps"] = apps
            return try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        }

        let legacy = try NativeAPI.decode(AppCatalogResponse.self, from: body).apps[0]
        XCTAssertNil(legacy.rosterState)
        XCTAssertEqual(legacy.effectiveRosterState, .available)

        let available = try NativeAPI.decode(
            AppCatalogResponse.self,
            from: try edited { $0["roster_state"] = "available" }
        ).apps[0]
        XCTAssertEqual(available.rosterState, .available)

        let comingSoon = try NativeAPI.decode(
            AppCatalogResponse.self,
            from: try edited {
                $0["app"] = "vneid"
                $0["availability"] = "unavailable"
                $0["roster_state"] = "coming_soon"
                $0["has_surface"] = false
                $0["link"] = ["mode": "none", "state": "never_linked"]
                $0["bot"] = NSNull()
            }
        ).apps[0]
        XCTAssertEqual(comingSoon.rosterState, .comingSoon)
        XCTAssertEqual(comingSoon.availability, .unavailable)
        XCTAssertNil(comingSoon.bot)
        XCTAssertFalse(comingSoon.hasSurface)
        XCTAssertEqual(comingSoon.link.mode, .none)

        for invalid in ["hidden", "Coming_Soon", "", "available ", 1, true] as [Any] {
            XCTAssertThrowsError(try NativeAPI.decode(
                AppCatalogResponse.self,
                from: try edited { $0["roster_state"] = invalid }
            ), "unknown roster_state must fail closed: \(invalid)")
        }
        XCTAssertThrowsError(try NativeAPI.decode(
            AppCatalogResponse.self,
            from: try edited { $0["roster_state"] = NSNull() }
        ))

        // A presentation-only entry cannot smuggle executable authority.
        for mutate in [
            { (app: inout [String: Any]) in app["availability"] = "available" },
            { (app: inout [String: Any]) in app["has_surface"] = true },
            { (app: inout [String: Any]) in app["link"] = ["mode": "external_account", "state": "linked"] },
        ] {
            XCTAssertThrowsError(try NativeAPI.decode(
                AppCatalogResponse.self,
                from: try edited {
                    $0["availability"] = "unavailable"
                    $0["roster_state"] = "coming_soon"
                    $0["has_surface"] = false
                    $0["link"] = ["mode": "none", "state": "never_linked"]
                    $0["bot"] = NSNull()
                    mutate(&$0)
                }
            ))
        }
        XCTAssertThrowsError(try NativeAPI.decode(
            AppCatalogResponse.self,
            from: try edited {
                $0["availability"] = "unavailable"
                $0["roster_state"] = "coming_soon"
                $0["has_surface"] = false
                $0["link"] = ["mode": "none", "state": "never_linked"]
            }
        ), "coming soon with a bot identity is refused")
    }

    func testMobileRosterDefaultsObeyServerStateBotOrderAndPins() throws {
        func shape(_ entries: [MobileAppRosterPolicy.Entry]) -> [String] {
            entries.map { entry in
                switch entry {
                case .shortcut: return "shortcut:" + entry.app.app
                }
            }
        }

        let both = try rosterCatalog()
        let moon = try XCTUnwrap(both.apps.first { $0.app == "moon" })
        // Owner, 30 Nov 2026: a coming-soon entry (vneid) draws no row.
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: both.apps, shortcuts: absentShortcuts(both.apps)
        )), ["shortcut:moon"])

        // A bot no longer bypasses roster_default.
        let noBotDefault = try rosterCatalog(moonDefault: false)
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: noBotDefault.apps, shortcuts: absentShortcuts(noBotDefault.apps)
        )), [])
        // A pin on the bot's chosen chat is an explicit person choice.
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: noBotDefault.apps, pinned: [moon.appID],
            shortcuts: absentShortcuts(noBotDefault.apps)
        )), ["shortcut:moon"])
        // Ordering is effective roster_order, then UUID.
        let reordered = try rosterCatalog(moonOrder: 6, comingSoonOrder: 0)
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: reordered.apps, shortcuts: absentShortcuts(reordered.apps)
        )), ["shortcut:moon"])
        // A legacy missing roster_state is available.
        let legacy = try rosterCatalog(moonState: nil)
        XCTAssertEqual(MobileAppRosterPolicy.entries(
            from: legacy.apps, shortcuts: absentShortcuts(legacy.apps)
        ).map(\.app.app), ["moon"])
        let none = try rosterCatalog(moonDefault: false, comingSoonDefault: false)
        XCTAssertEqual(MobileAppRosterPolicy.entries(
            from: none.apps, shortcuts: absentShortcuts(none.apps)
        ), [])
    }

    func testAppShortcutEventAndStateMatchTheDesktopCanonicalShape() {
        let appID = "00000000-0000-4000-8000-bd7662a5eeb4"
        XCTAssertEqual(MobileAppShortcutPolicy.eventType(appID: appID),
                       "io.atum.app_shortcut." + appID)
        XCTAssertEqual(MobileAppShortcutPolicy.eventType(appID: appID.uppercased()),
                       "io.atum.app_shortcut." + appID)
        for invalid in ["", "moon", appID + "x", "not-a-uuid",
                        "11111111-1111-1111-1111-111111111111"] {
            XCTAssertNil(MobileAppShortcutPolicy.eventType(appID: invalid), invalid)
        }

        XCTAssertEqual(MobileAppShortcutPolicy.state(contentJSON: nil), .absent)
        XCTAssertEqual(MobileAppShortcutPolicy.state(
            contentJSON: #"{"version":1,"visibility":"shown"}"#
        ), .shown)
        XCTAssertEqual(MobileAppShortcutPolicy.state(
            contentJSON: #"{"version":1,"visibility":"hidden"}"#
        ), .hidden)
        XCTAssertEqual(MobileAppShortcutPolicy.state(
            contentJSON: #"{"version":1,"visibility":"shown","future":true}"#
        ), .shown)
        for malformed in [
            #"{"version":2,"visibility":"shown"}"#,
            #"{"version":1,"visibility":"SHOWN"}"#,
            #"{"version":1,"visibility":"default"}"#,
            #"{"version":1}"#,
            #"{"version":true,"visibility":"shown"}"#,
            #"{"version":1,"visibility":true}"#,
            #""shown""#,
            "[]",
            "",
        ] {
            XCTAssertEqual(MobileAppShortcutPolicy.state(contentJSON: malformed),
                           .unknown, malformed)
        }
        XCTAssertEqual(
            MobileAppShortcutPolicy.contentJSON(visibility: .shown),
            #"{"version":1,"visibility":"shown"}"#
        )
        XCTAssertEqual(
            MobileAppShortcutPolicy.contentJSON(visibility: .hidden),
            #"{"version":1,"visibility":"hidden"}"#
        )
    }

    func testAppShortcutWriteRequiresExactReadbackAndFencesStaleScope() async {
        var writes = [String]()
        var reads = [
            #"{"version":1,"visibility":"hidden"}"#,
            #"{"version":1,"visibility":"shown"}"#,
        ]
        var pauses = 0
        var current = true
        let confirmed = await MobileAppShortcutWritePolicy.perform(
            visibility: .shown,
            attempts: 3,
            write: { writes.append($0) },
            read: { reads.removeFirst() },
            pause: { pauses += 1 },
            isCurrent: { current }
        )
        XCTAssertEqual(confirmed, .confirmed)
        XCTAssertEqual(writes, [#"{"version":1,"visibility":"shown"}"#])
        XCTAssertEqual(pauses, 1)

        let unconfirmed = await MobileAppShortcutWritePolicy.perform(
            visibility: .hidden,
            attempts: 2,
            write: { _ in },
            read: { #"{"version":1,"visibility":"shown"}"# },
            pause: {},
            isCurrent: { true }
        )
        XCTAssertEqual(unconfirmed, .unconfirmed)

        current = false
        var staleWriteCount = 0
        let staleBeforeWrite = await MobileAppShortcutWritePolicy.perform(
            visibility: .shown,
            write: { _ in staleWriteCount += 1 },
            read: { nil },
            pause: {},
            isCurrent: { current }
        )
        XCTAssertEqual(staleBeforeWrite, .stale)
        XCTAssertEqual(staleWriteCount, 0)

        current = true
        let staleAfterWrite = await MobileAppShortcutWritePolicy.perform(
            visibility: .shown,
            write: { _ in current = false },
            read: { XCTFail("a stale write must not read back"); return nil },
            pause: {},
            isCurrent: { current }
        )
        XCTAssertEqual(staleAfterWrite, .stale)
    }

    func testAppShortcutWriteReportsTransportFailureWithoutReadback() async {
        enum Refusal: Error { case denied }
        var readCount = 0
        let outcome = await MobileAppShortcutWritePolicy.perform(
            visibility: .hidden,
            write: { _ in throw Refusal.denied },
            read: { readCount += 1; return nil },
            pause: {},
            isCurrent: { true }
        )
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(readCount, 0)
    }

    func testExplicitShortcutWinsOverServerDefaultAndUnknownFailsClosed() throws {
        let both = try rosterCatalog()
        let moon = try XCTUnwrap(both.apps.first { $0.app == "moon" })
        let vneid = try XCTUnwrap(both.apps.first { $0.app == "vneid" })
        let noDefaults = try rosterCatalog(moonDefault: false, comingSoonDefault: false)

        func shape(_ entries: [MobileAppRosterPolicy.Entry]) -> [String] {
            entries.map { entry in
                switch entry {
                case .shortcut: return "shortcut:" + entry.app.app
                }
            }
        }

        // Explicit shown beats a false server default for a live row; it
        // never brings back a coming-soon row (owner, 30 Nov 2026).
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: noDefaults.apps,
            shortcuts: [moon.appID: .shown, vneid.appID: .shown]
        )), ["shortcut:moon"])

        // Explicit hidden beats a true server default.
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: both.apps,
            shortcuts: [moon.appID: .hidden, vneid.appID: .hidden]
        )), [])

        // No event follows the server default.
        XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
            from: both.apps, shortcuts: absentShortcuts(both.apps)
        )), ["shortcut:moon"])

        // Loading, a failed read and malformed content never guess a default.
        for state in [MobileAppShortcutState.unknown,
                      MobileAppShortcutPolicy.state(contentJSON: "{}")] {
            XCTAssertEqual(shape(MobileAppRosterPolicy.entries(
                from: both.apps,
                shortcuts: [moon.appID: state, vneid.appID: state]
            )), [])
        }

        // A shown preference never turns an unavailable executable app into a
        // shortcut.
        var unavailableValue = try XCTUnwrap(
            JSONSerialization.jsonObject(with: appCatalogBody()) as? [String: Any]
        )
        var unavailableApps = unavailableValue["apps"] as! [[String: Any]]
        unavailableApps[0]["availability"] = "unavailable"
        unavailableValue["apps"] = unavailableApps
        let unavailable = try NativeAPI.decode(
            AppCatalogResponse.self,
            from: JSONSerialization.data(withJSONObject: unavailableValue, options: .sortedKeys)
        ).apps[0]
        XCTAssertEqual(MobileAppRosterPolicy.entries(
            from: [unavailable], shortcuts: [unavailable.appID: .shown]
        ), [])
    }

    func testAppShortcutRefreshKeepsUnknownUntilInitialSyncAndDropsLateReads() async throws {
        let both = try rosterCatalog()
        let moon = try XCTUnwrap(both.apps.first { $0.app == "moon" })
        var reads = [AppCatalogID]()
        var current = true

        @MainActor func states(canRead: Bool,
                               existing: [AppCatalogID: MobileAppShortcutState],
                               content: String?)
            async -> [AppCatalogID: MobileAppShortcutState]? {
            await MobileAppShortcutRefreshPolicy.states(
                existing: existing,
                candidates: [moon.appID],
                canReadCachedAccountData: canRead,
                read: { appID in
                    reads.append(appID)
                    return MobileAppShortcutPolicy.state(contentJSON: content)
                },
                isCurrent: { current }
            )
        }
        @MainActor func rows(_ states: [AppCatalogID: MobileAppShortcutState]?) -> [String] {
            MobileAppRosterPolicy.entries(from: [moon], shortcuts: states ?? [:])
                .map { "shortcut:" + $0.app.app }
        }

        // A hidden preference does not flash before the cache is authoritative:
        // the nil pre-sync cache result is never read and the row stays absent.
        let beforeSync = await states(canRead: false,
                                      existing: [moon.appID: .hidden],
                                      content: nil)
        XCTAssertEqual(beforeSync, [moon.appID: .unknown])
        XCTAssertTrue(reads.isEmpty)
        XCTAssertEqual(rows(beforeSync), [])

        // First-sync completion makes the same nil cache result authoritative:
        // absent follows the true server default and the row appears.
        let afterSync = await states(canRead: true,
                                     existing: beforeSync ?? [:],
                                     content: nil)
        XCTAssertEqual(afterSync, [moon.appID: .absent])
        XCTAssertEqual(reads, [moon.appID])
        XCTAssertEqual(rows(afterSync), ["shortcut:moon"])

        // An existing hidden preference still wins once the gate opens.
        let hidden = await states(
            canRead: true,
            existing: afterSync ?? [:],
            content: #"{"version":1,"visibility":"hidden"}"#
        )
        XCTAssertEqual(hidden, [moon.appID: .hidden])
        XCTAssertEqual(rows(hidden), [])

        // A read that loses its runtime/account/generation/readiness fence is
        // discarded instead of publishing a late answer from another account.
        current = false
        let late = await states(
            canRead: true,
            existing: hidden ?? [:],
            content: #"{"version":1,"visibility":"shown"}"#
        )
        XCTAssertNil(late)
    }

    func testMobileRosterHasNoLegacySuggestionCapAndDropsUnavailableBots() throws {
        let body = appCatalogBody()
        var value = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let template = (value["apps"] as! [[String: Any]])[0]
        var apps = [[String: Any]]()
        for index in 0..<5 {
            var app = template
            app["app"] = "app-\(index)"
            app["app_id"] = String(format: "00000000-0000-4000-8000-%012d", index + 1)
            app["app_version_id"] = String(format: "00000000-0000-4000-8000-%012d", index + 101)
            app["roster_default"] = true
            app["roster_order"] = index
            app["availability"] = "available"
            app["has_surface"] = true
            if index > 0 { app["bot"] = NSNull() }
            apps.append(app)
        }
        value["apps"] = apps
        let catalog = try NativeAPI.decode(
            AppCatalogResponse.self,
            from: JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        )
        XCTAssertEqual(MobileAppRosterPolicy.entries(
            from: catalog.apps, shortcuts: absentShortcuts(catalog.apps)
        ).count, 5, "the server default set is not client-capped")

        var unavailableValue = value
        var unavailableApps = unavailableValue["apps"] as! [[String: Any]]
        unavailableApps[0]["availability"] = "unavailable"
        unavailableValue["apps"] = unavailableApps
        let unavailable = try NativeAPI.decode(
            AppCatalogResponse.self,
            from: JSONSerialization.data(withJSONObject: unavailableValue, options: .sortedKeys)
        )
        XCTAssertEqual(MobileAppRosterPolicy.entries(
            from: unavailable.apps, shortcuts: absentShortcuts(unavailable.apps)
        ).count, 4, "an unavailable app never becomes a shortcut")
    }

    func test401RefreshesOnceAndRetriesOnce() async throws {
        let authorization = TestAuthorization(first: "p2-old-token", refreshed: "p2-new-token")
        let body = Data("{\"error\":\"matrix_401\"}".utf8)
        NativeDomainProtocol.state.handler = { _ in .init(status: 401, chunks: [body]) }
        do {
            _ = try await client(authorization).wallet()
            XCTFail("Second 401 accepted")
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure else { return XCTFail("Unexpected failure \(failure)") }
            XCTAssertEqual(http.response.error, .unauthenticated)
        }
        XCTAssertEqual(authorization.normalCalls, 1)
        XCTAssertEqual(authorization.refreshCalls, 1)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Authorization") }, [
            "Bearer p2-old-token", "Bearer p2-new-token"
        ])
    }

    func testAuthorizationAndTerminal401FailuresNotifyDomainRecovery() async throws {
        var observed = [MobileDomainRecoveryState]()
        let interrupted = NativeDomainClient(
            testAuthorization: { _ in throw OIDCGrantFailure.refreshInterrupted },
            protocolClasses: [NativeDomainProtocol.self],
            onAuthenticationFailure: { observed.append(MobileDomainRecoveryPolicy.state(for: $0)) }
        )
        do {
            _ = try await interrupted.wallet()
            XCTFail("interrupted grant authorized a request")
        } catch {
            XCTAssertEqual(error as? OIDCGrantFailure, .refreshInterrupted)
        }
        XCTAssertEqual(observed, [.reauthenticationRequired])
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)

        NativeDomainProtocol.state.reset()
        observed.removeAll()
        let authorization = TestAuthorization(first: "p2-old-token", refreshed: "p2-new-token")
        let body = Data("{\"error\":\"matrix_401\"}".utf8)
        NativeDomainProtocol.state.handler = { _ in .init(status: 401, chunks: [body]) }
        let refused = NativeDomainClient(
            testAuthorization: { forceRefresh in
                try authorization.token(forceRefresh: forceRefresh)
            },
            protocolClasses: [NativeDomainProtocol.self],
            onAuthenticationFailure: { observed.append(MobileDomainRecoveryPolicy.state(for: $0)) }
        )
        do {
            _ = try await refused.wallet()
            XCTFail("second 401 accepted")
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure else { return XCTFail("Unexpected failure \(failure)") }
            XCTAssertEqual(http.response.error, .unauthenticated)
        }
        XCTAssertEqual(observed, [.reauthenticationRequired])
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 2)
    }

    func testHTTPFailurePreservesRetryAfterWithoutBodyOrTokenLeakage() async throws {
        let token = "p2-secret-token-must-not-leak"
        let authorization = TestAuthorization(first: token)
        let privateBody = "private server body " + token
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 429, headers: ["Content-Type": "application/json", "Retry-After": "120"],
                  chunks: [Data("{\"error\":\"matrix_429\"}".utf8)])
        }
        do {
            _ = try await client(authorization).agents()
            XCTFail("Rate limit accepted")
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure else { return XCTFail("Unexpected failure \(failure)") }
            XCTAssertEqual(http.retryAfterSeconds, 120)
        }

        NativeDomainProtocol.state.reset()
        NativeDomainProtocol.state.handler = { _ in .init(status: 400, chunks: [Data(privateBody.utf8)]) }
        do {
            _ = try await client(authorization).wallet()
            XCTFail("Undecodable private body accepted")
        } catch {
            let text = String(describing: error) + String(reflecting: error)
            XCTAssertFalse(text.contains(token))
            XCTAssertFalse(text.contains(privateBody))
        }
    }

    func testRedirectCancellationAndResponseBoundsAreRefused() async throws {
        let authorization = TestAuthorization(first: "p2-bound-token")
        let value = client(authorization)
        let variants: [(NativeDomainProtocol.Reply, NativeDomainClientFailure)] = [
            (.init(headers: ["Content-Type": "text/html"], chunks: [Data("<html>".utf8)]), .invalidResponse),
            (.init(headers: ["Content-Type": "application/json", "Content-Length": "262145"]), .responseTooLarge),
            (.init(chunks: [Data(repeating: 120, count: 131_072), Data(repeating: 120, count: 131_073)]), .responseTooLarge),
            (.init(chunks: [Data("{}".utf8)], responseURL: URL(string: "https://foreign.invalid/response")!), .invalidResponse),
            (.init(redirect: URL(string: "https://foreign.invalid/credential")!), .redirectRefused)
        ]
        for (reply, expected) in variants {
            NativeDomainProtocol.state.handler = { _ in reply }
            do {
                _ = try await value.wallet()
                XCTFail("Unsafe response accepted")
            } catch let failure as NativeDomainClientFailure {
                XCTAssertEqual(failure, expected)
            }
        }
        XCTAssertFalse(NativeDomainProtocol.state.requests.contains { $0.url?.host == "foreign.invalid" })

        NativeDomainProtocol.state.reset()
        let started = expectation(description: "request started")
        NativeDomainProtocol.state.handler = { _ in started.fulfill(); return .init(held: true) }
        let task = Task { try await value.wallet() }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled request completed")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .cancelled)
        }
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)

        let preCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await value.wallet()
        }
        do {
            _ = try await preCancelled.value
            XCTFail("Pre-cancelled request started")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .cancelled)
        }
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testCancellationWhileAuthorizationIsPendingNeverStartsARequest() async throws {
        let gate = AuthorizationGate()
        let value = NativeDomainClient(testAuthorization: { _ in
            await gate.token()
        }, protocolClasses: [NativeDomainProtocol.self])
        let task = Task { try await value.wallet() }
        await gate.waitUntilStarted()
        task.cancel()
        gate.release("p2-never-sent-token")

        do {
            _ = try await task.value
            XCTFail("Cancelled authorization started a request")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .cancelled)
        }
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    // MARK: Company workspace (B19 S4)

    private func companyFixture(_ name: String) throws -> Data {
        let base = try XCTUnwrap(Bundle.module.url(forResource: "company-workspace-v1.1", withExtension: nil))
        return try Data(contentsOf: base.appendingPathComponent(name))
    }

    func testCompanyListSendsTheOneOneHeaderAndReportsV1() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("v1.list.response.json"))
        }
        let read = try await client(TestAuthorization(first: "token")).companyList()
        XCTAssertEqual(read, .v1)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.1")
        XCTAssertNil(request.url?.query)
    }

    func testCompanyListDecodesTheOneOneDirectory() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("list.response.json"))
        }
        let read = try await client(TestAuthorization(first: "token")).companyList()
        let value = try XCTUnwrap(read.value)
        XCTAssertEqual(value.companies.count, 1)
        XCTAssertEqual(value.invitations.first?.inviter.handle, "minh")
        XCTAssertTrue(value.canCreate)
    }

    func testAcceptPostsTheExactBodyUnderTheHeader() async throws {
        let company = try NativeID("00000000-0000-4000-8000-2a39c7cf131c")
        let requestID = try NativeID("00000000-0000-4000-8000-175097128f22")
        let invitationID = try NativeID("00000000-0000-4000-8000-55301f2eb1d3")
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("snapshot-member.response.json"))
        }
        let snapshot = try await client(TestAuthorization(first: "token"))
            .acceptCompanyInvitation(companyID: company, requestID: requestID,
                                     invitationID: invitationID)
        XCTAssertEqual(snapshot.company.id, company)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path,
                       "/api/matrix/v1/companies/00000000-0000-4000-8000-2a39c7cf131c/accept")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.1")
        let body = try XCTUnwrap(body(of: request))
        let object = try JSONSerialization.jsonObject(with: body) as? [String: String]
        XCTAssertEqual(object, ["requestId": "00000000-0000-4000-8000-175097128f22",
                                "invitationId": "00000000-0000-4000-8000-55301f2eb1d3"])
    }

    func testAcceptRefusesAnAnswerForAnotherCompany() async throws {
        let company = try NativeID("00000000-0000-4000-8000-2a39c7cf131c")
        NativeDomainProtocol.state.handler = { _ in
            var body = try! JSONSerialization.jsonObject(
                with: try! self.companyFixture("snapshot-member.response.json")) as! [String: Any]
            var value = body["company"] as! [String: Any]
            value["id"] = "00000000-0000-4000-8000-48f58564068b"
            body["company"] = value
            return .json(try! JSONSerialization.data(withJSONObject: body))
        }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .acceptCompanyInvitation(
                    companyID: company,
                    requestID: try NativeID("00000000-0000-4000-8000-175097128f22"),
                    invitationID: try NativeID("00000000-0000-4000-8000-55301f2eb1d3"))
            XCTFail("a snapshot for another company must be refused")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
    }

    func testLeavePostsTheRequestAndKeepsRevoking() async throws {
        let company = try NativeID("00000000-0000-4000-8000-2a39c7cf131c")
        let requestID = try NativeID("00000000-0000-4000-8000-175097128f22")
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("leave.response.json"))
        }
        let acknowledgement = try await client(TestAuthorization(first: "token"))
            .leaveCompany(companyID: company, requestID: requestID)
        XCTAssertEqual(acknowledgement.state, .revoking)
        XCTAssertFalse(acknowledgement.isFinished)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.url?.path,
                       "/api/matrix/v1/companies/00000000-0000-4000-8000-2a39c7cf131c/leave")
        let body = try XCTUnwrap(body(of: request))
        let object = try JSONSerialization.jsonObject(with: body) as? [String: String]
        XCTAssertEqual(object, ["requestId": "00000000-0000-4000-8000-175097128f22"])
    }

    func testCreateCompanyPostsTheExactBodyToTheCollectionUnderTheHeader() async throws {
        let requestID = try NativeID("00000000-0000-4000-8000-175097128f22")
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("snapshot-create.response.json"))
        }
        let snapshot = try await client(TestAuthorization(first: "token"))
            .createCompany(requestID: requestID, displayName: "Công ty Atum")
        XCTAssertEqual(snapshot.company.displayName, "Công ty Atum")
        XCTAssertEqual(snapshot.company.role, .admin)
        XCTAssertNotNil(snapshot.defaultChannelId, "create seeds the default channel")
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.1")
        let body = try XCTUnwrap(body(of: request))
        let object = try JSONSerialization.jsonObject(with: body) as? [String: String]
        XCTAssertEqual(object, ["requestId": "00000000-0000-4000-8000-175097128f22",
                                "displayName": "Công ty Atum"],
                       "exactly the two keys the platform accepts")
    }

    func testCreateCompanyAV1AnswerDegradesInsteadOfShowingAMistakeInTheName() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("v1.snapshot.response.json"))
        }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .createCompany(requestID: try NativeID("00000000-0000-4000-8000-175097128f22"),
                               displayName: "Công ty Atum")
            XCTFail("a v1 snapshot must not be widened into a created company")
        } catch let refusal as CompanyWireRefusal {
            XCTAssertEqual(refusal, .v1Answer)
        }
    }

    func testCreateCompanyKeepsThePlatformsClosedRefusalAsItsOwnReason() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 403, chunks: [try! self.companyFixture("error-creation-closed.response.json")])
        }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .createCompany(requestID: try NativeID("00000000-0000-4000-8000-175097128f22"),
                               displayName: "Công ty Atum")
            XCTFail("a refused create must throw")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .refused(.denied, reason: "company_creation_closed", retryAfter: nil))
            XCTAssertEqual(CompanyCreateFailure(error), .closed)
        }
    }

    func testCreateCompanyNeverSendsANameThePlatformWouldRefuse() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.companyFixture("snapshot-create.response.json"))
        }
        let requestID = try NativeID("00000000-0000-4000-8000-175097128f22")
        for name in [" padded", "padded ", "", "line\nbreak", String(repeating: "a", count: 121)] {
            do {
                _ = try await client(TestAuthorization(first: "token"))
                    .createCompany(requestID: requestID, displayName: name)
                XCTFail("\(name.debugDescription) must be shaped before it is sent")
            } catch let error as CompanyAPIError {
                XCTAssertEqual(error, .invalid)
            }
        }
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty, "nothing reached the network")
    }

    func testAppOnboardingUsesOnlyTypedIOSBodiesAndNarrowRoutes() async throws {
        let initiation = "00000000-0000-4000-8000-3cdc9c4bc004"
        let version = "00000000-0000-4000-8000-088a99dcb870"
        let returnCode = String(repeating: "R", count: 43)
        let launchCode = String(repeating: "L", count: 43)
        NativeDomainProtocol.state.handler = { request in
            let path = request.url!.path
            let payload: String
            switch path {
            case "/api/matrix/v1/apps/moon/bot/consent":
                payload = """
                {"profile":"atum.app-bot-status/1","bot":null,
                 "consent":{"state":"accepted","disclosure_version":3,"locale":"vi","accepted_at":"2026-10-20T10:00:00.000Z"},
                 "link":{"state":"never_linked","ready":false,"available":false},"room_id":null}
                """
            case "/api/matrix/v1/apps/moon/connect":
                payload = "{\"authorize_url\":\"https://moon.atumplatform.com/atum/lien-ket?claim_ticket=fixture\",\"initiation_id\":\"\(initiation)\"}"
            case "/api/matrix/v1/apps/moon/connect/confirm":
                payload = "{\"status\":\"confirmed\"}"
            case "/api/matrix/v1/apps/moon/launch":
                payload = "{\"launch_url\":\"https://moon.atumplatform.com/atum/launch?code=\(launchCode)\",\"expires_at\":\"2026-10-20T10:01:00.000Z\"}"
            default:
                return .init(status: 404, chunks: [Data("{\"error\":\"matrix_404\"}".utf8)])
            }
            return .json(Data(payload.utf8))
        }
        let value = client(TestAuthorization(first: "phone-domain-token"))
        _ = try await value.acceptAppBotConsent(
            slug: "moon", value: try AppBotConsentRequest(disclosureVersion: 3, locale: .vietnamese)
        )
        let nonce = try AppLinkNonce(bytes: Data(repeating: 5, count: 32))
        let connect = try await value.beginAppConnection(slug: "moon", value: AppLinkConnectRequest(nonce: nonce))
        let callback = URL(string: nonce.redirectURL.absoluteString
                           + "?code=\(returnCode)&initiation_id=\(initiation)")!
        let proof = try AppLinkReturnProof.parse(callback, nonce: nonce,
                                                 initiationID: connect.initiationID)
        _ = try await value.confirmAppConnection(
            slug: "moon", value: try AppLinkConfirmRequest(proof: proof, disclosureVersion: 3)
        )
        let versionData = Data("""
        {"profile":"atum.app-workspace/1","descriptor":{"app":"moon","app_version_id":"\(version)"},
         "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"moon","app_version_id":"\(version)"},"launch":{},"routes":[]},
         "web_origin":"https://moon.atumplatform.com","network_origins":[]}
        """.utf8)
        let appVersion = try NativeAPI.decode(AppWorkspaceSnapshot.self, from: versionData).appVersionID
        _ = try await value.launchApp(
            slug: "moon", value: try AppLaunchRequest(appVersionID: appVersion, routeID: "readings")
        )

        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path }, [
            "/api/matrix/v1/apps/moon/bot/consent",
            "/api/matrix/v1/apps/moon/connect",
            "/api/matrix/v1/apps/moon/connect/confirm",
            "/api/matrix/v1/apps/moon/launch",
        ])
        let bodies = try NativeDomainProtocol.state.requests.map { request -> [String: Any] in
            let data = try XCTUnwrap(body(of: request))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        XCTAssertEqual(Set(bodies[0].keys), ["disclosure_version", "locale"])
        XCTAssertNil(bodies[0]["accepted_via"])
        XCTAssertEqual(Set(bodies[1].keys), ["redirect_uri"])
        XCTAssertEqual(Set(bodies[2].keys), ["initiation_id", "return_code", "confirmation", "consent_provenance"])
        XCTAssertNil(bodies[2]["accepted_via"])
        XCTAssertEqual(Set(bodies[3].keys), ["app_version_id", "route_id"])
    }

    // MARK: App Account and Settings (account-settings plan slice 1)

    /// `disconnectApp` sends `POST /apps/{slug}/disconnect` with exactly `{}`
    /// and a JSON content type, and decodes the committed state and drain.
    /// Bodies are hand-built from `matrix-app-links.ts` and
    /// `matrix-authority.ts` until the real-bytes fixtures land
    /// (`spec/mobile-native-api/v1.5/fixtures/wire/`).
    func testDisconnectAppPostsAnEmptyObjectAndDecodesTheAnswer() async throws {
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/apps/fixture-app/disconnect")
            return .json(Data(#"{"state":"unlinked","proxyCleanup":"pending"}"#.utf8))
        }
        let answer = try await client(TestAuthorization(first: "phone-domain-token")).disconnectApp(slug: "fixture-app")
        XCTAssertEqual(answer, AppDisconnectAnswer(state: .unlinked, proxyCleanup: .pending))
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(body(of: request), Data("{}".utf8))
    }

    /// `revokeAppBotConsent` sends `DELETE /apps/{slug}/bot/consent` with a
    /// zero-byte body and returns the status the platform reads back; a
    /// still-accepted answer is returned for the caller to classify.
    func testRevokeAppBotConsentSendsAnEmptyDelete() async throws {
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/apps/fixture-app/bot/consent")
            return .json(Data("""
            {"profile":"atum.app-bot-status/1","bot":null,
             "consent":{"state":"revoked","disclosure_version":3,"locale":null,"accepted_at":null},
             "link":{"state":"linked","ready":true,"available":true},"room_id":null}
            """.utf8))
        }
        let status = try await client(TestAuthorization(first: "phone-domain-token"))
            .revokeAppBotConsent(slug: "fixture-app")
        XCTAssertEqual(status.consent.state, .revoked)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(body(of: request) ?? Data(), Data())
    }

    /// The dialog's binding is checked at dispatch: a gate that says no sends nothing.
    func testAppManageWritesSendNothingWhenTheDispatchGateRefuses() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(Data(#"{"state":"unlinked"}"#.utf8)) }
        let api = client(TestAuthorization(first: "phone-domain-token"))
        do {
            _ = try await api.disconnectApp(slug: "fixture-app", dispatchGate: { false })
            XCTFail("a refused gate must not send")
        } catch is NativeDispatchBlocked {}
        do {
            _ = try await api.revokeAppBotConsent(slug: "fixture-app", dispatchGate: { false })
            XCTFail("a refused gate must not send")
        } catch is NativeDispatchBlocked {}
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    /// A wrong method on either path is refused client-side, before anything is sent.
    func testAppManageRoutesRefuseTheWrongMethod() {
        let empty = Data()
        let object = NativeDomainClient.disconnectBody
        let admits = NativeDomainClient.admitsAppManageMethod
        XCTAssertTrue(admits("disconnect", "POST", object))
        for (method, body) in [("GET", nil), ("DELETE", empty), ("PUT", object), ("POST", empty),
                               ("POST", Data(#"{"owner":"x"}"#.utf8))] as [(String, Data?)] {
            XCTAssertFalse(admits("disconnect", method, body), "\(method) \(String(describing: body))")
        }
        XCTAssertTrue(admits("bot/consent", "DELETE", empty))
        XCTAssertTrue(admits("bot/consent", "POST", Data(#"{"disclosure_version":3,"locale":"vi"}"#.utf8)))
        for (method, body) in [("GET", nil), ("PUT", object), ("POST", empty), ("DELETE", object)] as [(String, Data?)] {
            XCTAssertFalse(admits("bot/consent", method, body), "\(method)")
        }
        XCTAssertTrue(admits("connection", "GET", nil))
        XCTAssertFalse(admits("connection", "POST", object))
        XCTAssertTrue(admits("manifest", "GET", nil), "other routes keep their own rules")
    }

    // MARK: App workspace manifest (AS-11: the side panel's pages)

    /// The platform serves the workspace at `/apps/{slug}/manifest` and adds
    /// the declared pages only for the `atum.app-panel/1` negotiation header
    /// (desktop `electron/matrix/account.ts` `appRequest`).
    func testAppWorkspaceReadsTheManifestRouteAndNegotiatesThePanel() async throws {
        let version = "00000000-0000-4000-8000-088a99dcb870"
        let body = try appWorkspaceBody(slug: "moon", version: version)
        NativeDomainProtocol.state.handler = { request in
            guard request.url?.path == "/api/matrix/v1/apps/moon/manifest" else {
                return .init(status: 404, chunks: [Data("{\"error\":\"matrix_404\"}".utf8)])
            }
            return .json(body)
        }
        let workspace = try await client(TestAuthorization(first: "phone-domain-token")).appWorkspace(slug: "moon")
        XCTAssertEqual(workspace.panel?.pages.map(\.routeID), ["readings"])
        XCTAssertEqual(workspace.routes.map(\.label.en), ["Readings"])
        XCTAssertTrue(workspace.hasLookProjection)
        XCTAssertEqual(workspace.look?.id, LookFixtures.moonID)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/apps/moon/manifest")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-App-Panel-Profile"), "atum.app-panel/1")
        XCTAssertEqual(request.value(forHTTPHeaderField: LookPackContract.negotiationHeader), "1")
        XCTAssertNil(request.value(forHTTPHeaderField: "Atum-App-Launch-Profile"))
    }

    func testLookNegotiationCatalogGalleryAndOptionalCapability() async throws {
        var catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: appCatalogBody()) as? [String: Any])
        var apps = try XCTUnwrap(catalog["apps"] as? [[String: Any]])
        let moon = try LookFixtures.object()
        apps[0]["look"] = moon
        catalog["apps"] = apps
        let catalogBytes = try JSONSerialization.data(withJSONObject: catalog)
        let galleryBytes = try JSONSerialization.data(withJSONObject: [
            "profile": LookPackContract.galleryProfile, "items": [moon],
        ])
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: LookPackContract.negotiationHeader), "1")
            switch request.url?.path {
            case "/api/matrix/v1/apps": return .json(catalogBytes)
            case "/api/matrix/v1/looks/gallery": return .json(galleryBytes)
            default: return .init(status: 500)
            }
        }
        let client = client(TestAuthorization(first: "phone-domain-token"))
        let roster = try await client.apps()
        let app = try XCTUnwrap(roster.apps.first)
        XCTAssertTrue(app.hasLookProjection)
        XCTAssertEqual(app.look?.id, LookFixtures.moonID)
        let gallery = try await client.lookGallery()
        XCTAssertEqual(gallery?.items, [try XCTUnwrap(app.look)])
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 2)

        let choices = LookResolver.pickerChoices(gallery: gallery?.items ?? [],
            appPacks: [(app, try XCTUnwrap(app.look))], locale: "en", atumTitle: "Atum")
        XCTAssertEqual(choices.map(\.section), [.atum])
        XCTAssertEqual(choices.map(\.title), ["Moon"])
        XCTAssertEqual(choices.map(\.selection), [.pack(LookFixtures.moonID)])
        let own = "@owner:example.test"
        let bot = try XCTUnwrap(app.bot?.userID.rawValue)
        XCTAssertEqual(LookResolver.identityApp(in: roster.apps, direct: true, joined: true,
                                                ownUserID: own, activeMemberIDs: [own, bot]), app)
        XCTAssertNil(LookResolver.identityApp(in: roster.apps, direct: true, joined: true,
                                              ownUserID: own, activeMemberIDs: [own, bot, "@other:example.test"]))
        XCTAssertNil(LookResolver.identityApp(in: roster.apps, direct: false, joined: true,
                                              ownUserID: own, activeMemberIDs: [own, bot]))

        NativeDomainProtocol.state.handler = { _ in .init(status: 404) }
        let absent = try await client.lookGallery()
        XCTAssertNil(absent)

        apps[0]["look"] = ["profile": "future"]
        catalog["apps"] = apps
        let invalid = try NativeAPI.decode(AppCatalogResponse.self, from: JSONSerialization.data(withJSONObject: catalog))
        XCTAssertTrue(invalid.apps[0].hasLookProjection)
        XCTAssertNil(invalid.apps[0].look)
    }

    private func workspaceCatalog(look: Any? = nil, includingSecondApp: Bool = false,
                                  version: String? = nil) throws -> AppCatalogResponse {
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: appCatalogBody()) as? [String: Any])
        var apps = try XCTUnwrap(body["apps"] as? [[String: Any]])
        apps[0]["look"] = look
        if let version { apps[0]["app_version_id"] = version }
        if includingSecondApp {
            var other = apps[0]
            other["app"] = "other"
            other["app_id"] = "00000000-0000-4000-8000-b454f82c5858"
            other["app_version_id"] = "00000000-0000-4000-8000-b454f82c5859"
            other["bot"] = NSNull()
            apps.append(other)
        }
        body["apps"] = apps
        return try NativeAPI.decode(AppCatalogResponse.self, from: JSONSerialization.data(withJSONObject: body))
    }

    private func appWorkspaceBody(slug: String, version: String) throws -> Data {
        let look = try LookFixtures.data("fixtures/moon.published.json")
        return Data("""
        {"profile":"atum.app-workspace/1",
         "descriptor":{"app":"\(slug)","app_version_id":"\(version)","look":\(String(decoding: look, as: UTF8.self))},
         "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"\(slug)","app_version_id":"\(version)"},
          "launch":{"profile":"atum.app-launch/1","path":"/atum/launch"},
          "routes":[{"id":"readings","label":{"vi":"Luận Giải","en":"Readings"},"icon":"book-2","path":"/readings","placements":["menu"],"session":"required"}]},
         "web_origin":"https://moon.atumplatform.com","network_origins":[],
         "app_panel":{"profile":"atum.app-panel/1","pages":[{"route_id":"readings","glyph":"book-open-text"}]}}
        """.utf8)
    }

    private func lookWorkspace(for app: AppDescriptor) throws -> AppWorkspaceSnapshot {
        try NativeAPI.decode(AppWorkspaceSnapshot.self,
                             from: appWorkspaceBody(slug: app.app, version: app.appVersionID.rawValue))
    }

    @available(macOS 14.0, *)
    func testCatalogPrefetchReturnsWhileManifestReadIsPending() async throws {
        let catalog = try workspaceCatalog(includingSecondApp: true)
        let workspace = try lookWorkspace(for: catalog.apps[0])
        let otherWorkspace = try lookWorkspace(for: catalog.apps[1])
        let reads = AppWorkspaceReads()
        reads.updateCatalog(catalog)
        let requested = expectation(description: "First prefetch suspended")
        let (release, gate) = AsyncStream<Void>.makeStream()
        var requests: [String] = []
        reads.prefetch(catalog) { slug in
            requests.append(slug)
            if slug == workspace.slug {
                requested.fulfill()
                for await _ in release {}
                return workspace
            }
            return otherWorkspace
        }
        XCTAssertTrue(requests.isEmpty)
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(requests, [workspace.slug])
        XCTAssertNil(reads.workspace(for: catalog.apps[0]))
        gate.finish()
        await reads.prefetchTask?.value
        XCTAssertEqual(requests, catalog.apps.map(\.app))
        XCTAssertEqual(reads.workspace(for: catalog.apps[1]), otherWorkspace)
    }

    @available(macOS 14.0, *)
    func testPanelJoinsPrefetchAndSubsequentReadsUseItsFreshWorkspace() async throws {
        let catalog = try workspaceCatalog()
        let app = try XCTUnwrap(catalog.apps.first)
        let workspace = try lookWorkspace(for: app)
        var now = Date(timeIntervalSince1970: 0)
        let reads = AppWorkspaceReads(now: { now })
        reads.updateCatalog(catalog)
        let requested = expectation(description: "Prefetch requested manifest")
        let panelStarted = expectation(description: "Panel opened during prefetch")
        let (release, gate) = AsyncStream<Void>.makeStream()
        var requests = 0
        let fetch: AppWorkspaceReads.Fetch = { _ in
            requests += 1
            if requests == 1 {
                requested.fulfill()
                for await _ in release {}
            }
            return workspace
        }
        reads.prefetch(catalog, fetch: fetch)
        await fulfillment(of: [requested], timeout: 2)
        let panel = Task {
            panelStarted.fulfill()
            return await reads.refresh(app, fetch: fetch)
        }
        await fulfillment(of: [panelStarted], timeout: 2)
        gate.finish()
        let result = await panel.value
        XCTAssertTrue(result)
        XCTAssertEqual(reads.look(for: app)?.id, LookFixtures.moonID)

        let reopened = await reads.refresh(app, fetch: fetch)
        XCTAssertTrue(reopened)
        now.addTimeInterval(60)
        reads.updateCatalog(catalog)
        reads.prefetch(catalog, fetch: fetch)
        await reads.prefetchTask?.value
        XCTAssertEqual(requests, 1)
    }

    @available(macOS 14.0, *)
    func testManifestRateLimitStopsPrefetchUntilRetryAfter() async throws {
        let catalog = try workspaceCatalog(includingSecondApp: true)
        let app = try XCTUnwrap(catalog.apps.first)
        let manifestPath = "/api/matrix/v1/apps/moon/manifest"
        let client = client(TestAuthorization(first: "phone-domain-token"))
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 429, headers: ["Content-Type": "application/json", "Retry-After": "900"],
                  chunks: [Data("{\"error\":\"matrix_429\"}".utf8)])
        }
        var now = Date(timeIntervalSince1970: 0)
        let reads = AppWorkspaceReads(now: { now })
        reads.updateCatalog(catalog)
        reads.prefetch(catalog, fetch: client.appWorkspace(slug:))
        await reads.prefetchTask?.value
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path }, [manifestPath])

        now.addTimeInterval(899)
        reads.updateCatalog(catalog)
        reads.prefetch(catalog, fetch: client.appWorkspace(slug:))
        await reads.prefetchTask?.value
        let panelDuringBackoff = await reads.refresh(app, fetch: client.appWorkspace(slug:))
        XCTAssertFalse(panelDuringBackoff)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)

        now.addTimeInterval(1)
        reads.prefetch(catalog, fetch: client.appWorkspace(slug:))
        await reads.prefetchTask?.value
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path }, [manifestPath, manifestPath])
    }

    @available(macOS 14.0, *)
    func testRepeatedPrefetchFailuresLeaveQuotaForDirectReads() async throws {
        let catalog = try workspaceCatalog(includingSecondApp: true)
        let app = try XCTUnwrap(catalog.apps.first)
        let workspace = try lookWorkspace(for: app)
        var now = Date(timeIntervalSince1970: 0)
        let reads = AppWorkspaceReads(now: { now })
        reads.updateCatalog(catalog)
        var attempts = 0
        let unavailable: AppWorkspaceReads.Fetch = { _ in
            attempts += 1
            throw URLError(.notConnectedToInternet)
        }
        for _ in 0..<51 {
            reads.prefetch(catalog, fetch: unavailable)
            await reads.prefetchTask?.value
        }
        XCTAssertEqual(attempts, 100)
        let panel = await reads.refresh(app) { _ in workspace }
        XCTAssertTrue(panel)

        now.addTimeInterval(60 * 60)
        reads.prefetch(catalog, fetch: unavailable)
        await reads.prefetchTask?.value
        XCTAssertEqual(attempts, 102)
    }

    @available(macOS 14.0, *)
    func testFailedCatalogRefreshKeepsThePendingPanelRead() async throws {
        let catalog = try workspaceCatalog()
        let app = try XCTUnwrap(catalog.apps.first)
        let workspace = try lookWorkspace(for: app)
        let reads = AppWorkspaceReads()
        reads.updateCatalog(catalog)
        var published = NativeRead<AppCatalogResponse>()
        published.receive(catalog)
        let requested = expectation(description: "Panel requested manifest")
        let (release, gate) = AsyncStream<Void>.makeStream()
        let panel = Task {
            await reads.refresh(app) { _ in
                requested.fulfill()
                for await _ in release {}
                return workspace
            }
        }
        await fulfillment(of: [requested], timeout: 2)
        var refresh = AppCatalogRefresh()
        let revision = refresh.begin()
        if refresh.canPublish(revision) { published.fail(.failed) }
        XCTAssertTrue(published.isStale)
        gate.finish()

        let result = await panel.value
        XCTAssertTrue(result)
        let current = try XCTUnwrap(published.value?.apps.first)
        let state = AppPanelPagesPolicy.state(app: current, workspace: reads.workspace(for: current),
                                             readFailed: !result)
        guard case .pages(let pages) = state else { return XCTFail("Expected pages, got \(state)") }
        XCTAssertEqual(pages.map(\.id), ["readings"])
    }

    @available(macOS 14.0, *)
    func testCatalogWithdrawalWinsOverAnEarlierRefreshAndManifestCompletion() async throws {
        let legacy = try workspaceCatalog()
        let app = try XCTUnwrap(legacy.apps.first)
        let workspace = try lookWorkspace(for: app)
        let reads = AppWorkspaceReads()
        reads.updateCatalog(legacy)
        let requested = expectation(description: "Manifest fallback requested")
        let (release, gate) = AsyncStream<Void>.makeStream()
        let panel = Task {
            await reads.refresh(app) { _ in
                requested.fulfill()
                for await _ in release {}
                return workspace
            }
        }
        await fulfillment(of: [requested], timeout: 2)

        let offered = try workspaceCatalog(look: LookFixtures.object())
        var refresh = AppCatalogRefresh()
        let oldRevision = refresh.begin()
        // The foreground pass has its old response but is still waiting for its other reads.
        let manualRevision = refresh.begin()
        let withdrawn = try workspaceCatalog(look: NSNull())
        var published = NativeRead<AppCatalogResponse>()
        if refresh.canPublish(manualRevision) {
            published.receive(withdrawn)
            reads.updateCatalog(withdrawn)
        }
        if refresh.canPublish(oldRevision) { published.receive(offered) }
        gate.finish()

        XCTAssertEqual(offered.apps.first?.look?.id, LookFixtures.moonID)
        let currentApp = try XCTUnwrap(published.value?.apps.first)
        XCTAssertTrue(currentApp.hasLookProjection)
        let result = await panel.value
        XCTAssertTrue(result)
        XCTAssertEqual(reads.workspace(for: currentApp), workspace)
        XCTAssertEqual(workspace.look?.id, LookFixtures.moonID)
        XCTAssertNil(reads.look(for: currentApp))
    }

    @available(macOS 14.0, *)
    func testWorkspaceFlightDoesNotCrossAChangedVersionOrAccount() async throws {
        let catalog = try workspaceCatalog()
        let app = try XCTUnwrap(catalog.apps.first)
        let workspace = try lookWorkspace(for: app)
        let upgraded = try workspaceCatalog(version: "00000000-0000-4000-8000-b454f82c5800")
        let newerApp = try XCTUnwrap(upgraded.apps.first)
        let newerWorkspace = try lookWorkspace(for: newerApp)
        let reads = AppWorkspaceReads()
        reads.updateCatalog(catalog)
        let requested = expectation(description: "Old version requested")
        let (release, gate) = AsyncStream<Void>.makeStream()
        let pending = Task {
            await reads.refresh(app) { _ in
                requested.fulfill()
                for await _ in release {}
                return workspace
            }
        }
        await fulfillment(of: [requested], timeout: 2)
        reads.updateCatalog(upgraded)
        gate.finish()
        let oldResult = await pending.value
        XCTAssertFalse(oldResult)
        XCTAssertNil(reads.workspace(for: app))
        XCTAssertNil(reads.look(for: newerApp))

        let newResult = await reads.refresh(newerApp) { _ in newerWorkspace }
        XCTAssertTrue(newResult)
        XCTAssertEqual(reads.workspace(for: newerApp), newerWorkspace)

        reads.reset()
        XCTAssertNil(reads.workspace(for: newerApp))
        reads.updateCatalog(upgraded)
        var fetchedAgain = false
        let nextAccountResult = await reads.refresh(newerApp) { _ in
            fetchedAgain = true
            return newerWorkspace
        }
        XCTAssertTrue(nextAccountResult)
        XCTAssertTrue(fetchedAgain)
    }

    func testLookAssetTransportUsesAnUnauthenticatedFixedPathAndBoundsTheBody() async throws {
        let png = LookAssetTests.png
        let variant = try LookFixtures.decode(LookAssetVariant.self, LookFixtures.variant(mime: "image/png", data: png))
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/look-assets/" + variant.sha256)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/png")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return .init(headers: ["Content-Type": "image/png"], chunks: [png])
        }
        let bytes = try await NativeDomainClient.fetchLookAssetBytes(variant, protocolClasses: [NativeDomainProtocol.self])
        XCTAssertEqual(bytes, png)

        NativeDomainProtocol.state.handler = { _ in
            .init(headers: ["Content-Type": "image/png"], chunks: [png, Data([0])])
        }
        do {
            _ = try await NativeDomainClient.fetchLookAssetBytes(variant, protocolClasses: [NativeDomainProtocol.self])
            XCTFail("Oversized body was accepted")
        } catch NativeDomainClientFailure.responseTooLarge {}

        NativeDomainProtocol.state.handler = { _ in
            .init(headers: ["Content-Type": "image/svg+xml"], chunks: [png])
        }
        do {
            _ = try await NativeDomainClient.fetchLookAssetBytes(variant, protocolClasses: [NativeDomainProtocol.self])
            XCTFail("Mismatched MIME type was accepted")
        } catch NativeDomainClientFailure.invalidResponse {}
    }

    // MARK: Canonical-room arbitration (`POST /apps/{slug}/bot/start`)

    func testBotStartSendsTheRequestAndReadsEveryAnswerIgnoringUnknownFields() async throws {
        let replies = [
            #"{"state":"ready","roomId":"!room:example.invalid","botUserId":"@app-acme:atumplatform.com","extra":{"x":1}}"#,
            #"{"state":"create","botUserId":"@app-acme:atumplatform.com","hint":"later"}"#,
            #"{"state":"unavailable","reason":"not_published","note":"n"}"#,
            #"{"state":"unavailable","reason":"a_future_reason"}"#,
        ]
        var next = 0
        NativeDomainProtocol.state.handler = { _ in
            defer { next += 1 }
            return .json(Data(replies[next].utf8))
        }
        let value = client(TestAuthorization(first: "phone-domain-token"))
        let id = UUID()
        let request = try AppBotStartRequest(requestID: id, appVersion: "v1", roomID: "!mine:example.invalid")
        let ready = try await value.startAppBot(slug: "acme", value: request)
        XCTAssertEqual(ready, .answer(.ready(roomID: "!room:example.invalid",
                                             botUserID: "@app-acme:atumplatform.com")))
        let create = try await value.startAppBot(slug: "acme", value: request)
        XCTAssertEqual(create, .answer(.create(botUserID: "@app-acme:atumplatform.com")))
        let unpublished = try await value.startAppBot(slug: "acme", value: request)
        XCTAssertEqual(unpublished, .answer(.unavailable(.notPublished)))
        let future = try await value.startAppBot(slug: "acme", value: request)
        XCTAssertEqual(future, .answer(.unavailable(.other)))

        let sent = NativeDomainProtocol.state.requests
        XCTAssertEqual(Set(sent.map { $0.url?.path }), ["/api/matrix/v1/apps/acme/bot/start"])
        XCTAssertEqual(sent.first?.httpMethod, "POST")
        XCTAssertEqual(sent.first?.value(forHTTPHeaderField: "Authorization"), "Bearer phone-domain-token")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try XCTUnwrap(body(of: try XCTUnwrap(sent.first)))) as? [String: String])
        XCTAssertEqual(object, ["requestId": id.uuidString.lowercased(), "appVersion": "v1",
                                "roomId": "!mine:example.invalid"])
        // Optional fields are left out, not sent null.
        let bare = try AppBotStartRequest(requestID: id)
        let bareObject = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(bare)) as? [String: String])
        XCTAssertEqual(bareObject, ["requestId": id.uuidString.lowercased()])
        XCTAssertThrowsError(try AppBotStartRequest(roomID: "not-a-room"))
    }

    func testBotStartOnAnOlderShellIsRouteAbsentAndOtherFailuresAreNotAFallback() async throws {
        let value = client(TestAuthorization(first: "phone-domain-token"))
        let request = try AppBotStartRequest()
        // A 404 with the Matrix error, with another JSON body, and with no body.
        for reply in [
            NativeDomainProtocol.Reply(status: 404, chunks: [Data("{\"error\":\"matrix_404\"}".utf8)]),
            NativeDomainProtocol.Reply(status: 404, chunks: [Data("{\"error\":\"not_found\"}".utf8)]),
            NativeDomainProtocol.Reply(status: 404),
            .json(Data(#"{"state":"not_found"}"#.utf8)),
        ] {
            NativeDomainProtocol.state.handler = { _ in reply }
            let result = try await value.startAppBot(slug: "acme", value: request)
            XCTAssertEqual(result, .routeAbsent)
        }
        // A refusal the route itself made is an error: no fallback to local creation.
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 503, chunks: [Data("{\"error\":\"matrix_503\"}".utf8)])
        }
        do {
            _ = try await value.startAppBot(slug: "acme", value: request)
            XCTFail("a 503 must surface")
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure else { return XCTFail("\(failure)") }
            XCTAssertEqual(http.response.error, .unavailable)
        }
        // The shared transport refuses any non-JSON response (an HTML 404 from an
        // edge in front of an older Shell included): that is an error, as for
        // every other route, not a silent fallback.
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 404, headers: ["Content-Type": "text/html"], chunks: [Data("<h1>Not Found</h1>".utf8)])
        }
        do {
            _ = try await value.startAppBot(slug: "acme", value: request)
            XCTFail("a non-JSON reply is not an answer")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
        // An unknown state is refused, not guessed.
        NativeDomainProtocol.state.handler = { _ in .json(Data(#"{"state":"maybe"}"#.utf8)) }
        do {
            _ = try await value.startAppBot(slug: "acme", value: request)
            XCTFail("unknown state")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }
}

@MainActor private final class TestAuthorization: @unchecked Sendable {
    private let first: String
    private let refreshed: String?
    private(set) var normalCalls = 0
    private(set) var refreshCalls = 0

    init(first: String, refreshed: String? = nil) {
        self.first = first
        self.refreshed = refreshed
    }

    func token(forceRefresh: Bool) throws -> String {
        if forceRefresh {
            refreshCalls += 1
            guard let refreshed else { throw OIDCGrantFailure.reauthenticationRequired }
            return refreshed
        }
        normalCalls += 1
        return first
    }
}

@MainActor private final class AuthorizationGate: @unchecked Sendable {
    private var continuation: CheckedContinuation<String, Never>?
    private var started = false

    func token() async -> String {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilStarted() async {
        while !started { await Task.yield() }
    }

    func release(_ token: String) {
        continuation?.resume(returning: token)
        continuation = nil
    }
}

private final class NativeDomainProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: @unchecked Sendable {
        var status = 200
        var headers = ["Content-Type": "application/json"]
        var chunks: [Data] = []
        var responseURL: URL? = nil
        var error: Error? = nil
        var redirect: URL? = nil
        var held = false
        static func json(_ data: Data) -> Self { .init(chunks: [data]) }
        static func agentHome(_ data: Data, status: Int = 200) -> Self {
            .init(status: status,
                  headers: ["Content-Type": "application/json",
                            AgentHomeContract.wireHeader: AgentHomeContract.profile],
                  chunks: [data])
        }
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var block: ((URLRequest) -> Reply)?
        private var observed: [URLRequest] = []
        var handler: ((URLRequest) -> Reply)? {
            get { lock.withLock { block } }
            set { lock.withLock { block = newValue } }
        }
        var requests: [URLRequest] { lock.withLock { observed } }
        func receive(_ request: URLRequest) -> Reply {
            let action = lock.withLock { observed.append(request); return block }
            return action?(request) ?? .init(error: URLError(.unsupportedURL))
        }
        func reset() { lock.withLock { block = nil; observed = [] } }
    }

    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.atumplatform.com" || request.url?.host == "foreign.invalid"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.state.receive(request)
        if reply.held { return }
        if let error = reply.error { client?.urlProtocol(self, didFailWithError: error); return }
        if let target = reply.redirect {
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        let response = HTTPURLResponse(url: reply.responseURL ?? request.url!, statusCode: reply.status,
                                       httpVersion: nil, headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for data in reply.chunks { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

// MARK: Agent home (wire 2.5)

extension NativeDomainClientTests {
    private func agentHomePack(_ name: String) throws -> Data {
        let base = try XCTUnwrap(Bundle.module.url(forResource: "agent-home-v2.5", withExtension: nil))
        return try Data(contentsOf: base.appendingPathComponent("fixtures/" + name))
    }

    private func assertPhoneOwnerWrite(_ sent: URLRequest, fixture name: String,
                                       file: StaticString = #filePath, line: UInt = #line) throws {
        var actual = try XCTUnwrap(JSONSerialization.jsonObject(
            with: try XCTUnwrap(body(of: sent), file: file, line: line)
        ) as? [String: Any], file: file, line: line)
        var expected = try XCTUnwrap(JSONSerialization.jsonObject(
            with: agentHomePack(name)
        ) as? [String: Any], file: file, line: line)
        let meta = try XCTUnwrap(actual.removeValue(forKey: "meta") as? [String: String],
                                 file: file, line: line)
        let expectedMeta = try XCTUnwrap(expected.removeValue(forKey: "meta") as? [String: String],
                                         file: file, line: line)
        XCTAssertEqual(Set(meta.keys), ["requestId", "surface", "authenticatedChannel"],
                       file: file, line: line)
        XCTAssertEqual(meta["surface"], "phone", file: file, line: line)
        XCTAssertEqual(meta["authenticatedChannel"], "phone", file: file, line: line)
        XCTAssertNoThrow(try NativeID(XCTUnwrap(meta["requestId"])), file: file, line: line)
        XCTAssertEqual(meta["requestId"], expectedMeta["requestId"],
                       "the client sends the request ID the caller made, never one of its own",
                       file: file, line: line)
        XCTAssertEqual(Set(expectedMeta.keys), Set(meta.keys), file: file, line: line)
        XCTAssertEqual(actual as NSDictionary, expected as NSDictionary, file: file, line: line)
    }

    func testAgentHomeReadsUseOnlyTheExactAllowlistedPaths() async throws {
        let agent = try NativeID("00000000-0000-4000-8000-bd7662a5eeb4")
        let device = try NativeID("00000000-0000-4000-8000-b454f82c5857")
        let move = try NativeID("00000000-0000-4000-8000-303617b97302")
        NativeDomainProtocol.state.handler = { request in
            switch request.url!.path {
            case "/api/matrix/v1/agents/\(agent.rawValue)/home/owner":
                .agentHome(try! self.agentHomePack("owner.placement.snapshot.json"))
            case "/api/matrix/v1/agents/\(agent.rawValue)/home/catalogs/\(device.rawValue)":
                .agentHome(try! self.agentHomePack("mac.connection-catalog.fresh.json"))
            case "/api/matrix/v1/agents/\(agent.rawValue)/home/owner/model-choice/application":
                .agentHome(try! self.agentHomePack("model-choice.projection.applied.json"))
            case "/api/matrix/v1/agents/\(agent.rawValue)/home/owner/moves/\(move.rawValue)":
                .agentHome(try! self.agentHomePack("owner.move.progress.ready.json"))
            default: .init(status: 404)
            }
        }
        let value = client(TestAuthorization(first: "phone-domain-token"))
        _ = try await value.agentHome(agentPrincipal: agent)
        _ = try await value.agentHomeCatalog(agentPrincipal: agent, deviceServiceID: device)
        _ = try await value.agentHomeModelApplication(agentPrincipal: agent)
        _ = try await value.agentHomeMoveProgress(agentPrincipal: agent, moveID: move)

        let sent = NativeDomainProtocol.state.requests
        XCTAssertEqual(sent.map(\.httpMethod), ["GET", "GET", "GET", "GET"])
        XCTAssertEqual(sent.map { $0.url?.query }, [nil, nil, nil, nil])
        XCTAssertTrue(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer phone-domain-token" })
        XCTAssertTrue(sent.allSatisfy {
            $0.value(forHTTPHeaderField: AgentHomeContract.wireHeader) == AgentHomeContract.wireVersion
        })
    }

    func testAgentHomePreflightSendsBearerOnlyMetadataAndRefusesRedirects() async throws {
        let fixtureName = "owner.move.preflight-request.unsigned-phone.json"
        let fixture = try agentHomePack(fixtureName)
        let request = try NativeAPI.decode(AgentHomePreflightRequest.self, from: fixture)
        NativeDomainProtocol.state.handler = { _ in
            .agentHome(try! self.agentHomePack("owner.move.preflight.actual-losses.json"))
        }
        let value = client(TestAuthorization(first: "token"))
        _ = try await value.preflightAgentHomeMove(request.input, requestID: request.meta.requestID)
        let sent = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.url?.path,
                       "/api/matrix/v1/agents/00000000-0000-4000-8000-bd7662a5eeb4/home/owner/preflight")
        XCTAssertEqual(sent.value(forHTTPHeaderField: AgentHomeContract.wireHeader),
                       AgentHomeContract.wireVersion)
        XCTAssertNil(sent.url?.query)
        try assertPhoneOwnerWrite(sent, fixture: fixtureName)

        NativeDomainProtocol.state.reset()
        NativeDomainProtocol.state.handler = { _ in .init(redirect: URL(string: "https://foreign.invalid/steal")!) }
        do {
            _ = try await value.preflightAgentHomeMove(request.input, requestID: request.meta.requestID)
            XCTFail("owner commands must never follow a redirect")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .redirectRefused)
        }
    }

    func testAgentHomeMoveCancelAndModelWriteUseTheirSourceAwareRoutes() async throws {
        let value = client(TestAuthorization(first: "token"))
        let moveRequest = try NativeAPI.decode(AgentHomeMoveRequest.self,
                                               from: agentHomePack("owner.move.request.unsigned-phone.json"))
        let cancelRequest = try NativeAPI.decode(AgentHomeCancelRequest.self,
                                                 from: agentHomePack("owner.move.cancel.unsigned-phone.json"))
        let modelRequest = try NativeAPI.decode(AgentHomeModelChoiceWrite.self,
                                                from: agentHomePack("owner.model-choice.write.unsigned-phone.json"))
        NativeDomainProtocol.state.handler = { request in
            if request.httpMethod == "DELETE" {
                return .agentHome(try! self.agentHomePack("owner.move.progress.failed.owner_cancelled.json"))
            }
            if request.httpMethod == "PUT" {
                return .agentHome(try! self.agentHomePack("owner.model-choice.receipt.json"))
            }
            return .agentHome(try! self.agentHomePack("owner.move.progress.finishing.json"), status: 202)
        }
        _ = try await value.moveAgentHome(moveRequest.input, requestID: moveRequest.meta.requestID)
        _ = try await value.cancelAgentHomeMove(cancelRequest.input, requestID: cancelRequest.meta.requestID)
        _ = try await value.writeAgentHomeModelChoice(modelRequest.input,
                                                      requestID: modelRequest.meta.requestID)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map(\.httpMethod), ["POST", "DELETE", "PUT"])
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url!.path }, [
            "/api/matrix/v1/agents/00000000-0000-4000-8000-bd7662a5eeb4/home/owner/moves",
            "/api/matrix/v1/agents/00000000-0000-4000-8000-bd7662a5eeb4/home/owner/moves",
            "/api/matrix/v1/agents/00000000-0000-4000-8000-bd7662a5eeb4/home/owner/model-choice",
        ])
        try assertPhoneOwnerWrite(NativeDomainProtocol.state.requests[0],
                                  fixture: "owner.move.request.unsigned-phone.json")
        try assertPhoneOwnerWrite(NativeDomainProtocol.state.requests[1],
                                  fixture: "owner.move.cancel.unsigned-phone.json")
        try assertPhoneOwnerWrite(NativeDomainProtocol.state.requests[2],
                                  fixture: "owner.model-choice.write.unsigned-phone.json")
    }

    /// 2.5: a retry of one logical owner write reuses BOTH the bearer request ID
    /// and the operation idempotency key, so the platform sees one request twice,
    /// not two requests that happen to share a key.
    func testAgentHomeOwnerWriteRetryRepeatsTheRequestIDAndTheIdempotencyKey() async throws {
        let preflight = try NativeAPI.decode(AgentHomePreflightRequest.self,
                                             from: agentHomePack("owner.move.preflight-request.unsigned-phone.json"))
        let move = try NativeAPI.decode(AgentHomeMoveRequest.self,
                                        from: agentHomePack("owner.move.request.unsigned-phone.json"))
        let cancel = try NativeAPI.decode(AgentHomeCancelRequest.self,
                                          from: agentHomePack("owner.move.cancel.unsigned-phone.json"))
        let model = try NativeAPI.decode(AgentHomeModelChoiceWrite.self,
                                         from: agentHomePack("owner.model-choice.write.unsigned-phone.json"))
        NativeDomainProtocol.state.handler = { request in
            if request.httpMethod == "DELETE" {
                return .agentHome(try! self.agentHomePack("owner.move.progress.failed.owner_cancelled.json"))
            }
            if request.httpMethod == "PUT" {
                return .agentHome(try! self.agentHomePack("owner.model-choice.receipt.json"))
            }
            if request.url?.path.hasSuffix("/owner/preflight") == true {
                return .agentHome(try! self.agentHomePack("owner.move.preflight.actual-losses.json"))
            }
            return .agentHome(try! self.agentHomePack("owner.move.progress.finishing.json"), status: 202)
        }
        let value = client(TestAuthorization(first: "token"))
        for _ in 0..<2 {
            _ = try await value.preflightAgentHomeMove(preflight.input, requestID: preflight.meta.requestID)
            _ = try await value.moveAgentHome(move.input, requestID: move.meta.requestID)
            _ = try await value.cancelAgentHomeMove(cancel.input, requestID: cancel.meta.requestID)
            _ = try await value.writeAgentHomeModelChoice(model.input, requestID: model.meta.requestID)
        }

        let sent = NativeDomainProtocol.state.requests
        XCTAssertEqual(sent.count, 8)
        let bodies = try sent.map { request in
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body(of: request))) as? NSDictionary)
        }
        let identities: [(request: NativeID, key: NativeID)] = [
            (preflight.meta.requestID, preflight.input.idempotencyKey),
            (move.meta.requestID, move.input.idempotencyKey),
            (cancel.meta.requestID, cancel.input.idempotencyKey),
            (model.meta.requestID, model.input.idempotencyKey),
        ]
        for (index, body) in bodies.enumerated() {
            let identity = identities[index % 4]
            let meta = try XCTUnwrap(body["meta"] as? [String: String])
            XCTAssertEqual(meta["requestId"], identity.request.rawValue,
                           "write \(index % 4) must repeat its request ID on a retry")
            XCTAssertEqual(body["idempotencyKey"] as? String, identity.key.rawValue,
                           "write \(index % 4) must repeat its idempotency key on a retry")
        }
        for offset in 0..<4 {
            XCTAssertEqual(bodies[offset], bodies[offset + 4],
                           "a retry is byte-for-byte the same request, not a fresh one")
        }
    }

    /// The client has no request-ID source of its own: another logical operation
    /// is the caller handing it another ID.
    func testAgentHomeOwnerWriteNeverMakesARequestIDOfItsOwn() async throws {
        let request = try NativeAPI.decode(AgentHomePreflightRequest.self,
                                           from: agentHomePack("owner.move.preflight-request.unsigned-phone.json"))
        NativeDomainProtocol.state.handler = { _ in
            .agentHome(try! self.agentHomePack("owner.move.preflight.actual-losses.json"))
        }
        let value = client(TestAuthorization(first: "token"))
        let other = try NativeID("00000000-0000-4000-8000-f2da1f9533d4")
        _ = try await value.preflightAgentHomeMove(request.input, requestID: request.meta.requestID)
        _ = try await value.preflightAgentHomeMove(request.input, requestID: other)
        let requestIDs = try NativeDomainProtocol.state.requests.map { sent in
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body(of: sent))) as? [String: Any])
            return try XCTUnwrap((json["meta"] as? [String: String])?["requestId"])
        }
        XCTAssertEqual(requestIDs, [request.meta.requestID.rawValue, other.rawValue])
    }

    func testAgentHomeConflictBodiesAreDecodedAndTheWireReplyIsRequired() async throws {
        let request = try NativeAPI.decode(AgentHomeMoveRequest.self,
                                           from: agentHomePack("owner.move.request.unsigned-phone.json"))
        let value = client(TestAuthorization(first: "token"))
        NativeDomainProtocol.state.handler = { _ in
            .agentHome(try! self.agentHomePack("owner.move.refusal.feature_losses_changed.json"), status: 409)
        }
        guard case let .refused(refusal) = try await value.moveAgentHome(request.input,
                                                                         requestID: request.meta.requestID) else {
            return XCTFail("the signed 409 refusal must reach the UI")
        }
        XCTAssertEqual(refusal.reason, .featureLossesChanged)

        NativeDomainProtocol.state.reset()
        NativeDomainProtocol.state.handler = { _ in
            .json(try! self.agentHomePack("owner.move.preflight.actual-losses.json"))
        }
        let preflight = try NativeAPI.decode(AgentHomePreflightRequest.self,
                                             from: agentHomePack("owner.move.preflight-request.unsigned-phone.json"))
        do {
            _ = try await value.preflightAgentHomeMove(preflight.input, requestID: preflight.meta.requestID)
            XCTFail("a reply without the negotiated 2.5 wire cannot be trusted")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }
}

// MARK: Company conversations (wire 1.5)

extension NativeDomainClientTests {
    private func conversationPack(_ name: String) throws -> Data {
        let base = try XCTUnwrap(Bundle.module.url(forResource: "company-workspace-v1.5", withExtension: nil))
        return try Data(contentsOf: base.appendingPathComponent("fixtures/" + name))
    }

    private var conversationCompany: NativeID { get throws { try NativeID("00000000-0000-4000-8000-87c6455cae48") } }
    private var conversationRequest: NativeID { get throws { try NativeID("00000000-0000-4000-8000-f9ae298d66d3") } }
    private var conversationID: NativeID { get throws { try NativeID("00000000-0000-4000-8000-f6c6b8bb709f") } }
    private var anh: String { "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE" }
    private var bao: String { "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI" }
    private var chi: String { "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM" }

    func testCapabilitiesAreReadUnderTheDiscoveryWire() async throws {
        let base = try XCTUnwrap(Bundle.module.url(forResource: "company-workspace-v1.3-capabilities", withExtension: nil))
        NativeDomainProtocol.state.handler = { _ in
            .json(try! Data(contentsOf: base.appendingPathComponent("capabilities-active.response.json")))
        }
        let capabilities = try await client(TestAuthorization(first: "token")).companyCapabilities()
        XCTAssertFalse(capabilities.offersConversations, "the pack's fixture has the activation off")
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/company-capabilities")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
        XCTAssertNil(request.url?.query)
        XCTAssertNil(request.httpBody)
    }

    func testTheConversationListIsReadUnder15AndMustBelongToTheCompanyAsked() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(try! self.conversationPack("conversation-directory.response.json")) }
        let directory = try await client(TestAuthorization(first: "token"))
            .companyConversations(companyID: try conversationCompany)
        XCTAssertEqual(directory.conversations.count, 1)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path,
                       "/api/matrix/v1/companies/00000000-0000-4000-8000-87c6455cae48/conversations")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.5")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")

        // The same list for another company is not an answer.
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .companyConversations(companyID: try NativeID("00000000-0000-4000-8000-c70f27930704"))
            XCTFail("a list for another company must be refused")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
    }

    func testOpenSendsExactlyTheRequestIdAndRefsUnder15AndReadsTheAnswer() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(try! self.conversationPack("conversation-open.response.json")) }
        let answer = try await client(TestAuthorization(first: "token"))
            .openCompanyConversation(companyID: try conversationCompany, requestID: try conversationRequest,
                                     participantMemberRefs: [anh, bao])
        XCTAssertEqual(answer.conversation.id, try conversationID)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path,
                       "/api/matrix/v1/companies/00000000-0000-4000-8000-87c6455cae48/conversations")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.5")
        let body = try XCTUnwrap(body(of: request))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "participantMemberRefs"], "no room id, user id, handle or address")
        XCTAssertEqual(object["requestId"] as? String, "00000000-0000-4000-8000-f9ae298d66d3")
        XCTAssertEqual(object["participantMemberRefs"] as? [String], [anh, bao])
    }

    func testOpenRefusesAnAnswerForAnotherSetOrBreakingTheShapeBeforeAnyRequestIsSent() async throws {
        // The answer is for {anh, bao}; the person asked for {anh, chi}.
        NativeDomainProtocol.state.handler = { _ in .json(try! self.conversationPack("conversation-open.response.json")) }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .openCompanyConversation(companyID: try conversationCompany, requestID: try conversationRequest,
                                         participantMemberRefs: [anh, chi])
            XCTFail("an answer for another set must be refused")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
        NativeDomainProtocol.state.reset()
        for refs in [[anh], [anh, anh], [anh, "@bao:example.invalid"], Array(repeating: bao, count: 10)] {
            do {
                _ = try await client(TestAuthorization(first: "token"))
                    .openCompanyConversation(companyID: try conversationCompany, requestID: try conversationRequest,
                                             participantMemberRefs: refs)
                XCTFail("a malformed set must not be sent")
            } catch let error as CompanyAPIError {
                XCTAssertEqual(error, .invalid)
            }
        }
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    func testExpandNamesTheSourceInThePathAndBodyAndNeverReturnsTheSource() async throws {
        let group = try conversationPack("conversation-group.response.json")
        NativeDomainProtocol.state.handler = { _ in .json(group) }
        let answer = try await client(TestAuthorization(first: "token"))
            .expandCompanyConversation(companyID: try conversationCompany, sourceConversationID: try conversationID,
                                       requestID: try conversationRequest, participantMemberRefs: [anh, bao, chi])
        XCTAssertEqual(answer.conversation.participants.count, 3)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/00000000-0000-4000-8000-87c6455cae48"
                       + "/conversations/00000000-0000-4000-8000-f6c6b8bb709f/expand")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.5")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body(of: request))) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "sourceConversationId", "participantMemberRefs"])
        XCTAssertEqual(object["sourceConversationId"] as? String, "00000000-0000-4000-8000-f6c6b8bb709f")

        // An expansion needs three; the answer being the source itself is refused.
        NativeDomainProtocol.state.reset()
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .expandCompanyConversation(companyID: try conversationCompany, sourceConversationID: try conversationID,
                                           requestID: try conversationRequest, participantMemberRefs: [anh, bao])
            XCTFail("an expansion to two people is not an expansion")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
        let same = try conversationPack("conversation-group.response.json")
        NativeDomainProtocol.state.handler = { _ in .json(same) }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .expandCompanyConversation(companyID: try conversationCompany,
                                           sourceConversationID: try NativeID("00000000-0000-4000-8000-8a4e23bab81e"),
                                           requestID: try conversationRequest, participantMemberRefs: [anh, bao, chi])
            XCTFail("an expand answer that is its own source must be refused")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
    }

    func testHideSendsOnlyTheRequestAndStateAndChecksTheAnswer() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(try! self.conversationPack("conversation-hidden.response.json")) }
        let answer = try await client(TestAuthorization(first: "token"))
            .setCompanyConversationHidden(companyID: try conversationCompany, conversationID: try conversationID,
                                          requestID: try conversationRequest, hidden: true)
        XCTAssertTrue(answer.hidden)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/00000000-0000-4000-8000-87c6455cae48"
                       + "/conversations/00000000-0000-4000-8000-f6c6b8bb709f/hidden")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.5")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body(of: request))) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["requestId", "hidden"])
        XCTAssertEqual(object["hidden"] as? Bool, true)

        // The fixture answers hidden=true; unhiding is not satisfied by it.
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .setCompanyConversationHidden(companyID: try conversationCompany, conversationID: try conversationID,
                                              requestID: try conversationRequest, hidden: false)
            XCTFail("an answer for the wrong state must be refused")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
        }
    }

    func testATypedRefusalReachesTheCallerAndAPrivateDetailDoesNot() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 404, chunks: [try! self.conversationPack("conversation-error-unavailable.response.json")])
        }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .companyConversations(companyID: try conversationCompany)
            XCTFail("a 404 must throw")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(ConversationRefusal(error), .conversationUnavailable)
        }
        // A second detail key (a participant count) is not the closed refusal: nothing is surfaced.
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 404, chunks: [try! self.conversationPack("conversation-error-leak.response.json")])
        }
        do {
            _ = try await client(TestAuthorization(first: "token"))
                .companyConversations(companyID: try conversationCompany)
            XCTFail("a 404 must throw")
        } catch let error as CompanyAPIError {
            XCTAssertEqual(error, .invalid)
            XCTAssertEqual(ConversationRefusal(error), .lost)
        }
    }
}

// MARK: Apple purchases (frozen d1)

extension NativeDomainClientTests {
    func testApplePurchaseRoutesUseSameMASBearerAndExactRequestShape() async throws {
        let products = try ApplePurchaseTestData.data(.productsOpen)
        let token = try ApplePurchaseTestData.data(.accountToken)
        let transaction = try ApplePurchaseTestData.data(.transactionCredited)
        NativeDomainProtocol.state.handler = { request in
            switch request.url!.path {
            case "/api/matrix/v1/store/apple/products": return .json(products)
            case "/api/matrix/v1/store/apple/account-token": return .json(token)
            case "/api/matrix/v1/store/apple/transactions": return .init(status: 201, chunks: [transaction])
            default: return .init(status: 404)
            }
        }
        let client = client(TestAuthorization(first: "synthetic-mas-bearer"))
        _ = try await client.appleProducts()
        _ = try await client.appleAccountToken()
        _ = try await client.appleTransaction(.init(signedTransaction: "synthetic.payload.signature"))
        let requests = NativeDomainProtocol.state.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "POST"])
        for request in requests {
            XCTAssertEqual(request.url?.host, "api.atumplatform.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-mas-bearer")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        }
        let object = try JSONSerialization.jsonObject(with: XCTUnwrap(body(of: requests[2]))) as! [String: String]
        XCTAssertEqual(object, ["signedTransaction": "synthetic.payload.signature"])
    }

    func testApple401RefreshAndClosed422CodesAndStatusMismatch() async throws {
        let transaction = try ApplePurchaseTestData.data(.transactionReplayed)
        NativeDomainProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                return .init(status: 401, chunks: [Data(#"{"error":"matrix_401"}"#.utf8)])
            }
            return .json(transaction)
        }
        let authorization = TestAuthorization(first: "old", refreshed: "new")
        _ = try await client(authorization).appleTransaction(.init(signedTransaction: "a.b.c"))
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 2)
        let invalidSignature = try ApplePurchaseTestData.data(.errorInvalidSignature)
        for status in [422, 503] {
            NativeDomainProtocol.state.handler = { _ in .init(status: status, chunks: [invalidSignature]) }
            do {
                _ = try await client(TestAuthorization(first: "valid")).appleTransaction(.init(signedTransaction: "a.b.c"))
                XCTFail("An error must not become a transaction acknowledgement")
            } catch let error as ApplePurchaseError {
                XCTAssertEqual(status, 422); XCTAssertEqual(error.reason, .invalidSignature)
            } catch let error as NativeDomainClientFailure {
                XCTAssertEqual(status, 503); XCTAssertEqual(error, .invalidResponse)
            }
        }
    }
}

// MARK: Live cloud turn Stop

extension NativeDomainClientTests {
    private var stopRequestID: String { "8e0a2c4e-6b8d-4f0b-8d2f-4a6c8e0b2d79" }
    private var stopRoomID: String { "!stop-room:atum.test" }
    private var stopEventID: String { "$stop-question" }

    private func stopRequest() throws -> CloudTurnStop.Request {
        try CloudTurnStop.Request(requestId: NativeID(stopRequestID), agentPrincipal: NativeID(agentPrincipal),
                                  roomId: MatrixRoomID(stopRoomID), eventId: MatrixEventID(stopEventID))
    }

    private func stopReply(_ state: String, eventID: String? = nil) -> Data {
        Data("""
        {"agentPrincipal":"\(agentPrincipal)","target":{"kind":"turn","roomId":"\(stopRoomID)",\
        "eventId":"\(eventID ?? stopEventID)"},"state":"\(state)","stoppedAt":1790672700000}
        """.utf8)
    }

    private func stopAgent(answering: Any? = "cloud", status: String = "active",
                           matrixUser: Bool = true, runtime: String? = "hermes") throws -> AgentsResponse.Agent {
        var record = agentRecord(matrixUser: matrixUser)
        if !matrixUser { record["matrixUser"] = NSNull() }
        record["answering"] = answering
        record["status"] = status
        record["runtime"] = runtime
        return try NativeAPI.decode(AgentsResponse.Agent.self,
                                    from: JSONSerialization.data(withJSONObject: record))
    }

    func testCloudStopExactPOSTUsesBearerAndNoCookies() async throws {
        let expected = try stopRequest().body()
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/cloud/stop")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(self.body(of: request), expected)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stop-domain-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
            return .json(self.stopReply("stopped"))
        }
        let result = try await client(TestAuthorization(first: "stop-domain-token")).cloudStop(stopRequest())
        XCTAssertEqual(result.state, .stopped)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testCloudStopKeepsRequestIDAndBodyAcrossSingle401Refresh() async throws {
        let authorization = TestAuthorization(first: "stop-old-token", refreshed: "stop-new-token")
        NativeDomainProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer stop-old-token" {
                return .init(status: 401, chunks: [Data(#"{"error":"matrix_401"}"#.utf8)])
            }
            return .json(self.stopReply("stop_requested"))
        }
        let result = try await client(authorization).cloudStop(stopRequest())
        XCTAssertEqual(result.state, .stopRequested)
        XCTAssertEqual(authorization.refreshCalls, 1)
        let sent = NativeDomainProtocol.state.requests
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(body(of: sent[0]), try stopRequest().body())
        XCTAssertEqual(body(of: sent[0]), body(of: sent[1]))
        XCTAssertEqual(sent[1].value(forHTTPHeaderField: "Authorization"), "Bearer stop-new-token")
    }

    func testCloudStopEnforces4096RequestAnd262144ResponseBudgets() async throws {
        let value = client(TestAuthorization(first: "stop-budget-token"))
        // Both IDs fit their contract, but JSON escaping takes the body over
        // the native write budget. No bearer request may leave the client.
        let escaped = String(repeating: "\"", count: 1_023)
        let tooLarge = try CloudTurnStop.Request(
            requestId: NativeID(stopRequestID), agentPrincipal: NativeID(agentPrincipal),
            roomId: MatrixRoomID("!" + escaped), eventId: MatrixEventID("$" + escaped)
        )
        XCTAssertGreaterThan(try tooLarge.body().count, 4_096)
        do { _ = try await value.cloudStop(tooLarge); XCTFail("Oversized stop sent") }
        catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .invalidRequest) }
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)

        let maximumIDs = try CloudTurnStop.Request(
            requestId: NativeID(stopRequestID), agentPrincipal: NativeID(agentPrincipal),
            roomId: MatrixRoomID("!" + String(repeating: "r", count: 1_023)),
            eventId: MatrixEventID("$" + String(repeating: "e", count: 1_023))
        )
        NativeDomainProtocol.state.handler = { _ in .json(Data("{}".utf8)) }
        do { _ = try await value.cloudStop(maximumIDs); XCTFail("Uncorrelated reply accepted") }
        catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .invalidResponse) }
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1, "Maximum ordinary IDs fit the request budget")

        let valid = stopReply("completed")
        let atBudget = valid + Data(repeating: 32, count: 262_144 - valid.count)
        NativeDomainProtocol.state.handler = { _ in .json(atBudget) }
        let accepted = try await value.cloudStop(stopRequest())
        XCTAssertEqual(accepted.state, .completed)
        for reply in [
            NativeDomainProtocol.Reply(headers: ["Content-Type": "application/json", "Content-Length": "262145"]),
            .init(chunks: [atBudget, Data([32])]),
        ] {
            NativeDomainProtocol.state.handler = { _ in reply }
            do { _ = try await value.cloudStop(stopRequest()); XCTFail("Oversized response accepted") }
            catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .responseTooLarge) }
        }
    }

    func testCloudStopUsesClosedErrorsAndStrictCorrelatedReplies() async throws {
        let authorization = TestAuthorization(first: "stop-refusal-token")
        let value = client(authorization)
        for (status, code) in [(403, "matrix_403"), (404, "matrix_404"), (503, "matrix_503")] {
            NativeDomainProtocol.state.handler = { _ in
                .init(status: status, chunks: [Data("{\"error\":\"\(code)\"}".utf8)])
            }
            do { _ = try await value.cloudStop(stopRequest()); XCTFail("Refusal accepted") }
            catch let failure as NativeDomainClientFailure {
                guard case let .http(http) = failure else { return XCTFail("Expected closed HTTP failure") }
                XCTAssertEqual(http.response.error.rawValue, code)
            }
        }
        XCTAssertEqual(authorization.refreshCalls, 0, "Only unauthenticated may trigger a refresh")
        for reply in [
            NativeDomainProtocol.Reply(status: 403, chunks: [Data(#"{"error":"not_admitted"}"#.utf8)]),
            .json(stopReply("stopped", eventID: "$another-turn")),
            .json(stopReply("stopping")),
            .json(Data("{}".utf8)),
            .init(headers: ["Content-Type": "text/html"], chunks: [Data("<html>".utf8)]),
        ] {
            NativeDomainProtocol.state.handler = { _ in reply }
            do { _ = try await value.cloudStop(stopRequest()); XCTFail("Unconfirmed response accepted") }
            catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .invalidResponse) }
        }
        NativeDomainProtocol.state.handler = { _ in
            .init(redirect: URL(string: "https://foreign.invalid/stop")!)
        }
        do { _ = try await value.cloudStop(stopRequest()); XCTFail("Redirect followed") }
        catch let failure as NativeDomainClientFailure { XCTAssertEqual(failure, .redirectRefused) }
        XCTAssertTrue(NativeDomainProtocol.state.requests.allSatisfy { $0.url?.host == "api.atumplatform.com" })
    }

    func testLiveStopRouteOnlyExistsForAnActiveCloudRoomWithDomainAccess() throws {
        let cloud = try stopAgent()
        let route = CloudAssistantTurnStop(agent: cloud, roomID: stopRoomID, routeAvailable: true)
        XCTAssertEqual(route?.agentPrincipal, cloud.principal)
        XCTAssertEqual(route?.roomID.rawValue, stopRoomID)
        let answeringModes: [Any?] = ["local", "future_destination", nil, NSNull(), 42]
        for answering in answeringModes {
            XCTAssertNil(CloudAssistantTurnStop(agent: try stopAgent(answering: answering),
                                                roomID: stopRoomID, routeAvailable: true))
        }
        XCTAssertNil(CloudAssistantTurnStop(agent: nil, roomID: stopRoomID, routeAvailable: true))
        XCTAssertNil(CloudAssistantTurnStop(agent: cloud, roomID: stopRoomID, routeAvailable: false))
        XCTAssertNil(CloudAssistantTurnStop(agent: cloud, roomID: "invalid", routeAvailable: true))
        XCTAssertNil(CloudAssistantTurnStop(agent: try stopAgent(status: "retired"),
                                            roomID: stopRoomID, routeAvailable: true))
        XCTAssertNil(CloudAssistantTurnStop(agent: try stopAgent(matrixUser: false),
                                            roomID: stopRoomID, routeAvailable: true))
    }

    func testLiveStopBridgeDrivesStoppedRequestedAndCompletedPhases() async throws {
        let route = try XCTUnwrap(CloudAssistantTurnStop(agent: stopAgent(), roomID: stopRoomID,
                                                        routeAvailable: true))
        let value = client(TestAuthorization(first: "stop-live-token"))
        for (reply, phase) in [("stopped", AssistantTurnStop.Phase.stopped),
                               ("stop_requested", .stopping), ("completed", .finishing)] {
            NativeDomainProtocol.state.handler = { _ in .json(self.stopReply(reply)) }
            var state = AssistantTurnStop()
            state.observe(.init(unanswered: stopEventID, working: true))
            let intent = try XCTUnwrap(state.beginStop(newRequestID: stopRequestID))
            XCTAssertEqual(state.phase, .stopping)
            state.resolve(await route.stop(intent, using: value), for: intent)
            XCTAssertEqual(state.phase, phase)
            if reply == "stop_requested" {
                XCTAssertNil(state.beginStop(newRequestID: UUID().uuidString.lowercased()))
                state.observe(.idle)
                XCTAssertEqual(state.phase, .idle, "The room, not stop_requested, confirms the end")
            }
        }
    }

    func testLiveStopBridgeFailuresRemainHonestAndRetryTheSameRequest() async throws {
        let route = try XCTUnwrap(CloudAssistantTurnStop(agent: stopAgent(), roomID: stopRoomID,
                                                        routeAvailable: true))
        let value = client(TestAuthorization(first: "stop-live-token"))
        // Native forbidden/not-admitted, gate off, missing route, transport
        // loss and an unrelated 200 all leave the running turn unconfirmed.
        for reply in [
            NativeDomainProtocol.Reply(status: 403, chunks: [Data(#"{"error":"matrix_403","details":{"reason":"not_admitted"}}"#.utf8)]),
            .init(status: 503, chunks: [Data(#"{"error":"matrix_503","details":{"reason":"cloud_disabled"}}"#.utf8)]),
            .init(status: 404, chunks: [Data(#"{"error":"matrix_404"}"#.utf8)]),
            .init(error: URLError(.notConnectedToInternet)),
            .json(stopReply("stopped", eventID: "$another-turn")),
        ] {
            NativeDomainProtocol.state.reset()
            NativeDomainProtocol.state.handler = { _ in reply }
            var state = AssistantTurnStop()
            state.observe(.init(unanswered: stopEventID, working: true))
            let first = try XCTUnwrap(state.beginStop(newRequestID: stopRequestID))
            var unavailable = false
            state.resolve(await route.stop(first, using: value, onRouteUnavailable: { target in
                XCTAssertEqual(target, first.target)
                unavailable = true
            }),
                          for: first)
            XCTAssertEqual(state.phase, .failed)
            XCTAssertTrue(state.offersStop)
            XCTAssertTrue(state.isWorking)
            XCTAssertEqual(unavailable, [403, 404, 503].contains(reply.status))
            // The live host withdraws a known unavailable action until facts
            // refresh; after refresh (or transient failure) the same turn may
            // retry, always with its retained request ID.
            if unavailable {
                XCTAssertNil(CloudAssistantTurnStop(agent: try stopAgent(), roomID: stopRoomID,
                                                    routeAvailable: false))
            }
            let retry = try XCTUnwrap(state.beginStop(newRequestID: UUID().uuidString.lowercased()))
            XCTAssertEqual(retry, first)
            NativeDomainProtocol.state.handler = { _ in .json(self.stopReply("stopped")) }
            state.resolve(await route.stop(retry, using: value), for: retry)
            XCTAssertEqual(state.phase, .stopped)
            let requests = NativeDomainProtocol.state.requests
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(body(of: requests[0]), body(of: requests[1]))
        }
    }
}

// MARK: Native Store admission (no payment or desktop execution routes)
extension NativeDomainClientTests {
    private func storePack(_ name: String) throws -> Data {
        let base = try XCTUnwrap(Bundle.module.url(forResource: "store-v1.1", withExtension: nil))
        return try Data(contentsOf: base.appendingPathComponent(name + ".json"))
    }

    func testStoreAcquisitionSendsExactIntentHeaderAndReplays401WithSameID() async throws {
        let item = try StoreWire.decode(StoreCatalogResponse.self, from: storePack("catalog-pet")).items[0]
        let attempt = try StorePurchaseAttempt(item: item, assistantID: nil,
            idempotencyKey: NativeID("10000000-0000-4000-8000-000000000004"))
        let result = try storePack("result-completed")
        NativeDomainProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer first" {
                return .init(status: 401, chunks: [Data("{\"error\":\"matrix_401\"}".utf8)])
            }
            return .json(result)
        }
        let value = try await client(TestAuthorization(first: "first", refreshed: "second")).acquireStoreItem(attempt)
        guard case .purchased = value else { return XCTFail("expected acquisition") }
        let requests = NativeDomainProtocol.state.requests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/store/purchases")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Store-Capabilities"), "store.ownership.1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), attempt.idempotencyKey.rawValue)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Atum-Desktop-Version"))
            let data = try XCTUnwrap(body(of: request))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["offerId", "offerVersion", "idempotencyKey"])
            XCTAssertEqual(data, try attempt.body)
        }
    }

    func testStoreReadsAndCancellationUseOnlyAdmittedPaths() async throws {
        let inventory = try storePack("entitlements-agent")
        let history = try storePack("purchases-completed")
        let cancel = try storePack("cancel-agent")
        NativeDomainProtocol.state.handler = { request in
            if request.url!.path.hasSuffix("/cancel") { return .json(cancel) }
            return .json(request.url!.path.hasSuffix("/entitlements") ? inventory : history)
        }
        let api = client(TestAuthorization(first: "token"))
        let owned = try await api.storeEntitlements()
        XCTAssertEqual(owned.entitlements.count, 1)
        _ = try await api.storePurchases()
        let answer = try await api.cancelStoreSubscription(owned.entitlements[0].id)
        XCTAssertEqual(answer.subscription?.state, .cancelled)
        let requests = NativeDomainProtocol.state.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "POST"])
        XCTAssertEqual(try body(of: XCTUnwrap(requests.last)), Data("{}".utf8))
        for request in requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Store-Capabilities"), "store.ownership.1")
        }
    }

    func testStoreDispatchGateCanBlockTheFirstSendAndThe401Replay() async throws {
        let item = try StoreWire.decode(StoreCatalogResponse.self, from: storePack("catalog-pet")).items[0]
        let attempt = try StorePurchaseAttempt(item: item, assistantID: nil,
            idempotencyKey: NativeID("10000000-0000-4000-8000-000000000004"))
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 401, chunks: [Data("{\"error\":\"matrix_401\"}".utf8)])
        }
        let api = client(TestAuthorization(first: "first", refreshed: "second"))
        do {
            _ = try await api.acquireStoreItem(attempt, dispatchGate: { false })
            XCTFail("revocation should block the first send")
        } catch is NativeDispatchBlocked {}
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)

        var checks = 0
        do {
            _ = try await api.acquireStoreItem(attempt, dispatchGate: {
                checks += 1
                return checks == 1
            })
            XCTFail("revocation should block the replay")
        } catch is NativeDispatchBlocked {}
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testStoreMismatchAndProtectedMetadataFailClosed() async throws {
        let item = try StoreWire.decode(StoreCatalogResponse.self, from: storePack("catalog-pet")).items[0]
        let attempt = try StorePurchaseAttempt(item: item, assistantID: nil,
            idempotencyKey: NativeID("10000000-0000-4000-8000-999999999999"))
        let response = try storePack("result-completed")
        NativeDomainProtocol.state.handler = { _ in .json(response) }
        do {
            _ = try await client(TestAuthorization(first: "token")).acquireStoreItem(attempt)
            XCTFail("a different operation cannot complete this intent")
        } catch {}
        var catalog = try JSONSerialization.jsonObject(with: storePack("catalog-pet")) as! [String: Any]
        catalog["future"] = ["protectedBody": "synthetic-protected-text"]
        let poisoned = try JSONSerialization.data(withJSONObject: catalog)
        NativeDomainProtocol.state.handler = { _ in .json(poisoned) }
        do {
            _ = try await client(TestAuthorization(first: "token")).storeCatalog()
            XCTFail("protected metadata must not reach UI")
        } catch {}
    }
}

// MARK: AS-3/AS-4/AS-5: aliases and retire

extension NativeDomainClientTests {
    func testRetireIsABodilessDeleteOnTheAgentAlone() async throws {
        let assistantID = try NativeID(agentID)
        let value = client(TestAuthorization(first: "retire-token"))
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents/\(self.agentID)")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(self.body(of: request) ?? Data(), Data())
            return .json(Data(#"{"id":"\#(self.agentID)","status":"retired","sessionCleanup":"complete"}"#.utf8))
        }
        let retired = try await value.retireAgent(assistantID: assistantID)
        XCTAssertEqual(retired.id, assistantID)
        XCTAssertEqual(retired.sessionCleanup, .complete)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testRetireRefusesAnAnswerForAnotherAssistant() async throws {
        let value = client(TestAuthorization(first: "retire-token"))
        NativeDomainProtocol.state.handler = { _ in
            .json(Data(#"{"id":"00000000-0000-4000-8000-000000000001","status":"retired","sessionCleanup":"pending"}"#.utf8))
        }
        do {
            _ = try await value.retireAgent(assistantID: try NativeID(agentID))
            XCTFail("Another assistant's retirement must not read as this one's")
        } catch let failure as NativeDomainClientFailure {
            XCTAssertEqual(failure, .invalidResponse)
        }
    }

    func testAliasCallsUseTheirOwnRoutesAndShapes() async throws {
        let assistantID = try NativeID(agentID)
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            switch request.url?.path {
            case "/api/matrix/v1/aliases/check":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(components.queryItems, [URLQueryItem(name: "handle", value: "lan_bot"),
                                                       URLQueryItem(name: "assistantId", value: self.agentID)])
                return .json(Data(#"{"handle":"lan_bot","available":false,"code":"alias_unavailable"}"#.utf8))
            case "/api/matrix/v1/aliases/current":
                XCTAssertEqual(components.queryItems, [URLQueryItem(name: "assistantId", value: self.agentID)])
                return .json(Data("null".utf8))
            case "/api/matrix/v1/aliases/claim":
                XCTAssertEqual(request.httpMethod, "POST")
                let sent = try! JSONSerialization.jsonObject(with: self.body(of: request)!) as! [String: String]
                XCTAssertEqual(Set(sent.keys), ["handle", "requestId", "assistantId"])
                XCTAssertEqual(sent["handle"], "lan10_bot")
                return .json(Data(#"{"handle":"lan10_bot","state":"assigned","principal":"\#(self.agentID)","generation":1}"#.utf8))
            case "/api/matrix/v1/aliases/rename":
                let sent = try! JSONSerialization.jsonObject(with: self.body(of: request)!) as! [String: String]
                XCTAssertEqual(sent["from"], "lan10_bot")
                return .json(Data(#"{"handle":"lan_ai_bot","state":"assigned","principal":"\#(self.agentID)","generation":2,"previous":"lan10_bot"}"#.utf8))
            default:
                XCTFail("Unexpected path \(request.url?.path ?? "")")
                return .init(status: 404)
            }
        }
        let check = try await value.aliasCheck(handle: try NativeHandle("lan_bot"), assistantID: assistantID)
        XCTAssertFalse(check.available)
        XCTAssertEqual(check.code, .unavailable)
        let current = try await value.aliasCurrent(assistantID: assistantID)
        XCTAssertEqual(current, .none)
        let requestID = try NativeID("00000000-0000-4000-8000-0000000000c1")
        let claimed = try await value.aliasClaim(AgentAliasClaimRequest(
            handle: try NativeHandle("lan10_bot"), requestId: requestID, assistantId: assistantID))
        XCTAssertEqual(claimed.handle.rawValue, "lan10_bot")
        let renamed = try await value.aliasRename(try AgentAliasRenameRequest(
            handle: try NativeHandle("lan_ai_bot"), from: try NativeHandle("lan10_bot"),
            requestId: requestID, assistantId: assistantID))
        XCTAssertEqual(renamed.previous?.rawValue, "lan10_bot")
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 4)
    }

    func testOwnerAliasCurrentUsesBareAuthenticatedGET() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/aliases/current")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alias-token")
            XCTAssertNil(self.body(of: request))
            return .json(Data(#"{"handle":"owner_handle","generation":1}"#.utf8))
        }
        let result = try await value.aliasCurrent()
        XCTAssertEqual(result, .assigned(handle: try NativeHandle("owner_handle"), generation: 1))
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1)
    }

    func testOwnerAliasCurrentNullAndFailure() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { _ in .json(Data("null".utf8)) }
        let result = try await value.aliasCurrent()
        XCTAssertEqual(result, .none)
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 503, chunks: [Data(#"{"error":"matrix_503"}"#.utf8)])
        }
        do {
            _ = try await value.aliasCurrent()
            XCTFail("expected failure")
        } catch { XCTAssertEqual(AgentAliasRefusal.from(error), .unavailable) }
    }

    func testAdditiveHandleReadsKeepAuthenticationFailureQuiet() async throws {
        var notifications = 0
        let value = NativeDomainClient(testAuthorization: { _ in "alias-token" },
            protocolClasses: [NativeDomainProtocol.self], onAuthenticationFailure: { _ in notifications += 1 })
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 401, chunks: [Data(#"{"error":"matrix_401"}"#.utf8)])
        }
        do {
            _ = try await value.aliasCurrent()
            XCTFail("expected authentication refusal")
        } catch { XCTAssertEqual(AgentAliasRefusal.from(error), .authentication) }
        do {
            _ = try await value.aliasContacts(AliasContactsRequest(matrixUsers: ["@person:example.test"]))
            XCTFail("expected authentication refusal")
        } catch { XCTAssertEqual(AgentAliasRefusal.from(error), .authentication) }
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 4)

        let unavailable = NativeDomainClient(testAuthorization: { _ in
            throw NativeDomainClientFailure.authenticationRefused
        }, protocolClasses: [NativeDomainProtocol.self],
            onAuthenticationFailure: { _ in notifications += 1 })
        do {
            _ = try await unavailable.aliasCurrent()
            XCTFail("expected authorization failure")
        } catch { XCTAssertEqual(error as? NativeDomainClientFailure, .authenticationRefused) }
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 4)
    }

    func testAliasContactsUsesVersionedPOSTAndChecksIdentityOrder() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        let user = "@person:example.test"
        let input = try AliasContactsRequest(matrixUsers: [user])
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/aliases/contacts")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alias-token")
            let body = try! JSONSerialization.jsonObject(with: self.body(of: request)!) as! [String: Any]
            XCTAssertEqual(Set(body.keys), ["matrixUsers", "schemaVersion"])
            XCTAssertEqual(body["matrixUsers"] as? [String], [user])
            XCTAssertEqual(body["schemaVersion"] as? Int, 2)
            return .json(Data(#"{"contacts":[{"matrixUser":"@person:example.test","handle":"person_handle","status":"resolved","generation":1}],"schemaVersion":2,"revision":3}"#.utf8))
        }
        let result = try await value.aliasContacts(input)
        XCTAssertEqual(result.revision, 3)
        XCTAssertEqual(result.contacts.first?.handle?.rawValue, "person_handle")
        NativeDomainProtocol.state.handler = { _ in
            .json(Data(#"{"contacts":[{"matrixUser":"@other:example.test","handle":null,"status":"unknown","generation":null}],"schemaVersion":2,"revision":3}"#.utf8))
        }
        do {
            _ = try await value.aliasContacts(input)
            XCTFail("expected identity mismatch")
        } catch { XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse) }
    }

    func testAliasContactsLegacyOmitsVersionAndRejectsUnnegotiatedAnswer() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { request in
            let body = try! JSONSerialization.jsonObject(with: self.body(of: request)!) as! [String: Any]
            XCTAssertEqual(Set(body.keys), ["matrixUsers"])
            return .json(Data(#"{"contacts":[{"matrixUser":"@person:example.test","handle":null}]}"#.utf8))
        }
        let result = try await value.aliasContacts(AliasContactsRequest(matrixUsers: ["@person:example.test"], versioned: false))
        XCTAssertNil(result.contacts.first?.handle)
        XCTAssertNil(result.revision)
        NativeDomainProtocol.state.handler = { _ in
            .json(Data(#"{"contacts":[{"matrixUser":"@person:example.test","handle":null}]}"#.utf8))
        }
        do {
            _ = try await value.aliasContacts(AliasContactsRequest(matrixUsers: ["@person:example.test"]))
            XCTFail("expected schema mismatch")
        } catch { XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse) }
    }

    func testClaimsClosedIsItsOwnRefusal() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 403, chunks: [Data(#"{"error":"matrix_403","details":{"reason":"alias_claims_closed"}}"#.utf8)])
        }
        do {
            _ = try await value.aliasClaim(AgentAliasClaimRequest(
                handle: try NativeHandle("lan_bot"), requestId: try NativeID("00000000-0000-4000-8000-0000000000c2"),
                assistantId: try NativeID(agentID)))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(AgentAliasRefusal.from(error), .closed)
        }
    }
}

// MARK: The person's own public handle (spec/public-handles/v1)

extension NativeDomainClientTests {
    func testPersonHandleCallsNameNoAssistantOwnerOrTarget() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        let owner = try NativeID("00000000-0000-4000-8000-0000000000d1")
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer alias-token")
            switch request.url?.path {
            case "/api/matrix/v1/aliases/check":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.query, "handle=lan_nguyen")
                XCTAssertNil(self.body(of: request))
                return .json(Data(#"{"handle":"lan_nguyen","available":true,"code":null}"#.utf8))
            case "/api/matrix/v1/aliases/claim":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.url?.query)
                let sent = try! JSONSerialization.jsonObject(with: self.body(of: request)!) as! [String: String]
                XCTAssertEqual(sent, ["handle": "lan_nguyen", "requestId": "00000000-0000-4000-8000-0000000000d2"])
                return .json(Data(#"{"handle":"lan_nguyen","state":"assigned","principal":"\#(owner.rawValue)","generation":1}"#.utf8))
            case "/api/matrix/v1/aliases/rename":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.url?.query)
                let sent = try! JSONSerialization.jsonObject(with: self.body(of: request)!) as! [String: String]
                XCTAssertEqual(sent, ["handle": "lan_ng", "from": "lan_nguyen",
                                      "requestId": "00000000-0000-4000-8000-0000000000d3"])
                return .json(Data(#"{"handle":"lan_ng","state":"assigned","principal":"\#(owner.rawValue)","generation":2,"previous":"lan_nguyen"}"#.utf8))
            default:
                XCTFail("Unexpected path \(request.url?.path ?? "")")
                return .init(status: 404)
            }
        }
        let check = try await value.aliasCheck(handle: try NativeHandle("lan_nguyen"))
        XCTAssertTrue(check.available)
        let claimed = try await value.aliasClaim(PersonAliasClaimRequest(
            handle: try NativeHandle("lan_nguyen"), requestId: try NativeID("00000000-0000-4000-8000-0000000000d2")))
        XCTAssertEqual(claimed.handle.rawValue, "lan_nguyen")
        XCTAssertNil(claimed.previous)
        let renamed = try await value.aliasRename(try PersonAliasRenameRequest(
            handle: try NativeHandle("lan_ng"), from: try NativeHandle("lan_nguyen"),
            requestId: try NativeID("00000000-0000-4000-8000-0000000000d3")))
        XCTAssertEqual(renamed.previous?.rawValue, "lan_nguyen")
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 3)
    }

    func testPersonRenameRejectsAnAnswerForAnotherChange() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { _ in
            .json(Data(#"{"handle":"lan_ng","state":"assigned","principal":"00000000-0000-4000-8000-0000000000d1","generation":2,"previous":"someone_else"}"#.utf8))
        }
        do {
            _ = try await value.aliasRename(try PersonAliasRenameRequest(
                handle: try NativeHandle("lan_ng"), from: try NativeHandle("lan_nguyen"),
                requestId: try NativeID("00000000-0000-4000-8000-0000000000d4")))
            XCTFail("expected a mismatch")
        } catch { XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse) }
    }

    func testPersonRenameTooSoonCarriesItsWaitButACheckBudgetDoesNot() async throws {
        let value = client(TestAuthorization(first: "alias-token"))
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 429, headers: ["Content-Type": "application/json", "Retry-After": "86400"],
                  chunks: [Data(#"{"error":"matrix_429","details":{"reason":"alias_rename_too_soon"}}"#.utf8)])
        }
        do {
            _ = try await value.aliasRename(try PersonAliasRenameRequest(
                handle: try NativeHandle("lan_ng"), from: try NativeHandle("lan_nguyen"),
                requestId: try NativeID("00000000-0000-4000-8000-0000000000d5")))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(AgentAliasRefusal.renameWait(error), 86_400)
            XCTAssertEqual(AgentAliasRefusal.from(error), .limit(retryAfterSeconds: 86_400))
        }
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 429, headers: ["Content-Type": "application/json", "Retry-After": "120"],
                  chunks: [Data(#"{"error":"matrix_429"}"#.utf8)])
        }
        do {
            _ = try await value.aliasCheck(handle: try NativeHandle("lan_ng"))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertNil(AgentAliasRefusal.renameWait(error))
            XCTAssertEqual(AgentAliasRefusal.from(error), .limit(retryAfterSeconds: 120))
        }
    }
}

// MARK: Open listing hire (desktop PR #100, platform 0535)

extension NativeDomainClientTests {
    private static let researcherRow = #"""
    {"listingId":"open/agents/researcher","displayName":"Researcher",
     "title":{"en":"Researcher","vi":"Nhà nghiên cứu"},
     "summary":{"en":"Finds and checks sources.","vi":"Tìm và kiểm tra nguồn."},
     "glyph":"🔎","accent":"#4b6bfb","visibility":"open","revision":1,
     "skills":["trend-researcher","atum-weekly-digest"],
     "seatPriceProtons":60000,"hireRequired":true}
    """#

    func testOpenCatalogReadsTheOneFixedQueryAndDropsRowsItCannotShow() async throws {
        let value = client(TestAuthorization(first: "hire-token"))
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents")
            XCTAssertEqual(request.url?.query, "catalog=open")
            XCTAssertNil(self.body(of: request))
            return .json(Data(("[" + Self.researcherRow + #"""
            ,{"listingId":"","displayName":"Broken","seatPriceProtons":1,"hireRequired":false}
            ,{"listingId":"open/agents/x","displayName":"No price","hireRequired":false}
            ,{"listingId":"open/agents/y","displayName":"Plain","title":"Plain title","skills":null,
              "seatPriceProtons":0,"hireRequired":false}]
            """#).utf8))
        }
        let listings = try await value.openAgentListings()
        XCTAssertEqual(listings.map(\.listingID), ["open/agents/researcher", "open/agents/y"])
        let researcher = try XCTUnwrap(listings.first)
        XCTAssertEqual(researcher.title(locale: "vi"), "Nhà nghiên cứu")
        XCTAssertEqual(researcher.title(locale: "ja"), "Researcher")
        XCTAssertEqual(researcher.summary(locale: "en"), "Finds and checks sources.")
        XCTAssertEqual(researcher.glyph, "🔎")
        XCTAssertEqual(researcher.seatPriceProtons, 60_000)
        XCTAssertTrue(researcher.hireRequired)
        XCTAssertEqual(listings[1].title(locale: "vi"), "Plain title")
        XCTAssertEqual(listings[1].skills, [])
    }

    func testOpenCatalogThatIsNotAListIsAnEmptyShelf() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(Data(#"{"rows":[]}"#.utf8)) }
        let listings = try await client(TestAuthorization(first: "hire-token")).openAgentListings()
        XCTAssertEqual(listings, [])
    }

    func testPlainCreateBodyIsUnchangedAndAHireCarriesItsListing() throws {
        let id = try NativeID("00000000-0000-4000-8000-c9ead89f3604")
        let plain = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(AgentCreateRequest(requestId: id, displayName: "Alfred"))) as? [String: Any]
        XCTAssertEqual(Set(try XCTUnwrap(plain).keys), ["requestId", "displayName"])

        let free = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            AgentCreateRequest(requestId: id, displayName: "Researcher", listingId: "open/agents/researcher")))
            as? [String: Any]
        XCTAssertEqual(Set(try XCTUnwrap(free).keys), ["requestId", "displayName", "listingId"])

        let confirmed = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            AgentCreateRequest(requestId: id, displayName: "Researcher 2", listingId: "open/agents/researcher",
                               hireConfirmed: true, disclosureVersion: 3))) as? [String: Any]
        XCTAssertEqual(confirmed?["hireConfirmed"] as? Bool, true)
        XCTAssertEqual(confirmed?["disclosureVersion"] as? Int, 3)
        XCTAssertEqual(confirmed?["listingId"] as? String, "open/agents/researcher")

        XCTAssertThrowsError(try AgentCreateRequest(requestId: id, displayName: "R", listingId: ""))
        XCTAssertThrowsError(try AgentCreateRequest(requestId: id, displayName: "R",
                                                    listingId: String(repeating: "x", count: 129)))
    }

    func testListingHirePostsTheExistingCreateRoute() async throws {
        let value = client(TestAuthorization(first: "hire-token"))
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/agents")
            XCTAssertNil(request.url?.query)
            let body = try! XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(self.body(of: request))) as? [String: Any])
            XCTAssertEqual(body["listingId"] as? String, "open/agents/researcher")
            XCTAssertEqual(body["displayName"] as? String, "Researcher")
            XCTAssertNil(body["persona"])
            var record = self.agentRecord(matrixUser: true)
            record["cloud_placement"] = "placed"
            return .json(try! JSONSerialization.data(withJSONObject: record))
        }
        let created = try await value.createAgent(AgentCreateRequest(
            requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"), displayName: "Researcher",
            listingId: "open/agents/researcher"))
        XCTAssertEqual(created.id.rawValue, agentID)
    }

    /// Review finding 4: the hire's answer keeps `cloud_placement`, so a
    /// `capacity` seat isn't shown as an open chat. An unknown placement is
    /// absent, never a failed create (the seat is already charged).
    func testListingHireKeepsThePlatformsPlacement() async throws {
        func placed(_ placement: Any?) async throws -> AgentCreateResponse {
            var record = agentRecord(matrixUser: true)
            if let placement { record["cloud_placement"] = placement }
            let data = try JSONSerialization.data(withJSONObject: record)
            NativeDomainProtocol.state.handler = { _ in .json(data) }
            return try await client(TestAuthorization(first: "hire-token")).createAgentPlaced(AgentCreateRequest(
                requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"), displayName: "Researcher",
                listingId: "open/agents/researcher"))
        }
        let capacity = try await placed("capacity")
        XCTAssertEqual(capacity.placement, .capacity)
        XCTAssertEqual(capacity.agent.id.rawValue, agentID)
        let pendingTrust = try await placed("pending_trust")
        XCTAssertEqual(pendingTrust.placement, .pendingTrust)
        let placedNow = try await placed("placed")
        XCTAssertEqual(placedNow.placement, .placed)
        let unknown = try await placed("somewhere_new")
        XCTAssertNil(unknown.placement)
        let malformed = try await placed(7)
        XCTAssertNil(malformed.placement)
        let absent = try await placed(nil)
        XCTAssertNil(absent.placement)
    }

    func testHireRefusalsMapAsDesktopsDo() async throws {
        func refusal(_ status: Int, _ body: String) async -> OpenAgentHireRefusal {
            NativeDomainProtocol.state.handler = { _ in .init(status: status, chunks: [Data(body.utf8)]) }
            do {
                _ = try await client(TestAuthorization(first: "hire-token")).createAgent(AgentCreateRequest(
                    requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"), displayName: "Researcher",
                    listingId: "open/agents/researcher"))
                XCTFail("hire accepted")
                return .retry
            } catch {
                return OpenAgentHireRefusal.from(error)
            }
        }
        let required = await refusal(409, #"{"error":"matrix_409","details":{"reason":"hire_required","hire":{"price_protons":60000,"price_micro_protons":60000000000}}}"#)
        XCTAssertEqual(required, .hireRequired(priceProtons: 60_000))
        XCTAssertFalse(required.letsNameChange)
        let malformedPrice = await refusal(409, #"{"error":"matrix_409","details":{"reason":"hire_required","hire":{"price_protons":"lots"}}}"#)
        XCTAssertEqual(malformedPrice, .hireRequired(priceProtons: nil))
        let short = await refusal(409, #"{"error":"matrix_409","details":{"reason":"hire_insufficient_protons","hire":{"price_protons":60000}}}"#)
        XCTAssertEqual(short, .short)
        XCTAssertFalse(short.letsNameChange)
        let outage = await refusal(503, #"{"error":"matrix_503"}"#)
        XCTAssertEqual(outage, .retry)
        XCTAssertFalse(outage.letsNameChange)
        // A blocked dispatch sent nothing; the request is retried as stored.
        XCTAssertEqual(OpenAgentHireRefusal.from(NativeDispatchBlocked()), .retry)
    }

    /// Review r2 finding 3: the platform checks the name before it looks a
    /// request up (0192 `matrix_agent_create_begin`), so a 422 doesn't prove
    /// the UUID was never charged. No refusal lets a sent request go; only
    /// a name refusal lets the next try change the name, and a bare 400
    /// (`matrix_invalid`) is retried, not read as a name.
    func testNoRefusalLetsASentHireRequestGoAndOnlyANameRefusalRenames() async throws {
        func refusal(_ status: Int, _ body: String) async -> OpenAgentHireRefusal {
            NativeDomainProtocol.state.handler = { _ in .init(status: status, chunks: [Data(body.utf8)]) }
            do {
                _ = try await client(TestAuthorization(first: "hire-token")).createAgentPlaced(AgentCreateRequest(
                    requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"), displayName: "Researcher",
                    listingId: "open/agents/researcher"))
                XCTFail("hire accepted")
                return .retry
            } catch {
                return OpenAgentHireRefusal.from(error)
            }
        }
        let name = await refusal(422, #"{"error":"assistant_name_taken"}"#)
        XCTAssertEqual(name, .name)
        XCTAssertTrue(name.letsNameChange)
        let invalid = await refusal(400, #"{"error":"matrix_400"}"#)
        XCTAssertEqual(invalid, .retry, "a bare 400 after provisioning began reads as a name refusal")
        XCTAssertFalse(invalid.letsNameChange)
        let limit = await refusal(409, #"{"error":"matrix_409"}"#)
        XCTAssertEqual(limit, .limit)
        XCTAssertFalse(limit.letsNameChange)
        let account = await refusal(403, #"{"error":"matrix_403"}"#)
        XCTAssertEqual(account, .account)
        XCTAssertFalse(account.letsNameChange)
        let missing = await refusal(404, #"{"error":"matrix_404"}"#)
        XCTAssertEqual(missing, .account)
        XCTAssertFalse(missing.letsNameChange)
    }

    /// Review r2 finding 1: checkout can close (or the account change) while
    /// the token is read or force-refreshed. The gate is asked right before
    /// each send: closed before the first, nothing is sent; open for the
    /// first, which answers 401, and closed after the refresh, the resend
    /// never goes out. Open throughout, the 401 resend goes as before.
    func testAHireDispatchGateIsRecheckedBeforeEachSend() async throws {
        let request = try AgentCreateRequest(
            requestId: NativeID("00000000-0000-4000-8000-c9ead89f3604"), displayName: "Researcher",
            listingId: "open/agents/researcher", hireConfirmed: true)
        let created = try JSONSerialization.data(withJSONObject: agentRecord(matrixUser: true))
        NativeDomainProtocol.state.handler = { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer hire-old"
                ? .init(status: 401, chunks: [Data(#"{"error":"matrix_401"}"#.utf8)]) : .json(created)
        }

        var asked = 0
        do {
            _ = try await client(TestAuthorization(first: "hire-old", refreshed: "hire-new"))
                .createAgentPlaced(request, dispatchGate: { asked += 1; return false })
            XCTFail("a blocked hire was sent")
        } catch {
            XCTAssertEqual(error as? NativeDispatchBlocked, NativeDispatchBlocked())
        }
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty, "nothing goes out when the gate is closed")

        asked = 0
        let authorization = TestAuthorization(first: "hire-old", refreshed: "hire-new")
        do {
            _ = try await client(authorization)
                .createAgentPlaced(request, dispatchGate: { asked += 1; return asked == 1 })
            XCTFail("the resend went out after the gate closed")
        } catch {
            XCTAssertEqual(error as? NativeDispatchBlocked, NativeDispatchBlocked())
        }
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(authorization.refreshCalls, 1)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 1, "only the first send went out")

        NativeDomainProtocol.state.reset()
        NativeDomainProtocol.state.handler = { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer hire-old"
                ? .init(status: 401, chunks: [Data(#"{"error":"matrix_401"}"#.utf8)]) : .json(created)
        }
        asked = 0
        let placed = try await client(TestAuthorization(first: "hire-old", refreshed: "hire-new"))
            .createAgentPlaced(request, dispatchGate: { asked += 1; return true })
        XCTAssertEqual(placed.agent.id.rawValue, agentID)
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 2)
        let bodies = NativeDomainProtocol.state.requests.map { self.body(of: $0) }
        XCTAssertEqual(bodies[0], bodies[1], "the resend is the same request")
    }
}

// MARK: - W4-E3 the agent's desk on the Shell's host routes (desktop #51)

extension NativeDomainClientTests {
    private var deskAgent: NativeID { get throws { try NativeID("7c1e2d3f-4a5b-4c6d-8e7f-9a0b1c2d3e42") } }

    func testHostDeskFilesPostsDesktopsExactRequestToTheShell() async throws {
        let expected = try HostAgentDesk.deskBody(agent: deskAgent, read: .files(path: "home/reports"))
        XCTAssertEqual(String(decoding: expected, as: UTF8.self),
                       #"{"agent":"7c1e2d3f-4a5b-4c6d-8e7f-9a0b1c2d3e42","path":"home/reports","read":"files"}"#)
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/host/desk")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(self.body(of: request), expected)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer desk-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: HostAgentDesk.bridgeHeader), HostAgentDesk.bridgeVersion)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            return .json(Data(#"{"read":"files","root":"home","path":"reports","truncated":false,"rows":[{"name":"q3.md","kind":"file","size":10,"modifiedAt":1}]}"#.utf8))
        }
        let agent = try deskAgent
        let files = try await client(TestAuthorization(first: "desk-token")).hostDeskFiles(agent: agent, path: "home/reports")
        XCTAssertEqual(files.rows.map(\.name), ["q3.md"])
        XCTAssertEqual(files.deskPath, "home/reports")
    }

    func testHostDeskRefusesAListingForAnotherFolder() async throws {
        NativeDomainProtocol.state.handler = { _ in
            .json(Data(#"{"read":"files","root":"work","path":"","truncated":false,"rows":[]}"#.utf8))
        }
        let agent = try deskAgent
        do {
            _ = try await client(TestAuthorization(first: "t")).hostDeskFiles(agent: agent, path: nil)
            XCTFail("a listing of work answered a read of home")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }
    }

    func testHostAgentControlNamesStoppedBusyAndChanged() async throws {
        var status = 409
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/host/agent-control")
            XCTAssertEqual(self.body(of: request).map { String(decoding: $0, as: UTF8.self) },
                           #"{"action":"routine_off","agent":"7c1e2d3f-4a5b-4c6d-8e7f-9a0b1c2d3e42","job":"job-1"}"#)
            if status == 200 { return .json(Data(#"{"action":"routine_off","changed":1}"#.utf8)) }
            return .init(status: status, chunks: [Data(#"{"error":"conflict"}"#.utf8)])
        }
        let value = client(TestAuthorization(first: "t"))
        let agent = try deskAgent
        let control = HostAgentDesk.Control.routineOff(job: "job-1")
        let stopped = await value.hostAgentControl(agent: agent, control)
        XCTAssertEqual(stopped, .stopped)
        status = 429
        let busy = await value.hostAgentControl(agent: agent, control)
        XCTAssertEqual(busy, .busy)
        status = 200
        let changed = await value.hostAgentControl(agent: agent, control)
        XCTAssertEqual(changed, .changed(1))
    }

    func testHostAgentPauseDoesNotSendWhenTheAgentChangesDuringAuthorization() async throws {
        let agent = try deskAgent
        let replacement = try NativeID("01234567-89ab-4def-8123-456789abcdef")
        var currentAgent = agent
        let gate = AuthorizationGate()
        let client = NativeDomainClient(testAuthorization: { _ in
            await gate.token()
        }, protocolClasses: [NativeDomainProtocol.self])

        let pending = Task { await client.hostAgentControl(agent: agent, .pause, canSend: { currentAgent == agent }) }
        await gate.waitUntilStarted()
        currentAgent = replacement
        gate.release("desk-token")

        let outcome = await pending.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    func testHostAgentResumeDoesNotRetry401WhenTheAgentChangesDuringRefresh() async throws {
        let agent = try deskAgent
        let replacement = try NativeID("01234567-89ab-4def-8123-456789abcdef")
        var currentAgent = agent
        let gate = AuthorizationGate()
        NativeDomainProtocol.state.handler = { _ in .init(status: 401) }
        let client = NativeDomainClient(testAuthorization: { forceRefresh in
            if forceRefresh { return await gate.token() }
            return "first-desk-token"
        }, protocolClasses: [NativeDomainProtocol.self])

        let pending = Task { await client.hostAgentControl(agent: agent, .resume, canSend: { currentAgent == agent }) }
        await gate.waitUntilStarted()
        currentAgent = replacement
        gate.release("refreshed-desk-token")

        let outcome = await pending.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer first-desk-token"])
    }

    func testHostDeskScheduleAndFilesDoNotSendWhenTheContextIsStale() async throws {
        let agent = try deskAgent
        let client = client(TestAuthorization(first: "desk-token"))
        do {
            _ = try await client.hostDeskSchedule(agent: agent, canSend: { false })
            XCTFail("Stale context sent a schedule read")
        } catch NativeDomainClientFailure.cancelled {}
        do {
            _ = try await client.hostDeskFiles(agent: agent, path: nil, canSend: { false })
            XCTFail("Stale context sent a file read")
        } catch NativeDomainClientFailure.cancelled {}
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    func testHostDeskFilesNamesTheReadAdmissionBusy() async throws {
        // Platform migration 0471: a second files read within 10 s is 429, not a broken folder.
        NativeDomainProtocol.state.handler = { _ in .init(status: 429, chunks: [Data(#"{"error":"busy"}"#.utf8)]) }
        let agent = try deskAgent
        do {
            _ = try await client(TestAuthorization(first: "t")).hostDeskFiles(agent: agent, path: "home/reports")
            XCTFail("a busy read was a listing")
        } catch {
            XCTAssertEqual(error as? HostAgentDesk.ReadBusy, HostAgentDesk.ReadBusy())
        }
    }

    func testHostDeskAndControlCapTheirRepliesAtTheContractLimits() async throws {
        let agent = try deskAgent
        // The desk: 64 KiB, refused by the transport before decoding.
        NativeDomainProtocol.state.handler = { _ in
            .init(headers: ["Content-Type": "application/json", "Content-Length": "65537"])
        }
        do {
            _ = try await client(TestAuthorization(first: "t")).hostDeskSchedule(agent: agent)
            XCTFail("an oversized desk reply was read")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .responseTooLarge)
        }
        // The control: 4 KiB, even on a 429 that would otherwise read as busy.
        NativeDomainProtocol.state.handler = { _ in
            .init(status: 429, headers: ["Content-Type": "application/json", "Content-Length": "4097"])
        }
        let outcome = await client(TestAuthorization(first: "t")).hostAgentControl(agent: agent, .pause)
        XCTAssertEqual(outcome, .failed)
    }

    func testHostAgentControlRefusesAReplyForAnotherAction() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(Data(#"{"action":"resume","changed":1}"#.utf8)) }
        let agent = try deskAgent
        let outcome = await client(TestAuthorization(first: "t")).hostAgentControl(agent: agent, .pause)
        XCTAssertEqual(outcome, .failed)
    }
}

extension NativeDomainClientTests {
    func testScheduledStopRequiresTheRosterHermesCapabilityButManualStopStillWorks() async throws {
        let agent = try stopAgent(runtime: nil)
        let route = try XCTUnwrap(CloudAssistantTurnStop(agent: agent, roomID: stopRoomID, routeAvailable: true))
        XCTAssertFalse(route.supportsScheduledStop)
        let api = client(TestAuthorization(first: "stop-fixture-token"))
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "fixture-job", execution: "run-a"))
        let schedule = AssistantTurnStopIntent(target: .schedule(execution), requestID: "request")
        let refused = await route.stop(schedule, using: api)
        XCTAssertEqual(refused, .failed)
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)

        NativeDomainProtocol.state.handler = { _ in .json(self.stopReply("stopped")) }
        let manual = await route.stop(.init(eventID: stopEventID, requestID: stopRequestID), using: api)
        XCTAssertEqual(manual, .stopped)
        XCTAssertEqual(NativeDomainProtocol.state.requests.map { $0.url?.path }, ["/api/matrix/v1/cloud/stop"])
    }

    func testScheduledStopUsesAuthenticatedShellAndReplaysTheExactBodyOn401() async throws {
        let agent = try stopAgent()
        let route = try XCTUnwrap(CloudAssistantTurnStop(agent: agent, roomID: "!fixture:example.test",
                                                        routeAvailable: true))
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "fixture-job", execution: "run-a"))
        let input = try CloudScheduleStop.Request(agent: agent.principal, execution: execution)
        let expected = try input.body()
        let pending = Data("""
        {"ok":true,"requestId":"\(input.requestId.rawValue)","state":"pending","cancelled":false,"interrupted":false}
        """.utf8)
        NativeDomainProtocol.state.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/host/stop")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://api.atumplatform.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Host-Bridge-Contract"), "atum.s2.host-bridge/1.0.0")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(self.body(of: request), expected)
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer stop-old-token" {
                return .init(status: 401)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stop-new-token")
            return .json(pending)
        }
        let authorization = TestAuthorization(first: "stop-old-token", refreshed: "stop-new-token")
        let intent = AssistantTurnStopIntent(target: .schedule(execution), requestID: "composer-intent")
        let result = await route.stop(intent, using: client(authorization))
        XCTAssertEqual(result, .stopRequested)
        XCTAssertEqual(authorization.refreshCalls, 1)
        XCTAssertEqual(NativeDomainProtocol.state.requests.count, 2)

        NativeDomainProtocol.state.handler = { _ in .init(status: 403) }
        var refusedTarget: AssistantTurnStopIntent.Target?
        let refused = await route.stop(intent, using: client(TestAuthorization(first: "stop-new-token")),
                                       onRouteUnavailable: { refusedTarget = $0 })
        XCTAssertEqual(refused, .failed)
        XCTAssertEqual(refusedTarget, intent.target)
    }
}

extension NativeDomainClientTests {
    func testStopRefusalsOnlyDisableTheAttemptedSourceAcrossBothRoutes() async throws {
        let agent = try stopAgent()
        let route = try XCTUnwrap(CloudAssistantTurnStop(agent: agent, roomID: stopRoomID, routeAvailable: true))
        let api = client(TestAuthorization(first: "stop-fixture-token"))
        let manual = AssistantTurnStopIntent(eventID: stopEventID, requestID: stopRequestID)
        let laterManual = AssistantTurnStopIntent(eventID: "$later", requestID: stopRequestID)
        let firstExecution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "first"))
        let nextExecution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "next"))
        let scheduled = AssistantTurnStopIntent(target: .schedule(firstExecution), requestID: "first")
        let laterSchedule = AssistantTurnStopIntent(target: .schedule(nextExecution), requestID: "next")
        let nextID = try CloudScheduleStop.Request(agent: agent.principal, execution: nextExecution).requestId.rawValue

        NativeDomainProtocol.state.handler = { request in
            switch request.url?.path {
            case "/api/matrix/v1/cloud/stop":
                if String(decoding: self.body(of: request) ?? Data(), as: UTF8.self).contains("$later") {
                    return .json(self.stopReply("stopped", eventID: "$later"))
                }
                return .init(status: 403, chunks: [Data(#"{"error":"matrix_403","details":{"reason":"not_admitted"}}"#.utf8)])
            case "/api/host/stop":
                if String(decoding: self.body(of: request) ?? Data(), as: UTF8.self).contains(nextID) {
                    return .json(Data("""
                        {"ok":true,"requestId":"\(nextID)","state":"finished","cancelled":false,"interrupted":false}
                        """.utf8))
                }
                return .init(status: 403)
            default:
                XCTFail("unexpected Stop route")
                return .init(status: 404)
            }
        }
        var unavailable = Set<AssistantTurnStopIntent.Target>()
        for (intent, expected) in [(manual, AssistantTurnStopResult.failed), (scheduled, .failed),
                                   (manual, .failed), (scheduled, .failed),
                                   (laterManual, .stopped), (laterSchedule, .completed)] {
            let result = await route.stop(intent, using: api, unavailableTargets: unavailable,
                                          onRouteUnavailable: { unavailable.insert($0) })
            XCTAssertEqual(result, expected)
        }
        XCTAssertEqual(unavailable, [manual.target, scheduled.target])
        XCTAssertEqual(NativeDomainProtocol.state.requests.compactMap { $0.url?.path },
                       ["/api/matrix/v1/cloud/stop", "/api/host/stop", "/api/matrix/v1/cloud/stop", "/api/host/stop"])
    }
}

extension NativeDomainClientTests {
    /// Review r1: a transient 503 from the host Stop route is a refusal to
    /// show and retry, not a definitive denial. Only 403 and 404 withdraw
    /// the execution's Stop.
    func testScheduledStop503StaysRetryableAndOnlyDenialsWithdrawIt() async throws {
        let agent = try stopAgent()
        let route = try XCTUnwrap(CloudAssistantTurnStop(agent: agent, roomID: stopRoomID, routeAvailable: true))
        let api = client(TestAuthorization(first: "stop-fixture-token"))
        let execution = try XCTUnwrap(ChatScheduleExecution(job: "job", execution: "transient"))
        for (status, withdrawn) in [(503, false), (403, true), (404, true)] {
            NativeDomainProtocol.state.reset()
            NativeDomainProtocol.state.handler = { _ in .init(status: status) }
            var state = AssistantTurnStop()
            state.observe(.init(unanswered: nil, working: true, scheduled: execution))
            let intent = try XCTUnwrap(state.beginStop(newRequestID: "scheduled-\(status)"))
            var unavailable = Set<AssistantTurnStopIntent.Target>()
            let result = await route.stop(intent, using: api, unavailableTargets: unavailable,
                                          onRouteUnavailable: { unavailable.insert($0) })
            XCTAssertEqual(result, .failed, "\(status)")
            state.resolve(result, for: intent)
            XCTAssertEqual(state.notice, .refused, "\(status): the refused band")
            XCTAssertEqual(state.control, .stop(enabled: true), "\(status)")
            XCTAssertEqual(unavailable.contains(intent.target), withdrawn, "\(status)")
            // The retry reaches the route again only when nothing withdrew it.
            let retry = await route.stop(intent, using: api, unavailableTargets: unavailable)
            XCTAssertEqual(retry, .failed)
            XCTAssertEqual(NativeDomainProtocol.state.requests.count, withdrawn ? 1 : 2, "\(status)")
        }
    }
}

// MARK: Bot API 1.3 composer chips (`atum.chat-chips/1`)

extension NativeDomainClientTests {
    func testWorkspaceReadNegotiatesChatChipsAndDecodesStarterChips() async throws {
        NativeDomainProtocol.state.handler = { request in
            guard request.url?.path == "/api/matrix/v1/apps/sample-app/manifest" else { return .init(status: 500) }
            return .json(AppBotChatChipsTests.workspace(starterChips: AppBotChatChipsTests.conformanceStarters))
        }
        let workspace = try await client(TestAuthorization(first: "phone-domain-token")).appWorkspace(slug: "sample-app")
        XCTAssertEqual(workspace.starterChips.map(\.id), ["start_intro", "open_home"])
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-App-Chips-Profile"), "atum.chat-chips/1")
        XCTAssertEqual(request.value(forHTTPHeaderField: AppBotChatChipsContract.negotiationHeader),
                       AppBotChatChipsContract.profile)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-App-Panel-Profile"), "atum.app-panel/1")
    }

    func testChatChipsReadSendsOneEncodedRoomAndTheAppLanguage() async throws {
        NativeDomainProtocol.state.handler = { _ in .json(Data(AppBotChatChipsTests.conformanceRead.utf8)) }
        let api = client(TestAuthorization(first: "phone-domain-token"))
        let response = try await api.appBotChatChips(slug: "sample-app", roomID: "!a/b?c&d:example.test", locale: "en-US")
        XCTAssertEqual(response.chips.count, 3)
        let request = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.url?.path, "/api/matrix/v1/apps/sample-app/bot/chips")
        XCTAssertEqual(request.url?.query, "room_id=%21a%2Fb%3Fc%26d%3Aexample.test")
        let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items, [URLQueryItem(name: "room_id", value: "!a/b?c&d:example.test")])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en")
        XCTAssertNil(request.value(forHTTPHeaderField: "Atum-App-Chips-Profile"))

        _ = try await api.appBotChatChips(slug: "sample-app", roomID: AppBotChatChipsTests.room, locale: "vi")
        XCTAssertEqual(NativeDomainProtocol.state.requests.last?.value(forHTTPHeaderField: "Accept-Language"), "vi")
    }

    func testChatChipsRefuseANonRoomOrSlugBeforeAnyRequest() async {
        let api = client(TestAuthorization(first: "phone-domain-token"))
        for (slug, room) in [("sample-app", "#alias:example.test"), ("sample-app", ""), ("Bad Slug", AppBotChatChipsTests.room),
                             ("sample-app", "!x\u{0007}:example.test")] {
            do {
                _ = try await api.appBotChatChips(slug: slug, roomID: room, locale: "en")
                XCTFail("accepted \(slug) \(room)")
            } catch {}
        }
        XCTAssertTrue(NativeDomainProtocol.state.requests.isEmpty)
    }

    func testChatChipDismissPostsTheClosedBodyAndReadsAConflict() async throws {
        let replies = [
            NativeDomainProtocol.Reply.json(Data(#"{"profile":"atum.chat-chips/1","revision":3,"dismissed":true}"#.utf8)),
            NativeDomainProtocol.Reply(status: 409, chunks: [Data(#"{"error":"revision_mismatch","revision":6}"#.utf8)]),
        ]
        let counter = NSLock()
        nonisolated(unsafe) var index = 0
        NativeDomainProtocol.state.handler = { _ in counter.withLock { defer { index += 1 }; return replies[index] } }
        let api = client(TestAuthorization(first: "phone-domain-token"))
        let request = try AppBotChatChipsDismissRequest(roomID: AppBotChatChipsTests.room,
                                                        instanceID: "chip_a1b2c3d4e5f6g7h8i9j0k1", expectedRevision: 2)
        let first = try await api.dismissAppBotChatChip(slug: "sample-app", value: request)
        XCTAssertEqual(first, .dismissed(revision: 3))
        let second = try await api.dismissAppBotChatChip(slug: "sample-app", value: request)
        XCTAssertEqual(second, .revisionMismatch(revision: 6))
        let sent = try XCTUnwrap(NativeDomainProtocol.state.requests.first)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.url?.path, "/api/matrix/v1/apps/sample-app/bot/chips/dismiss")
        XCTAssertNil(sent.url?.query)
        XCTAssertNil(sent.value(forHTTPHeaderField: "Accept-Language"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(self.body(of: sent))) as? [String: Any])
        XCTAssertEqual(body as NSDictionary, ["room_id": AppBotChatChipsTests.room,
                                              "instance_id": "chip_a1b2c3d4e5f6g7h8i9j0k1",
                                              "expected_revision": 2] as NSDictionary)
    }

    func testChatChipsUnavailableIsAnError() async {
        NativeDomainProtocol.state.handler = { _ in .init(status: 503, chunks: [Data(#"{"error":"matrix_503"}"#.utf8)]) }
        let api = client(TestAuthorization(first: "phone-domain-token"))
        do {
            _ = try await api.appBotChatChips(slug: "sample-app", roomID: AppBotChatChipsTests.room, locale: "en")
            XCTFail("a 503 must not read as chips")
        } catch {}
    }
}
