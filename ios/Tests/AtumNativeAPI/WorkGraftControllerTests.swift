import Foundation
import XCTest
@testable import AtumNativeAPI

// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the controller the Work tab draws
// from, composed of the P1-G lifecycle, the host bridge and P1-A's peer bridge.

private let manifest = """
{
  "keychainKeys": [
    "t3code.connection-catalog.v1", "t3code.connections", "t3code.cloud.dpop-proof-key",
    "t3code.cloud.relay-access-tokens", "t3code.preferences", "t3code.preferences.fallback",
    "t3code.agent-awareness.device-id", "t3code.analytics.device-id",
    "t3code.agent-awareness.registration", "t3code.recent-thread-shortcuts"
  ],
  "keychainServices": ["work.securestore"],
  "keychainTags": ["T3DpopKeys"],
  "sqliteDatabase": "Documents/SQLite/t3code-client.db",
  "draftDirectories": ["Documents/composer-drafts", "Documents/pull-request-drafts"],
  "attachmentDirectories": ["Documents/t3-composer-attachments", "Library/Caches/downloads"],
  "temporaryUploadPatterns": ["tmp/t3-upload-*"],
  "outboxDirectories": ["Documents/thread-outbox"],
  "outboxFiles": ["Documents/thread-triage-outbox.json"],
  "previewDirectories": ["Library/Caches/t3-composer-previews"],
  "diagramDirectories": ["Library/Caches/t3-diagrams"],
  "pdfDirectories": ["Library/Caches/pdf"],
  "imageVideoDirectories": ["Library/Caches/images"],
  "otherFiles": ["Documents/voice-audio-grant-id", "tmp/t3-diff-highlight-trace.jsonl"],
  "otherDirectories": ["Documents/incoming-share"],
  "tunnelCookieOrigins": [],
  "urlCacheSince": "firstWorkMount"
}
"""
private let origin = "https://mac.atumplatform.com"
private let start: Int64 = 1_797_775_000_000

