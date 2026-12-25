import Foundation
import XCTest
@testable import AtumNativeAPI

/// P-4b: strict decode of the two read-only `atum.company-store/1` routes, the
/// page's visibility and order, the per-company, per-account store (scope and
/// race tests mirror Slice T), the client's fixed routes, and the locked copy.
@available(macOS 14.0, *)
final class CompanyMarketplaceTests: XCTestCase {
    private static let companyA = "0a0a0a0a-0000-4000-8000-00000000000a"
    private static let companyB = "0b0b0b0b-0000-4000-8000-00000000000b"

    override func tearDown() {
        MarketplaceURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Fixture helpers

    private static func fixtureDirectory() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "company-store-v1", withExtension: nil))
    }

    private func fixture() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.fixtureDirectory().appendingPathComponent("company-store-v1.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func fixtureData(_ key: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: XCTUnwrap(fixture()[key]))
    }

    private func catalogData(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try XCTUnwrap(fixture()["catalog"] as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// The catalog with one edit applied to its first item (`skill/summarize`).
    private func firstItemEdited(_ edit: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
        { object in
            var items = object["items"] as! [[String: Any]]
            edit(&items[0])
            object["items"] = items
        }
    }

    private func agentsData(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try XCTUnwrap(fixture()["agents"] as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func firstAgentEdited(_ edit: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
        { object in
            var agents = object["agents"] as! [[String: Any]]
            edit(&agents[0])
            object["agents"] = agents
        }
    }

    // MARK: - Decode

    func testFrozenCatalogDecodesWithTypedAccentAndRequiredFields() throws {
        let catalog = try CompanyStoreCatalog.decode(fixtureData("catalog"))
        XCTAssertFalse(catalog.viewer.canAct)
        XCTAssertEqual(catalog.items.count, 5)
        let researcher = try XCTUnwrap(catalog.items.first { $0.id == "agent/researcher" })
        XCTAssertEqual(researcher.accent, CompanyWorkspaceThemeColor(red: 0x20, green: 0x40, blue: 0x60))
        XCTAssertTrue(researcher.deliverable)
        XCTAssertEqual(researcher.ownership.state, .owned)
        XCTAssertEqual(researcher.ownership.assistantIDs.map(\.rawValue), ["c0a4b000-0000-4000-8000-000000000101"])
        let summarize = try XCTUnwrap(catalog.items.first { $0.id == "skill/summarize" })
        XCTAssertEqual(summarize.accent, CompanyWorkspaceThemeColor(red: 0x2F, green: 0x6F, blue: 0xDE))
        XCTAssertEqual(summarize.item.title.localized(locale: "vi"), "Tóm tắt")
        XCTAssertEqual(summarize.item.tryPrompt.localized(locale: "en"), "Summarize this thread.")

        let empty = try CompanyStoreCatalog.decode(fixtureData("emptyCatalog"))
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertTrue(empty.viewer.canAct)
    }

    func testPublicStoreAdditionsAndNullableInstallAreAcceptedOnlyWhereAllowed() throws {
        let data = try catalogData(firstItemEdited {
            $0["audiences"] = ["personal", "company"]
            $0["presentation"] = ["revision": 2]
            $0["install"] = NSNull()
        })
        let catalog = try CompanyStoreCatalog.decode(data)
        XCTAssertNil(catalog.items[0].item.install)
        XCTAssertThrowsError(try StoreWire.decode(StoreCatalogResponse.self, from: data))
        XCTAssertThrowsError(try CompanyStoreCatalog.decode(catalogData(firstItemEdited {
            $0["offer"] = NSNull()
            $0["install"] = ["source": "hermes_hub", "id": "official/other/skill"]
        })))
    }

    func testFrozenAgentsDecode() throws {
        let agents = try CompanyStoreAgents.decode(fixtureData("agents")).agents
        XCTAssertEqual(agents.map(\.name), ["Planner", "Researcher"])
        let planner = agents[0], researcher = agents[1]
        XCTAssertEqual(planner.state, .preparing)
        XCTAssertNil(planner.matrixUserID)
        XCTAssertNil(planner.avatarMatrixURI)
        XCTAssertNil(planner.renewAt)
        XCTAssertEqual(researcher.state, .ready)
        XCTAssertEqual(researcher.avatarMatrixURI, "mxc://atum.example/researcher")
        XCTAssertEqual(researcher.renewAt?.rawValue, "2027-01-18T00:00:00.000Z")
        XCTAssertEqual(try CompanyStoreAgents.decode(fixtureData("emptyAgents")).agents, [])
    }

    func testMalformedCatalogsAreRejected() throws {
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("wrong profile", { $0["profile"] = "atum.company-store/2" }),
            ("missing profile", { $0["profile"] = nil }),
            ("unknown top-level key", { $0["balance"] = 10 }),
            ("missing viewer", { $0["viewer"] = nil }),
            ("unknown viewer key", { $0["viewer"] = ["canAct": true, "role": "owner"] }),
            ("viewer canAct not bool", { $0["viewer"] = ["canAct": "yes"] }),
            ("missing items", { $0["items"] = nil }),
            ("missing deliverable", firstItemEdited { $0["deliverable"] = nil }),
            ("null deliverable", firstItemEdited { $0["deliverable"] = NSNull() }),
            ("missing ownership", firstItemEdited { $0["ownership"] = nil }),
            ("unknown ownership key", firstItemEdited {
                $0["ownership"] = ["state": "available", "source": NSNull(), "assistantIds": [], "until": NSNull(),
                                   "extra": 1]
            }),
            ("available with a source", firstItemEdited {
                $0["ownership"] = ["state": "available", "source": "promo", "assistantIds": [], "until": NSNull()]
            }),
            ("bad accent", firstItemEdited { $0["accent"] = "#2F6FDZ" }),
            ("short accent", firstItemEdited { $0["accent"] = "#2F6FD" }),
            ("accent without hash", firstItemEdited { $0["accent"] = "2F6FDE0" }),
            ("item kind mismatch", firstItemEdited { $0["kind"] = "agent" }),
            ("forbidden field", firstItemEdited { $0["receipt"] = ["id": "x"] }),
            ("forbidden bearer", { $0["viewer"] = ["canAct": true, "humanBearer": "secret"] }),
            ("forbidden nested token", firstItemEdited { $0["audiences"] = [["token": "x"]] }),
            ("duplicate item", { object in
                var items = object["items"] as! [[String: Any]]
                items.append(items[0])
                object["items"] = items
            }),
        ]
        for (name, edit) in edits {
            XCTAssertThrowsError(try CompanyStoreCatalog.decode(catalogData(edit)), name)
        }
        // More than the bound is refused.
        XCTAssertThrowsError(try CompanyStoreCatalog.decode(catalogData { object in
            let first = (object["items"] as! [[String: Any]])[0]
            object["items"] = (0...CompanyStoreContract.maximumItems).map { index -> [String: Any] in
                var item = first
                item["itemId"] = "skill/s\(index)"
                return item
            }
        }), "over 1,000 items")
    }

    func testMalformedAgentsAreRejected() throws {
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("unknown top-level key", { $0["balance"] = 10 }),
            ("missing agents", { $0["agents"] = nil }),
            ("unknown agent key", firstAgentEdited { $0["seat"] = 1 }),
            ("missing renewAt", firstAgentEdited { $0["renewAt"] = nil }),
            ("missing avatar", firstAgentEdited { $0["avatar"] = nil }),
            ("missing matrixUserId", firstAgentEdited { $0["matrixUserId"] = nil }),
            ("bad renewAt", firstAgentEdited { $0["renewAt"] = "tomorrow" }),
            ("invalid date", firstAgentEdited { $0["renewAt"] = "2026-02-30T10:00:00Z" }),
            ("non-UTC offset", firstAgentEdited { $0["renewAt"] = "2026-02-28T10:00:00+01:00" }),
            ("bad state", firstAgentEdited { $0["state"] = "hired" }),
            ("bad agentId", firstAgentEdited { $0["agentId"] = "not-a-uuid" }),
            ("empty name", firstAgentEdited { $0["name"] = "" }),
            ("control character in name", firstAgentEdited { $0["name"] = "Plan\u{0007}ner" }),
            ("empty matrixUserId", firstAgentEdited { $0["matrixUserId"] = "" }),
            ("empty itemId", firstAgentEdited { $0["itemId"] = "" }),
            ("long itemId", firstAgentEdited { $0["itemId"] = String(repeating: "a", count: 129) }),
            ("forbidden field", firstAgentEdited { $0["accessToken"] = "x" }),
            ("duplicate agent", { object in
                var agents = object["agents"] as! [[String: Any]]
                agents[1]["agentId"] = agents[0]["agentId"]
                object["agents"] = agents
            }),
            ("duplicate agent with upper case", { object in
                var agents = object["agents"] as! [[String: Any]]
                agents[1]["agentId"] = (agents[0]["agentId"] as! String).uppercased()
                object["agents"] = agents
            }),
        ]
        for (name, edit) in edits {
            XCTAssertThrowsError(try CompanyStoreAgents.decode(agentsData(edit)), name)
        }
        XCTAssertThrowsError(try CompanyStoreAgents.decode(agentsData { object in
            let first = (object["agents"] as! [[String: Any]])[0]
            object["agents"] = (0...CompanyStoreContract.maximumAgents).map { index -> [String: Any] in
                var agent = first
                agent["agentId"] = String(format: "c0a4b000-0000-4000-8000-%012d", index)
                return agent
            }
        }), "over 500 agents")
    }

    // MARK: - Visibility & order

    func testVisibleItemsFilterAndSortDeterministically() throws {
        let catalog = try CompanyStoreCatalog.decode(fixtureData("catalog"))
        // Featured first, then sortOrder, then itemId; available-and-undeliverable is hidden.
        XCTAssertEqual(catalog.visibleItems.map(\.id),
                       ["agent/researcher", "agent/planner", "skill/notes", "skill/summarize"])
        let byID = Dictionary(uniqueKeysWithValues: catalog.items.map { ($0.id, $0) })
        XCTAssertFalse(try XCTUnwrap(byID["pet/otter"]).isVisible, "available && !deliverable is hidden")
        XCTAssertTrue(try XCTUnwrap(byID["skill/notes"]).isVisible, "owned && !deliverable shows")
        XCTAssertTrue(try XCTUnwrap(byID["agent/planner"]).isVisible, "visiting && !deliverable shows")
        XCTAssertTrue(try XCTUnwrap(byID["skill/summarize"]).isVisible, "available && deliverable shows")
    }

    func testSnapshotSortsAgentsMatchesCatalogTitlesAndKnowsWhenEmpty() throws {
        let catalog = try CompanyStoreCatalog.decode(fixtureData("catalog"))
        let agents = try CompanyStoreAgents.decode(fixtureData("agents")).agents
        let snapshot = CompanyMarketplaceSnapshot(catalog: catalog, agents: agents.reversed())
        XCTAssertEqual(snapshot.agents.map(\.name), ["Planner", "Researcher"])
        XCTAssertEqual(snapshot.catalogTitle(for: agents[1])?.localized(locale: "en"), "Researcher")
        XCTAssertTrue(snapshot.hasContent)

        let empty = try CompanyStoreCatalog.decode(fixtureData("emptyCatalog"))
        XCTAssertFalse(CompanyMarketplaceSnapshot(catalog: empty, agents: []).hasContent)
        XCTAssertTrue(CompanyMarketplaceSnapshot(catalog: empty, agents: agents).hasContent)
        // Only hidden items and no team: nothing to show.
        let hiddenOnly = try CompanyStoreCatalog.decode(catalogData { object in
            object["items"] = (object["items"] as! [[String: Any]]).filter { $0["itemId"] as? String == "pet/otter" }
        })
        XCTAssertTrue(hiddenOnly.visibleItems.isEmpty)
        XCTAssertFalse(CompanyMarketplaceSnapshot(catalog: hiddenOnly, agents: []).hasContent)
    }

    // MARK: - Client

    @MainActor
    func testClientReadsOnlyTheTwoFixedGetRoutesWithTheProfileHeader() async throws {
        let companyID = try NativeID(Self.companyA)
        let catalog = try fixtureData("catalog"), agents = try fixtureData("agents")
        MarketplaceURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Company-Store"), "1")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Store-Capabilities"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
            switch request.url?.path {
            case "/api/matrix/v1/companies/\(Self.companyA)/store/catalog":
                return (200, ["Content-Type": "application/json"], catalog)
            case "/api/matrix/v1/companies/\(Self.companyA)/agents":
                return (200, ["Content-Type": "application/json"], agents)
            default:
                XCTFail("unexpected path \(request.url?.path ?? "")")
                return (500, [:], Data())
            }
        }
        let client = makeClient()
        let read = try await client.companyStoreCatalog(companyID: companyID, isCurrent: { true })
        XCTAssertEqual(read.items.count, 5)
        let team = try await client.companyStoreAgents(companyID: companyID, isCurrent: { true })
        XCTAssertEqual(team.agents.count, 2)

        // 403, 404 and a malformed 200 are refusals, never a fatal error.
        let notFound = try fixtureData("404")
        for (status, body) in [(403, notFound), (404, notFound), (200, Data("{}".utf8))] {
            // Refusals are final at the headers, even with an unusable error body.
            MarketplaceURLProtocol.state.handler = { _ in
                let headers = status == 403 ? ["Content-Length": "9999999"] : ["Content-Type": "application/json"]
                return (status, headers, body)
            }
            do {
                _ = try await client.companyStoreCatalog(companyID: companyID, isCurrent: { true })
                XCTFail("Expected refusal for \(status)")
            } catch {
                XCTAssertTrue(error is CompanyMarketplaceRefused, "\(status): \(error)")
            }
            do {
                _ = try await client.companyStoreAgents(companyID: companyID, isCurrent: { true })
                XCTFail("Expected refusal for \(status)")
            } catch {
                XCTAssertTrue(error is CompanyMarketplaceRefused, "\(status): \(error)")
            }
        }

        // The gate is honoured before anything is sent.
        let sent = MarketplaceURLProtocol.state.requestCount
        do {
            _ = try await client.companyStoreCatalog(companyID: companyID, isCurrent: { false })
            XCTFail("A closed gate must not dispatch")
        } catch {}
        XCTAssertEqual(MarketplaceURLProtocol.state.requestCount, sent)

        // Only the two read routes are accepted by the transport.
        for suffix in ["store/purchases", "store/purchases/\(Self.companyB)", "store/entitlements",
                       "store/entitlements/\(Self.companyB)/cancel", "store/receipts", "store", "agents/x"] {
            do {
                _ = try await client.companyStoreHTTP(companyID: companyID, suffix: suffix,
                                                      maximumResponseBodyBytes: 1_024, isCurrent: { true })
                XCTFail("\(suffix) must be refused")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidRequest, suffix)
            }
        }
        XCTAssertEqual(MarketplaceURLProtocol.state.requestCount, sent)
    }

    @MainActor
    private func makeClient() -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in "bearer-token-1" },
                           protocolClasses: [MarketplaceURLProtocol.self],
                           onAuthenticationFailure: { _ in })
    }

    @MainActor
    func testGenericCompanyTransportCannotBypassStoreProfileOrWrite() async throws {
        let client = makeClient()
        for suffix in ["store/catalog", "agents"] {
            let url = try client.companyURL(NativeID(Self.companyA), suffix: suffix)
            for method in ["GET", "POST", "PATCH", "PUT", "DELETE"] {
                do {
                    _ = try await client.companyData(url: url, method: method,
                                                     body: method == "GET" ? nil : Data("{}".utf8))
                    XCTFail("Unexpected \(method) to \(suffix)")
                } catch {}
            }
        }
        XCTAssertEqual(MarketplaceURLProtocol.state.requestCount, 0)
    }

    @MainActor
    func testRefreshDistinguishesTransientOutageFromRefusalOnEitherRoute() async throws {
        let catalog = try fixtureData("catalog"), agents = try fixtureData("agents")
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "owner", api: makeClient())
        store.select(companyID: try NativeID(Self.companyA))
        for suffix in ["store/catalog", "agents"] {
            for status in [403, 404] {
                MarketplaceURLProtocol.state.handler = { request in
                    (200, ["Content-Type": "application/json"],
                     request.url!.path.hasSuffix("agents") ? agents : catalog)
                }
                await store.refreshNow()
                XCTAssertEqual(store.active?.agents.count, 2)
                XCTAssertEqual(store.active?.refreshFailed, false)
                for failure in [503, status] {
                    MarketplaceURLProtocol.state.handler = { request in
                        if request.url!.path.hasSuffix(suffix) { return (failure, [:], Data()) }
                        return (200, ["Content-Type": "application/json"], catalog)
                    }
                    await store.refreshNow()
                    if failure == 503 {
                        XCTAssertEqual(store.active?.agents.count, 2)
                        XCTAssertEqual(store.active?.refreshFailed, true)
                    } else {
                        XCTAssertNil(store.active)
                        XCTAssertFalse(store.isAvailable(for: Self.companyA))
                    }
                }
            }
        }
    }

    // MARK: - Store scope & races

    @MainActor
    func testCompanyAThenPersonalThenBWithDelayedAnswerNeverLeaks() async throws {
        let a = try NativeID(Self.companyA), b = try NativeID(Self.companyB)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "account-1", api: api)

        store.select(companyID: a)
        let aRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(1)

        store.select(companyID: nil) // Personal
        XCTAssertNil(store.active)
        XCTAssertFalse(store.isAvailable(for: Self.companyA))
        XCTAssertFalse(store.isAvailable(for: nil))

        store.select(companyID: b)
        let bRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(2)
        try api.answerCatalog(b, with: .success(catalog(only: "skill/summarize")))
        await api.waitForAgentCalls(1)
        try api.answerAgents(b, with: .success(CompanyStoreAgents(agents: [])))
        await bRead.value
        XCTAssertEqual(store.active?.visibleItems.map(\.id), ["skill/summarize"])
        XCTAssertTrue(store.isAvailable(for: Self.companyB))

        // A's late answer lands only under A's key.
        try api.answerCatalog(a, with: .success(catalog(only: "agent/researcher")))
        await api.waitForAgentCalls(2)
        try api.answerAgents(a, with: .success(CompanyStoreAgents(agents: [])))
        await aRead.value
        XCTAssertEqual(store.activeCompanyID, b)
        XCTAssertEqual(store.active?.visibleItems.map(\.id), ["skill/summarize"])
        XCTAssertFalse(store.isAvailable(for: Self.companyA))
        XCTAssertNil(store.snapshot(for: Self.companyA))

        store.select(companyID: nil)
        XCTAssertNil(store.active)
        store.select(companyID: a)
        XCTAssertEqual(store.snapshot(for: Self.companyA)?.visibleItems.map(\.id), ["agent/researcher"])
        XCTAssertFalse(store.isAvailable(for: Self.companyB), "only the open company is ever available")
    }

    @MainActor
    func testAccountSwitchAndSignOutWipeCacheAndDropInFlightReads() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let first = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(1)
        try api.answerCatalog(a, with: .success(catalog(only: "agent/researcher")))
        await api.waitForAgentCalls(1)
        try api.answerAgents(a, with: .success(CompanyStoreAgents(agents: [])))
        await first.value
        XCTAssertTrue(store.isAvailable(for: Self.companyA))

        // Account switch wipes at once; the prior account's in-flight answer is dropped.
        let stale = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(2)
        let generation = store.generation
        let api2 = DeferredMarketplaceAPI()
        store.bind(accountID: "account-2", api: api2)
        XCTAssertTrue(stale.isCancelled)
        XCTAssertGreaterThan(store.generation, generation)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertNil(store.active)
        store.select(companyID: a)
        XCTAssertFalse(store.isAvailable(for: Self.companyA), "the prior account's cache is gone")
        try api.answerCatalog(a, with: .success(catalog(only: "skill/notes")))
        await stale.value
        XCTAssertNil(store.active, "a prior account's answer must not land")
        XCTAssertEqual(api.agentCalls, 1, "a dropped catalog never asks for the team")

        // Sign-out wipes and refuses to select anything.
        let next = try XCTUnwrap(store.scheduleRefresh())
        await api2.waitForCatalogCalls(1)
        store.signOut()
        XCTAssertTrue(next.isCancelled)
        try api2.answerCatalog(a, with: .success(catalog(only: "skill/notes")))
        await next.value
        XCTAssertNil(store.accountID)
        store.select(companyID: a)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertNil(store.active)
        XCTAssertNil(store.scheduleRefresh())
    }

    @MainActor
    func testQueuedReadCannotBorrowReplacementAccountOrClient() async throws {
        let a = try NativeID(Self.companyA)
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "account-1", api: makeClient())
        for account in ["account-2", "account-2"] {
            store.select(companyID: a)
            let read = try XCTUnwrap(store.scheduleRefresh())
            // Rebind before the main actor yields, even with the same selected company.
            store.bind(accountID: account, api: makeClient())
            store.select(companyID: a)
            await read.value
            XCTAssertTrue(read.isCancelled)
            XCTAssertEqual(MarketplaceURLProtocol.state.requestCount, 0)
            XCTAssertNil(store.active)
        }
    }

    @MainActor
    func testRefusalsAndTransportFailuresKeepThePageHidden() async throws {
        let a = try NativeID(Self.companyA), b = try NativeID(Self.companyB)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "account-1", api: api)

        // 404 / 403 / malformed (all refusals) and a first-read transport failure.
        let failures: [any Error] = [CompanyMarketplaceRefused(), URLError(.notConnectedToInternet),
                                     NativeDomainClientFailure.invalidResponse]
        for (index, failure) in failures.enumerated() {
            store.select(companyID: a)
            let read = try XCTUnwrap(store.scheduleRefresh())
            await api.waitForCatalogCalls(index + 1)
            try api.answerCatalog(a, with: .failure(failure))
            await read.value
            XCTAssertFalse(store.isAvailable(for: Self.companyA), "\(failure)")
            XCTAssertNil(store.active)
        }
        XCTAssertEqual(api.agentCalls, 0, "a failed catalog never asks for the team")

        // An empty catalog and an empty team is no page either (never a dead tab).
        store.select(companyID: b)
        let empty = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(4)
        try api.answerCatalog(b, with: .success(CompanyStoreCatalog.decode(fixtureData("emptyCatalog"))))
        await api.waitForAgentCalls(1)
        try api.answerAgents(b, with: .success(CompanyStoreAgents(agents: [])))
        await empty.value
        XCTAssertNotNil(store.active)
        XCTAssertFalse(store.isAvailable(for: Self.companyB))

        // An empty catalog with a team is a page.
        let team = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(5)
        try api.answerCatalog(b, with: .success(CompanyStoreCatalog.decode(fixtureData("emptyCatalog"))))
        await api.waitForAgentCalls(2)
        try api.answerAgents(b, with: .success(CompanyStoreAgents.decode(fixtureData("agents"))))
        await team.value
        XCTAssertTrue(store.isAvailable(for: Self.companyB))
    }

    @MainActor
    func testCatalogWithFailedTeamDegradesAndLaterFailuresBehaveByKind() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)

        let first = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(1)
        try api.answerCatalog(a, with: .success(CompanyStoreCatalog.decode(fixtureData("catalog"))))
        await api.waitForAgentCalls(1)
        try api.answerAgents(a, with: .failure(URLError(.timedOut)))
        await first.value
        XCTAssertTrue(store.isAvailable(for: Self.companyA))
        XCTAssertEqual(store.active?.agents, [])
        XCTAssertEqual(store.active?.visibleItems.count, 4)
        XCTAssertEqual(store.active?.refreshFailed, true)

        // A later transport failure keeps the last answer, marked.
        let offline = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(2)
        try api.answerCatalog(a, with: .failure(URLError(.timedOut)))
        await offline.value
        XCTAssertTrue(store.isAvailable(for: Self.companyA))
        XCTAssertEqual(store.active?.refreshFailed, true)

        // A good answer clears the mark.
        let back = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(3)
        try api.answerCatalog(a, with: .success(CompanyStoreCatalog.decode(fixtureData("catalog"))))
        await api.waitForAgentCalls(2)
        try api.answerAgents(a, with: .success(CompanyStoreAgents.decode(fixtureData("agents"))))
        await back.value
        XCTAssertEqual(store.active?.refreshFailed, false)
        XCTAssertEqual(store.active?.agents.count, 2)

        // A later refusal (removed from the company, profile off) hides the page.
        let refused = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(4)
        try api.answerCatalog(a, with: .failure(CompanyMarketplaceRefused()))
        await refused.value
        XCTAssertFalse(store.isAvailable(for: Self.companyA))
        XCTAssertNil(store.active)
    }

    @MainActor
    func testQueuedPageRefreshAndLateRosterCannotCrossBindings() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "owner", api: api)
        store.select(companyID: a)
        let epoch = store.generation
        let reading = Task { await store.refreshNow(for: Self.companyA, generation: epoch) }
        await api.waitForCatalogCalls(1)
        try api.answerCatalog(a, with: .success(catalog(only: "skill/notes")))
        await api.waitForAgentCalls(1)
        store.bind(accountID: "owner", api: makeClient())
        store.select(companyID: a)
        try api.answerAgents(a, with: .success(CompanyStoreAgents.decode(fixtureData("agents"))))
        await reading.value
        XCTAssertNil(store.active)
        await store.refreshNow(for: Self.companyA, generation: epoch)
        await store.refreshNow(for: Self.companyB, generation: store.generation)
        XCTAssertEqual(MarketplaceURLProtocol.state.requestCount, 0)
    }

    @MainActor
    func testCancelledPullDoesNotAdoptLateRosterOrBlockNextRefresh() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "owner", api: api)
        store.select(companyID: a)
        let pull = Task { await store.refreshNow() }
        await api.waitForCatalogCalls(1)
        try api.answerCatalog(a, with: .success(catalog(only: "skill/notes")))
        await api.waitForAgentCalls(1)
        pull.cancel()
        try api.answerAgents(a, with: .success(CompanyStoreAgents.decode(fixtureData("agents"))))
        await pull.value
        XCTAssertNil(store.active)
        let next = Task { await store.refreshNow() }
        await api.waitForCatalogCalls(2)
        try api.answerCatalog(a, with: .success(catalog(only: "agent/planner")))
        await api.waitForAgentCalls(2)
        try api.answerAgents(a, with: .success(CompanyStoreAgents(agents: [])))
        await next.value
        XCTAssertEqual(store.active?.visibleItems.map(\.id), ["agent/planner"])
    }

    @MainActor
    func testOlderReadForSameCompanyCannotOverwriteNewerOne() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredMarketplaceAPI()
        let store = CompanyMarketplaceStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let older = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCatalogCalls(1)
        let newer = try XCTUnwrap(store.scheduleRefresh())
        XCTAssertTrue(older.isCancelled)
        await api.waitForCatalogCalls(2)
        try api.answerCatalog(a, index: 1, with: .success(catalog(only: "skill/notes")))
        await api.waitForAgentCalls(1)
        try api.answerAgents(a, with: .success(CompanyStoreAgents(agents: [])))
        await newer.value
        try api.answerCatalog(a, index: 0, with: .success(catalog(only: "agent/researcher")))
        await older.value
        XCTAssertEqual(store.active?.visibleItems.map(\.id), ["skill/notes"])
    }

    // MARK: - Copy & App Review terms

    func testCopyTableIsCompleteInEveryLocaleAndResolvesAppLocales() {
        for key in CompanyMarketplaceCopy.Key.allCases {
            let row = CompanyMarketplaceCopy.tables[key]
            XCTAssertEqual(Set(row?.keys ?? [:].keys), Set(CompanyMarketplaceCopy.locales), key.rawValue)
            for locale in CompanyMarketplaceCopy.locales {
                let value = CompanyMarketplaceCopy.text(key, locale: locale)
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale) \(key)")
                XCTAssertNotEqual(value, key.rawValue, "\(locale) \(key)")
                XCTAssertFalse(value.contains("!") || value.contains("'") || value.contains("..."),
                               "\(locale) \(key)")
            }
        }
        // The export's Simplified Chinese is `zh`.
        XCTAssertEqual(CompanyMarketplaceCopy.text(.agentReady, locale: "zh"), "已就绪")
        XCTAssertEqual(CompanyMarketplaceCopy.text(.agentReady, locale: "zh-Hant"), "已就緒")
        XCTAssertEqual(CompanyMarketplaceCopy.text(.agentReady, locale: "vi"), "Sẵn sàng")
        XCTAssertEqual(CompanyMarketplaceCopy.text(.agentReady, locale: "fr"), "Ready")
        XCTAssertEqual(CompanyMarketplaceCopy.agentState(.ending, locale: "en"), "Ending soon")
        XCTAssertEqual(CompanyMarketplaceCopy.kind(.pet, locale: "ja"), "コンパニオン")
        XCTAssertEqual(CompanyMarketplaceCopy.ownership(.visiting, locale: "en"), "Visiting")
        XCTAssertEqual(CompanyMarketplaceCopy.text(.loadError, locale: "en"), "Couldn\u{2019}t load Marketplace.")
    }

    /// The upload gate's own HARD_BANNED and WATCH lists, read from
    /// `scripts/verify-app-review-bundle.py` so this test never drifts from it.
    private static func reviewTerms() throws -> [String] {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/verify-app-review-bundle.py")
        let source = try String(contentsOf: script, encoding: .utf8)
        var terms: [String] = []
        for name in ["HARD_BANNED", "WATCH"] {
            let start = try XCTUnwrap(source.range(of: "\n\(name) = [")?.upperBound, name)
            let end = try XCTUnwrap(source[start...].range(of: "]")?.lowerBound, name)
            let list = source[start..<end]
            let found = list.split(separator: "\"", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
            XCTAssertGreaterThan(found.count, 10, name)
            XCTAssertFalse(found.contains { $0.contains(",") || $0.trimmingCharacters(in: .whitespaces).isEmpty }, name)
            terms += found
        }
        return terms.map { $0.lowercased() }
    }

    func testCopyAndFixturesCarryNoAppReviewTermsOrPurchaseWords() throws {
        let reviewTerms = try Self.reviewTerms()
        let purchaseWords = ["buy", "price", "proton", "billing", "subscribe", "renew", "pay", "purchase",
                             "desktop", "http", "mua", "giá", "thanh toán", "購入", "价格", "購買"]
        for key in CompanyMarketplaceCopy.Key.allCases {
            for locale in CompanyMarketplaceCopy.locales {
                let value = CompanyMarketplaceCopy.text(key, locale: locale).lowercased()
                for term in reviewTerms + purchaseWords {
                    XCTAssertFalse(value.contains(term), "\(locale) \(key) contains \(term)")
                }
            }
        }
        let directory = try Self.fixtureDirectory()
        for name in ["company-store-v1.json", "README.md"] {
            let text = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8).lowercased()
            for term in reviewTerms {
                XCTAssertFalse(text.contains(term), "\(name) contains \(term)")
            }
        }
    }

    // MARK: - Builders

    /// The frozen catalog reduced to one item.
    private func catalog(only itemID: String) throws -> CompanyStoreCatalog {
        try CompanyStoreCatalog.decode(catalogData { object in
            object["items"] = (object["items"] as! [[String: Any]]).filter { $0["itemId"] as? String == itemID }
        })
    }
}

