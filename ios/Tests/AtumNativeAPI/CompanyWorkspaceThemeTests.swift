import Combine
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Slice T (`T-M`): strict decode of `GET /companies/{id}/theme` and the
/// per-company, per-account theme store (scope and race tests from the plan).
final class CompanyWorkspaceThemeTests: XCTestCase {
    private static let fixtureCompanyID = "06580000-0000-4000-8000-000000000002"
    private static let companyA = "0a0a0a0a-0000-4000-8000-00000000000a"
    private static let companyB = "0b0b0b0b-0000-4000-8000-00000000000b"

    override func tearDown() {
        ThemeURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Fixture helpers

    private func fixture() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "company-workspace-theme-v1", withExtension: nil))
        let data = try Data(contentsOf: url.appendingPathComponent("company-workspace-theme-v1.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func fixtureData(_ key: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: XCTUnwrap(fixture()[key]))
    }

    /// The derived fixture with one edit applied to its JSON object.
    private func derivedData(companyID: String? = nil,
                             _ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try XCTUnwrap(fixture()["derived"] as? [String: Any])
        if let companyID { object["companyId"] = companyID }
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private static func color(_ hex: String) -> CompanyWorkspaceThemeColor { CompanyWorkspaceThemeColor(hex: hex)! }

    // MARK: - Decode

    func testFrozenDerivedFixtureDecodesAllTwelveTokensExactly() throws {
        let view = try CompanyWorkspaceThemeView.decode(fixtureData("derived"))
        XCTAssertEqual(view.companyId.rawValue, Self.fixtureCompanyID)
        XCTAssertEqual(view.theme.state, .derived)
        XCTAssertEqual(view.theme.avatarRevision, 1)
        XCTAssertEqual(view.theme.themeRevision, 1)
        let tokens = try XCTUnwrap(view.theme.activeTokens)
        let expected: [(CompanyWorkspaceThemePalette, [String])] = [
            (tokens.light, ["#00436e", "#ffffff", "#0071b4", "#e1f1ff", "#0090e3", "#f3f9ff"]),
            (tokens.dark, ["#86c8ff", "#18191d", "#0093e6", "#172836", "#006faf", "#141b22"]),
        ]
        for (palette, hex) in expected {
            let roles = [palette.accent, palette.onAccent, palette.accentText,
                         palette.accentSoft, palette.focusRing, palette.sidebarWash]
            XCTAssertEqual(roles, hex.map(Self.color))
        }
        XCTAssertEqual(tokens.light.accent, CompanyWorkspaceThemeColor(red: 0x00, green: 0x43, blue: 0x6E))
        XCTAssertEqual(tokens.dark.onAccent, CompanyWorkspaceThemeColor(red: 0x18, green: 0x19, blue: 0x1D))
    }

    func testNeutralAndOffFixturesResolveToNoPalette() throws {
        for (key, state) in [("neutral", CompanyWorkspaceTheme.State.neutral), ("off", .off)] {
            let view = try CompanyWorkspaceThemeView.decode(fixtureData(key))
            XCTAssertEqual(view.theme.state, state)
            XCTAssertNil(view.theme.tokens)
            XCTAssertNil(view.theme.activeTokens, key)
        }
    }

    func testNonDerivedStatesRequireExplicitNullTokensAndAllowZeroRevisions() throws {
        for state in ["off", "neutral"] {
            var object = try XCTUnwrap(fixture()["derived"] as? [String: Any])
            var theme = try XCTUnwrap(object["theme"] as? [String: Any])
            theme["state"] = state
            theme["avatarRevision"] = 0
            theme["themeRevision"] = 0
            func decode() throws -> CompanyWorkspaceTheme {
                object["theme"] = theme
                return try CompanyWorkspaceThemeView.decode(JSONSerialization.data(withJSONObject: object)).theme
            }
            XCTAssertThrowsError(try decode(), state)
            theme["tokens"] = nil
            XCTAssertThrowsError(try decode(), state)
            theme["tokens"] = NSNull()
            let decoded = try decode()
            XCTAssertEqual(decoded.avatarRevision, 0)
            XCTAssertEqual(decoded.themeRevision, 0)
            XCTAssertNil(decoded.tokens)
        }
    }

    func testHexParserAcceptsOnlyStrictSixDigitHex() {
        XCTAssertEqual(CompanyWorkspaceThemeColor(hex: "#A1b2C3"), CompanyWorkspaceThemeColor(red: 0xA1, green: 0xB2, blue: 0xC3))
        for bad in ["00436e", "#00436", "#00436e0", "#0043 6e", "#+0436e", "#-0436e", "#gg436e", "", "#", "＃00436e",
                    "#00436e\n", "rgb(0,0,0)"] {
            XCTAssertNil(CompanyWorkspaceThemeColor(hex: bad), bad)
        }
    }

    func testMalformedAnswersAreRejected() throws {
        func editTheme(_ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { object in
                var theme = object["theme"] as! [String: Any]
                change(&theme)
                object["theme"] = theme
            }
        }
        func editLight(_ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            editTheme { theme in
                var tokens = theme["tokens"] as! [String: Any]
                var light = tokens["light"] as! [String: Any]
                change(&light)
                tokens["light"] = light
                theme["tokens"] = tokens
            }
        }
        let rejects: [(String, (inout [String: Any]) -> Void)] = [
            ("malformed hex", editLight { $0["accent"] = "#00436" }),
            ("named colour", editLight { $0["accent"] = "navy" }),
            ("missing role", editLight { $0["focusRing"] = nil }),
            ("unknown role", editLight { $0["border"] = "#000000" }),
            ("unknown envelope key", { $0["extra"] = true }),
            ("unknown theme key", editTheme { $0["seed"] = 1 }),
            ("unknown tokens key", editTheme { theme in
                var tokens = theme["tokens"] as! [String: Any]
                tokens["contrast"] = tokens["light"]
                theme["tokens"] = tokens
            }),
            ("unknown state", editTheme { $0["state"] = "custom" }),
            ("negative revision", editTheme { $0["avatarRevision"] = -1 }),
            ("fractional revision", editTheme { $0["themeRevision"] = 1.5 }),
            ("derived without tokens", editTheme { $0["tokens"] = NSNull() }),
            ("derived missing tokens", editTheme { $0["tokens"] = nil }),
            ("bad company id", { $0["companyId"] = "not-a-company" }),
            ("uppercase company id", { $0["companyId"] = Self.companyA.uppercased() }),
        ]
        for (name, edit) in rejects {
            XCTAssertThrowsError(try CompanyWorkspaceThemeView.decode(derivedData(edit)), name)
        }
    }

    // MARK: - Client

    @MainActor
    func testClientReadsFixedRouteAndRejectsForeignCompanyAndRefusals() async throws {
        let companyID = try NativeID(Self.fixtureCompanyID)
        let derived = try fixtureData("derived")
        ThemeURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/\(Self.fixtureCompanyID)/theme")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
            return (200, ["Content-Type": "application/json"], derived)
        }
        let client = makeClient()
        let view = try await client.companyWorkspaceTheme(companyID: companyID, isCurrent: { true })
        XCTAssertEqual(view.theme.state, .derived)

        // A theme answered for another company is never adopted.
        let foreign = try derivedData(companyID: Self.companyB)
        ThemeURLProtocol.state.handler = { _ in (200, ["Content-Type": "application/json"], foreign) }
        await assertFailsClosed(client, companyID)

        for status in [403, 404] {
            ThemeURLProtocol.state.handler = { _ in (status, ["Content-Type": "text/html"], Data("no".utf8)) }
            await assertFailsClosed(client, companyID)
        }
        let refusal = try fixtureData("403")
        ThemeURLProtocol.state.handler = { _ in (403, ["Content-Type": "application/json"], refusal) }
        await assertFailsClosed(client, companyID)

        // The gate is honoured before anything is sent.
        let sent = ThemeURLProtocol.state.requestCount
        do {
            _ = try await client.companyWorkspaceTheme(companyID: companyID, isCurrent: { false })
            XCTFail("A closed gate must not dispatch")
        } catch {}
        XCTAssertEqual(ThemeURLProtocol.state.requestCount, sent)
    }

    @MainActor
    private func assertFailsClosed(_ client: NativeDomainClient, _ companyID: NativeID,
                                   file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await client.companyWorkspaceTheme(companyID: companyID, isCurrent: { true })
            XCTFail("Expected failure", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, file: file, line: line)
        }
    }

    @MainActor
    private func makeClient() -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { _ in "bearer-token-1" },
                           protocolClasses: [ThemeURLProtocol.self],
                           onAuthenticationFailure: { _ in })
    }

    // MARK: - Store scope & races

    @MainActor
    func testCompanyAThenPersonalThenBWithDelayedAnswerNeverPaintsA() async throws {
        let a = try NativeID(Self.companyA), b = try NativeID(Self.companyB)
        let api = DeferredThemeAPI()
        let store = CompanyWorkspaceThemeStore()
        store.bind(accountID: "account-1", api: api)

        store.select(companyID: a)
        let aRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(1)

        store.select(companyID: nil) // Personal
        XCTAssertNil(store.activeTokens)
        XCTAssertNil(store.tokens(for: Self.companyA))

        store.select(companyID: b)
        let bRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(2)
        try api.answer(b, with: .success(view(b, accent: "#112233")))
        await bRead.value
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#112233"))

        // A's late answer lands only under A's key.
        try api.answer(a, with: .success(view(a, accent: "#aa0000")))
        await aRead.value
        XCTAssertEqual(store.activeCompanyID, b)
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#112233"))
        XCTAssertNil(store.tokens(for: Self.companyA))

        // Personal again: neutral, even though A and B are cached.
        store.select(companyID: nil)
        XCTAssertNil(store.activeTokens)
        // Back to A: its own cached tokens.
        store.select(companyID: a)
        XCTAssertEqual(store.tokens(for: Self.companyA)?.light.accent, Self.color("#aa0000"))
    }

    @MainActor
    func testAccountSwitchAndSignOutClearTokensAndDropInFlightAnswers() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredThemeAPI()
        let store = CompanyWorkspaceThemeStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let first = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(1)
        try api.answer(a, with: .success(view(a, accent: "#aa0000")))
        await first.value
        XCTAssertNotNil(store.activeTokens)

        // Account switch wipes at once; the prior account's in-flight answer is dropped.
        let stale = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(2)
        let generation = store.generation
        let api2 = DeferredThemeAPI()
        store.bind(accountID: "account-2", api: api2)
        XCTAssertTrue(stale.isCancelled)
        XCTAssertGreaterThan(store.generation, generation)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertNil(store.activeTokens)
        store.select(companyID: a)
        try api.answer(a, with: .success(view(a, accent: "#bb0000")))
        await stale.value
        XCTAssertNil(store.activeTokens, "a prior account's answer must not land")

        // Sign-out wipes and refuses to select anything.
        let next = try XCTUnwrap(store.scheduleRefresh())
        await api2.waitForCalls(1)
        store.signOut()
        XCTAssertTrue(next.isCancelled)
        try api2.answer(a, with: .success(view(a, accent: "#cc0000")))
        await next.value
        XCTAssertNil(store.accountID)
        store.select(companyID: a)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertNil(store.activeTokens)
    }

    @MainActor
    func testQueuedReadCannotBorrowReplacementAccountOrClient() async throws {
        let a = try NativeID(Self.companyA)
        let store = CompanyWorkspaceThemeStore()
        store.bind(accountID: "account-1", api: makeClient())
        for account in ["account-2", "account-2"] {
            store.select(companyID: a)
            let read = try XCTUnwrap(store.scheduleRefresh())
            // Rebind before the main actor yields, even with the same selected company.
            store.bind(accountID: account, api: makeClient())
            store.select(companyID: a)
            await read.value
            XCTAssertTrue(read.isCancelled)
            XCTAssertEqual(ThemeURLProtocol.state.requestCount, 0)
            XCTAssertNil(store.activeTokens)
        }
    }

    @MainActor
    func testSameCompanyLogoRefreshPublishesWithoutClearingAndClientSwapRetiresRead() async throws {
        let a = try NativeID(Self.companyA)
        let store = CompanyWorkspaceThemeStore()
        let api = DeferredThemeAPI()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        var painted: [CompanyWorkspaceThemeColor?] = []
        let observation = store.$activeTokens.sink { painted.append($0?.light.accent) }
        defer { observation.cancel() }
        for (index, hex) in ["#112233", "#445566"].enumerated() {
            let read = try XCTUnwrap(store.scheduleRefresh())
            await api.waitForCalls(index + 1)
            try api.answer(a, with: .success(view(a, accent: hex)))
            await read.value
        }
        XCTAssertEqual(painted, [nil, Self.color("#112233"), Self.color("#445566")])
        let stale = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(3)
        store.bind(accountID: "account-1", api: DeferredThemeAPI())
        store.select(companyID: a)
        XCTAssertTrue(stale.isCancelled)
        XCTAssertNil(store.activeTokens)
        try api.answer(a, with: .success(view(a, accent: "#778899")))
        await stale.value
        XCTAssertNil(store.activeTokens)
    }

    @MainActor
    func testNeutralOffAndFailuresResolveToNilWithoutPoisoningAnotherCompany() async throws {
        let a = try NativeID(Self.companyA), b = try NativeID(Self.companyB)
        let api = DeferredThemeAPI()
        let store = CompanyWorkspaceThemeStore()
        store.bind(accountID: "account-1", api: api)

        // B has a theme.
        store.select(companyID: b)
        let bRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(1)
        try api.answer(b, with: .success(view(b, accent: "#112233")))
        await bRead.value

        store.select(companyID: a)
        var calls = 1
        let outcomes: [Result<CompanyWorkspaceThemeView, any Error>] = [
            .success(try view(a, accent: "#aa0000")),
            .success(try CompanyWorkspaceThemeView.decode(fixtureWithCompany("neutral", a))),
            .success(try view(a, accent: "#aa0000")),
            .success(try CompanyWorkspaceThemeView.decode(fixtureWithCompany("off", a))),
            .success(try view(a, accent: "#aa0000")),
            .failure(NativeDomainClientFailure.invalidResponse), // 403/404/decode
            .success(try view(a, accent: "#aa0000")),
            .failure(NativeDomainClientFailure.transportUnavailable),
            .success(try view(b, accent: "#ff0000")), // foreign company
        ]
        for (index, outcome) in outcomes.enumerated() {
            let read = try XCTUnwrap(store.scheduleRefresh())
            calls += 1
            await api.waitForCalls(calls)
            try api.answer(a, with: outcome)
            await read.value
            if index.isMultiple(of: 2) == false || index == outcomes.count - 1 {
                XCTAssertNil(store.activeTokens, "outcome \(index) must read as neutral")
            } else {
                XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#aa0000"))
            }
        }
        store.select(companyID: b)
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#112233"), "B is untouched")
    }

    @MainActor
    func testOlderReadForSameCompanyCannotOverwriteNewerOne() async throws {
        let a = try NativeID(Self.companyA)
        let api = DeferredThemeAPI()
        let store = CompanyWorkspaceThemeStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let older = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(1)
        let newer = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(2)
        try api.answer(a, index: 1, with: .success(view(a, accent: "#222222")))
        await newer.value
        try api.answer(a, index: 0, with: .success(view(a, accent: "#111111")))
        await older.value
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#222222"))
    }

    // MARK: - Builders

    private func fixtureWithCompany(_ key: String, _ companyID: NativeID) throws -> Data {
        var object = try XCTUnwrap(fixture()[key] as? [String: Any])
        object["companyId"] = companyID.rawValue
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func view(_ companyID: NativeID, accent: String) throws -> CompanyWorkspaceThemeView {
        try CompanyWorkspaceThemeView.decode(derivedData(companyID: companyID.rawValue) { object in
            var theme = object["theme"] as! [String: Any]
            var tokens = theme["tokens"] as! [String: Any]
            var light = tokens["light"] as! [String: Any]
            light["accent"] = accent
            tokens["light"] = light
            theme["tokens"] = tokens
            object["theme"] = theme
        })
    }
}

/// Holds every read until the test answers it, so answers can land in any order.
@MainActor
private final class DeferredThemeAPI: CompanyWorkspaceThemeAPI {
    private var pending = [(companyID: NativeID, continuation: CheckedContinuation<CompanyWorkspaceThemeView, any Error>?)]()
    private(set) var calls = 0

    func companyWorkspaceTheme(companyID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyWorkspaceThemeView {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pending.append((companyID, continuation))
            calls += 1
        }
    }

    func waitForCalls(_ count: Int) async {
        while calls < count { await Task.yield() }
    }

    /// Answers the oldest unanswered read for `companyID`, or the `index`-th read overall.
    func answer(_ companyID: NativeID, index: Int? = nil,
                with outcome: Result<CompanyWorkspaceThemeView, any Error>) throws {
        let slot = try XCTUnwrap(index ?? pending.indices.first {
            pending[$0].companyID == companyID && pending[$0].continuation != nil
        })
        let continuation = try XCTUnwrap(pending[slot].continuation)
        pending[slot].continuation = nil
        continuation.resume(with: outcome)
    }
}

private final class ThemeURLProtocolState: @unchecked Sendable {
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

private final class ThemeURLProtocol: URLProtocol {
    static let state = ThemeURLProtocolState()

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
