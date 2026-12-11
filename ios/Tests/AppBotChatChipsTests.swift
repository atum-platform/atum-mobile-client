import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Bot API 1.3 composer nudge chips (`atum.chat-chips/1`): wire decoding, the
/// iOS store boundary, the strip's visibility gates, starter chips, and the
/// dismiss controller. Every fixture uses a neutral, made-up app.
final class AppBotChatChipsTests: XCTestCase {
    static let room = "!chips-room:example.test"
    static let now: Int64 = 1_765_200_000_000
    static let later: Int64 = 1_765_300_000_000

    /// The platform conformance pack's `native_read_response`
    /// (`packages/protocol/conformance/bot-api-chips-v1.json`).
    static let conformanceRead = """
    {"profile":"atum.chat-chips/1","revision":2,"cleared":false,"chips":[
     {"instance_id":"chip_a1b2c3d4e5f6g7h8i9j0k1","id":"daily_prompt","kind":"reply","label":"Today's check-in",
      "text":"Run today's check-in","tone":"accent","icon":"sparkle","expires_at":1765300000000,"dismissible":true},
     {"instance_id":"chip_m1n2o3p4q5r6s7t8u9v0w1","id":"open_inbox","kind":"route","label":"2 updates",
      "route_id":"inbox","start_param":"unread","url":"https://app.example/inbox","tone":"neutral",
      "expires_at":1765300000000,"dismissible":true},
     {"instance_id":"chip_z9y8x7w6v5u4t3s2r1q0p9","id":"help_guide","kind":"url","label":"How it works",
      "url":"https://app.example/help","tone":"subtle","expires_at":1765300000000,"dismissible":false}]}
    """

    static func decode(_ text: String) throws -> AppBotChatChipsResponse {
        try NativeAPI.decode(AppBotChatChipsResponse.self, from: Data(text.utf8))
    }

    static func chip(_ suffix: String, kind: AppBotChatChip.Kind, expiresAt: Int64 = later,
                     dismissible: Bool = true) -> AppBotChatChip {
        AppBotChatChip(instanceID: "chip_" + String(repeating: suffix, count: 16), chipID: "c" + suffix,
                       label: "Label " + suffix, expiresAt: expiresAt, dismissible: dismissible, kind: kind)
    }

    static let inboxGate = AppBotChatChipsRouteGate(launchableRouteIDs: ["inbox", "home", "checkout", "store"],
                                                    purchaseRouteID: "store")

    // MARK: Wire decoding

    func testConformanceReadDecodesEveryKindAndKeepsNoURL() throws {
        let response = try Self.decode(Self.conformanceRead)
        XCTAssertEqual(response.revision, 2)
        XCTAssertFalse(response.cleared)
        XCTAssertEqual(response.chips.map(\.chipID), ["daily_prompt", "open_inbox", "help_guide"])
        XCTAssertEqual(response.chips[0].kind, .reply(text: "Run today's check-in"))
        XCTAssertEqual(response.chips[0].tone, .accent)
        XCTAssertEqual(response.chips[0].icon, "sparkle")
        XCTAssertEqual(response.chips[1].kind, .route(routeID: "inbox", startParam: "unread"))
        XCTAssertEqual(response.chips[2].kind, .url)
        XCTAssertFalse(response.chips[2].dismissible)
        XCTAssertEqual(response.chips[0].expiresAt, 1_765_300_000_000)
        // No decoded value keeps the chips' raw URLs.
        XCTAssertFalse(String(describing: response).contains("app.example"))
    }

    func testUnknownKindDropsOnlyThatChipAndUnknownFieldsAreIgnored() throws {
        let response = try Self.decode("""
        {"profile":"atum.chat-chips/1","revision":1,"cleared":false,"chips":[
         {"instance_id":"chip_aaaaaaaaaaaaaaaa","id":"a","kind":"poll","label":"Poll","tone":"neutral",
          "expires_at":1765300000000,"dismissible":true},
         {"instance_id":"chip_bbbbbbbbbbbbbbbb","id":"b","kind":"reply","label":"B","text":"b","extra":1,
          "tone":"neutral","expires_at":1765300000000,"dismissible":true},
         {"instance_id":"chip_cccccccccccccccc","id":"c","kind":"reply","label":"C","text":"c",
          "tone":"neutral","expires_at":1765300000000,"dismissible":true}]}
        """)
        // An additive key no longer drops a chip; an unknown kind still does.
        XCTAssertEqual(response.chips.map(\.chipID), ["b", "c"])
        XCTAssertEqual(response.chips[0].kind, .reply(text: "b"))
    }

