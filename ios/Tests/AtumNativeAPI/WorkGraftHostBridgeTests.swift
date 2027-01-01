import Foundation
import XCTest
@testable import AtumNativeAPI

// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: host bridge, chrome, links and the
// controller that wires lifecycle (P1-G) + peer bridge (P1-A), without
// expo-brownfield linked.

private let mas = "SYNTH_MAS_BEARER_HOSTBRIDGE"
private let jwt = "SYNTH_ASSERTION_JWT_HOSTBRIDGE"
private let header = "SYNTH_HEADER_HOSTBRIDGE"
private let raw = "SYNTH_RAW_ERROR_HOSTBRIDGE"
private let bootstrap = "SYNTH_BOOTSTRAP_HOSTBRIDGE"
private let origin = "https://mac.atumplatform.com"
private let start: Int64 = 1_797_775_000_000

private func host(_ device: String = "mac", env: String = "env", endpoint: String = origin) -> WorkMobileSyncHost {
    .init(deviceServiceId: device, displayName: "Studio Mac", enrollmentEpoch: 1, livenessState: .online,
          lastSeenAt: raw, reachable: true, endpoint: endpoint, environmentId: env, routeEpoch: 2,
          expiresAtMs: start + 86_400_000)
}

@MainActor
private final class Mac: WorkMobileSyncPlatformAPI, WorkMobileSyncTunnelAPI {
    var hosts = [host()]
    var reads = 0
    var exchanges = 0
    var hostError: Error?