/// Holds every read until the test answers it, so answers can land in any order.
@MainActor
private final class DeferredMarketplaceAPI: CompanyMarketplaceAPI {
    private var catalogs = [(companyID: NativeID, continuation: CheckedContinuation<CompanyStoreCatalog, any Error>?)]()
    private var teams = [(companyID: NativeID, continuation: CheckedContinuation<CompanyStoreAgents, any Error>?)]()
    private(set) var catalogCalls = 0
    private(set) var agentCalls = 0

    func companyStoreCatalog(companyID: NativeID,
                             isCurrent: @escaping NativeDispatchGate) async throws -> CompanyStoreCatalog {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            catalogs.append((companyID, continuation))
            catalogCalls += 1
        }
    }

    func companyStoreAgents(companyID: NativeID,
                            isCurrent: @escaping NativeDispatchGate) async throws -> CompanyStoreAgents {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            teams.append((companyID, continuation))
            agentCalls += 1
        }
    }

    func waitForCatalogCalls(_ count: Int) async {
        while catalogCalls < count { await Task.yield() }
    }

    func waitForAgentCalls(_ count: Int) async {
        while agentCalls < count { await Task.yield() }
    }

    func answerCatalog(_ companyID: NativeID, index: Int? = nil,
                       with outcome: Result<CompanyStoreCatalog, any Error>) throws {
        let slot = try XCTUnwrap(index ?? catalogs.indices.first {
            catalogs[$0].companyID == companyID && catalogs[$0].continuation != nil
        })
        let continuation = try XCTUnwrap(catalogs[slot].continuation)
        catalogs[slot].continuation = nil
        continuation.resume(with: outcome)
    }

    func answerAgents(_ companyID: NativeID, with outcome: Result<CompanyStoreAgents, any Error>) throws {
        let slot = try XCTUnwrap(teams.indices.first {
            teams[$0].companyID == companyID && teams[$0].continuation != nil
        })
        let continuation = try XCTUnwrap(teams[slot].continuation)
        teams[slot].continuation = nil
        continuation.resume(with: outcome)
    }
}

private final class MarketplaceURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: ((URLRequest) -> (Int, [String: String], Data))?
    private var _requestCount = 0

    var handler: ((URLRequest) -> (Int, [String: String], Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requestCount: Int { lock.withLock { _requestCount } }

    func handle(_ request: URLRequest) -> (Int, [String: String], Data) {
        let handler = lock.withLock { () -> ((URLRequest) -> (Int, [String: String], Data))? in
            _requestCount += 1
            return _handler
        }
        return handler?(request) ?? (500, [:], Data())
    }

    func reset() {
        lock.withLock {
            _handler = nil
            _requestCount = 0
        }
    }
}

private final class MarketplaceURLProtocol: URLProtocol {
    static let state = MarketplaceURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, headers, body) = Self.state.handle(request)
        let url = request.url ?? URL(string: "https://api.atumplatform.com")!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