    func testAdditiveKeysNeverWeakenTheKnownFieldChecks() throws {
        let response = try Self.decode("""
        {"profile":"atum.chat-chips/1","revision":1,"cleared":false,"future":{"a":1},"chips":[
         {"instance_id":"chip_aaaaaaaaaaaaaaaa","id":"a","kind":"route","label":"A","route_id":"Bad Route",
          "tone":"neutral","expires_at":1765300000000,"dismissible":true,"badge":3},
         {"instance_id":"bad","id":"b","kind":"reply","label":"B","text":"b",
          "tone":"neutral","expires_at":1765300000000,"dismissible":true,"badge":3},
         {"instance_id":"chip_cccccccccccccccc","id":"c","kind":"reply","label":"C","text":"c",
          "tone":"loud","expires_at":1765300000000,"dismissible":true,"badge":3},
         {"instance_id":"chip_eeeeeeeeeeeeeeee","id":"e","kind":"route","label":"E","route_id":"inbox",
          "start_param":"ok","tone":"neutral","expires_at":1765300000000,"dismissible":false,"badge":3}]}
        """)
        XCTAssertEqual(response.chips.map(\.chipID), ["e"])
        XCTAssertEqual(response.chips[0].kind, .route(routeID: "inbox", startParam: "ok"))
    }

