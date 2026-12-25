import Foundation
import Observation
import XCTest
@testable import AtumNativeAPI

/// Slice T (`T-M`): strict decode of `GET /companies/{id}/theme` and the
/// per-company, per-account theme store (scope and race tests from the plan).
/// `T-M2`: the `PUT` contract against the frozen fixtures, the store's write
/// (publish, conflict, refusal, lost answers, scope races, monotonic revisions),
/// the logo swatch port and the locked five-locale copy.
@available(macOS 14.0, *)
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
        var tracking = true
        func observe() {
            guard tracking else { return }
            let accent = withObservationTracking {
                store.activeTokens?.light.accent
            } onChange: {
                Task { @MainActor in observe() }
            }
            painted.append(accent)
        }
        observe()
        defer { tracking = false }
        for (index, hex) in ["#112233", "#445566"].enumerated() {
            let read = try XCTUnwrap(store.scheduleRefresh())
            await api.waitForCalls(index + 1)
            try api.answer(a, with: .success(view(a, accent: hex)))
            await read.value
            await Task.yield()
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
        // Revisions only move forward (T-M2), as the server's do.
        let outcomes: [Result<CompanyWorkspaceThemeView, any Error>] = [
            .success(try view(a, accent: "#aa0000")),
            .success(try view(a, state: "neutral", avatar: 2, theme: 1)),
            .success(try view(a, accent: "#aa0000", avatar: 2, theme: 2)),
            .success(try view(a, state: "off", avatar: 2, theme: 3)),
            .success(try view(a, accent: "#aa0000", avatar: 2, theme: 4)),
            .failure(NativeDomainClientFailure.invalidResponse), // 403/404/decode
            .success(try view(a, accent: "#aa0000", avatar: 2, theme: 5)),
            .failure(NativeDomainClientFailure.transportUnavailable),
            .success(try view(b, accent: "#ff0000", avatar: 9, theme: 9)), // foreign company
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

    // MARK: - Write contract (T-M2)

    private static let setSwatches = [CompanyWorkspaceThemeSwatch(l: 0.5, c: 0.2, h: 90)!,
                                      CompanyWorkspaceThemeSwatch(l: 0.61, c: 0.18, h: 245)!]

    private func fixtureObject(_ key: String) throws -> NSDictionary {
        try XCTUnwrap(fixture()[key] as? NSDictionary)
    }

    private func jsonObject(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testSetAndResetRequestsEncodeExactlyTheFrozenFixtures() throws {
        let set = try CompanyWorkspaceThemeWriteRequest(
            requestId: "theme-set-1", expectedAvatarRevision: 1, expectedThemeRevision: 0,
            action: .set(swatches: Self.setSwatches, selection: 1))
        XCTAssertEqual(try jsonObject(set.encoded()), try fixtureObject("set"))
        XCTAssertEqual(Set(try jsonObject(set.encoded()).allKeys as! [String]),
                       ["requestId", "expectedAvatarRevision", "expectedThemeRevision", "action", "swatches", "selection"])

        let reset = try CompanyWorkspaceThemeWriteRequest(
            requestId: "theme-reset-1", expectedAvatarRevision: 2, expectedThemeRevision: 1, action: .reset)
        XCTAssertEqual(try jsonObject(reset.encoded()), try fixtureObject("reset"))
        XCTAssertEqual(Set(try jsonObject(reset.encoded()).allKeys as! [String]),
                       ["requestId", "expectedAvatarRevision", "expectedThemeRevision", "action"])

        // The fixture's swatches decode back to the same closed values.
        let swatches = try XCTUnwrap(fixture()["set"] as? [String: Any])["swatches"]
        let decoded = try JSONDecoder().decode([CompanyWorkspaceThemeSwatch].self,
                                               from: JSONSerialization.data(withJSONObject: XCTUnwrap(swatches)))
        XCTAssertEqual(decoded, Self.setSwatches)

        // An empty set (a logo with no distinct colour) still names selection 0.
        let empty = try CompanyWorkspaceThemeWriteRequest(requestId: "a", expectedAvatarRevision: 1,
                                                          expectedThemeRevision: 0,
                                                          action: .set(swatches: [], selection: 0))
        let emptyObject = try jsonObject(empty.encoded())
        XCTAssertEqual((emptyObject["swatches"] as? [Any])?.count, 0)
        XCTAssertEqual(emptyObject["selection"] as? Int, 0)
    }

    func testWriteRequestRejectsEveryInputThePlatformRefuses() {
        let four = Array(repeating: Self.setSwatches[0], count: 4)
        func make(_ requestId: String = "ok", avatar: Int64 = 1, theme: Int64 = 0,
                  action: CompanyWorkspaceThemeWriteAction = .reset) throws -> CompanyWorkspaceThemeWriteRequest {
            try CompanyWorkspaceThemeWriteRequest(requestId: requestId, expectedAvatarRevision: avatar,
                                                  expectedThemeRevision: theme, action: action)
        }
        XCTAssertNoThrow(try make(String(repeating: "a", count: 128)))
        XCTAssertNoThrow(try make("A-z_0-9"))
        XCTAssertNoThrow(try make(UUID().uuidString))
        XCTAssertNoThrow(try make(action: .set(swatches: four, selection: 3)))
        XCTAssertNoThrow(try make(avatar: 0, theme: 0))
        for bad in ["", String(repeating: "a", count: 129), "theme set", "théme", "a.b", "a/b", "a\n"] {
            XCTAssertThrowsError(try make(bad), bad)
        }
        XCTAssertThrowsError(try make(avatar: -1))
        XCTAssertThrowsError(try make(theme: -1))
        XCTAssertThrowsError(try make(avatar: NativeAPI.maximumInteger + 1))
        XCTAssertThrowsError(try make(theme: NativeAPI.maximumInteger), "the answer could not carry theme + 1")
        let invalid: [CompanyWorkspaceThemeWriteAction] = [
            .set(swatches: four + [Self.setSwatches[1]], selection: 0),
            .set(swatches: four, selection: 4),
            .set(swatches: [], selection: 4),
            .set(swatches: [], selection: -1),
            .set(swatches: Self.setSwatches, selection: 2),
            .set(swatches: [CompanyWorkspaceThemeSwatch(unchecked: 1.0001, c: 0.1, h: 10)], selection: 0),
            .set(swatches: [CompanyWorkspaceThemeSwatch(unchecked: 0.5, c: .nan, h: 10)], selection: 0),
        ]
        for action in invalid {
            XCTAssertFalse(action.isValid, "\(action)")
            XCTAssertThrowsError(try make(action: action), "\(action)")
        }
    }

    func testSwatchIsClosedFiniteAndBounded() throws {
        XCTAssertNotNil(CompanyWorkspaceThemeSwatch(l: 0, c: 0, h: 0))
        XCTAssertNotNil(CompanyWorkspaceThemeSwatch(l: 1, c: 0.4, h: 360))
        for (l, c, h) in [(-0.001, 0.1, 1.0), (1.001, 0.1, 1), (0.5, 0.401, 1), (0.5, -0.1, 1), (0.5, 0.1, 360.5),
                          (0.5, 0.1, -1), (.nan, 0.1, 1), (0.5, .infinity, 1), (0.5, 0.1, .nan)] {
            XCTAssertNil(CompanyWorkspaceThemeSwatch(l: l, c: c, h: h), "\(l) \(c) \(h)")
        }
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(CompanyWorkspaceThemeSwatch.self, from: Data(#"{"l":0.5,"c":0.2,"h":90}"#.utf8)),
                       Self.setSwatches[0])
        for bad in [#"{"l":0.5,"c":0.2,"h":90,"a":1}"#, #"{"l":0.5,"c":0.2}"#, #"{"l":"0.5","c":0.2,"h":90}"#,
                    #"{"l":0.5,"c":0.5,"h":90}"#, #"{"l":0.5,"c":0.2,"h":361}"#] {
            XCTAssertThrowsError(try decoder.decode(CompanyWorkspaceThemeSwatch.self, from: Data(bad.utf8)), bad)
        }
    }

    func testConflictIsTheClosedMatrix409Object() throws {
        let conflict = try CompanyWorkspaceThemeConflict.decode(fixtureData("409"))
        XCTAssertEqual(conflict.avatarRevision, 2)
        XCTAssertEqual(conflict.themeRevision, 1)
        XCTAssertThrowsError(try CompanyWorkspaceThemeConflict.decode(fixtureData("403")))
        for bad in [#"{"error":"matrix_403","avatarRevision":2,"themeRevision":1}"#,
                    #"{"error":"matrix_409","avatarRevision":2,"themeRevision":1,"theme":null}"#,
                    #"{"error":"matrix_409","avatarRevision":2}"#,
                    #"{"error":"matrix_409","avatarRevision":-1,"themeRevision":1}"#,
                    #"{"error":"matrix_409","avatarRevision":2,"themeRevision":1.5}"#] {
            XCTAssertThrowsError(try CompanyWorkspaceThemeConflict.decode(Data(bad.utf8)), bad)
        }
    }

    // MARK: - Write client

    private static func body(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func setRequest() throws -> CompanyWorkspaceThemeWriteRequest {
        try CompanyWorkspaceThemeWriteRequest(requestId: "theme-set-1", expectedAvatarRevision: 1,
                                              expectedThemeRevision: 0,
                                              action: .set(swatches: Self.setSwatches, selection: 1))
    }

    @MainActor
    func testClientPutsTheFixedRouteAndSavesOnlyTheNextRevision() async throws {
        let companyID = try NativeID(Self.fixtureCompanyID)
        let derived = try fixtureData("derived")
        let expectedBody = try fixtureObject("set")
        let sentBodies = ThemeLockedBox<[Data]>([])
        ThemeURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/\(Self.fixtureCompanyID)/theme")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
            sentBodies.mutate { $0.append(Self.body(request) ?? Data()) }
            return (200, ["Content-Type": "application/json"], derived)
        }
        let client = makeClient()
        let result = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: setRequest(),
                                                                  isCurrent: { true })
        XCTAssertEqual(result, .saved(try CompanyWorkspaceThemeView.decode(derived)))
        XCTAssertEqual(sentBodies.value.count, 1)
        XCTAssertEqual(try jsonObject(XCTUnwrap(sentBodies.value.first)), expectedBody)

        // Reset: the `off` fixture is `2 → 2 + 1`.
        let off = try fixtureData("off")
        ThemeURLProtocol.state.handler = { _ in (200, ["Content-Type": "application/json"], off) }
        let reset = try CompanyWorkspaceThemeWriteRequest(requestId: "theme-reset-1", expectedAvatarRevision: 2,
                                                          expectedThemeRevision: 1, action: .reset)
        let saved = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: reset,
                                                                 isCurrent: { true })
        XCTAssertEqual(saved, .saved(try CompanyWorkspaceThemeView.decode(off)))
    }

    @MainActor
    func testClientMapsConflictRefusalAndRejectsEveryOtherAnswer() async throws {
        let companyID = try NativeID(Self.fixtureCompanyID)
        let client = makeClient()
        let request = try setRequest()
        func answer(_ status: Int, _ body: Data, type: String = "application/json") {
            ThemeURLProtocol.state.handler = { _ in (status, ["Content-Type": type], body) }
        }

        answer(409, try fixtureData("409"))
        let conflict = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: request,
                                                                    isCurrent: { true })
        XCTAssertEqual(conflict, .conflict(try CompanyWorkspaceThemeConflict.decode(fixtureData("409"))))

        for (body, type) in [(try fixtureData("403"), "application/json"), (Data("no".utf8), "text/html")] {
            answer(403, body, type: type)
            let refused = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: request,
                                                                       isCurrent: { true })
            XCTAssertEqual(refused, .forbidden)
        }

        let rejected: [(String, Int, Data)] = [
            ("stale theme revision", 200, try derivedData { object in
                var theme = object["theme"] as! [String: Any]
                theme["themeRevision"] = 2
                object["theme"] = theme
            }),
            ("moved avatar revision", 200, try derivedData { object in
                var theme = object["theme"] as! [String: Any]
                theme["avatarRevision"] = 2
                object["theme"] = theme
            }),
            ("foreign company", 200, try derivedData(companyID: Self.companyB)),
            ("malformed theme", 200, try derivedData { $0["extra"] = true }),
            ("malformed conflict", 409, Data(#"{"error":"matrix_409","avatarRevision":2}"#.utf8)),
            ("bad request", 400, Data(#"{"error":"matrix_400"}"#.utf8)),
            ("older server", 404, Data("no".utf8)),
            ("server error", 500, Data(#"{"error":"matrix_500"}"#.utf8)),
        ]
        for (name, status, body) in rejected {
            answer(status, body, type: status == 404 ? "text/html" : "application/json")
            do {
                _ = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: request,
                                                                 isCurrent: { true })
                XCTFail("\(name) must fail")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, name)
            }
        }

        // The gate is honoured before anything is sent.
        let sent = ThemeURLProtocol.state.requestCount
        do {
            _ = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: request,
                                                             isCurrent: { false })
            XCTFail("A closed gate must not dispatch")
        } catch {}
        XCTAssertEqual(ThemeURLProtocol.state.requestCount, sent)
    }

    @MainActor
    func testClientRefreshesTheBearerOnceThenReportsTerminalRejection() async throws {
        let companyID = try NativeID(Self.fixtureCompanyID)
        let derived = try fixtureData("derived")
        let rejected = ThemeLockedBox<Int>(0)
        let client = NativeDomainClient(testAuthorization: { refresh in refresh ? "bearer-token-2" : "bearer-token-1" },
                                        protocolClasses: [ThemeURLProtocol.self],
                                        onAuthenticationFailure: { _ in rejected.mutate { $0 += 1 } })
        let bodies = ThemeLockedBox<[Data]>([])
        ThemeURLProtocol.state.handler = { request in
            bodies.mutate { $0.append(Self.body(request) ?? Data()) }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-token-2"
                ? (200, ["Content-Type": "application/json"], derived)
                : (401, ["Content-Type": "text/plain"], Data())
        }
        let result = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: setRequest(),
                                                                  isCurrent: { true })
        XCTAssertEqual(result, .saved(try CompanyWorkspaceThemeView.decode(derived)))
        XCTAssertEqual(bodies.value.count, 2)
        XCTAssertEqual(bodies.value[0], bodies.value[1], "the one replay carries the same request id")
        XCTAssertEqual(rejected.value, 0)

        ThemeURLProtocol.state.handler = { _ in (401, ["Content-Type": "text/plain"], Data()) }
        do {
            _ = try await client.updateCompanyWorkspaceTheme(companyID: companyID, request: setRequest(),
                                                             isCurrent: { true })
            XCTFail("A terminal 401 must fail")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }
        XCTAssertEqual(rejected.value, 1, "the refreshed bearer is reported once")
    }

    // MARK: - Store writes

    /// Account bound, A open, and A's theme read at `(avatar, theme)` as `state`.
    @MainActor
    private func readyStore(state: String = "neutral", avatar: Int64 = 1, theme: Int64 = 0)
        async throws -> (CompanyWorkspaceThemeStore, DeferredThemeAPI, NativeID) {
        let a = try NativeID(Self.companyA)
        let api = DeferredThemeAPI()
        let store = CompanyWorkspaceThemeStore()
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let read = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(1)
        try api.answer(a, with: .success(view(a, state: state, avatar: avatar, theme: theme)))
        await read.value
        XCTAssertEqual(store.theme(for: Self.companyA)?.themeRevision, theme)
        return (store, api, a)
    }

    @MainActor
    func testPendingLogoActionCannotBorrowTheSameCompanyAfterRebinding() async throws {
        let (store, api, a) = try await readyStore()
        let original = store.generation
        XCTAssertTrue(store.isCurrent(companyID: a.rawValue, generation: original))
        store.select(companyID: try NativeID(Self.companyB))
        XCTAssertFalse(store.isCurrent(companyID: a.rawValue, generation: original))
        store.bind(accountID: "account-2", api: api)
        store.select(companyID: a)
        XCTAssertFalse(store.isCurrent(companyID: a.rawValue, generation: original))
        let second = store.generation
        store.bind(accountID: "account-2", api: DeferredThemeAPI())
        store.select(companyID: a)
        XCTAssertFalse(store.isCurrent(companyID: a.rawValue, generation: second))
        let third = store.generation
        store.signOut()
        XCTAssertFalse(store.isCurrent(companyID: a.rawValue, generation: third))
    }

    func testSavedNoticeFollowsTheServerState() {
        XCTAssertEqual(CompanyWorkspaceThemeCopy.savedNotice(for: .derived), .savedNotice)
        XCTAssertEqual(CompanyWorkspaceThemeCopy.savedNotice(for: .neutral), .noColorNotice)
        XCTAssertEqual(CompanyWorkspaceThemeCopy.savedNotice(for: .off), .resetSavedNotice)
    }

    @MainActor
    func testSetThenResetPublishTheSavedThemeAtOnceWithoutAReread() async throws {
        let (store, api, a) = try await readyStore()
        XCTAssertNil(store.activeTokens)
        XCTAssertEqual(store.activeTheme?.state, .neutral)

        let set = Task { await store.write(companyID: a, action: .set(swatches: Self.setSwatches, selection: 1),
                                           requestID: "theme-set-1") }
        await api.waitForWrites(1)
        XCTAssertEqual(store.writingCompanyID, a)
        let sent = try XCTUnwrap(api.writeRequests.first)
        XCTAssertEqual(sent.companyID, a)
        XCTAssertEqual(sent.request, try setRequest())
        let saved = try view(a, accent: "#123456", avatar: 1, theme: 1)
        try api.answerWrite(with: .success(.saved(saved)))
        let outcome = await set.value
        XCTAssertEqual(outcome, .saved(saved.theme))
        XCTAssertNil(store.writingCompanyID)
        XCTAssertEqual(store.activeTheme, saved.theme)
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#123456"))
        XCTAssertEqual(store.tokens(for: Self.companyA)?.light.accent, Self.color("#123456"))
        XCTAssertEqual(api.calls, 1, "a saved write is published without a re-read")

        let reset = Task { await store.write(companyID: a, action: .reset, requestID: "theme-reset-1") }
        await api.waitForWrites(2)
        XCTAssertEqual(api.writeRequests[1].request,
                       try CompanyWorkspaceThemeWriteRequest(requestId: "theme-reset-1", expectedAvatarRevision: 1,
                                                             expectedThemeRevision: 1, action: .reset))
        let off = try view(a, state: "off", avatar: 1, theme: 2)
        try api.answerWrite(1, with: .success(.saved(off)))
        let resetOutcome = await reset.value
        XCTAssertEqual(resetOutcome, .saved(off.theme))
        XCTAssertEqual(store.activeTheme?.state, .off)
        XCTAssertNil(store.activeTokens)
        XCTAssertEqual(api.calls, 1)
    }

    @MainActor
    func testConflictAndLostAnswersRereadWithoutReplayingTheWrite() async throws {
        let (store, api, a) = try await readyStore()
        let first = Task { await store.write(companyID: a, action: .reset) }
        await api.waitForWrites(1)
        try api.answerWrite(with: .success(.conflict(CompanyWorkspaceThemeConflict.decode(fixtureData("409")))))
        let conflict = await first.value
        XCTAssertEqual(conflict, .conflict)
        await api.waitForCalls(2)
        try api.answer(a, with: .success(view(a, accent: "#0a0b0c", avatar: 2, theme: 1)))
        while store.activeTheme?.avatarRevision != 2 { await Task.yield() }
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#0a0b0c"))
        XCTAssertEqual(api.writeCalls, 1, "a conflict is never replayed")

        let lost = Task { await store.write(companyID: a, action: .reset) }
        await api.waitForWrites(2)
        XCTAssertEqual(api.writeRequests[1].request.expectedAvatarRevision, 2, "the next write uses the re-read")
        try api.answerWrite(1, with: .failure(NativeDomainClientFailure.transportUnavailable))
        let failed = await lost.value
        XCTAssertEqual(failed, .failed)
        await api.waitForCalls(3)
        // The lost write had committed: the re-read shows it.
        try api.answer(a, with: .success(view(a, state: "off", avatar: 2, theme: 2)))
        while store.activeTheme?.state != .off { await Task.yield() }
        XCTAssertEqual(api.writeCalls, 2, "a lost answer is never replayed")
    }

    @MainActor
    func testForbiddenWriteKeepsTheThemeAndDoesNotReread() async throws {
        let (store, api, a) = try await readyStore(state: "derived", avatar: 1, theme: 1)
        let before = store.activeTheme
        let write = Task { await store.write(companyID: a, action: .reset) }
        await api.waitForWrites(1)
        try api.answerWrite(with: .success(.forbidden))
        let outcome = await write.value
        XCTAssertEqual(outcome, .forbidden)
        XCTAssertEqual(store.activeTheme, before)
        XCTAssertEqual(api.calls, 1)
        XCTAssertNil(store.writingCompanyID)
    }

    @MainActor
    func testRevisionsOnlyMoveForwardAndAStaleReadNeverErasesAWrite() async throws {
        let (store, api, a) = try await readyStore()
        // A read in flight from before the write answers with the old revisions.
        let staleRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(2)
        let write = Task { await store.write(companyID: a, action: .set(swatches: Self.setSwatches, selection: 0)) }
        await api.waitForWrites(1)
        let saved = try view(a, accent: "#123456", avatar: 1, theme: 1)
        try api.answerWrite(with: .success(.saved(saved)))
        _ = await write.value
        try api.answer(a, with: .success(view(a, state: "neutral", avatar: 1, theme: 0)))
        await staleRead.value
        XCTAssertEqual(store.activeTheme, saved.theme, "an older theme revision never overwrites a newer one")

        // A refusal from a read that started before a saved write does not erase it.
        let refusedRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(3)
        let reset = Task { await store.write(companyID: a, action: .reset) }
        await api.waitForWrites(2)
        let off = try view(a, state: "off", avatar: 1, theme: 2)
        try api.answerWrite(1, with: .success(.saved(off)))
        _ = await reset.value
        try api.answer(a, with: .failure(NativeDomainClientFailure.invalidResponse))
        await refusedRead.value
        XCTAssertEqual(store.activeTheme, off.theme)

        // An older avatar revision is dropped too.
        let olderAvatar = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(4)
        try api.answer(a, with: .success(view(a, accent: "#654321", avatar: 0, theme: 9)))
        await olderAvatar.value
        XCTAssertEqual(store.activeTheme, off.theme)

        // A refusal from a read that started after the write is the current answer.
        let laterRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(5)
        try api.answer(a, with: .failure(NativeDomainClientFailure.invalidResponse))
        await laterRead.value
        XCTAssertNil(store.activeTheme)
    }

    @MainActor
    func testWriteRefusesWithoutAReadThemeAnOpenCompanyOrWhileAnotherWriteRuns() async throws {
        let a = try NativeID(Self.companyA), b = try NativeID(Self.companyB)
        let api = DeferredThemeAPI()
        let store = CompanyWorkspaceThemeStore()
        let unbound = await store.write(companyID: a, action: .reset)
        XCTAssertEqual(unbound, .failed)
        store.bind(accountID: "account-1", api: api)
        store.select(companyID: a)
        let unread = await store.write(companyID: a, action: .reset)
        XCTAssertEqual(unread, .failed, "no theme read yet, so no revisions to send")
        let read = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(1)
        try api.answer(a, with: .success(view(a, state: "neutral", avatar: 1, theme: 0)))
        await read.value

        let other = await store.write(companyID: b, action: .reset)
        XCTAssertEqual(other, .failed, "only the open company")
        let invalid = await store.write(companyID: a, action: .set(swatches: Self.setSwatches, selection: 3))
        XCTAssertEqual(invalid, .failed)
        let badID = await store.write(companyID: a, action: .reset, requestID: "not valid")
        XCTAssertEqual(badID, .failed)
        XCTAssertEqual(api.writeCalls, 0)

        let first = Task { await store.write(companyID: a, action: .reset) }
        await api.waitForWrites(1)
        let overlapping = await store.write(companyID: a, action: .reset)
        XCTAssertEqual(overlapping, .failed, "one write at a time")
        XCTAssertEqual(api.writeCalls, 1)
        try api.answerWrite(with: .success(.saved(view(a, state: "off", avatar: 1, theme: 1))))
        _ = await first.value
        // A generated request id is a valid wire id.
        let next = Task { await store.write(companyID: a, action: .reset) }
        await api.waitForWrites(2)
        XCTAssertTrue(CompanyWorkspaceThemeContract.isValidRequestID(api.writeRequests[1].request.requestId))
        try api.answerWrite(1, with: .success(.forbidden))
        _ = await next.value
    }

    @MainActor
    func testCompanySwitchMidWriteDropsTheAnswerAndNeverPaintsAnotherCompany() async throws {
        let (store, api, a) = try await readyStore()
        let b = try NativeID(Self.companyB)
        store.select(companyID: b)
        let bRead = try XCTUnwrap(store.scheduleRefresh())
        await api.waitForCalls(2)
        try api.answer(b, with: .success(view(b, accent: "#112233", avatar: 1, theme: 1)))
        await bRead.value
        store.select(companyID: a)

        let write = Task { await store.write(companyID: a, action: .set(swatches: Self.setSwatches, selection: 0)) }
        await api.waitForWrites(1)
        store.select(companyID: b)
        XCTAssertFalse(try XCTUnwrap(api.writeGates.first)(), "the gate closes once another company is open")
        try api.answerWrite(with: .success(.saved(view(a, accent: "#aa0000", avatar: 1, theme: 1))))
        let outcome = await write.value
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(store.activeTokens?.light.accent, Self.color("#112233"), "B keeps its own theme")
        XCTAssertNil(store.writingCompanyID)
        store.select(companyID: nil)
        XCTAssertNil(store.activeTheme)
        XCTAssertNil(store.theme(for: Self.companyA))
    }

    @MainActor
    func testAccountSwitchAndSignOutMidWriteDropTheAnswer() async throws {
        for signOut in [false, true] {
            let (store, api, a) = try await readyStore()
            let write = Task { await store.write(companyID: a, action: .set(swatches: Self.setSwatches, selection: 1)) }
            await api.waitForWrites(1)
            let gate = try XCTUnwrap(api.writeGates.first)
            if signOut {
                store.signOut()
            } else {
                store.bind(accountID: "account-2", api: DeferredThemeAPI())
                store.select(companyID: a)
            }
            XCTAssertFalse(gate())
            XCTAssertNil(store.writingCompanyID)
            try api.answerWrite(with: .success(.saved(view(a, accent: "#aa0000", avatar: 1, theme: 1))))
            let outcome = await write.value
            XCTAssertEqual(outcome, .failed)
            XCTAssertNil(store.activeTheme, "a prior account's write never lands")
            XCTAssertNil(store.activeTokens)
            XCTAssertEqual(api.calls, 1, "and is not re-read under the new scope")
        }
    }

    // MARK: - Swatches

    private static func pixels(_ count: Int, _ rgba: [UInt8]) -> [UInt8] {
        Array([[UInt8]](repeating: rgba, count: count).joined())
    }

    private static func swatch(_ l: Double, _ c: Double, _ h: Double) -> CompanyWorkspaceThemeSwatch {
        CompanyWorkspaceThemeSwatch(l: l, c: c, h: h)!
    }

    func testRgbToOklchMatchesTheDesktopPort() {
        let red = CompanyWorkspaceThemeSwatches.rgbToOklch(red: 255, green: 0, blue: 0)
        XCTAssertEqual(red.l, 0.6279553606145516, accuracy: 1e-12)
        XCTAssertEqual(red.c, 0.2576833077361567, accuracy: 1e-12)
        XCTAssertEqual(red.h, 29.233885192342655, accuracy: 1e-9)
        let blue = CompanyWorkspaceThemeSwatches.rgbToOklch(red: 0, green: 113, blue: 180)
        XCTAssertEqual(blue.l, 0.5307486201498844, accuracy: 1e-12)
        XCTAssertEqual(blue.c, 0.13465457667671848, accuracy: 1e-12)
        XCTAssertEqual(blue.h, 245.37490705576553, accuracy: 1e-9)
        let white = CompanyWorkspaceThemeSwatches.rgbToOklch(red: 255, green: 255, blue: 255)
        XCTAssertEqual(white.l, 1, accuracy: 1e-7)
        XCTAssertEqual(white.c, 0, accuracy: 1e-7)
    }

    func testExtractLogoSwatchesMatchesTheDesktopOnEveryShape() {
        let side = CompanyWorkspaceThemeSwatches.side * CompanyWorkspaceThemeSwatches.side
        typealias Case = (String, [UInt8], [CompanyWorkspaceThemeSwatch])
        let cases: [Case] = [
            ("solid chromatic", Self.pixels(side, [0, 113, 180, 255]), [Self.swatch(0.531, 0.135, 245.375)]),
            ("grey", Self.pixels(side, [128, 128, 128, 255]), []),
            ("white", Self.pixels(side, [255, 255, 255, 255]), []),
            ("black", Self.pixels(side, [0, 0, 0, 255]), []),
            ("transparent", Self.pixels(side, [0, 0, 0, 0]), []),
            ("translucent colour ignored", Self.pixels(4_000, [220, 30, 40, 127]) + Self.pixels(96, [128, 128, 128, 255]), []),
            ("alpha 128 counts", Self.pixels(4_000, [220, 30, 40, 127]) + Self.pixels(96, [20, 90, 200, 128]),
             [Self.swatch(0.496, 0.184, 260.003)]),
            ("under 3 %", Self.pixels(122, [220, 30, 40, 255]) + Self.pixels(3_974, [255, 255, 255, 255]), []),
            ("at 3 %", Self.pixels(123, [220, 30, 40, 255]) + Self.pixels(3_973, [255, 255, 255, 255]),
             [Self.swatch(0.573, 0.219, 25.99)]),
            ("four colours by weight",
             Self.pixels(2_000, [220, 30, 40, 255]) + Self.pixels(1_000, [20, 90, 200, 255])
                + Self.pixels(600, [30, 160, 60, 255]) + Self.pixels(300, [240, 180, 0, 255])
                + Self.pixels(196, [255, 255, 255, 255]),
             [Self.swatch(0.573, 0.219, 25.99), Self.swatch(0.496, 0.184, 260.003),
              Self.swatch(0.618, 0.176, 146.285), Self.swatch(0.803, 0.165, 84.304)]),
            ("five colours keep the top four",
             Self.pixels(1_000, [220, 30, 40, 255]) + Self.pixels(800, [20, 90, 200, 255])
                + Self.pixels(600, [30, 160, 60, 255]) + Self.pixels(400, [240, 180, 0, 255])
                + Self.pixels(200, [150, 40, 200, 255]) + Self.pixels(1_096, [255, 255, 255, 255]),
             [Self.swatch(0.573, 0.219, 25.99), Self.swatch(0.496, 0.184, 260.003),
              Self.swatch(0.618, 0.176, 146.285), Self.swatch(0.803, 0.165, 84.304)]),
            ("empty", [], []),
            ("a trailing partial pixel is ignored", [0, 113, 180], []),
        ]
        for (name, rgba, expected) in cases {
            let swatches = CompanyWorkspaceThemeSwatches.extractLogoSwatches(rgba: rgba)
            XCTAssertEqual(swatches, expected, name)
            XCTAssertTrue(swatches.allSatisfy(\.isValid), name)
            XCTAssertTrue(CompanyWorkspaceThemeWriteAction.set(swatches: swatches, selection: 0).isValid, name)
        }
    }

    func testOklchToSRGBIsTheShellPaintByteForByte() throws {
        // The Shell's neutral and fixture palettes are `paint` of these seeds.
        let neutral = try XCTUnwrap(fixture()["neutralPalette"] as? [String: [String: String]])
        let derived = try XCTUnwrap(((fixture()["derived"] as? [String: Any])?["theme"] as? [String: Any])?["tokens"]
            as? [String: [String: String]])
        let cases: [(Double, Double, Double, String?)] = [
            (0.95, 0, 0, neutral["light"]?["accentSoft"]), (0.98, 0, 0, neutral["light"]?["sidebarWash"]),
            (0.27, 0, 0, neutral["dark"]?["accentSoft"]), (0.22, 0, 0, neutral["dark"]?["sidebarWash"]),
            (0.95, 0.035, 245, derived["light"]?["accentSoft"]), (0.98, 0.016, 245, derived["light"]?["sidebarWash"]),
            (0.27, 0.035, 245, derived["dark"]?["accentSoft"]), (0.22, 0.016, 245, derived["dark"]?["sidebarWash"]),
            // Gamut mapping: the chroma shrinks, hue and lightness hold.
            (0.5, 0.2, 90, "#7a6000"), (0.61, 0.18, 245, "#0089d8"), (0.5, 0.4, 0, "#b5005e"),
            (0.7, 0.4, 150, "#00be58"), (0.3, 0.4, 264, "#001784"), (1, 0.4, 30, "#ffffff"), (0, 0, 0, "#000000"),
        ]
        for (l, c, h, hex) in cases {
            let expected = try XCTUnwrap(hex.flatMap(CompanyWorkspaceThemeColor.init(hex:)), "\(l) \(c) \(h)")
            XCTAssertEqual(CompanyWorkspaceThemeSwatches.oklchToSRGB(Self.swatch(l, c, h)), expected, "\(l) \(c) \(h)")
        }
    }

    // MARK: - Copy

    func testCopyIsTheLockedTableInEveryLocale() {
        let expected: [CompanyWorkspaceThemeCopy.Key: [String]] = [
            .title: ["Workspace accent", "Màu nhấn không gian làm việc", "ワークスペースのアクセント", "工作区强调色", "工作區強調色"],
            .body: ["Tint this Team Space with a color from your company logo.",
                    "Tô điểm Không gian nhóm này bằng một màu lấy từ logo công ty.",
                    "会社のロゴの色でこのチームスペースを彩ります。",
                    "使用公司徽标中的颜色为该团队空间增添主题色。",
                    "使用公司標誌中的色彩為此團隊空間增添主題色。"],
            .stateDerived: ["Matched to company logo", "Đang khớp với logo công ty", "会社のロゴに合わせています",
                            "已匹配公司徽标", "已符合公司標誌"],
            .stateNeutral: ["Neutral", "Trung tính", "ニュートラル", "中性", "中性"],
            .stateOff: ["Default neutral", "Trung tính mặc định", "デフォルト（ニュートラル）", "默认中性", "預設中性"],
            .swatchesLabel: ["Colors from logo", "Màu từ logo", "ロゴからの色", "来自徽标的颜色", "來自標誌的色彩"],
            .swatchAccessibility: ["Logo color {index} of {total}", "Màu logo {index} trên {total}",
                                   "ロゴの色 {index} / {total}", "徽标颜色 {index} / {total}", "標誌色彩 {index} / {total}"],
            .applyAction: ["Match company logo", "Khớp logo công ty", "会社ロゴに合わせる", "匹配公司徽标", "符合公司標誌"],
            .resetAction: ["Reset to neutral", "Đặt lại trung tính", "ニュートラルに戻す", "重置为中性", "重設為中性"],
            .noLogoHint: ["Add a company logo to derive a workspace accent.",
                          "Thêm logo công ty để tạo màu nhấn cho không gian làm việc.",
                          "ワークスペースのアクセントを作るには会社のロゴを追加してください。",
                          "添加公司徽标后即可生成工作区强调色。",
                          "新增公司標誌後即可產生工作區強調色。"],
            .savedNotice: ["Workspace accent updated.", "Đã cập nhật màu nhấn không gian làm việc.",
                           "ワークスペースのアクセントを更新しました。", "工作区强调色已更新。", "工作區強調色已更新。"],
            .resetSavedNotice: ["Workspace accent reset to neutral.", "Đã đặt lại màu nhấn về trung tính.",
                                "ワークスペースのアクセントをニュートラルに戻しました。", "工作区强调色已重置为中性。",
                                "工作區強調色已重設為中性。"],
            .noColorNotice: ["This logo has no distinct color, so the workspace stays neutral.",
                             "Logo này không có màu nổi bật nên không gian làm việc giữ màu trung tính.",
                             "ロゴに目立つ色がないため、ワークスペースはニュートラルのままになります。",
                             "此徽标没有明显色彩，工作区保持中性。",
                             "此標誌沒有明顯色彩，工作區維持中性。"],
            .forbiddenNotice: ["Only company owners and admins can change the workspace accent.",
                               "Chỉ chủ sở hữu và quản trị viên công ty mới có thể đổi màu nhấn.",
                               "ワークスペースのアクセントを変更できるのはオーナーと管理者のみです。",
                               "仅公司所有者和管理员可更改工作区强调色。",
                               "僅公司擁有者與管理員可變更工作區強調色。"],
            .conflictNotice: ["The logo or theme changed elsewhere. We refreshed it — try again.",
                              "Logo hoặc giao diện vừa thay đổi ở nơi khác. Đã làm mới — hãy thử lại.",
                              "ロゴまたはテーマが他で更新されました。最新状態を読み込みましたので、もう一度お試しください。",
                              "徽标或主题已在其他地方更改。已刷新，请重试。",
                              "標誌或主題已在其他位置變更。已重新整理，請再試一次。"],
            .failedNotice: ["Couldn't update the workspace accent. Check your connection and try again.",
                            "Không thể cập nhật màu nhấn. Kiểm tra kết nối rồi thử lại.",
                            "ワークスペースのアクセントを更新できませんでした。接続を確認してもう一度お試しください。",
                            "无法更新工作区强调色。请检查网络后重试。",
                            "無法更新工作區強調色。請檢查網路後再試一次。"],
        ]
        XCTAssertEqual(CompanyWorkspaceThemeCopy.Key.allCases.count, 16)
        XCTAssertEqual(Set(expected.keys), Set(CompanyWorkspaceThemeCopy.Key.allCases))
        XCTAssertEqual(CompanyWorkspaceThemeCopy.locales, ["en", "vi", "ja", "zh-Hans", "zh-Hant"])
        for key in CompanyWorkspaceThemeCopy.Key.allCases {
            XCTAssertEqual(Set(CompanyWorkspaceThemeCopy.tables[key]?.keys.map { $0 } ?? []),
                           Set(CompanyWorkspaceThemeCopy.locales), "\(key)")
            for (offset, locale) in CompanyWorkspaceThemeCopy.locales.enumerated() {
                let value = CompanyWorkspaceThemeCopy.text(key, locale: locale)
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value, expected[key]?[offset], "\(locale) \(key)")
            }
        }
    }

    func testCopyLocalesStateAndSwatchLabels() {
        XCTAssertEqual(CompanyWorkspaceThemeCopy.tableLocale("zh"), "zh-Hans")
        XCTAssertEqual(CompanyWorkspaceThemeCopy.tableLocale("zh-Hant-TW"), "zh-Hant")
        XCTAssertEqual(CompanyWorkspaceThemeCopy.text(.title, locale: "zh"), "工作区强调色")
        XCTAssertEqual(CompanyWorkspaceThemeCopy.text(.title, locale: "fr"), "Workspace accent")
        XCTAssertEqual(CompanyWorkspaceThemeCopy.state(.derived, locale: "vi"), "Đang khớp với logo công ty")
        XCTAssertEqual(CompanyWorkspaceThemeCopy.state(.neutral, locale: "ja"), "ニュートラル")
        XCTAssertEqual(CompanyWorkspaceThemeCopy.state(.off, locale: "zh-Hant"), "預設中性")
        let labels = CompanyWorkspaceThemeCopy.locales.map {
            CompanyWorkspaceThemeCopy.swatchAccessibility(index: 2, total: 4, locale: $0)
        }
        XCTAssertEqual(labels, ["Logo color 2 of 4", "Màu logo 2 trên 4", "ロゴの色 2 / 4", "徽标颜色 2 / 4", "標誌色彩 2 / 4"])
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
            let found = source[start..<end].split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                .filter { $0.offset % 2 == 1 }.map { String($0.element) }
            XCTAssertGreaterThan(found.count, 10, name)
            terms += found
        }
        return terms.map { $0.lowercased() }
    }

    func testCopyAndSourcesCarryNoAppReviewTerms() throws {
        let terms = try Self.reviewTerms()
        var texts: [(String, String)] = []
        for key in CompanyWorkspaceThemeCopy.Key.allCases {
            for locale in CompanyWorkspaceThemeCopy.locales {
                texts.append(("\(locale) \(key)", CompanyWorkspaceThemeCopy.text(key, locale: locale)))
            }
        }
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        for path in ["Sources/AtumNativeAPI/CompanyWorkspaceTheme.swift",
                     "Sources/AtumNativeAPI/CompanyWorkspaceThemeStore.swift",
                     "Sources/AtumNativeAPI/CompanyWorkspaceThemeSwatches.swift",
                     "Sources/AtumNativeAPI/CompanyWorkspaceThemeCopy.swift",
                     "App/Company/CompanyWorkspaceThemeSettingsSection.swift",
                     "Tests/AtumNativeAPI/CompanyWorkspaceThemeTests.swift"] {
            texts.append((path, try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)))
        }
        for (name, text) in texts {
            let lowered = text.lowercased()
            for term in terms {
                XCTAssertFalse(lowered.contains(term), "\(name) contains \(term)")
            }
        }
    }

    // MARK: - Builders

    private func fixtureWithCompany(_ key: String, _ companyID: NativeID) throws -> Data {
        var object = try XCTUnwrap(fixture()[key] as? [String: Any])
        object["companyId"] = companyID.rawValue
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func view(_ companyID: NativeID, state: String = "derived", accent: String = "#00436e",
                      avatar: Int64 = 1, theme themeRevision: Int64 = 1) throws -> CompanyWorkspaceThemeView {
        try CompanyWorkspaceThemeView.decode(derivedData(companyID: companyID.rawValue) { object in
            var theme = object["theme"] as! [String: Any]
            theme["state"] = state
            theme["avatarRevision"] = avatar
            theme["themeRevision"] = themeRevision
            if state == "derived" {
                var tokens = theme["tokens"] as! [String: Any]
                var light = tokens["light"] as! [String: Any]
                light["accent"] = accent
                tokens["light"] = light
                theme["tokens"] = tokens
            } else {
                theme["tokens"] = NSNull()
            }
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

    // Writes (T-M2), held the same way.
    private var pendingWrites = [CheckedContinuation<CompanyWorkspaceThemeWriteResult, any Error>?]()
    private(set) var writeRequests = [(companyID: NativeID, request: CompanyWorkspaceThemeWriteRequest)]()
    private(set) var writeGates = [NativeDispatchGate]()
    var writeCalls: Int { writeRequests.count }

    func updateCompanyWorkspaceTheme(companyID: NativeID, request: CompanyWorkspaceThemeWriteRequest,
                                     isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyWorkspaceThemeWriteResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingWrites.append(continuation)
            writeGates.append(isCurrent)
            writeRequests.append((companyID, request))
        }
    }

    func waitForWrites(_ count: Int) async {
        while writeCalls < count { await Task.yield() }
    }

    func answerWrite(_ index: Int = 0, with outcome: Result<CompanyWorkspaceThemeWriteResult, any Error>) throws {
        let continuation = try XCTUnwrap(pendingWrites[index])
        pendingWrites[index] = nil
        continuation.resume(with: outcome)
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

/// What the URL protocol saw, read back on the test's actor.
private final class ThemeLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) { _value = value }

    var value: Value { lock.withLock { _value } }

    func mutate(_ change: (inout Value) -> Void) {
        lock.withLock { change(&_value) }
    }
}