@MainActor
private final class Device: WorkGraftRuntime, WorkGraftMarkerStore, WorkPeerPolicyStore, WorkGraftNativeStorage,
    WorkMobileSyncPlatformAPI, WorkMobileSyncTunnelAPI {
    enum Fault: Error { case locked }

    var marker: WorkGraftCleanupMarker?
    var fence: WorkGraftFence?
    var policies: [String: WorkPeerPolicyRecord] = [:]
    var initializations = 0
    var instances = 0
    var disposals = 0
    var removed: [WorkGraftStorageLocation] = []
    var lockedKeychain = false
    var reads = 0

    func initialize() { initializations += 1 }
    func initializeInstance() { instances += 1 }
    func detachViewController() throws {}
    func cleanupPreviousInstance() throws { disposals += 1 }

    func hasMarker() throws -> Bool { marker != nil }
    func saveMarker(_ value: WorkGraftCleanupMarker) throws { marker = value }
    func clearMarker() throws { marker = nil }
    func loadFence() throws -> WorkGraftFence? { fence }
    func saveFence(_ value: WorkGraftFence?) throws { fence = value }
    func loadPolicies() throws -> [String: WorkPeerPolicyRecord] { policies }
    func savePolicies(_ value: [String: WorkPeerPolicyRecord]) throws { policies = value }
    func clearPolicies() throws { policies.removeAll() }

    func remove(_ location: WorkGraftStorageLocation) async throws {
        if lockedKeychain, case .keychainService = location { throw Fault.locked }
        removed.append(location)
    }

    func isEmpty(_ location: WorkGraftStorageLocation) async throws -> Bool {
        if lockedKeychain, case .keychainService = location { throw Fault.locked }
        return true
    }

    func fetchWorkMobileSyncHosts(dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncHostsResponse {
        reads += 1
        return .init(revision: "r", hosts: [.init(
            deviceServiceId: "mac", displayName: "Mac", enrollmentEpoch: 1, livenessState: .online, reachable: true,
            endpoint: origin, environmentId: "env", routeEpoch: 2, expiresAtMs: start + 86_400_000)])
    }

    func mintWorkMobileSyncAssertion(targetDeviceServiceId: String,
                                    dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncAssertionResponse {
        throw WorkMobileSyncError.cancelled
    }

    func exchangeDesktopPeer(originURL: URL, assertion: String,
                             dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncExchangeResponse {
        throw WorkMobileSyncError.cancelled
    }

    func establishBrowserSession(originURL: URL, bootstrapToken: String,
                                 dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncCookies {
        XCTFail("The native graft never establishes a browser session")
        throw WorkMobileSyncError.cancelled
    }

    var tunnelCookieWipes: [URL] {
        removed.compactMap { if case .tunnelCookies(let url) = $0 { url } else { nil } }
    }
}

@MainActor
private final class JS: WorkGraftMessageTransport {
    weak var bridge: WorkGraftHostBridge?
    var sent: [WorkGraftMessage] = []

    func send(_ message: WorkGraftMessage) {
        sent.append(message)
        if message["op"] as? String == "account.teardown", let id = message["id"] as? String {
            guard let generation = message["generation"] else { return }
            Task { @MainActor in
                self.bridge?.receive(["op": "account.teardown.ack", "id": id, "generation": generation, "ok": true])
            }
        }
    }
}

@available(macOS 14.0, *)
@MainActor
final class WorkGraftControllerTests: XCTestCase {
    private var device = Device()
    private var js = JS()

    private func make(relaunch: Bool = false) -> WorkGraftController {
        let controller = WorkGraftController(
            runtime: device, store: device, storage: device, tunnel: device,
            requiresRelaunchAfterDisposal: relaunch,
            nowMs: { start }, manifestData: { Data(manifest.utf8) })
        js.bridge = controller.bridge
        controller.bridge.connect(js)
        return controller
    }

    private func access(_ owner: UUID?, relay: Bool = true, signingOut: Bool = false,
                        fenced: Bool = false) -> WorkGraftAccess {
        WorkGraftAccess(ownerToken: owner, workRelayEntitled: relay, betaEnabled: true,
                        signOutInProgress: signingOut, accountAccessFenced: fenced)
    }

    private func settle(_ controller: WorkGraftController, until condition: () -> Bool,
                        file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "phase \(controller.phase)", file: file, line: line)
    }

    private func mounted(_ owner: UUID, _ controller: WorkGraftController) async -> UInt64? {
        controller.accessChanged(access(owner), platform: device)
        await settle(controller) { controller.phase == .idle || controller.phase.isMounted }
        await controller.appear()
        guard case let .mounted(generation, token) = controller.phase else { return nil }
        XCTAssertEqual(token, owner.uuidString)
        return generation
    }

    func testIneligibleAccountsNeverMount() async {
        let controller = make()
        XCTAssertEqual(controller.phase, .unavailable)
        for denied in [access(nil), access(UUID(), relay: false), access(UUID(), signingOut: true),
                       access(UUID(), fenced: true)] {
            controller.accessChanged(denied, platform: device)
            await controller.appear()
            await settle(controller) { controller.phase == .unavailable }
        }
        controller.accessChanged(access(UUID()), platform: nil)
        await controller.appear()
        XCTAssertEqual(controller.phase, .unavailable, "no platform client yet")
        XCTAssertEqual(device.initializations, 0)
    }

    func testColdMountWipesUnownedStorageThenInitializesOnce() async throws {
        let controller = make()
        let owner = UUID()
        let mount = await mounted(owner, controller)
        let generation = try XCTUnwrap(mount)
        XCTAssertEqual(device.initializations, 1)
        XCTAssertEqual(device.fence?.ownerToken, owner)
        XCTAssertFalse(device.removed.isEmpty, "a cold start treats unowned storage as foreign")
        let props = try XCTUnwrap(controller.initialProps(bottomTabBarInset: 83, topHeaderInset: 54))
        XCTAssertEqual(props["ownerToken"] as? String, owner.uuidString)
        XCTAssertEqual(props["generation"] as? NSNumber, NSNumber(value: generation))
        XCTAssertEqual(controller.bridge.generation, generation)
        await controller.appear()
        XCTAssertEqual(device.initializations + device.instances, 1, "appear is idempotent")
        // Mount prefetches /hosts in parallel so peers.get hits the prefetched/in-flight Flight.
        controller.bridge.receive(["id": "prefetched", "op": "peers.get", "generation": generation])
        await settle(controller) { self.js.sent.contains { $0["replyTo"] as? String == "prefetched" } }
        XCTAssertEqual(device.reads, 1, "mount prefetch satisfies peers.get without a second /hosts fetch")
    }

    func testInterruptedSignOutStopsRequestsAndKeepsDraftsThroughARebind() async throws {
        let owner = UUID()
        let controller = make()
        let first = await mounted(owner, controller)
        let outgoing = try XCTUnwrap(first)
        // A mount starts discovery asynchronously. Record the Mac before
        // comparing the complete owner fence across the two mounts.
        controller.bridge.receive(["id": "before-stop", "op": "peers.get", "generation": outgoing])
        await settle(controller) { self.js.sent.contains { $0["replyTo"] as? String == "before-stop" } }
        let fence = try XCTUnwrap(device.fence)
        XCTAssertEqual(fence.tunnelOrigins, [origin])
        device.removed.removeAll()
        controller.beginSignOutPreflight(owner: owner)
        XCTAssertFalse(controller.lifecycle.accepts(generation: outgoing))
        XCTAssertNil(controller.bridge.generation)
        XCTAssertNil(controller.access)
        XCTAssertNil(device.marker)
        await settle(controller) { controller.phase == .unavailable }
        XCTAssertTrue(device.removed.isEmpty)
        XCTAssertEqual(device.fence, fence)
        XCTAssertEqual(device.disposals, 1)
        await controller.appear()
        XCTAssertFalse(controller.phase.isMounted)
        let second = await mounted(owner, controller)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(device.fence, fence)
        XCTAssertTrue(device.removed.isEmpty)
        XCTAssertFalse(controller.lifecycle.accepts(generation: outgoing))
    }

    func testSameOwnerCanResumeWhilePreflightIsStopping() async {
        let owner = UUID()
        let controller = make()
        _ = await mounted(owner, controller)
        device.removed.removeAll()
        controller.beginSignOutPreflight(owner: owner)
        controller.accessChanged(access(owner), platform: device)
        await settle(controller) { controller.phase == .idle }
        await controller.appear()
        XCTAssertTrue(controller.phase.isMounted)
        XCTAssertTrue(device.removed.isEmpty)
        XCTAssertNil(device.marker)
    }

    func testSignOutRevocationAndSwitchOverridePreflightBeforeOrAfterStop() async {
        let owner = UUID()
        for wait in [false, true] {
            for next in [access(nil), access(owner, relay: false), access(owner, fenced: true), access(UUID())] {
                let controller = make()
                _ = await mounted(owner, controller)
                device.removed.removeAll()
                let count = device.disposals
                controller.beginSignOutPreflight(owner: owner)
                if wait { await settle(controller) { controller.phase == .unavailable } }
                controller.accessChanged(next, platform: next.denial == nil ? device : nil)
                XCTAssertNotNil(device.marker)
                await settle(controller) { device.marker == nil && !device.removed.isEmpty }
                XCTAssertNil(device.fence)
                XCTAssertEqual(device.disposals, count + 1)
                XCTAssertFalse(controller.phase.isMounted)
            }
        }
    }

    func testColdPreflightKeepsTheFenceUntilSignOutCommits() async {
        let owner = UUID()
        let controller = make()
        device.fence = .init(ownerToken: owner, firstWorkMount: Date())
        controller.accessChanged(access(owner), platform: device)
        controller.beginSignOutPreflight(owner: owner)
        XCTAssertEqual(device.fence?.ownerToken, owner)
        XCTAssertNil(device.marker)
        XCTAssertTrue(device.removed.isEmpty)
        controller.accessChanged(access(nil), platform: nil)
        XCTAssertNotNil(device.marker)
        await settle(controller) { device.fence == nil }
        XCTAssertFalse(device.removed.isEmpty)
    }

    func testAccountSwitchDisposesRuntimeAndWipesRecordedOrigins() async throws {
        let controller = make()
        let first = UUID()
        let mount = await mounted(first, controller)
        let generation = try XCTUnwrap(mount)
        controller.bridge.receive(["id": "g", "op": "peers.get", "generation": generation])
        await settle(controller) { self.js.sent.contains { $0["replyTo"] as? String == "g" } }
        XCTAssertEqual(device.fence?.tunnelOrigins, [origin], "the origin is fenced before JS sees it")
        controller.bridge.receive(["op": "peers.requireReconnect", "generation": generation,
                                   "deviceServiceId": "mac", "environmentId": "env"])
        XCTAssertFalse(device.policies.isEmpty, "per-Mac policy lives in account-scoped store")
        controller.bridge.receive(["op": "chrome.state", "generation": generation, "depth": 2,
                                   "keyboardVisible": false])
        XCTAssertTrue(controller.hidesTabBar(workSelected: true))
        XCTAssertFalse(controller.hidesTabBar(workSelected: false))
        device.removed = []

        let second = UUID()
        controller.accessChanged(access(second), platform: device)
        XCTAssertNil(controller.bridge.generation, "invalidated synchronously")
        XCTAssertFalse(controller.hidesTabBar(workSelected: true), "the tab bar returns at teardown")
        await settle(controller) { controller.phase == .idle }
        XCTAssertEqual(device.disposals, 1)
        XCTAssertEqual(device.tunnelCookieWipes, [URL(string: origin)!])
        XCTAssertNil(device.fence)
        XCTAssertTrue(device.policies.isEmpty, "account switch atomically wipes per-Mac peer policy")
        XCTAssertTrue(js.sent.contains { $0["op"] as? String == "account.teardown" })

        await controller.appear()
        XCTAssertEqual(controller.phase.isMounted, true)
        XCTAssertEqual(device.instances, 1, "later mounts reuse the host with a fresh instance")
        XCTAssertEqual(device.fence?.ownerToken, second)
    }

    private func searches() -> [String] {
        js.sent.filter { $0["op"] as? String == "chrome.search" }
            .map { "\($0["query"] as? String ?? "?")|\($0["active"] as? Bool ?? false)" }
    }

    func testRootHeaderStaysReachableUnlessT3HasPushedAScreen() async throws {
        let controller = make()
        XCTAssertEqual(controller.phase, .unavailable)
        XCTAssertTrue(controller.showsRootHeader(workSelected: true), "Team Space and Settings stay reachable")
        let mount = await mounted(UUID(), controller)
        let generation = try XCTUnwrap(mount)
        controller.bridge.receive(["op": "chrome.state", "generation": generation, "depth": 0,
                                   "keyboardVisible": true])
        XCTAssertTrue(controller.showsRootHeader(workSelected: true), "typing in the header keeps it")
        XCTAssertTrue(controller.hidesTabBar(workSelected: true))
        XCTAssertFalse(controller.showsRootHeader(workSelected: false))
        controller.bridge.receive(["op": "chrome.state", "generation": generation, "depth": 1,
                                   "keyboardVisible": false])
        XCTAssertFalse(controller.showsRootHeader(workSelected: true))
        controller.accessChanged(access(nil), platform: device)
        XCTAssertTrue(controller.showsRootHeader(workSelected: true), "teardown brings it back")
        await settle(controller) { controller.phase == .unavailable }
    }

    func testMenuActionsFollowTheReportedRootAndResetAtSignOut() async throws {
        let controller = make()
        XCTAssertFalse(controller.perform(.openSettings), "not mounted: the view opens Atum's Settings")
        let mount = await mounted(UUID(), controller)
        let generation = try XCTUnwrap(mount)
        XCTAssertFalse(controller.perform(.openSettings), "T3's root has not reported yet")
        controller.bridge.receive(["op": "chrome.rootState", "generation": generation, "canNewTask": true,
                                   "canNewProject": false, "activeTab": "threads", "connectionBanner": "Offline"])
        XCTAssertEqual(controller.rootState, .init(canNewTask: true, activeTab: "threads", connectionBanner: "Offline"))
        XCTAssertFalse(controller.perform(.newProject), "not offered")
        XCTAssertTrue(controller.perform(.newTask))
        XCTAssertTrue(controller.perform(.openEnvironments), "offline still reaches the other Macs")
        XCTAssertTrue(controller.perform(.openSettings))
        XCTAssertEqual(js.sent.filter { $0["op"] as? String == "chrome.action" }.compactMap { $0["action"] as? String },
                       ["newTask", "openEnvironments", "openSettings"])
        controller.accessChanged(access(nil), platform: device)
        XCTAssertEqual(controller.rootState, .initial)
        XCTAssertFalse(controller.perform(.newTask))
        await settle(controller) { controller.phase == .unavailable }
    }

    func testSearchReachesT3AndEndsWithCancelTabChangeAndAccount() async throws {
        let controller = make()
        controller.accessChanged(access(UUID()), platform: device)
        await settle(controller) { controller.phase == .idle }
        controller.setSearchQuery("early")
        await controller.appear()
        XCTAssertTrue(controller.phase.isMounted)
        XCTAssertEqual(controller.searchQuery, "early", "mounting keeps what was typed")
        XCTAssertEqual(searches(), ["early|true"])
        // Cancel, as PhoneRootHeader does it: the text, then the editing.
        controller.setSearchEditing(true)
        controller.setSearchQuery("")
        controller.setSearchEditing(false)
        XCTAssertEqual(searches(), ["early|true", "|true", "|false"])
        // Leaving the tab.
        controller.setSearchEditing(true)
        controller.setSearchQuery("tab")
        controller.clearSearch()
        XCTAssertEqual(controller.searchQuery, "")
        XCTAssertEqual(searches().last, "|false")
        // A pushed result keeps the query for the way back.
        controller.setSearchQuery("keep")
        controller.setSearchEditing(false)
        XCTAssertEqual(searches().last, "keep|true")
        controller.background()
        XCTAssertEqual(controller.searchQuery, "keep", "backgrounding is not leaving the tab")
        // Another account.
        controller.accessChanged(access(UUID()), platform: device)
        XCTAssertEqual(controller.searchQuery, "")
        XCTAssertEqual(searches().last, "|false")
        await settle(controller) { controller.phase == .idle }
        let count = searches().count
        await controller.appear()
        XCTAssertTrue(controller.phase.isMounted)
        XCTAssertEqual(searches().count, count, "the next account starts with no search")
    }

    func testLosingWorkEndsTheSearchForTheSameOwner() async throws {
        let controller = make()
        let owner = UUID()
        let mount = await mounted(owner, controller)
        _ = try XCTUnwrap(mount)
        controller.setSearchQuery("private")
        controller.accessChanged(access(owner, relay: false), platform: nil)
        XCTAssertEqual(controller.searchQuery, "")
        XCTAssertEqual(searches(), ["private|true", "|false"])
        await settle(controller) { controller.phase == .unavailable }
    }

    func testNativeReconnectPromptCannotSurviveTabChangeOrRevocation() async throws {
        let controller = make()
        let owner = UUID()
        let mount = await mounted(owner, controller)
        let generation = try XCTUnwrap(mount)
        controller.bridge.receive(["id": "g", "op": "peers.get", "generation": generation])
        await settle(controller) { self.js.sent.contains { $0["replyTo"] as? String == "g" } }
        device.removed = []
        for id in ["leave", "peer-revoke", "revoke"] {
            controller.bridge.receive(["id": id, "op": "peers.issueCredential", "generation": generation,
                                       "deviceServiceId": "mac", "environmentId": "env", "reason": "user_reconnect"])
            await settle(controller) { controller.reconnectPrompt != nil }
            let prompt = try XCTUnwrap(controller.reconnectPrompt)
            XCTAssertEqual(prompt.displayName, "Mac")
            if id == "leave" { controller.leaveWork() }
            else if id == "peer-revoke" {
                controller.bridge.receive(["op": "peers.requireReconnect", "generation": generation,
                                           "deviceServiceId": "mac", "environmentId": "env"])
            } else { controller.accessChanged(access(owner, relay: false), platform: nil) }
            XCTAssertNil(controller.reconnectPrompt)
            controller.resolveReconnect(prompt.id, approved: true)
            await settle(controller) { self.js.sent.contains { $0["replyTo"] as? String == id } }
            let reply = js.sent.first { $0["replyTo"] as? String == id }
            let body = try XCTUnwrap(reply?["payload"] as? [String: Any])
            XCTAssertEqual(body["code"] as? String, id == "revoke" ? "stale_generation" : "budget_exhausted")
        }
        await settle(controller) { controller.phase == .unavailable }
        XCTAssertEqual(device.disposals, 1)
        XCTAssertEqual(device.tunnelCookieWipes, [URL(string: origin)!])
        for prefix in WorkGraftStorageManifest.verifiedTemporaryPrefixes {
            XCTAssertTrue(device.removed.contains(.temporaryPrefix(prefix)))
        }
    }

    func testSignOutFinishesCleanupAndStaysUnavailable() async throws {
        let controller = make()
        let mount = await mounted(UUID(), controller)
        _ = try XCTUnwrap(mount)
        controller.accessChanged(access(nil), platform: device)
        XCTAssertNotEqual(controller.phase, .idle)
        await settle(controller) { controller.phase == .unavailable }
        XCTAssertEqual(device.disposals, 1)
        XCTAssertNil(device.marker)
        XCTAssertNil(controller.initialProps(bottomTabBarInset: 0, topHeaderInset: 0))
        device.removed = []
        controller.accessChanged(access(nil), platform: device)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(device.removed.isEmpty, "the same denial again is not another wipe")
        XCTAssertEqual(controller.phase, .unavailable)
    }

    func testOwnerMismatchFromJSTearsDown() async throws {
        let controller = make()
        let owner = UUID()
        let mount = await mounted(owner, controller)
        let generation = try XCTUnwrap(mount)
        controller.bridge.receive(["op": "account.cleanupRequired", "generation": generation,
                                   "reason": "owner_mismatch"])
        await settle(controller) { controller.phase == .idle }
        XCTAssertEqual(device.disposals, 1)
        await controller.appear()
        XCTAssertTrue(controller.phase.isMounted)
    }

    func testLockedKeychainKeepsWorkLockedUntilProtectedDataReturns() async throws {
        let controller = make()
        let mount = await mounted(UUID(), controller)
        _ = try XCTUnwrap(mount)
        device.lockedKeychain = true
        controller.accessChanged(access(UUID()), platform: device)
        await settle(controller) { controller.phase == .cleanupIncomplete }
        XCTAssertNotNil(device.marker)
        await controller.appear()
        XCTAssertEqual(controller.phase, .cleanupIncomplete, "no mount over a pending cleanup")
        device.lockedKeychain = false
        controller.protectedDataAvailable()
        await settle(controller) { controller.phase == .idle }
        XCTAssertNil(device.marker)
    }

    func testRuntimeThatCannotBeReleasedRequiresRelaunch() async throws {
        let controller = make(relaunch: true)
        let mount = await mounted(UUID(), controller)
        _ = try XCTUnwrap(mount)
        controller.accessChanged(access(UUID()), platform: device)
        await settle(controller) { controller.phase == .relaunchRequired }
        await controller.appear()
        XCTAssertEqual(controller.phase, .relaunchRequired)
    }

    func testLinksBecomeNoticesOrInAppBrowserAndClearAtTeardown() async throws {
        let controller = make()
        let mount = await mounted(UUID(), controller)
        let generation = try XCTUnwrap(mount)
        controller.bridge.receive(["op": "link.open", "generation": generation, "url": "https://buy.stripe.com/x"])
        XCTAssertEqual(controller.notice, .linkHeld)
        controller.dismissNotice()
        controller.bridge.receive(["op": "link.open", "generation": generation, "url": "http://localhost:3000"])
        XCTAssertEqual(controller.notice, .previewOnMac)
        controller.bridge.receive(["op": "link.open", "generation": generation, "url": "https://example.com/a"])
        XCTAssertEqual(controller.browserURL, URL(string: "https://example.com/a"))
        controller.accessChanged(access(nil), platform: device)
        XCTAssertNil(controller.browserURL)
        XCTAssertNil(controller.notice)
    }
}