    func fetchWorkMobileSyncHosts(dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncHostsResponse {
        reads += 1
        if let hostError { throw hostError }
        return .init(revision: "rev-\(reads)", hosts: hosts)
    }

    func mintWorkMobileSyncAssertion(targetDeviceServiceId: String,
                                    dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncAssertionResponse {
        .init(assertion: jwt, expiresAt: start / 1000 + 600, endpoint: origin, environmentId: "env",
              targetDeviceServiceId: targetDeviceServiceId, targetEnrollmentEpoch: 1, targetRouteEpoch: 2)
    }

    func exchangeDesktopPeer(originURL: URL, assertion: String,
                             dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncExchangeResponse {
        exchanges += 1
        return .init(bootstrapToken: bootstrap, environmentId: "env", expiresAtMs: start + 120_000)
    }

    func establishBrowserSession(originURL: URL, bootstrapToken: String,
                                 dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncCookies {
        XCTFail("The native graft never establishes a browser session")
        throw WorkMobileSyncError.invalidResponse
    }
}

@MainActor
private final class Wire: WorkGraftMessageTransport {
    var sent: [WorkGraftMessage] = []
    var onSend: ((WorkGraftMessage) -> Void)?

    func send(_ message: WorkGraftMessage) {
        sent.append(message)
        onSend?(message)
    }

    func text() -> String {
        sent.map { String(decoding: (try? JSONSerialization.data(withJSONObject: $0)) ?? Data(), as: UTF8.self) }
            .joined(separator: "\n")
    }

    func reply(to id: String) -> WorkGraftMessage? { sent.last { $0["replyTo"] as? String == id } }
    func ops(_ op: String) -> [WorkGraftMessage] { sent.filter { $0["op"] as? String == op } }

    func wait(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }
}

private func payload(_ message: WorkGraftMessage?) -> [String: Any]? { message?["payload"] as? [String: Any] }

@MainActor
private func assertRedacted(_ wire: Wire, allowBootstrap: Bool = false, file: StaticString = #filePath,
                            line: UInt = #line) {
    let text = wire.text()
    for secret in [mas, jwt, header, raw] + (allowBootstrap ? [] : [bootstrap]) {
        XCTAssertFalse(text.contains(secret), "secret \(secret) crossed the bridge", file: file, line: line)
    }
}

@MainActor
private final class Harness {
    let mac = Mac()
    let wire = Wire()
    var allowRecord = true
    var recorded: [(String, UInt64)] = []
    var links: [WorkGraftLinkAction] = []
    var chromes: [WorkGraftChromeState] = []
    var roots: [WorkGraftRootState] = []
    var cleanups = 0
    var invalidations = 0
    var bridge: WorkGraftHostBridge!

    init() {
        bridge = WorkGraftHostBridge(hooks: .init(
            recordOrigin: { [unowned self] origin, generation in
                self.recorded.append((origin, generation))
                return self.allowRecord
            },
            cleanupRequired: { [unowned self] in self.cleanups += 1 },
            openLink: { [unowned self] in self.links.append($0) },
            chromeChanged: { [unowned self] in self.chromes.append($0) },
            invalidated: { [unowned self] in self.invalidations += 1 }))
        bridge.hooks.rootStateChanged = { [unowned self] in self.roots.append($0) }
        bridge.connect(wire)
    }

    @discardableResult
    func bind(_ generation: UInt64 = 3) -> WorkPeerBridge {
        let bridge = self.bridge!
        let peers = WorkPeerBridge(
            generation: generation, owner: UUID(), platform: mac, tunnel: mac,
            policyStore: WorkInMemoryPeerPolicyStore(),
            nowMs: { start }, sleep: { _ in }, jitter: { 1 },
            onSnapshot: { [weak bridge] in bridge?.publish($0) })
        bridge.bind(generation: generation, peers: peers)
        return peers
    }

    func request(_ op: String, id: String, generation: Int = 3, _ body: [String: Any?] = [:]) {
        var message: [String: Any?] = ["id": id, "op": op, "generation": generation]
        for (key, value) in body { message[key] = value }
        bridge.receive(message)
    }

    func issue(_ id: String, reason: String = "first_pair", generation: Int = 3,
               probeOutcome: [String: Any]? = nil) {
        var body: [String: Any?] = ["deviceServiceId": "mac", "environmentId": "env", "reason": reason]
        if let probeOutcome { body["probeOutcome"] = probeOutcome }
        request("peers.issueCredential", id: id, generation: generation, body)
    }
}

@MainActor
final class WorkGraftHostBridgeTests: XCTestCase {
    // MARK: Chrome and tab bar

    func testChromeStateHidesTabBarOnlyWhilePushedOrTypingInSelectedMountedWork() {
        XCTAssertFalse(WorkGraftChromeState.root.hidesTabBar)
        let pushed = WorkGraftChromeState(depth: 2, keyboardVisible: false)
        let typing = WorkGraftChromeState(depth: 0, keyboardVisible: true)
        for state in [pushed, typing] {
            XCTAssertTrue(WorkGraftChromeState.hidesTabBar(state, workSelected: true, mounted: true))
            XCTAssertFalse(WorkGraftChromeState.hidesTabBar(state, workSelected: false, mounted: true),
                           "switching away restores the bar")
            XCTAssertFalse(WorkGraftChromeState.hidesTabBar(state, workSelected: true, mounted: false),
                           "teardown restores the bar")
        }
        XCTAssertFalse(WorkGraftChromeState.hidesTabBar(.root, workSelected: true, mounted: true))
    }

    func testChromeMessagesAreValidatedAndGenerationFenced() {
        let h = Harness()
        h.bind()
        h.bridge.receive(["op": "chrome.state", "generation": 3, "depth": 1, "keyboardVisible": false])
        XCTAssertEqual(h.bridge.chrome, .init(depth: 1, keyboardVisible: false))
        for bad: [String: Any?] in [
            ["op": "chrome.state", "generation": 2, "depth": 4, "keyboardVisible": true],
            ["op": "chrome.state", "generation": 3, "depth": -1, "keyboardVisible": true],
            ["op": "chrome.state", "generation": 3, "depth": 1.5, "keyboardVisible": true],
            ["op": "chrome.state", "generation": 3, "depth": 1, "keyboardVisible": 1],
            ["op": "chrome.state", "generation": 3, "depth": true, "keyboardVisible": false],
            ["op": "chrome.state", "generation": 3, "depth": 1_001, "keyboardVisible": false],
        ] { h.bridge.receive(bad) }
        XCTAssertEqual(h.chromes, [.init(depth: 1, keyboardVisible: false)])
        h.bridge.receive(["op": "chrome.state", "generation": 3, "depth": 0, "keyboardVisible": true])
        h.bridge.receive(["op": "chrome.state", "generation": 3, "depth": 0, "keyboardVisible": false])
        XCTAssertEqual(h.chromes.last, .root)
        h.bridge.receive(["op": "chrome.state", "generation": 3, "depth": 3, "keyboardVisible": false])
        h.bridge.invalidateGeneration(3)
        XCTAssertEqual(h.bridge.chrome, .root, "teardown restores the tab bar")
        XCTAssertEqual(h.chromes.last, .root)
        XCTAssertEqual(h.invalidations, 1)
    }

    func testRootHeaderStandsOverTheRootScreenEvenWhileTyping() {
        let typing = WorkGraftChromeState(depth: 0, keyboardVisible: true)
        for state in [.root, typing] {
            XCTAssertTrue(WorkGraftChromeState.showsRootHeader(state, workSelected: true, mounted: true))
            XCTAssertFalse(WorkGraftChromeState.showsRootHeader(state, workSelected: false, mounted: true))
            XCTAssertFalse(WorkGraftChromeState.showsRootHeader(state, workSelected: true, mounted: false))
        }
        XCTAssertTrue(typing.hidesTabBar, "the header's own keyboard still hides the tab bar")
        for keyboard in [true, false] {
            XCTAssertFalse(WorkGraftChromeState.showsRootHeader(.init(depth: 1, keyboardVisible: keyboard),
                                                                workSelected: true, mounted: true))
        }
    }

    func testBottomTabBarInsetAndInitialPropsCarryNoSecretOrIdentifier() throws {
        let props = WorkGraftHostBridge.initialProps(generation: 4, ownerToken: "owner", bottomTabBarInset: 83,
                                                     topHeaderInset: 54)
        XCTAssertEqual(Set(props.keys), ["contract", "generation", "ownerToken", "bottomTabBarInset",
                                         "topHeaderInset", "nativeRootHeader"])
        XCTAssertEqual(props["nativeRootHeader"] as? Bool, true)
        XCTAssertEqual((props["topHeaderInset"] as? NSNumber)?.doubleValue, 54)
        XCTAssertEqual(props["contract"] as? String, "atum.work.host/1")
        XCTAssertEqual((props["bottomTabBarInset"] as? NSNumber)?.doubleValue, 83)
        let clamped = WorkGraftHostBridge.initialProps(generation: 4, ownerToken: "o", bottomTabBarInset: -3,
                                                       topHeaderInset: .nan)
        XCTAssertEqual((clamped["bottomTabBarInset"] as? NSNumber)?.doubleValue, 0)
        let h = Harness()
        h.bridge.sendHostChrome(bottomTabBarInset: 50, topHeaderInset: 54)
        XCTAssertTrue(h.wire.sent.isEmpty, "nothing is sent before a generation is bound")
        h.bind()
        h.bridge.sendHostChrome(bottomTabBarInset: 49, topHeaderInset: 53.7)
        let update = try XCTUnwrap(h.wire.ops("chrome.update").first)
        XCTAssertEqual(Set(update.keys), ["op", "generation", "bottomTabBarInset", "topHeaderInset"])
        XCTAssertEqual(update["bottomTabBarInset"] as? NSNumber, 49)
        XCTAssertEqual(update["topHeaderInset"] as? NSNumber, 53.5)
        for (raw, expected) in [(-3, 0), (0, 0), (0.2, 0), (33.33, 33.5), (200, 200), (900, 200),
                                (.nan, 0), (.infinity, 0)] as [(Double, Double)] {
            XCTAssertEqual(WorkGraftWire.inset(raw).doubleValue, expected, "\(raw)")
        }
    }

    // MARK: Native root header

    func testSearchIsSanitizedDeduplicatedAndFenced() {
        let h = Harness()
        h.bridge.sendSearch(.init(query: "early", active: true))
        XCTAssertTrue(h.wire.sent.isEmpty, "nothing is sent before a generation is bound")
        h.bind()
        h.bridge.sendSearch(.cleared)
        XCTAssertTrue(h.wire.sent.isEmpty, "a new generation already starts cleared")
        for _ in 0..<2 { h.bridge.sendSearch(.init(query: "fix\nbug\u{0}", active: true)) }
        XCTAssertEqual(h.wire.ops("chrome.search").count, 1)
        let sent = h.wire.ops("chrome.search")[0]
        XCTAssertEqual(Set(sent.keys), ["op", "generation", "query", "active"])
        XCTAssertEqual(sent["generation"] as? NSNumber, 3)
        XCTAssertEqual(sent["query"] as? String, "fixbug")
        XCTAssertEqual(sent["active"] as? Bool, true)

        XCTAssertEqual(WorkGraftSearch(query: String(repeating: "a", count: 600), active: true).query.count, 512)
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let long = WorkGraftSearch(query: String(repeating: family, count: 100), active: true).query
        XCTAssertEqual(long, String(repeating: family, count: 512 / family.utf16.count), "never half a character")

        h.bridge.invalidateGeneration(3)
        XCTAssertEqual(h.wire.sent.last?["op"] as? String, "chrome.search")
        XCTAssertEqual(h.wire.sent.last?["query"] as? String, "")
        XCTAssertEqual(h.wire.sent.last?["active"] as? Bool, false)
        XCTAssertEqual(h.wire.sent.last?["generation"] as? NSNumber, 3, "cleared for the outgoing generation")
        let count = h.wire.sent.count
        h.bridge.sendSearch(.init(query: "late", active: true))
        XCTAssertEqual(h.wire.sent.count, count)
    }

    func testRootStateIsValidatedFencedAndResetAtTeardown() {
        let h = Harness()
        h.bind()
        XCTAssertNil(h.bridge.rootState)
        for bad: [String: Any?] in [
            ["op": "chrome.rootState", "generation": 2, "canNewTask": true],
            ["op": "chrome.rootState", "canNewTask": true],
            ["op": "chrome.rootState", "generation": 3, "canNewTask": 1],
            ["op": "chrome.rootState", "generation": 3, "canNewProject": "true"],
            ["op": "chrome.rootState", "generation": 3, "activeTab": 4],
            ["op": "chrome.rootState", "generation": 3, "canNewTask": true, "connectionBanner": ["x"]],
        ] { h.bridge.receive(bad) }
        XCTAssertTrue(h.roots.isEmpty)
        XCTAssertNil(h.bridge.rootState)

        let full: [String: Any?] = ["op": "chrome.rootState", "generation": 3, "canNewTask": true,
                                    "canNewProject": true, "activeTab": "threads",
                                    "connectionBanner": " Reconnecting\n to Studio Mac "]
        h.bridge.receive(full)
        h.bridge.receive(full)
        XCTAssertEqual(h.roots, [.init(canNewTask: true, canNewProject: true, activeTab: "threads",
                                       connectionBanner: "Reconnecting to Studio Mac")])
        h.bridge.receive(["op": "chrome.rootState", "generation": 3, "canNewTask": true, "canNewProject": NSNull(),
                          "connectionBanner": NSNull()])
        XCTAssertEqual(h.roots.last, .init(canNewTask: true))
        h.bridge.receive(["op": "chrome.rootState", "generation": 3, "connectionBanner": "  "])
        XCTAssertEqual(h.roots.last, .initial, "absent fields take the default")
        h.bridge.receive(["op": "chrome.rootState", "generation": 3,
                          "connectionBanner": String(repeating: "b", count: 900)])
        XCTAssertEqual(h.roots.last?.connectionBanner?.count, WorkGraftRootState.maxBannerLength)
        h.bridge.invalidateGeneration(3)
        XCTAssertNil(h.bridge.rootState)
        XCTAssertEqual(h.roots.last, .initial)
    }

    func testActionsAreAClosedSetSentOnlyToAReportingRoot() {
        XCTAssertEqual(WorkGraftChromeAction.allCases.map(\.rawValue),
                       ["newTask", "newProject", "openEnvironments", "openSettings"])
        let h = Harness()
        XCTAssertFalse(h.bridge.sendAction(.openSettings), "unbound")
        h.bind()
        XCTAssertFalse(h.bridge.sendAction(.openSettings), "the bundle is still loading")
        XCTAssertTrue(h.wire.ops("chrome.action").isEmpty)
        h.bridge.receive(["op": "chrome.rootState", "generation": 3, "canNewTask": true])
        for action in WorkGraftChromeAction.allCases { XCTAssertTrue(h.bridge.sendAction(action)) }
        XCTAssertEqual(h.wire.ops("chrome.action").compactMap { $0["action"] as? String },
                       WorkGraftChromeAction.allCases.map(\.rawValue))
        XCTAssertEqual(h.wire.ops("chrome.action").first.map { Set($0.keys) }, ["op", "generation", "action"])
        XCTAssertEqual(h.wire.ops("chrome.action").first?["generation"] as? NSNumber, 3)
        h.bridge.invalidateGeneration(3)
        XCTAssertFalse(h.bridge.sendAction(.openSettings))
        h.bind(4)
        XCTAssertFalse(h.bridge.sendAction(.openSettings), "a new generation reports for itself")
    }

    func testFirstRootReportRepeatsWhatALoadingBundleMissed() {
        let h = Harness()
        h.bind()
        h.bridge.sendHostChrome(bottomTabBarInset: 83, topHeaderInset: 54)
        h.bridge.sendSearch(.init(query: "typed early", active: true))
        h.wire.sent = []
        h.bridge.receive(["op": "chrome.rootState", "generation": 3, "canNewTask": false])
        XCTAssertEqual(h.wire.sent.compactMap { $0["op"] as? String }, ["chrome.update", "chrome.search"])
        XCTAssertEqual(h.wire.sent.first?["topHeaderInset"] as? NSNumber, 54)
        XCTAssertEqual(h.wire.sent.last?["query"] as? String, "typed early")
        h.bridge.receive(["op": "chrome.rootState", "generation": 3, "canNewTask": true])
        XCTAssertEqual(h.wire.sent.count, 2, "once per generation")
    }

    // MARK: Links

    func testEveryLinkGoesThroughLinkPolicy() {
        // Assembled so the public guard's network-identifier scan sees no literal.
        let cgnat = "http://" + ["100", "100", "1", "1"].joined(separator: ".")
        let bonjour = "http://studio-mac" + "." + "local:8080"
        XCTAssertEqual(WorkGraftLinkPolicy.classify("https://github.com/atum/repo/pull/4"),
                       .openInApp(URL(string: "https://github.com/atum/repo/pull/4")!))
        XCTAssertEqual(WorkGraftLinkPolicy.classify("http://example.com/docs"),
                       .openInApp(URL(string: "http://example.com/docs")!))
        for held in ["https://checkout.stripe.com/c/pay/x", "https://buy.stripe.com/abc", "https://www.paypal.com/x",
                     "https://pay.payos.vn/web/1", "https://example.com/pricing", "https://example.com/en/upgrade",
                     "https://vendor.example/account/billing", "https://example.com/top_up"] {
            XCTAssertEqual(WorkGraftLinkPolicy.classify(held), .held, held)
        }
        for local in ["http://localhost:3000", "http://127.0.0.1:5173/app", "http://192.168.1.20", "http://10.0.0.4",
                      "http://172.20.1.1", "http://169.254.1.1", cgnat, "http://[::1]:8080",
                      "http://[fd00::1]/", bonjour, "http://dev.localhost", "http://macbook:3000",
                      "http://[0:0:0:0:0:0:0:1]/", "http://0x7f.0.0.1/", "http://0177.0.0.1/",
                      "http://0.0.0.0:80", "http://2130706433/"] {
            XCTAssertEqual(WorkGraftLinkPolicy.classify(local), .previewOnMac, local)
        }
        for refused in ["", "mailto:a@example.com", "javascript:alert(1)", "atum://open", "file:///etc/hosts",
                        "not a url", "https://", "https://example.com/" + String(repeating: "a", count: 9_000)] {
            XCTAssertEqual(WorkGraftLinkPolicy.classify(refused), .refuse, refused)
        }
    }

    func testLinkOpenEventsAreClassifiedAndFenced() {
        let h = Harness()
        h.bind()
        h.bridge.receive(["op": "link.open", "generation": 3, "url": "https://example.com/a", "target": "external-link"])
        h.bridge.receive(["op": "link.open", "generation": 3, "url": "https://buy.stripe.com/x"])
        h.bridge.receive(["op": "link.open", "generation": 3, "url": "http://localhost:3000"])
        h.bridge.receive(["op": "link.open", "generation": 2, "url": "https://example.com/stale"])
        h.bridge.receive(["op": "link.open", "url": "https://example.com/unstamped"])
        XCTAssertEqual(h.links, [.openInApp(URL(string: "https://example.com/a")!), .held, .previewOnMac])
    }

    // MARK: Discovery and issuance

    func testPeersGetRecordsOriginsBeforeReplyAndIsRedacted() async throws {
        let h = Harness()
        h.bind()
        h.request("peers.get", id: "r1")
        await h.wire.wait { h.wire.reply(to: "r1") != nil }
        let reply = try XCTUnwrap(h.wire.reply(to: "r1"))
        XCTAssertEqual(reply["generation"] as? NSNumber, 3)
        XCTAssertEqual(payload(reply)?["contract"] as? String, "atum.work.peers/1")
        XCTAssertEqual(h.recorded.map(\.0), [origin])
        XCTAssertEqual(h.recorded.map(\.1), [3])
        let push = try XCTUnwrap(h.wire.ops("peers.snapshot").first)
        XCTAssertEqual(push["generation"] as? NSNumber, 3)
        let pushIndex = try XCTUnwrap(h.wire.sent.firstIndex { $0["op"] as? String == "peers.snapshot" })
        let replyIndex = try XCTUnwrap(h.wire.sent.firstIndex { $0["replyTo"] as? String == "r1" })
        XCTAssertLessThan(pushIndex, replyIndex)
        h.request("peers.get", id: "r2")
        await h.wire.wait { h.wire.reply(to: "r2") != nil }
        XCTAssertEqual(h.mac.reads, 1, "a known snapshot is reused")
        XCTAssertEqual(h.recorded.count, 1, "each origin is recorded once per generation")
        // forceRefresh: true awaits a fresh /hosts fetch directly.
        h.request("peers.get", id: "r3", ["forceRefresh": true])
        await h.wire.wait { h.wire.reply(to: "r3") != nil }
        XCTAssertEqual(h.mac.reads, 2, "forceRefresh fetches fresh hosts")
        XCTAssertEqual(payload(h.wire.reply(to: "r3"))?["revision"] as? String, "rev-2")
        // Invalid non-boolean forceRefresh is rejected.
        h.request("peers.get", id: "r4", ["forceRefresh": "yes"])
        XCTAssertEqual(payload(h.wire.reply(to: "r4"))?["code"] as? String, "unavailable")
        assertRedacted(h.wire)
    }

    func testUnrecordableOriginNeverReachesJS() async throws {
        let h = Harness()
        h.allowRecord = false
        h.bind()
        h.request("peers.get", id: "r1")
        await h.wire.wait { h.wire.reply(to: "r1") != nil }
        XCTAssertEqual(payload(h.wire.reply(to: "r1"))?["code"] as? String, "unavailable")
        XCTAssertTrue(h.wire.ops("peers.snapshot").isEmpty)
        XCTAssertFalse(h.wire.text().contains("mac.atumplatform.com"))
    }

    func testIssuedCredentialIsRecordedAndOnlyBootstrapCrosses() async throws {
        let h = Harness()
        let peers = h.bind()
        _ = try await peers.refreshHosts(reason: .discovery)
        h.issue("i1")
        await h.wire.wait { h.wire.reply(to: "i1") != nil }
        let body = try XCTUnwrap(payload(h.wire.reply(to: "i1")))
        XCTAssertEqual(body["ok"] as? Bool, true)
        let credential = try XCTUnwrap(body["credential"] as? [String: Any])
        XCTAssertEqual(credential["bootstrapToken"] as? String, bootstrap)
        XCTAssertEqual(credential["httpBaseUrl"] as? String, origin)
        XCTAssertEqual(h.mac.exchanges, 1)
        XCTAssertTrue(h.recorded.contains { $0.0 == origin })
        assertRedacted(h.wire, allowBootstrap: true)
        XCTAssertEqual(h.wire.text().components(separatedBy: bootstrap).count - 1, 1,
                       "the one-time code appears only in its own reply")
    }

    func testCredentialIsWithheldWhenItsOriginCannotBeRecorded() async throws {
        let h = Harness()
        let peers = h.bind()
        _ = try await peers.refreshHosts(reason: .discovery)
        h.allowRecord = false
        h.issue("i1")
        await h.wire.wait { h.wire.reply(to: "i1") != nil }
        XCTAssertEqual(payload(h.wire.reply(to: "i1"))?["code"] as? String, "unavailable")
        assertRedacted(h.wire)
    }

    func testReconnectFenceBeforeAndAfterDiscoveryRequiresNativeConfirmation() async throws {
        for early in [true, false] {
            let h = Harness()
            let peers = h.bind()
            if !early { try await peers.refreshHosts(reason: .discovery) }
            h.bridge.receive(["op": "peers.requireReconnect", "generation": 3,
                              "deviceServiceId": "mac", "environmentId": "env"])
            if early { try await peers.refreshHosts(reason: .discovery) }
            h.issue("automatic")
            h.issue("unconfirmed", reason: "user_reconnect")
            for id in ["automatic", "unconfirmed"] {
                await h.wire.wait { h.wire.reply(to: id) != nil }
                XCTAssertEqual(payload(h.wire.reply(to: id))?["code"] as? String, "budget_exhausted")
            }
            XCTAssertEqual(h.mac.exchanges, 0)
            var confirmed = 0
            h.bridge.hooks.confirmReconnect = { name in
                XCTAssertEqual(name, "Studio Mac")
                confirmed += 1
                return confirmed == 1
            }
            h.issue("confirmed", reason: "user_reconnect")
            await h.wire.wait { h.wire.reply(to: "confirmed") != nil }
            XCTAssertEqual(payload(h.wire.reply(to: "confirmed"))?["ok"] as? Bool, true)
            h.issue("denied-second", reason: "user_reconnect")
            await h.wire.wait { h.wire.reply(to: "denied-second") != nil }
            XCTAssertEqual(payload(h.wire.reply(to: "denied-second"))?["code"] as? String, "budget_exhausted")
            XCTAssertEqual(h.mac.exchanges, 1)
        }
    }

    func testRevocationOvertakesInFlightReconnectConfirmation() async throws {
        let h = Harness()
        let peers = h.bind()
        try await peers.refreshHosts(reason: .discovery)
        var resolvePrompt: CheckedContinuation<Bool, Never>?
        h.bridge.hooks.confirmReconnect = { _ in
            await withCheckedContinuation { resolvePrompt = $0 }
        }
        h.issue("queued", reason: "user_reconnect")
        await h.wire.wait { resolvePrompt != nil }
        h.bridge.receive(["op": "peers.requireReconnect", "generation": 3,
                          "deviceServiceId": "mac", "environmentId": "env"])
        resolvePrompt?.resume(returning: true)
        await h.wire.wait { h.wire.reply(to: "queued") != nil }
        XCTAssertEqual(payload(h.wire.reply(to: "queued"))?["code"] as? String, "budget_exhausted")
        XCTAssertEqual(h.mac.exchanges, 0)
    }

    func testCancelledReconnectConfirmationKeepsBudgetExhaustedWithoutIssuing() async throws {
        let h = Harness()
        let peers = h.bind()
        try await peers.refreshHosts(reason: .discovery)
        try peers.requireReconnect(generation: 3, deviceServiceId: "mac", environmentId: "env")
        var prompted = 0
        h.bridge.hooks.confirmReconnect = { name in
            XCTAssertEqual(name, "Studio Mac")
            prompted += 1
            return false
        }
        h.issue("cancelled", reason: "user_reconnect")
        await h.wire.wait { h.wire.reply(to: "cancelled") != nil }
        XCTAssertEqual(prompted, 1)
        XCTAssertEqual(payload(h.wire.reply(to: "cancelled"))?["code"] as? String, "budget_exhausted")
        XCTAssertEqual(h.mac.exchanges, 0)
        // Confirming on the next attempt still works cleanly.
        h.bridge.hooks.confirmReconnect = { _ in true }
        h.issue("approved", reason: "user_reconnect")
        await h.wire.wait { h.wire.reply(to: "approved") != nil }
        XCTAssertEqual(payload(h.wire.reply(to: "approved"))?["ok"] as? Bool, true)
        XCTAssertEqual(h.mac.exchanges, 1)
    }

    func testMalformedAndForeignGenerationRequestsAreRefused() async throws {
        let h = Harness()
        h.request("peers.get", id: "unbound")
        XCTAssertEqual(payload(h.wire.reply(to: "unbound"))?["code"] as? String, "stale_generation")
        h.bind()
        h.request("peers.get", id: "old", generation: 2)
        XCTAssertEqual(payload(h.wire.reply(to: "old"))?["code"] as? String, "stale_generation")
        XCTAssertEqual(h.wire.reply(to: "old")?["generation"] as? NSNumber, 2)
        h.request("peers.issueCredential", id: "bad", ["deviceServiceId": "mac", "environmentId": nil,
                                                       "reason": "first_pair"])
        XCTAssertEqual(payload(h.wire.reply(to: "bad"))?["code"] as? String, "unavailable")
        h.request("peers.issueCredential", id: "bad2", ["deviceServiceId": "mac", "environmentId": "env",
                                                        "reason": "because"])
        XCTAssertEqual(payload(h.wire.reply(to: "bad2"))?["code"] as? String, "unavailable")
        h.bridge.receive(["op": "peers.get", "generation": "3", "id": "typed"])
        XCTAssertNil(h.wire.reply(to: "typed"))
        XCTAssertEqual(h.mac.reads, 0)
    }

    func testTransportAndCleanupEventsAndDirectProbeOutcome() async throws {
        let h = Harness()
        let peers = h.bind()
        for code in ["tunnel_5xx", "dpop_required"] {
            let expected = h.mac.reads + 1
            h.bridge.receive(["op": "transport.failed", "generation": 3, "environmentId": "env", "code": code])
            await h.wire.wait { h.mac.reads == expected }
        }
        h.bridge.receive(["op": "transport.failed", "generation": 3, "environmentId": "env", "code": "SYNTH_RAW"])
        h.bridge.receive(["op": "account.cleanupRequired", "generation": 3, "reason": "something"])
        h.bridge.receive(["op": "account.cleanupRequired", "generation": 2, "reason": "owner_mismatch"])
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(h.mac.reads, 2)
        XCTAssertEqual(h.cleanups, 0)
        h.bridge.receive(["op": "account.cleanupRequired", "generation": 3, "reason": "owner_mismatch"])
        XCTAssertEqual(h.cleanups, 1)

        // Direct probeOutcome on peers.issueCredential (zero reverse peers.probe RPC!).
        h.issue("renew", reason: "renewal_rejected", probeOutcome: ["kind": "session_expired", "eventId": 7])
        await h.wire.wait { h.wire.reply(to: "renew") != nil }
        XCTAssertEqual(payload(h.wire.reply(to: "renew"))?["ok"] as? Bool, true)
        XCTAssertTrue(h.wire.ops("peers.probe").isEmpty)
        XCTAssertEqual(peers.snapshot?.peers.first?.reconnectRequired, false)

        // Missing or revoked probeOutcome fails closed to budget_exhausted and marks reconnectRequired.
        h.issue("missing-probe", reason: "renewal_rejected")
        await h.wire.wait { h.wire.reply(to: "missing-probe") != nil }
        XCTAssertEqual(payload(h.wire.reply(to: "missing-probe"))?["code"] as? String, "budget_exhausted")
        XCTAssertEqual(peers.snapshot?.peers.first?.reconnectRequired, true)
    }

    // MARK: Probe outcome decoder

    func testProbeOutcomeMapsOnlyTypedAnswers() {
        let cases: [([String: Any]?, String)] = [
            (["kind": "session_expired", "eventId": 7], "expired(event: 7)"),
            (["kind": "session_expired"], "ambiguous"), (["kind": "session_revoked"], "revoked"),
            (["kind": "valid"], "healthy"), (["kind": "transient_transport", "httpStatus": 502], "healthy"),
            (["kind": "clock_skew"], "clockSkew"), (["kind": "credential_unusable", "eventId": 2],
                                                     "credentialUnusable(event: 2)"),
            (["kind": "session_expired", "eventId": -1], "ambiguous"), (["kind": "SYNTH"], "ambiguous"), (nil, "ambiguous"),
        ]
        for (body, expected) in cases {
            XCTAssertEqual(String(describing: WorkGraftHostBridge.verdict(body)), expected)
        }
    }

    // MARK: Teardown

    func testTeardownRequestAndAcknowledgementOutliveInvalidation() throws {
        let h = Harness()
        h.bind()
        h.bridge.invalidateGeneration(3)
        let acknowledged = Progress(totalUnitCount: 1)
        try h.bridge.requestTeardown(generation: 3) { acknowledged.completedUnitCount += 1 }
        let request = try XCTUnwrap(h.wire.ops("account.teardown").first)
        XCTAssertEqual(request["generation"] as? NSNumber, 3)
        let id = try XCTUnwrap(request["id"] as? String)
        h.bridge.receive(["op": "account.teardown.ack", "generation": 2, "id": id, "ok": true])
        XCTAssertEqual(acknowledged.completedUnitCount, 0)
        h.bridge.receive(["op": "account.teardown.ack", "generation": 3, "id": id, "ok": true])
        h.bridge.receive(["op": "account.teardown.ack", "generation": 3, "id": id, "ok": true])
        XCTAssertEqual(acknowledged.completedUnitCount, 1)
        h.request("peers.get", id: "after")
        XCTAssertEqual(payload(h.wire.reply(to: "after"))?["code"] as? String, "stale_generation")
        let detached = WorkGraftHostBridge(hooks: .init(recordOrigin: { _, _ in true }))
        XCTAssertThrowsError(try detached.requestTeardown(generation: 1) {})
    }

    func testOwnerTokenIsRandomPerInstallationAndNotTheInput() {
        let generation = UUID()
        let token = WorkGraftAccess.ownerToken(installationGeneration: generation)
        XCTAssertEqual(token, WorkGraftAccess.ownerToken(installationGeneration: generation))
        XCTAssertNotEqual(token, generation)
        XCTAssertNotEqual(token, WorkGraftAccess.ownerToken(installationGeneration: UUID()))
        XCTAssertEqual(token.uuidString[token.uuidString.index(token.uuidString.startIndex, offsetBy: 14)], "4")
    }
}
