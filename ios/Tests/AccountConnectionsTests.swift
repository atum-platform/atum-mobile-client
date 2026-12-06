import AtumChat
import AtumDesign
import Foundation
import XCTest
@testable import AtumNativeAPI

/// W4-E6: the account's connections (`atum.account-connections/1`) as the
/// phone reads and draws them, ported from the desktop's `view.ts` and its
/// tests (`apps/desktop/src/app/connections/view.test.ts`, #106).
final class AccountConnectionsTests: XCTestCase {
    /// The desktop's typed example (`ACCOUNT_CONNECTIONS_FIXTURE`), on the wire.
    static let fixture = Data("""
    {"profile":"atum.account-connections/1","connections":[
      {"id":"codex","kind":"plan","provider":"codex","custody":"device","status":"connected",
       "devices":[{"deviceServiceId":"11111111-1111-4111-8111-11111111abcd","displayName":"MacBook Pro","status":"connected","observedAt":1795000000000}],
       "models":[{"id":"gpt-6","displayName":"GPT-6"},{"id":"gpt-6-mini","displayName":"GPT-6 mini"}],
       "reach":{"chat":"relay","work":"native","agents":"all"}},
      {"id":"claude","kind":"plan","provider":"claude","custody":"device","status":"connected",
       "devices":[{"deviceServiceId":"22222222-2222-4222-8222-22222222abcd","displayName":"Mac mini","status":"stale","observedAt":1794900000000}],
       "models":[{"id":"claude-sonnet-5-5","displayName":"Claude Sonnet 5.5"}],
       "reach":{"chat":"relay","work":"native","agents":"all"}},
      {"id":"antigravity","kind":"plan","provider":"antigravity","custody":"device","status":"not_connected",
       "devices":[],"models":[],"reach":{"chat":"none","work":"none","agents":"all"}},
      {"id":"opencode_go","kind":"apiKey","provider":"opencode_go","custody":"cloud","status":"not_connected","reach":{"chat":"direct","work":"none","agents":"all"}},
      {"id":"google","kind":"integration","provider":"google","custody":"cloud","status":"connected","reach":{"chat":"direct","work":"none","agents":"all"}},
      {"id":"owner_chats","kind":"tools","provider":"owner_chats","custody":"cloud","status":"connected","reach":{"chat":"direct","work":"none","agents":"all"}},
      {"id":"home_hub:strap","kind":"tools","provider":"home_hub:strap","custody":"cloud","status":"connected","reach":{"chat":"direct","work":"none","agents":"all"}}
    ]}
    """.utf8)

    private func registry(_ data: Data = fixture) throws -> AccountConnections {
        try NativeAPI.decode(AccountConnections.self, from: data)
    }

    /// The fixture with one substring replaced, for the strictness cases.
    private func mutated(_ from: String, _ to: String) -> Data {
        let text = String(decoding: Self.fixture, as: UTF8.self)
        precondition(text.contains(from), from)
        return Data(text.replacingOccurrences(of: from, with: to).utf8)
    }

    // MARK: The contract

    func testTheDesktopsFixtureDecodes() throws {
        let value = try registry()
        XCTAssertEqual(value.connections.map(\.id),
                       ["codex", "claude", "antigravity", "opencode_go", "google", "owner_chats", "home_hub:strap"])
        XCTAssertEqual(value.connections[1].devices.first?.stale, true)
        XCTAssertEqual(value.connections[0].plan, .codex)
        XCTAssertNil(value.connections[3].plan)
    }