    func testResponseEnvelopeIsOpenToAdditiveKeysAndStillBounded() throws {
        XCTAssertEqual(try Self.decode(#"{"profile":"atum.chat-chips/1","revision":0,"cleared":false,"chips":[],"x":1}"#).revision, 0)
        XCTAssertThrowsError(try Self.decode(#"{"revision":0,"cleared":false,"chips":[]}"#))
        XCTAssertThrowsError(try Self.decode(#"{"profile":"atum.chat-chips/1","cleared":false,"chips":[]}"#))
        XCTAssertThrowsError(try Self.decode(#"{"profile":"atum.chat-chips/2","revision":0,"cleared":false,"chips":[]}"#))
        XCTAssertThrowsError(try Self.decode(#"{"profile":"atum.chat-chips/1","revision":-1,"cleared":false,"chips":[]}"#))
        XCTAssertThrowsError(try Self.decode(#"{"profile":"atum.chat-chips/1","revision":1.5,"cleared":false,"chips":[]}"#))
        let five = (0..<5).map { index in
            #"{"instance_id":"chip_\#(String(repeating: "\(index)", count: 16))","id":"c\#(index)","kind":"reply","label":"L","text":"t","tone":"neutral","expires_at":1765300000000,"dismissible":true}"#
        }.joined(separator: ",")
        XCTAssertThrowsError(try Self.decode(#"{"profile":"atum.chat-chips/1","revision":1,"cleared":false,"chips":[\#(five)]}"#))
    }

    func testDuplicateIDsAndInvalidLabelsAreDropped() throws {
        let response = try Self.decode("""
        {"profile":"atum.chat-chips/1","revision":3,"cleared":false,"chips":[
         {"instance_id":"chip_aaaaaaaaaaaaaaaa","id":"a","kind":"reply","label":"A","text":"a","tone":"neutral","expires_at":1765300000000,"dismissible":true},
         {"instance_id":"chip_bbbbbbbbbbbbbbbb","id":"a","kind":"reply","label":"A2","text":"a","tone":"neutral","expires_at":1765300000000,"dismissible":true},
         {"instance_id":"chip_cccccccccccccccc","id":"c","kind":"reply","label":"line\\nbreak","text":"c","tone":"neutral","expires_at":1765300000000,"dismissible":true},
         {"instance_id":"chip_dddddddddddddddd","id":"d","kind":"route","label":"D","route_id":"Bad Route","tone":"neutral","expires_at":1765300000000,"dismissible":true}]}
        """)
        XCTAssertEqual(response.chips.map(\.chipID), ["a"])
    }

    func testDismissWireShapes() throws {
        let request = try AppBotChatChipsDismissRequest(roomID: Self.room, instanceID: "chip_aaaaaaaaaaaaaaaa",
                                                        expectedRevision: 4)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["room_id", "instance_id", "expected_revision"])
        XCTAssertEqual(object["expected_revision"] as? Int, 4)
        XCTAssertThrowsError(try AppBotChatChipsDismissRequest(roomID: Self.room, instanceID: "chip_aaaaaaaaaaaaaaaa",
                                                               expectedRevision: 0))
        XCTAssertThrowsError(try AppBotChatChipsDismissRequest(roomID: "#alias:example.test",
                                                               instanceID: "chip_aaaaaaaaaaaaaaaa", expectedRevision: 1))
        XCTAssertThrowsError(try AppBotChatChipsDismissRequest(roomID: Self.room, instanceID: "nope", expectedRevision: 1))
        XCTAssertEqual(try NativeAPI.decode(AppBotChatChipsDismissResponse.self, from: Data(
            #"{"profile":"atum.chat-chips/1","revision":5,"dismissed":true,"duplicate":false}"#.utf8)).revision, 5)
        XCTAssertEqual(try NativeAPI.decode(AppBotChatChipsRevisionMismatch.self, from: Data(
            #"{"error":"revision_mismatch","revision":7}"#.utf8)).revision, 7)
    }

    // MARK: iOS store boundary

    func testIOSFilterDropsURLChipsAndUngatedRoutesAndKeepsReplies() throws {
        let response = try Self.decode(Self.conformanceRead)
        let gated = AppBotChatChipsPolicy.dynamicChips(response.chips, hidden: [], gate: Self.inboxGate, nowMs: Self.now)
        XCTAssertEqual(gated.map(\.action), [.fillDraft("Run today's check-in"),
                                            .openRoute(routeID: "inbox", startParam: "unread")])
        XCTAssertEqual(gated.map(\.dismissInstanceID), ["chip_a1b2c3d4e5f6g7h8i9j0k1", "chip_m1n2o3p4q5r6s7t8u9v0w1"])
        // An undeclared route never shows, and nothing falls back to its URL.
        let closed = AppBotChatChipsPolicy.dynamicChips(response.chips, hidden: [], gate: .closed, nowMs: Self.now)
        XCTAssertEqual(closed.map(\.action), [.fillDraft("Run today's check-in")])
        XCTAssertFalse(String(describing: gated + closed).contains("https"))
    }

    func testCommerceAndPurchaseRoutesAreHeldEvenWhenDeclared() {
        let chips = [Self.chip("a", kind: .route(routeID: "checkout", startParam: nil)),
                     Self.chip("b", kind: .route(routeID: "store", startParam: nil)),
                     Self.chip("c", kind: .route(routeID: "top_up", startParam: nil)),
                     Self.chip("d", kind: .route(routeID: "home", startParam: "x"))]
        let gate = AppBotChatChipsRouteGate(launchableRouteIDs: ["checkout", "store", "top_up", "home"],
                                            purchaseRouteID: "store")
        let shown = AppBotChatChipsPolicy.dynamicChips(chips, hidden: [], gate: gate, nowMs: Self.now)
        XCTAssertEqual(shown.map(\.action), [.openRoute(routeID: "home", startParam: "x")])
    }

    func testExpiryAndLocalHidesAreEnforced() {
        let chips = [Self.chip("a", kind: .reply(text: "a"), expiresAt: Self.now),
                     Self.chip("b", kind: .reply(text: "b"), expiresAt: Self.now - 1),
                     Self.chip("c", kind: .reply(text: "c"), expiresAt: Self.now + 1),
                     Self.chip("d", kind: .reply(text: "d"))]
        let shown = AppBotChatChipsPolicy.dynamicChips(chips, hidden: [chips[3].instanceID], gate: .closed,
                                                       nowMs: Self.now)
        XCTAssertEqual(shown.map(\.label), ["Label c"])
    }

    func testRouteGateFollowsTheManifestLaunchRules() {
        let routes = [
            AppWorkspaceSnapshot.Route(id: "inbox", label: .init(vi: "Hộp thư", en: "Inbox"), icon: "tray",
                                       placements: [.menu], session: .required),
            AppWorkspaceSnapshot.Route(id: "about", label: .init(vi: "Giới thiệu", en: "About"), icon: "info",
                                       placements: [.menu], session: .none),
            AppWorkspaceSnapshot.Route(id: "pricing", label: .init(vi: "Giá", en: "Pricing"), icon: "tag",
                                       placements: [.menu], session: .required),
        ]
        let version = try! NativeAPI.decode(AppCatalogID.self, from: Data(#""00000000-0000-4000-8000-000000000001""#.utf8))
        let launching = AppWorkspaceSnapshot(slug: "sample-app", appVersionID: version, routes: routes,
                                             supportsLaunch: true)
        let gate = AppBotChatChipsRouteGate(workspace: launching, purchaseRouteID: nil)
        XCTAssertTrue(gate.allows("inbox"))
        XCTAssertFalse(gate.allows("about"))
        XCTAssertFalse(gate.allows("pricing"))
        XCTAssertFalse(gate.allows("undeclared"))
        let noLaunch = AppWorkspaceSnapshot(slug: "sample-app", appVersionID: version,
                                            routes: routes.filter { $0.session == .none }, supportsLaunch: false)
        XCTAssertEqual(AppBotChatChipsRouteGate(workspace: noLaunch, purchaseRouteID: nil).launchableRouteIDs, [])
        XCTAssertEqual(AppBotChatChipsRouteGate(workspace: nil, purchaseRouteID: nil), .closed)
    }

    // MARK: Visibility gates

    func testStripVisibilityGates() {
        let open = AppBotChatChipsPolicy.StripFacts(verifiedOneToOneAppBot: true, roomIsEncrypted: false,
                                                    composerReady: true, replyOrEditActive: false,
                                                    voiceActive: false, draftIsEmpty: true, hasAttachments: false)
        XCTAssertTrue(AppBotChatChipsPolicy.stripVisible(open))
        var facts = open
        facts.verifiedOneToOneAppBot = false
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = open; facts.roomIsEncrypted = nil
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = open; facts.roomIsEncrypted = true
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = open; facts.composerReady = false
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = open; facts.replyOrEditActive = true
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = open; facts.voiceActive = true
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        // Any text hides the strip, a lone space too (raw emptiness).
        facts = open; facts.draftIsEmpty = false
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        facts = open; facts.hasAttachments = true
        XCTAssertFalse(AppBotChatChipsPolicy.stripVisible(facts))
        XCTAssertTrue(AppBotChatChipsPolicy.fetchEligible(verifiedOneToOneAppBot: true, roomIsEncrypted: false))
        XCTAssertFalse(AppBotChatChipsPolicy.fetchEligible(verifiedOneToOneAppBot: true, roomIsEncrypted: nil))
        XCTAssertFalse(AppBotChatChipsPolicy.fetchEligible(verifiedOneToOneAppBot: false, roomIsEncrypted: false))
    }

    // MARK: Starter chips (manifest)

    static func workspace(starterChips: String?) -> Data {
        let starter = starterChips.map { #","starter_chips":"# + $0 } ?? ""
        return Data("""
        {"profile":"atum.app-workspace/1",
         "descriptor":{"app":"sample-app","app_version_id":"00000000-0000-4000-8000-000000000001"},
         "manifest":{"profile":"atum.remote-app-manifest/1",
          "app":{"slug":"sample-app","app_version_id":"00000000-0000-4000-8000-000000000001"},
          "launch":{"profile":"atum.app-launch/1","path":"/atum/launch"},
          "routes":[{"id":"home","label":{"vi":"Trang chủ","en":"Home"},"icon":"house","path":"/home","placements":["menu"],"session":"required"}]\(starter)},
         "web_origin":"https://sample.example","network_origins":[]}
        """.utf8)
    }

    static let conformanceStarters = """
    [{"id":"start_intro","label":{"vi":"Bắt đầu nhanh","en":"Quick start"},"tone":"accent","icon":"sparkle",
      "action":{"kind":"reply","text":{"vi":"Hướng dẫn mình bắt đầu nhé","en":"Help me get started"}}},
     {"id":"open_home","label":{"vi":"Mở ứng dụng","en":"Open app"},"action":{"kind":"route","route_id":"home"}}]
    """

    func testManifestDecodesWithAndWithoutStarterChips() throws {
        let without = try NativeAPI.decode(AppWorkspaceSnapshot.self, from: Self.workspace(starterChips: nil))
        XCTAssertEqual(without.starterChips, [])
        XCTAssertEqual(without.routes.map(\.id), ["home"])

        let with = try NativeAPI.decode(AppWorkspaceSnapshot.self, from: Self.workspace(starterChips: Self.conformanceStarters))
        XCTAssertEqual(with.starterChips.map(\.id), ["start_intro", "open_home"])
        XCTAssertEqual(with.starterChips[0].action,
                       .reply(text: .init(vi: "Hướng dẫn mình bắt đầu nhé", en: "Help me get started")))
        XCTAssertEqual(with.starterChips[0].tone, .accent)
        XCTAssertEqual(with.starterChips[1].action, .route(routeID: "home"))
        XCTAssertNil(with.starterChips[1].tone)

        // An invalid list (unknown field, url action, empty, duplicates) is dropped; the manifest stays.
        for invalid in [
            #"[{"id":"a","label":{"vi":"A","en":"A"},"action":{"kind":"reply","text":{"vi":"a","en":"a"}},"x":1}]"#,
            #"[{"id":"a","label":{"vi":"A","en":"A"},"action":{"kind":"url","url":"https://sample.example"}}]"#,
            #"[]"#,
            #"[{"id":"a","label":{"vi":"A","en":"A"},"action":{"kind":"route","route_id":"home"}},{"id":"a","label":{"vi":"B","en":"B"},"action":{"kind":"route","route_id":"home"}}]"#,
            #""nope""#,
        ] {
            let decoded = try NativeAPI.decode(AppWorkspaceSnapshot.self, from: Self.workspace(starterChips: invalid))
            XCTAssertEqual(decoded.starterChips, [], invalid)
            XCTAssertEqual(decoded.routes.map(\.id), ["home"])
        }
    }

    func testStarterChipsShowOnlyBeforeAnyChipsOrUserMessage() throws {
        let workspace = try NativeAPI.decode(AppWorkspaceSnapshot.self,
                                             from: Self.workspace(starterChips: Self.conformanceStarters))
        let gate = AppBotChatChipsRouteGate(workspace: workspace, purchaseRouteID: nil)
        let fresh = AppBotChatChipsResponse(revision: 0, cleared: false, chips: [])
        func shown(_ response: AppBotChatChipsResponse?, user: Bool = false, locale: String = "en",
                   gate: AppBotChatChipsRouteGate = gate) -> [AppBotChatChipDisplay] {
            AppBotChatChipsPolicy.chips(response: response, hidden: [], starters: workspace.starterChips,
                                        hasUserMessages: user, gate: gate, nowMs: Self.now, locale: locale)
        }
        XCTAssertEqual(shown(fresh).map(\.label), ["Quick start", "Open app"])
        XCTAssertEqual(shown(fresh).map(\.action), [.fillDraft("Help me get started"),
                                                    .openRoute(routeID: "home", startParam: nil)])
        XCTAssertEqual(shown(fresh, locale: "vi").map(\.label), ["Bắt đầu nhanh", "Mở ứng dụng"])
        XCTAssertEqual(shown(fresh, locale: "vi").first?.action, .fillDraft("Hướng dẫn mình bắt đầu nhé"))
        XCTAssertTrue(shown(fresh).allSatisfy { $0.dismissInstanceID == nil })
        // The same route rule: an undeclared route starter is hidden.
        XCTAssertEqual(shown(fresh, gate: .closed).map(\.label), ["Quick start"])
        // Not before a read, not once the person wrote, not after a clear or any set.
        XCTAssertEqual(shown(nil), [])
        XCTAssertEqual(shown(fresh, user: true), [])
        XCTAssertEqual(shown(AppBotChatChipsResponse(revision: 0, cleared: true, chips: [])), [])
        XCTAssertEqual(shown(AppBotChatChipsResponse(revision: 3, cleared: false, chips: [])), [])
        // Live chips win over starters.
        let live = AppBotChatChipsResponse(revision: 1, cleared: false,
                                           chips: [Self.chip("a", kind: .reply(text: "live"))])
        XCTAssertEqual(shown(live).map(\.action), [.fillDraft("live")])
    }

    func testLockedAccessibilityCopy() {
        XCTAssertEqual(AppBotChatChipsCopy.stripLabel(locale: "en"), "Suggested actions")
        XCTAssertEqual(AppBotChatChipsCopy.stripLabel(locale: "en-GB"), "Suggested actions")
        XCTAssertEqual(AppBotChatChipsCopy.stripLabel(locale: "vi"), "Gợi ý thao tác")
        XCTAssertEqual(AppBotChatChipsCopy.dismissLabel(locale: "en"), "Dismiss suggestion")
        XCTAssertEqual(AppBotChatChipsCopy.dismissLabel(locale: "vi"), "Ẩn gợi ý")
    }

    // MARK: Zero app hardcoding

    func testChipsSourcesNameNoApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = ["Sources/AtumNativeAPI/AppBotChatChips.swift", "Sources/AtumNativeAPI/AppBotChatChipsCache.swift",
                     "Sources/AtumNativeAPI/AppBotChatChipsPushRule.swift", "App/Chat/Views/AppBotChatChipsStrip.swift"]
        let names = ["moon", "andy", "skinexa", "atum-moon", "hermes"]
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8).lowercased()
            for name in names {
                XCTAssertNil(text.range(of: "\\b" + name + "\\b", options: .regularExpression), "\(file) names \(name)")
            }
        }
    }
}

// MARK: - Controller

@available(macOS 14.0, *)
@MainActor
final class AppBotChatChipsControllerTests: XCTestCase {
    typealias Scope = AppBotChatChipsController.Scope

    /// A scripted Shell: queued answers, and every call recorded.
    @MainActor final class Shell {
        var reads = [Result<AppBotChatChipsResponse, any Error>]()
        var dismissals = [Result<AppBotChatChipsDismissOutcome, any Error>]()
        var readScopes = [Scope]()
        var dismissRequests = [AppBotChatChipsDismissRequest]()
        var readGate: AsyncStream<Void>?

        func transport() -> AppBotChatChipsController.Transport {
            .init(fetch: { [self] scope in
                readScopes.append(scope)
                guard !reads.isEmpty else { throw NativeDomainClientFailure.transportUnavailable }
                let next = reads.removeFirst()
                if let gate = readGate {
                    readGate = nil
                    for await _ in gate {}
                }
                return try next.get()
            }, dismiss: { [self] _, request in
                dismissRequests.append(request)
                guard !dismissals.isEmpty else { throw NativeDomainClientFailure.transportUnavailable }
                return try dismissals.removeFirst().get()
            })
        }
    }

    let scope = Scope(accountGeneration: 1, slug: "sample-app", roomID: AppBotChatChipsTests.room)
    let a = AppBotChatChipsTests.chip("a", kind: .reply(text: "a"))
    let b = AppBotChatChipsTests.chip("b", kind: .reply(text: "b"))

    func response(_ revision: Int64, _ chips: [AppBotChatChip]) -> AppBotChatChipsResponse {
        AppBotChatChipsResponse(revision: revision, cleared: false, chips: chips)
    }

    func controller(_ shell: Shell) -> AppBotChatChipsController {
        AppBotChatChipsController(accountGeneration: 1, transport: shell.transport(), coalesceDelay: .milliseconds(20))
    }

    func testRefreshAppliesAndAFailedReadKeepsTheLastGoodState() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a, b])), .failure(NativeDomainClientFailure.transportUnavailable)]
        let chips = controller(shell)
        await chips.refresh(scope)
        XCTAssertEqual(chips.state(for: scope)?.response.chips.map(\.instanceID), [a.instanceID, b.instanceID])
        await chips.refresh(scope)
        XCTAssertEqual(chips.state(for: scope)?.response.revision, 1)
        // Another account's scope never reads.
        await chips.refresh(Scope(accountGeneration: 2, slug: "sample-app", roomID: AppBotChatChipsTests.room))
        XCTAssertEqual(shell.readScopes.count, 2)
    }

    func testAStaleReadNeverOverwritesANewerOne() async {
        let shell = Shell()
        let (release, gate) = AsyncStream<Void>.makeStream()
        shell.reads = [.success(response(1, [a])), .success(response(2, [b]))]
        shell.readGate = release
        let chips = controller(shell)
        let first = Task { await chips.refresh(scope) }
        while shell.readScopes.isEmpty { await Task.yield() }
        await chips.refresh(scope)
        gate.finish()
        await first.value
        XCTAssertEqual(chips.state(for: scope)?.response.revision, 2)
    }

    func testAccountChangePurgesStateInFlightReadsAndPendingDismissals() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a]))]
        shell.dismissals = [.failure(NativeDomainClientFailure.transportUnavailable)]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertEqual(chips.pendingDismissals.count, 1)

        let (release, gate) = AsyncStream<Void>.makeStream()
        shell.reads = [.success(response(5, [b]))]
        shell.readGate = release
        let inFlight = Task { await chips.refresh(scope) }
        while shell.readScopes.count < 2 { await Task.yield() }
        chips.beginAccount(2)
        gate.finish()
        await inFlight.value
        XCTAssertTrue(chips.states.isEmpty)
        XCTAssertTrue(chips.pendingDismissals.isEmpty)
        XCTAssertNil(chips.state(for: scope))
        XCTAssertEqual(shell.dismissRequests.count, 1)
    }

    func testDismissHidesAtOnceAndSettlesWithTheShell() async throws {
        let shell = Shell()
        shell.reads = [.success(response(1, [a, b]))]
        shell.dismissals = [.success(.dismissed(revision: 2))]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        let request = try XCTUnwrap(shell.dismissRequests.first)
        XCTAssertEqual(request.roomID, AppBotChatChipsTests.room)
        XCTAssertEqual(request.instanceID, a.instanceID)
        XCTAssertEqual(request.expectedRevision, 1)
        // The served set and its revision stay the GET's; the answer's
        // revision is kept apart and the chip stays hidden.
        XCTAssertEqual(chips.state(for: scope)?.visibleChips.map(\.instanceID), [b.instanceID])
        XCTAssertEqual(chips.state(for: scope)?.response.revision, 1)
        XCTAssertEqual(chips.state(for: scope)?.dismissalRevision, 2)
        XCTAssertEqual(chips.state(for: scope)?.knownRevision, 2)
        XCTAssertTrue(chips.pendingDismissals.isEmpty)
    }

    func testOptimisticHideIsVisibleWhileTheShellAnswers() async {
        @MainActor final class Probe { var chips: AppBotChatChipsController?; var hidden: Set<String>? }
        let probe = Probe()
        let only = a
        let chips = AppBotChatChipsController(accountGeneration: 1, transport: .init(
            fetch: { _ in AppBotChatChipsResponse(revision: 1, cleared: false, chips: [only]) },
            dismiss: { scope, _ in
                probe.hidden = probe.chips?.state(for: scope)?.hidden
                return .dismissed(revision: 2)
            }))
        probe.chips = chips
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertEqual(probe.hidden, [a.instanceID])
        XCTAssertEqual(chips.state(for: scope)?.visibleChips, [])
    }

    func testUndismissibleOrUnknownChipsAreNotSent() async {
        let shell = Shell()
        let fixed = AppBotChatChipsTests.chip("c", kind: .reply(text: "c"), dismissible: false)
        shell.reads = [.success(response(3, [fixed]))]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: fixed.instanceID)
        await chips.dismiss(scope, instanceID: "chip_zzzzzzzzzzzzzzzz")
        XCTAssertTrue(shell.dismissRequests.isEmpty)
        XCTAssertEqual(chips.state(for: scope)?.hidden, [])
    }

    func testConflictReadsAgainAndRetriesOnceAgainstTheNewRevision() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a, b])), .success(response(4, [a, b]))]
        shell.dismissals = [.success(.revisionMismatch(revision: 4)), .success(.dismissed(revision: 5))]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertEqual(shell.dismissRequests.map(\.expectedRevision), [1, 4])
        XCTAssertEqual(shell.readScopes.count, 2)
        XCTAssertEqual(chips.state(for: scope)?.visibleChips.map(\.instanceID), [b.instanceID])
        XCTAssertEqual(chips.state(for: scope)?.response.revision, 4)
        XCTAssertEqual(chips.state(for: scope)?.dismissalRevision, 5)
    }

    func testConflictWhoseChipIsGoneSettlesWithoutRetry() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a])), .success(response(2, [b]))]
        shell.dismissals = [.success(.revisionMismatch(revision: 2))]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertEqual(shell.dismissRequests.count, 1)
        XCTAssertEqual(chips.state(for: scope)?.response.chips.map(\.instanceID), [b.instanceID])
        XCTAssertEqual(chips.state(for: scope)?.hidden, [])
    }

    func testOfflineDismissStaysHiddenAndReconcilesOnTheNextRead() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a, b])), .success(response(3, [a, b]))]
        shell.dismissals = [.failure(NativeDomainClientFailure.transportUnavailable), .success(.dismissed(revision: 4))]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertEqual(chips.pendingDismissals,
                       [.init(scope: scope, instanceID: a.instanceID)])
        XCTAssertEqual(chips.state(for: scope)?.hidden, [a.instanceID])
        let shown = AppBotChatChipsPolicy.dynamicChips(chips.state(for: scope)!.response.chips,
                                                       hidden: chips.state(for: scope)!.hidden,
                                                       gate: .closed, nowMs: AppBotChatChipsTests.now)
        XCTAssertEqual(shown.map(\.dismissInstanceID), [b.instanceID])

        await chips.reconcilePendingDismissals()
        XCTAssertEqual(shell.dismissRequests.map(\.expectedRevision), [1, 3])
        XCTAssertTrue(chips.pendingDismissals.isEmpty)
        XCTAssertEqual(chips.state(for: scope)?.visibleChips.map(\.instanceID), [b.instanceID])
    }

    func testPendingDismissWhoseChipIsGoneIsDropped() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a])), .success(response(2, []))]
        shell.dismissals = [.failure(URLError(.notConnectedToInternet))]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertEqual(chips.pendingDismissals.count, 1)
        await chips.refresh(scope)
        XCTAssertTrue(chips.pendingDismissals.isEmpty)
        XCTAssertEqual(shell.dismissRequests.count, 1)
    }

    func testARefusalShowsTheChipAgain() async {
        let shell = Shell()
        shell.reads = [.success(response(1, [a]))]
        shell.dismissals = [.failure(NativeDomainClientFailure.invalidResponse)]
        let chips = controller(shell)
        await chips.refresh(scope)
        await chips.dismiss(scope, instanceID: a.instanceID)
        XCTAssertTrue(chips.pendingDismissals.isEmpty)
        XCTAssertEqual(chips.state(for: scope)?.hidden, [])
    }

    func testBotMessagesInARowMakeOneRead() async throws {
        let shell = Shell()
        shell.reads = [.success(response(1, [a])), .success(response(2, [b]))]
        let chips = controller(shell)
        chips.scheduleRefresh(scope)
        chips.scheduleRefresh(scope)
        chips.scheduleRefresh(scope)
        for _ in 0..<200 where chips.state(for: scope) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(shell.readScopes.count, 1)
        XCTAssertEqual(chips.state(for: scope)?.response.revision, 1)
    }

    func testOfflineClassification() {
        XCTAssertTrue(AppBotChatChipsController.defaultIsOffline(URLError(.timedOut)))
        XCTAssertTrue(AppBotChatChipsController.defaultIsOffline(NativeDomainClientFailure.transportUnavailable))
        XCTAssertFalse(AppBotChatChipsController.defaultIsOffline(NativeDomainClientFailure.invalidResponse))
        XCTAssertFalse(AppBotChatChipsController.defaultIsOffline(NativeDomainClientFailure.cancelled))
    }

    @MainActor
    func testDelayedInFlightGetDoesNotUndoConfirmedDismissal() async throws {
        let scope = AppBotChatChipsController.Scope(accountGeneration: 1, slug: "demo", roomID: "!r:example.com")
        let chip = AppBotChatChip(
            instanceID: "chip_1111111111111111", chipID: "c1", label: "Ask",
            tone: .neutral, icon: nil, expiresAt: 9_999_999_999_000, dismissible: true,
            kind: .reply(text: "Ask now")
        )
        let rev7 = AppBotChatChipsResponse(revision: 7, cleared: false, chips: [chip])
        var resumeDelayedGet: CheckedContinuation<AppBotChatChipsResponse, any Error>?
        var fetchCalls = 0
        let controller = AppBotChatChipsController(
            accountGeneration: 1,
            transport: .init(
                fetch: { _ in
                    fetchCalls += 1
                    if fetchCalls == 1 { return rev7 }
                    return try await withCheckedThrowingContinuation { cont in
                        resumeDelayedGet = cont
                    }
                },
                dismiss: { _, _ in .dismissed(revision: 8) }
            )
        )

        await controller.refresh(scope)
        XCTAssertEqual(controller.state(for: scope)?.response.revision, 7)

        // Start a second GET that stays in flight while a POST dismiss completes at revision 8.
        let delayedGetTask = Task { await controller.refresh(scope) }
        for _ in 0..<50 where resumeDelayedGet == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        await controller.dismiss(scope, instanceID: chip.instanceID)
        XCTAssertEqual(controller.state(for: scope)?.dismissalRevision, 8)
        XCTAssertEqual(controller.state(for: scope)?.visibleChips.count, 0)

        // The delayed GET lands (no ack fences a GET) but predates the
        // answer at 8, so the dismissed chip stays hidden.
        resumeDelayedGet?.resume(returning: rev7)
        await delayedGetTask.value
        XCTAssertEqual(controller.state(for: scope)?.response.revision, 7)
        XCTAssertEqual(controller.state(for: scope)?.visibleChips.count, 0)
        XCTAssertEqual(controller.state(for: scope)?.dismissalRevision, 8)
    }

    @MainActor
    func testNotDismissedNoOpReconcilesWithFreshRead() async throws {
        let scope = AppBotChatChipsController.Scope(accountGeneration: 1, slug: "demo", roomID: "!r:example.com")
        let chip = AppBotChatChip(
            instanceID: "chip_2222222222222222", chipID: "c2", label: "Ask",
            tone: .neutral, icon: nil, expiresAt: 9_999_999_999_000, dismissible: true,
            kind: .reply(text: "Ask now")
        )
        let initial = AppBotChatChipsResponse(revision: 3, cleared: false, chips: [chip])
        let refreshed = AppBotChatChipsResponse(revision: 4, cleared: false, chips: [chip])
        var fetchCalls = 0
        let controller = AppBotChatChipsController(
            accountGeneration: 1,
            transport: .init(
                fetch: { _ in
                    fetchCalls += 1
                    return fetchCalls == 1 ? initial : refreshed
                },
                dismiss: { _, _ in .notDismissed(revision: 3) }
            )
        )

        await controller.refresh(scope)
        await controller.dismiss(scope, instanceID: chip.instanceID)
        XCTAssertEqual(fetchCalls, 2)
        XCTAssertEqual(controller.state(for: scope)?.response.revision, 4)
        XCTAssertEqual(controller.state(for: scope)?.hidden.count, 0)
    }

    @MainActor
    func testInvalidateDropsReplacedRoomStateWhileKeepingReplacementReachable() async throws {
        let oldScope = AppBotChatChipsController.Scope(accountGeneration: 1, slug: "demo", roomID: "!old:example.com")
        let newScope = AppBotChatChipsController.Scope(accountGeneration: 1, slug: "demo", roomID: "!new:example.com")
        let chip = AppBotChatChip(
            instanceID: "chip_3333333333333333", chipID: "c3", label: "Check",
            tone: .accent, icon: nil, expiresAt: 9_999_999_999_000, dismissible: true,
            kind: .reply(text: "Check now")
        )
        let loaded = AppBotChatChipsResponse(revision: 2, cleared: false, chips: [chip])
        let controller = AppBotChatChipsController(
            accountGeneration: 1,
            transport: .init(
                fetch: { _ in loaded },
                dismiss: { _, _ in .dismissed(revision: 3) }
            )
        )

        await controller.refresh(oldScope)
        XCTAssertNotNil(controller.state(for: oldScope))

        // Simulates canonical room replacement: old room invalidated, replacement room loads cleanly.
        controller.invalidate(oldScope)
        XCTAssertNil(controller.state(for: oldScope))

        await controller.refresh(newScope)
        XCTAssertEqual(controller.state(for: newScope)?.response.revision, 2)
    }
}