    func testClaudeRegistryAndPickerIDsResolveToTheSamePlan() throws {
        for alias in [Self.fixture, mutated(#""claude""#, #""claude-plan""#),
                      mutated(#""id":"claude""#, #""id":"claude-plan""#)] {
            let value = try registry(alias)
            XCTAssertEqual(value.connections[1].plan, .claude)
            XCTAssertEqual(AccountConnectionsView.planRow(value, .claude).state, .stale)
        }
        XCTAssertEqual(AccountPlan.claude.pickerID, "claude-plan")
        XCTAssertEqual(AccountPlan.claude.rawValue, "claude")
    }

    func testAnAnswerOutsideTheContractIsNotShownAtAll() {
        let broken: [(String, String)] = [
            (#""profile":"atum.account-connections/1""#, #""profile":"atum.account-connections/2""#),
            (#""provider":"claude""#, #""provider":"codex""#),
            (#""displayName":"Mac mini""#, #""displayName":"an@example.invalid""#),
            (#""status":"stale""#, #""status":"asleep""#),
            (#""custody":"device","status":"not_connected""#, #""custody":"cloud","status":"not_connected""#),
            (#""agents":"all"}},"#, #""agents":"some"}},"#),
            (#""id":"home_hub:strap","kind":"tools","provider":"home_hub:strap""#,
             #""id":"home_hub:Strap","kind":"tools","provider":"home_hub:Strap""#),
            (#""observedAt":1795000000000"#, #""observedAt":1795000000000.5"#),
            (#""models":[],"reach""#, #""models":[],"token":"x","reach""#),
        ]
        for (from, to) in broken {
            XCTAssertThrowsError(try registry(mutated(from, to)), "\(from) → \(to)")
        }
    }

    func testDisplayLabelsUseTheDesktopsUTF16Bounds() throws {
        let deviceLabel = String(repeating: "🚀", count: 64)
        let modelLabel = String(repeating: "🚀", count: 100)
        let deviceField = #""displayName":"MacBook Pro""#
        let modelField = #""displayName":"GPT-6""#
        let deviceAnswer = try registry(mutated(deviceField, #""displayName":"\#(deviceLabel)""#))
        let modelAnswer = try registry(mutated(modelField, #""displayName":"\#(modelLabel)""#))
        XCTAssertEqual(deviceAnswer.connections[0].devices.first?.displayName, deviceLabel)
        XCTAssertEqual(modelAnswer.connections[0].models.first?.displayName, modelLabel)
        XCTAssertThrowsError(try registry(mutated(deviceField, #""displayName":"\#(deviceLabel)a""#)))
        XCTAssertThrowsError(try registry(mutated(modelField, #""displayName":"\#(modelLabel)a""#)))
    }

    func testObservedAtAcceptsIntegralDecimalsWithinTheSafeIntegerRange() throws {
        let field = #""observedAt":1795000000000"#
        let accepted: [(String, Int64)] = [("1.0", 1), ("9007199254740991.0", 9_007_199_254_740_991)]
        for (json, value) in accepted {
            let answer = try registry(mutated(field, #""observedAt":\#(json)"#))
            XCTAssertEqual(answer.connections[0].devices.first?.observedAt, value)
        }
        for json in ["1.5", "-1.0", "9007199254740992.0", "true", #""1.0""#] {
            XCTAssertThrowsError(try registry(mutated(field, #""observedAt":\#(json)"#)), json)
        }
    }

    // MARK: Rows (desktop view.test.ts)

    func testTheSignInFallbackListsSignedInFirstThenLastSeenThenTheRest() throws {
        XCTAssertEqual(AccountConnectionsView.planRows(try registry()).map { [$0.plan.rawValue, $0.state.rawValue] },
                       [["codex", "signedIn"], ["claude", "stale"], ["antigravity", "notConnected"]])
        XCTAssertEqual(AccountConnectionsView.planRows(nil).map(\.state), [.notConnected, .notConnected, .notConnected])
        XCTAssertEqual(AccountConnectionsView.planRows(nil).map(\.plan), [.codex, .claude, .antigravity])
    }

    /// Desktop's AI plans order (`accountPlanUse` rank): a last-seen plan is
    /// ready, so it sits above a plan that needs signing in again.
    func testNeedsAttentionSortsAfterReadyPlansAndOffersConnect() throws {
        let value = try registry(mutated(#""provider":"codex","custody":"device","status":"connected""#,
                                         #""provider":"codex","custody":"device","status":"needs_attention""#))
        let rows = AccountConnectionsView.planRows(value)
        XCTAssertEqual(rows.map(\.state), [.stale, .needsAttention, .notConnected])
        XCTAssertEqual(rows.map(\.offersConnect), [false, true, true])
        XCTAssertEqual(rows.map(\.isReady), [true, false, false])
        XCTAssertEqual(AccountConnectionsView.line(rows[1]), .needsAttention)
    }

    /// The owner's account consent rides on the Mac-facts read; only a record
    /// for the plan that was asked about counts.
    func testThePlanConsentReadsOnOnlyForItsOwnPlan() throws {
        func snapshot(_ state: String, provider: String = "claude") throws -> WorkPlanMachinesSnapshot {
            try JSONDecoder().decode(WorkPlanMachinesSnapshot.self, from: Data("""
                {"issuedAt":1,"consent":{"provider":"\(provider)","state":"\(state)","agents":"all","devices":[],
                 "alsoWhenScheduled":true,"revision":3},"facts":[]}
                """.utf8))
        }
        XCTAssertTrue(try snapshot("on").consentOn(for: .claude))
        XCTAssertFalse(try snapshot("off").consentOn(for: .claude))
        XCTAssertThrowsError(try snapshot("on").consentOn(for: .codex))
        XCTAssertThrowsError(try snapshot("maybe"))
        let revoked = try JSONDecoder().decode(WorkPlanConsentRecord.self, from: Data("""
            {"provider":"antigravity","state":"off","agents":[],"devices":[],"alsoWhenScheduled":false,"revision":4}
            """.utf8))
        XCTAssertEqual(revoked.provider, .antigravity)
        XCTAssertEqual(revoked.state, .off)
        let body = try JSONEncoder().encode(WorkPlanConsentRevokeRequest(provider: "antigravity"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String],
                       ["operation": "work_consent_revoke", "provider": "antigravity"])
    }

    func testEachMacIsNamedByItsOwnNameNeverThisMac() throws {
        let value = try registry()
        XCTAssertEqual(AccountConnectionsView.line(AccountConnectionsView.planRow(value, .codex)), .onMacs("MacBook Pro"))
        XCTAssertEqual(AccountConnectionsView.line(AccountConnectionsView.planRow(value, .claude)), .lastSeen("Mac mini"))
        XCTAssertEqual(AccountConnectionsView.line(AccountConnectionsView.planRow(value, .antigravity)), .notConnected)
    }

    func testOnMacsNamesOnlyFreshMacsAndLastSeenNamesThemAll() {
        let fresh = AccountConnectionDevice(deviceServiceID: "a", displayName: "Studio", stale: false, observedAt: 1)
        let asleep = AccountConnectionDevice(deviceServiceID: "b", displayName: "Mac mini", stale: true, observedAt: 1)
        let other = AccountConnectionDevice(deviceServiceID: "c", displayName: "MacBook Air", stale: false, observedAt: 1)
        let mixed = AccountConnections(connections: [
            AccountConnection(id: "claude", kind: .plan, status: .connected, devices: [asleep, fresh, other])])
        let row = AccountConnectionsView.planRow(mixed, .claude)
        XCTAssertEqual(row.macs.map(\.name), ["Studio", "MacBook Air", "Mac mini"])
        XCTAssertEqual(AccountConnectionsView.line(row), .onMacs("Studio, MacBook Air"))
        let allAsleep = AccountConnections(connections: [
            AccountConnection(id: "claude", kind: .plan, status: .connected, devices: [asleep, asleep])])
        XCTAssertEqual(AccountConnectionsView.line(AccountConnectionsView.planRow(allAsleep, .claude)),
                       .lastSeen("Mac mini, Mac mini"))
    }

    func testAPlanWithNoMacLeftReadsNotConnectedWhateverItsStatusSays() {
        let value = AccountConnections(connections: AccountPlan.allCases.map {
            AccountConnection(id: $0.rawValue, kind: .plan, status: .connected,
                              models: [AccountConnectionModel(id: "m", displayName: "M")])
        })
        XCTAssertTrue(AccountConnectionsView.planRows(value).allSatisfy { $0.state == .notConnected && $0.models.isEmpty })
    }

    func testOpenCodeGoIsInTheCloudOnlyOnceConnected() throws {
        XCTAssertFalse(AccountConnectionsView.openCodeGoConnected(try registry()))
        XCTAssertTrue(AccountConnectionsView.openCodeGoConnected(try registry(mutated(
            #""provider":"opencode_go","custody":"cloud","status":"not_connected""#,
            #""provider":"opencode_go","custody":"cloud","status":"connected""#))))
        XCTAssertFalse(AccountConnectionsView.openCodeGoConnected(nil))
    }

    func testDataAndToolsAlwaysListsYourChatsAndTheHomeHubsTheRegistryHas() throws {
        XCTAssertEqual(AccountConnectionsView.toolRows(try registry()),
                       [.ownerChats, .homeHub(id: "home_hub:strap", name: "Strap", connected: true)])
        XCTAssertEqual(AccountConnectionsView.toolRows(nil), [.ownerChats])
        let hubFirst = AccountConnections(connections: [
            AccountConnection(id: "home_hub:situation-hub", kind: .tools, status: .notConnected)])
        XCTAssertEqual(AccountConnectionsView.toolRows(hubFirst),
                       [.ownerChats, .homeHub(id: "home_hub:situation-hub", name: "Situation hub", connected: false)])
        XCTAssertEqual(AccountConnectionsView.homeHubName("home_hub:situation-hub"), "Situation hub")
    }

    func testThePickerOffersConnectOnlyForPlansWithNothingToPick() throws {
        // A last-seen plan keeps its models: an asleep Mac never greys a plan.
        XCTAssertEqual(AccountConnectionsView.pickerConnectPlans(try registry()), [.antigravity])
        XCTAssertEqual(AccountConnectionsView.planRow(try registry(), .claude).models.map(\.id), ["claude-sonnet-5-5"])
    }

    // MARK: Words, from the pin

    private func text(_ copy: AtumCopy, _ phrase: AccountConnectionsCopy.Phrase, _ locale: String) throws -> String {
        try copy.text(phrase.key, locale: locale, arguments: phrase.arguments.map { .text($0) })
    }

    func testEveryLineAndSheetWordResolvesInEveryLocale() throws {
        let copy = try AtumCopy()
        let lines: [AccountPlanLine] = [.onMacs("Mac mini"), .lastSeen("Mac mini"), .needsAttention, .notConnected]
        var phrases = lines.map(AccountConnectionsCopy.line)
        for plan in AccountPlan.allCases {
            phrases += [AccountConnectionsCopy.sheetTitle(plan), AccountConnectionsCopy.done(plan),
                        AccountConnectionsCopy.inUse(plan),
                        AccountConnectionsCopy.pickerUse(plan)]
        }
        phrases += [AccountConnectionsCopy.aiPlans, AccountConnectionsCopy.dataAndTools,
                    AccountConnectionsCopy.needsRenew, AccountConnectionsCopy.stopUsing,
                    AccountConnectionsCopy.inCloud, AccountConnectionsCopy.connect,
                    AccountConnectionsCopy.ownerChatsTitle, AccountConnectionsCopy.ownerChatsLine,
                    AccountConnectionsCopy.homeToolsLine, AccountConnectionsCopy.needsMac,
                    AccountConnectionsCopy.close, AccountConnectionsCopy.tryAgain, AccountConnectionsCopy.readFailed]
        for locale in copy.locales {
            for phrase in phrases {
                let value = try text(copy, phrase, locale)
                XCTAssertFalse(value.isEmpty, "\(locale) \(phrase.key)")
                XCTAssertFalse(value.contains("%"), "\(locale) \(phrase.key): \(value)")
            }
        }
    }

    func testTheDesktopsEnglishAndVietnameseWords() throws {
        let copy = try AtumCopy()
        let value = try registry()
        let line = { (plan: AccountPlan, locale: String) in
            try self.text(copy, AccountConnectionsCopy.line(AccountConnectionsView.line(
                AccountConnectionsView.planRow(value, plan))), locale)
        }
        XCTAssertEqual(try line(.codex, "en"), "On MacBook Pro")
        XCTAssertEqual(try line(.claude, "en"), "Last seen on Mac mini")
        XCTAssertEqual(try line(.antigravity, "vi"), "Chưa kết nối")
        XCTAssertEqual(try line(.codex, "vi"), "Trên MacBook Pro")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.sheetTitle(.claude), "en"), "Connect Claude")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.done(.codex), "en"), "ChatGPT is connected")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.pickerUse(.antigravity), "vi"), "Dùng gói Antigravity của bạn")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.needsMac, "en"), "Open Atum on your Mac to connect.")
        // Wave 4 catch-up (desktop `connections-section.tsx`): the headings and the in-use row.
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.aiPlans, "en"), "AI plans")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.aiPlans, "vi"), "Gói AI")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.dataAndTools, "en"), "Apps & data")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.dataAndTools, "vi"), "Ứng dụng và dữ liệu")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.line(.needsRenew), "en"), "Connect again")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.inUse(.codex), "en"), "ChatGPT · your assistants use it")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.inUse(.claude), "vi"), "Claude · trợ lý đang sử dụng")
        XCTAssertEqual(try text(copy, AccountConnectionsCopy.stopUsing, "vi"), "Ngừng dùng")
    }

    func testAPlanKeyTakesOnlyTheChoiceItWasExportedFor() throws {
        let copy = try AtumCopy()
        let key = "src.matrix.mobile-copy.mobileScreensCopy.connections.sheet.title.plan=codex"
        XCTAssertEqual(try copy.text(key, locale: "en", arguments: [.text("codex")]), "Connect ChatGPT")
        XCTAssertThrowsError(try copy.text(key, locale: "en", arguments: [.text("claude")]))
        XCTAssertThrowsError(try copy.text(key, locale: "en", arguments: [.text("gemini")]))
        XCTAssertThrowsError(try copy.text(key, locale: "en"))
    }

    // MARK: Relay turn lines (relay-copy.ts, wave 4b)

    private func resolve(_ copy: AtumCopy, _ phrase: RelayTurnLine.Phrase, _ locale: String) throws -> String {
        var failure: Error?
        let value = phrase.resolve { key, arguments in
            do {
                return try copy.text(key, locale: locale, arguments: arguments.map {
                    switch $0 {
                    case let .text(value): .text(value)
                    case let .number(value): .number(value)
                    case .phrase: .text("")
                    }
                })
            } catch { failure = error; return "" }
        }
        if let failure { throw failure }
        return value
    }

    func testRelayTurnLinesSayTheDesktopsWords() throws {
        let copy = try AtumCopy()
        let line = { (chrome: RelayTurnChrome) -> String? in
            try RelayTurnLine.phrase(chrome, plan: "ChatGPT", model: "GPT-6 Luna").map { try self.resolve(copy, $0, "en") }
        }
        XCTAssertNil(try line(.none))
        XCTAssertEqual(try line(.waiting()), "Waiting for your Mac")
        XCTAssertEqual(try line(.waiting(waitingForAnswer: true)), "Waiting for your answer")
        XCTAssertEqual(try line(.waiting(waitingForAnswer: true, invalidAnswer: true)), "Reply again with a valid answer")
        XCTAssertEqual(try line(.needsOK), "Needs your OK on your Mac")
        XCTAssertEqual(try line(.limit(resetsAt: "14:00")), "ChatGPT limit reached · continues at 14:00")
        XCTAssertEqual(try line(.limit(resetsAt: nil)), "ChatGPT limit reached · continues when it resets")
        XCTAssertEqual(try line(.fallback(.macOff)), "GPT-6 Luna answered · your Mac was off")
        XCTAssertEqual(try line(.fallback(.limit)), "GPT-6 Luna answered · ChatGPT limit reached")
        XCTAssertEqual(try line(.late(finishedAt: "09:12")), "Finished on your Mac at 09:12")
        XCTAssertEqual(try line(.queued), "Waiting for the reply above")
        XCTAssertTrue(RelayTurnChrome.waiting(waitingForAnswer: true).isLive)
        XCTAssertFalse(RelayTurnChrome.late(finishedAt: "09:12").isLive)
    }

    func testEveryRelayLineResolvesInEveryLocale() throws {
        let copy = try AtumCopy()
        let chromes: [RelayTurnChrome] = [
            .waiting(), .waiting(waitingForAnswer: true), .waiting(waitingForAnswer: true, invalidAnswer: true),
            .needsOK, .limit(resetsAt: "14:00"), .limit(resetsAt: nil), .stopping, .stopped, .queued,
            .late(finishedAt: "09:12"), .empty, .failed,
        ] + ([.macOff, .macSlow, .consentOff, .switchOff, .limit, .other] as [RelayTurnChrome.FallbackReason])
            .map(RelayTurnChrome.fallback)
        for locale in copy.locales {
            // `mac_slow` is pending until the export carries it; the app reads it
            // from `PhoneModelPickerPendingCopy` (RelayHonestCopyTests).
            for chrome in chromes where chrome != .fallback(.macSlow) || copy.contains(Self.macSlowKey) {
                let phrase = try XCTUnwrap(RelayTurnLine.phrase(chrome, plan: "Claude", model: "GPT-6 Luna"))
                XCTAssertFalse(try resolve(copy, phrase, locale).isEmpty, "\(locale) \(chrome)")
            }
        }
    }

    private static let macSlowKey = "src.matrix.mobile-copy.mobileScreensCopy.relay.fallbackWhy.mac_slow"

    /// Desktop #223 (owner 1 Dec): a Mac that was on but did not answer in time
    /// has its own reason, never "your Mac was off", and never names the plan.
    func testASlowMacIsNotCalledOff() throws {
        let copy = try AtumCopy()
        let phrase = try XCTUnwrap(RelayTurnLine.phrase(.fallback(.macSlow), plan: "ChatGPT", model: "GPT-6 Luna"))
        guard case let .phrase(why)? = phrase.arguments.last else { return XCTFail("no reason phrase") }
        XCTAssertEqual(why.key, Self.macSlowKey)
        XCTAssertTrue(why.arguments.isEmpty)
        if copy.contains(Self.macSlowKey) {
            XCTAssertEqual(try resolve(copy, phrase, "en"), "GPT-6 Luna answered · your Mac didn’t answer in time")
            XCTAssertEqual(try resolve(copy, phrase, "vi"), "GPT-6 Luna trả lời · máy Mac của bạn chưa trả lời kịp")
        }
    }

    func testTheUsagePhraseAndItsScheduledRuns() throws {
        let copy = try AtumCopy()
        let usage = { (value: RelayTurnLine.Usage, runs: Int64?) -> String in
            try RelayTurnLine.usage(value, scheduledRuns: runs).map { try self.resolve(copy, $0, "en") }
                .joined(separator: " · ")
        }
        XCTAssertEqual(try usage(.used(percent: 42, resetsAt: "Mon 9:00"), nil), "42% used · resets Mon 9:00")
        XCTAssertEqual(try usage(.used(percent: 140, resetsAt: nil), nil), "100% used")
        XCTAssertEqual(try usage(.limit(resetsAt: nil), 3), "Limit reached · 3 scheduled runs")
        // Desktop's own English for one run.
        XCTAssertEqual(try usage(.unknown, 1), "Usage not reported · 1 scheduled runs")
        XCTAssertEqual(try usage(.unknown, 0), "Usage not reported · 0 scheduled runs")
        XCTAssertEqual(try RelayTurnLine.usage(.unknown, scheduledRuns: 2).map { try resolve(copy, $0, "vi") }.last,
                       "2 lượt chạy theo lịch")
    }
}

/// The read is the desktop's own request on the existing device-services
/// transport: a POST of exactly `{"operation":"account_connections_read"}`.
@MainActor final class AccountConnectionsTransportTests: XCTestCase {
    func testReadinessPostsExactOperationAndSeparatesUnsupportedFromUnavailable() async throws {
        let probe = PollProbe()
        let client = NativeDomainClient(
            testAuthorization: { forceRefresh in
                probe.refreshes.append(forceRefresh)
                return "rotating-token"
            },
            protocolClasses: [AccountConnectionsProtocol.self],
            testStoredAuthorization: { probe.stored },
            onAuthenticationFailure: { _ in probe.failures += 1 })
        let response = try WorkPlanReadinessTests.fixture("response")
        AccountConnectionsProtocol.reset(answers: [(200, response)])
        let answer = await client.workPlanReadiness()
        XCTAssertEqual(answer, .available(try NativeAPI.decode(WorkPlanReadiness.self, from: response)))
        let seen = try XCTUnwrap(AccountConnectionsProtocol.seen)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/matrix/v1/device-services")
        XCTAssertEqual(seen.authorization, "Bearer stored-token")
        XCTAssertEqual(seen.body, try WorkPlanReadinessTests.fixture("request", trim: true))
        XCTAssertNil(seen.version)

        for status in [400, 404, 405, 501, 401, 403, 408, 429, 500, 503, 200] {
            // Older servers reject the unknown operation with invalid input.
            let error = status == 400 ? #"{"error":"invalid"}"# : "{}"
            AccountConnectionsProtocol.reset(answers: [(status, Data(error.utf8)), (200, response)])
            let refused = await client.workPlanReadiness()
            if [400, 404, 405, 501].contains(status) {
                XCTAssertNotEqual(refused, .unavailable, "HTTP \(status) signals an unsupported operation")
                XCTAssertNil(refused.snapshot)
            } else {
                XCTAssertEqual(refused, .unavailable, "HTTP \(status)")
            }
            XCTAssertEqual(AccountConnectionsProtocol.requests, 1, "HTTP \(status) must not replay")
        }
        probe.stored = nil
        AccountConnectionsProtocol.reset(answers: [(200, response)])
        let noBearer = await client.workPlanReadiness()
        XCTAssertEqual(noBearer, .unavailable)
        XCTAssertEqual(AccountConnectionsProtocol.requests, 0)
        XCTAssertEqual(probe.refreshes, [])
        XCTAssertEqual(probe.failures, 0)
    }

    func testTheReadPostsTheDesktopsOperationAndDecodesTheRegistry() async throws {
        let client = NativeDomainClient(testAuthorization: { _ in "native-token" },
                                        protocolClasses: [AccountConnectionsProtocol.self])
        AccountConnectionsProtocol.reset(answers: [
            (200, AccountConnectionsTests.fixture),
            (200, Data(#"{"profile":"atum.account-connections/1","connections":[{"id":"x"}]}"#.utf8)),
            (503, Data(#"{"error":"matrix_503"}"#.utf8)),
        ])
        let value = try await client.accountConnections()
        XCTAssertEqual(value.connections.count, 7)
        XCTAssertEqual(AccountConnectionsProtocol.requests, 1)
        let seen = try XCTUnwrap(AccountConnectionsProtocol.seen)
        XCTAssertEqual(seen.method, "POST")
        XCTAssertEqual(seen.path, "/api/matrix/v1/device-services")
        XCTAssertEqual(seen.authorization, "Bearer native-token")
        XCTAssertEqual(seen.body, Data(#"{"operation":"account_connections_read"}"#.utf8))
        XCTAssertNil(seen.version, "a POST carries no device-service version header")

        do { _ = try await client.accountConnections(); XCTFail("an unreadable registry was shown") }
        catch { XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse) }
        do { _ = try await client.accountConnections(); XCTFail("a 503 was read as an answer") }
        catch { XCTAssertEqual((error as? PhoneRegistryError)?.error, .unavailable) }
        XCTAssertEqual(AccountConnectionsProtocol.requests, 3)
    }

    /// The connect sheet's poll can run as the app suspends, so it must never
    /// start the one-time token spend: no refresh of an expired bearer, no
    /// 401 replay, no authentication-failure report. The foreground read,
    /// the control, still refreshes once on a 401.
    func testAPollNeverRefreshesOrReplaysA401() async throws {
        let probe = PollProbe()
        let client = NativeDomainClient(
            testAuthorization: { forceRefresh in
                probe.refreshes.append(forceRefresh)
                return forceRefresh ? "refreshed-token" : "rotating-token"
            },
            protocolClasses: [AccountConnectionsProtocol.self],
            testStoredAuthorization: { probe.stored },
            onAuthenticationFailure: { _ in probe.failures += 1 })

        // A valid stored bearer: one request with it, and the registry.
        AccountConnectionsProtocol.reset(answers: [(200, AccountConnectionsTests.fixture)])
        let value = try await client.accountConnections(.poll)
        XCTAssertEqual(value.connections.count, 7)
        XCTAssertEqual(AccountConnectionsProtocol.requests, 1)
        XCTAssertEqual(AccountConnectionsProtocol.seen?.authorization, "Bearer stored-token")

        // A 401 is final: one request, no refresh, no replay, no report.
        AccountConnectionsProtocol.reset(answers: [(401, Data(#"{"error":"matrix_401"}"#.utf8)),
                                                   (200, AccountConnectionsTests.fixture)])
        do { _ = try await client.accountConnections(.poll); XCTFail("a 401 poll was replayed into an answer") }
        catch { XCTAssertEqual(error as? NativeDomainClientFailure, .authenticationRefused) }
        XCTAssertEqual(AccountConnectionsProtocol.requests, 1, "a poll never replays a 401")

        // A bearer that would need a refresh: no request at all.
        probe.stored = nil
        AccountConnectionsProtocol.reset(answers: [(200, AccountConnectionsTests.fixture)])
        do { _ = try await client.accountConnections(.poll); XCTFail("a poll ran without a stored bearer") }
        catch { XCTAssertEqual(error as? NativeDomainClientFailure, .authenticationRefused) }
        XCTAssertEqual(AccountConnectionsProtocol.requests, 0)

        XCTAssertEqual(probe.refreshes, [], "a poll never asks the grant for a bearer, let alone a refresh")
        XCTAssertEqual(probe.failures, 0, "a poll reports no authentication failure")

        // Control: the foreground read refreshes once on a 401 and replays.
        AccountConnectionsProtocol.reset(answers: [(401, Data(#"{"error":"matrix_401"}"#.utf8)),
                                                   (200, AccountConnectionsTests.fixture)])
        _ = try await client.accountConnections()
        XCTAssertEqual(probe.refreshes, [false, true])
        XCTAssertEqual(AccountConnectionsProtocol.requests, 2)
        XCTAssertEqual(AccountConnectionsProtocol.seen?.authorization, "Bearer refreshed-token")
    }
}

@MainActor final class WorkAccountConsentTests: XCTestCase {
    private let off = #"{"state":"off","alsoWhenScheduled":false,"revision":0,"pausedPlans":[]}"#
    private let granted = #"{"state":"on","alsoWhenScheduled":false,"revision":1,"grantedAt":0,"pausedPlans":[]}"#
    private let revoked = #"{"state":"off","alsoWhenScheduled":false,"revision":2,"grantedAt":0,"revokedAt":1,"pausedPlans":[]}"#

    func testReadsNeverGrantedAndExplicitlyRevokedStates() async throws {
        let client = client(replies: [off, revoked])
        let missing = try await client.readWorkAccountConsent()
        XCTAssertEqual(missing.state, .off)
        XCTAssertEqual(missing.revision, 0)
        XCTAssertNil(missing.grantedAt)
        XCTAssertNil(missing.revokedAt)
        XCTAssertFalse(missing.alsoWhenScheduled)
        XCTAssertEqual(missing.pausedPlans, [])
        try assertRequest(["operation": "work_account_consent_read"])

        let record = try await client.revokeWorkAccountConsent()
        XCTAssertEqual(record.state, .off)
        XCTAssertEqual(record.revision, 2)
        XCTAssertEqual(record.grantedAt, 0)
        XCTAssertEqual(record.revokedAt, 1)
        try assertRequest(["operation": "work_account_consent_revoke"])
    }

    func testSetOmitsNilAndResumesEachPlanUsingItsWorkRelayID() async throws {
        let planIDs = ["codex", "claude", "antigravity", "opencode-go"]
        let plans = WorkAccountConsentRecord.Plan.allCases
        XCTAssertEqual(plans.map(\.workRelayID), planIDs)
        XCTAssertEqual(planIDs.compactMap(WorkAccountConsentRecord.Plan.init(workRelayID:)), plans)
        let scheduled = granted.replacingOccurrences(of: "false", with: "true")
        let client = client(replies: [granted] + plans.map { _ in scheduled })
        let interactive = try await client.setWorkAccountConsent(alsoWhenScheduled: false)
        XCTAssertEqual(interactive.state, .on)
        XCTAssertFalse(interactive.alsoWhenScheduled)
        try assertRequest(["operation": "work_account_consent_set", "alsoWhenScheduled": false])
        for (plan, id) in zip(plans, planIDs) {
            let record = try await client.setWorkAccountConsent(alsoWhenScheduled: true, resumePlan: plan)
            XCTAssertTrue(record.alsoWhenScheduled)
            XCTAssertEqual(record.pausedPlans, [])
            try assertRequest(["operation": "work_account_consent_set", "alsoWhenScheduled": true,
                               "resumePlan": id])
        }
    }

    func testReadsFourPausedPlansAndSafeIntegerBoundaries() async throws {
        let maximum = NativeAPI.maximumInteger
        let body = """
        {"state":"on","alsoWhenScheduled":true,"revision":\(maximum),"grantedAt":\(maximum),
         "pausedPlans":["codex","claude","antigravity","opencode-go"]}
        """
        let record = try await client(replies: [body]).readWorkAccountConsent()
        XCTAssertEqual(record.state, .on)
        XCTAssertTrue(record.alsoWhenScheduled)
        XCTAssertEqual(record.revision, maximum)
        XCTAssertEqual(record.grantedAt, maximum)
        XCTAssertEqual(record.pausedPlans, WorkAccountConsentRecord.Plan.allCases)
    }

    func testRejectsInvalidRecordShapesAndInvariants() async {
        let invalid = [
            off.replacingOccurrences(of: #""off""#, with: #""pending""#),
            off.replacingOccurrences(of: "false", with: "true"),
            off.replacingOccurrences(of: "[]", with: #"["claude"]"#),
            off.replacingOccurrences(of: "false", with: #""false""#),
            granted.replacingOccurrences(of: #""revision":1"#, with: #""revision":0"#),
            granted.replacingOccurrences(of: #""revision":1"#, with: #""revision":-1"#),
            granted.replacingOccurrences(of: #""revision":1"#, with: #""revision":true"#),
            granted.replacingOccurrences(of: #""revision":1"#, with: #""revision":1.5"#),
            granted.replacingOccurrences(of: #""revision":1"#, with: #""revision":9007199254740992"#),
            granted.replacingOccurrences(of: #","grantedAt":0"#, with: ""),
            granted.replacingOccurrences(of: #""grantedAt":0"#, with: #""grantedAt":null"#),
            granted.replacingOccurrences(of: #""grantedAt":0"#, with: #""grantedAt":-1"#),
            granted.replacingOccurrences(of: #""grantedAt":0"#, with: #""grantedAt":9007199254740992"#),
            granted.replacingOccurrences(of: #""grantedAt":0"#, with: #""grantedAt":0,"revokedAt":1"#),
            revoked.replacingOccurrences(of: #""revokedAt":1"#, with: #""revokedAt":-1"#),
            revoked.replacingOccurrences(of: #""revokedAt":1"#, with: #""revokedAt":9007199254740992"#),
            revoked.replacingOccurrences(of: #""revokedAt":1"#, with: #""revokedAt":null"#),
            granted.replacingOccurrences(of: "[]", with: #"["claude","claude"]"#),
            granted.replacingOccurrences(of: "[]", with: #"["codex","claude","antigravity","opencode-go","codex"]"#),
            granted.replacingOccurrences(of: "[]", with: #"["claude-plan"]"#),
            granted.replacingOccurrences(of: "[]", with: #"["openai-codex"]"#),
            granted.replacingOccurrences(of: "[]", with: #"["opencode_go"]"#),
            granted.replacingOccurrences(of: #","pausedPlans":[]"#, with: ""),
            granted.replacingOccurrences(of: #""pausedPlans":[]"#, with: #""pausedPlans":[],"extra":true"#),
            off + String(repeating: " ", count: AccountConnectionsContract.maximumResponseBytes - off.utf8.count + 1),
        ]
        let client = client(replies: invalid)
        for index in invalid.indices {
            await assertInvalidResponse("invalid record \(index)") { try await client.readWorkAccountConsent() }
        }
    }

    func testRejectsWriteRepliesThatDoNotAcknowledgeTheRequestedChange() async {
        let paused = granted.replacingOccurrences(of: "[]", with: #"["claude"]"#)
        let client = client(replies: [off, granted, paused, granted])
        await assertInvalidResponse("set returned off") { try await client.setWorkAccountConsent(alsoWhenScheduled: false) }
        await assertInvalidResponse("scheduled flag did not match") {
            try await client.setWorkAccountConsent(alsoWhenScheduled: true)
        }
        await assertInvalidResponse("resumed plan was still paused") {
            try await client.setWorkAccountConsent(alsoWhenScheduled: false, resumePlan: .claude)
        }
        await assertInvalidResponse("revoke returned on") { try await client.revokeWorkAccountConsent() }
    }

    func testWorkSelectionPreservesStructuredConsentRefusalsAndConflict() async throws {
        let client = NativeDomainClient(testAuthorization: { _ in "owner-fixture" },
                                        protocolClasses: [AccountConnectionsProtocol.self])
        let agent = try NativeID("11111111-1111-4111-8111-11111111abcd")
        let selection = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        AccountConnectionsProtocol.reset(answers: [
            (403, Data(#"{"error":"matrix_403","details":{"reason":"work_consent_required"}}"#.utf8)),
            (403, Data(#"{"error":"matrix_403","details":{"reason":"future_reason"}}"#.utf8)),
            (409, Data(#"{"error":"matrix_409"}"#.utf8)),
        ])
        for expected in [true, false] {
            do {
                _ = try await client.setWorkSelection(agentPrincipal: agent, selection: selection,
                                                      expectedRevision: 0, isCurrent: { true })
                XCTFail("expected a registry refusal")
            } catch let error as PhoneRegistryError {
                XCTAssertEqual(error.error, .forbidden)
                XCTAssertEqual(error.isWorkConsentRequired, expected)
            }
        }
        let conflict = try await client.setWorkSelection(agentPrincipal: agent, selection: selection,
                                                        expectedRevision: 0, isCurrent: { true })
        XCTAssertEqual(conflict, .conflict)
    }

    private func client(replies: [String]) -> NativeDomainClient {
        AccountConnectionsProtocol.reset(answers: replies.map { (200, Data($0.utf8)) })
        return NativeDomainClient(testAuthorization: { _ in "owner-fixture" },
                                  protocolClasses: [AccountConnectionsProtocol.self])
    }

    private func assertRequest(_ expected: [String: Any]) throws {
        let request = try XCTUnwrap(AccountConnectionsProtocol.seen)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/api/matrix/v1/device-services")
        XCTAssertEqual(request.authorization, "Bearer owner-fixture")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.body))
        XCTAssertEqual(body as? NSDictionary, expected as NSDictionary)
    }

    private func assertInvalidResponse(_ description: String,
                                       operation: () async throws -> WorkAccountConsentRecord) async {
        do {
            _ = try await operation()
            XCTFail(description)
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, description)
        }
    }
}

@MainActor private final class PollProbe {
    var refreshes: [Bool] = []
    var failures = 0
    var stored: String? = "stored-token"
}

private final class AccountConnectionsProtocol: URLProtocol, @unchecked Sendable {
    struct Seen { let method: String; let path: String; let authorization: String?; let body: Data?; let version: String? }
    nonisolated(unsafe) static var seen: Seen?
    nonisolated(unsafe) private static var answers: [(Int, Data)] = []
    nonisolated(unsafe) static var requests = 0

    static func reset(answers: [(Int, Data)]) {
        self.answers = answers
        requests = 0
        seen = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen = Seen(method: request.httpMethod ?? "", path: request.url?.path ?? "",
                         authorization: request.value(forHTTPHeaderField: "Authorization"),
                         body: Self.body(of: request),
                         version: request.value(forHTTPHeaderField: "Atum-Device-Service-Version"))
        Self.requests += 1
        guard !Self.answers.isEmpty else {
            XCTFail("Unexpected device-services request")
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let (status, data) = Self.answers.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                                              headerFields: ["Content-Type": "application/json"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { break }
            result.append(bytes, count: count)
        }
        return result
    }
}
