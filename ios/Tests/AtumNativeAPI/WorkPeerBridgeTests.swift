import Foundation
import XCTest
@testable import AtumNativeAPI

private typealias Bridge = WorkPeerBridge
private let mas = "SYNTH_MAS_BEARER_TEST_SECRET"
private let jwt = "SYNTH_ASSERTION_JWT_TEST_SECRET"
private let header = "SYNTH_HEADER_TEST_SECRET"
private let raw = "SYNTH_RAW_ERROR_TEST_SECRET"
private let bootstrap = "SYNTH_BOOTSTRAP_TEST_SECRET"
private let origin = "https://mac.atumplatform.com"
private let start: Int64 = 1_797_775_000_000

private func clean(_ text: String, allowBootstrap: Bool = false) {
    for secret in [mas, jwt, header, raw] + (allowBootstrap ? [] : [bootstrap]) {
        XCTAssertFalse(text.contains(secret), "Secret in outbound message or diagnostic")
    }
}

private func json<T: Encodable>(_ object: T, allowBootstrap: Bool = false) throws -> [String: Any] {
    clean(String(describing: object))
    clean(String(reflecting: object))
    let data = try JSONEncoder().encode(object)
    clean(String(decoding: data, as: UTF8.self), allowBootstrap: allowBootstrap)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func host(
    _ device: String = "mac", env: String? = "env", endpoint: String? = origin,
    enrollment: Int64 = 1, route: Int64? = 2, expiry: Int64? = start + 86_400_000,
    state: WorkMobileSyncLivenessState = .online
) -> WorkMobileSyncHost {
    .init(deviceServiceId: device, displayName: "  " + String(repeating: "M", count: 260) + " ",
          enrollmentEpoch: enrollment, livenessState: state, lastSeenAt: raw, reachable: state == .online,
          endpoint: endpoint, environmentId: env, routeEpoch: route, expiresAtMs: expiry)
}

private func assertion(
    _ device: String = "mac", env: String = "env", endpoint: String = origin,
    enrollment: Int64 = 1, route: Int64 = 2, expiry: Int64 = start / 1000 + 86_400
) -> WorkMobileSyncAssertionResponse {
    .init(assertion: jwt, expiresAt: expiry, endpoint: endpoint, environmentId: env,
          targetDeviceServiceId: device, targetEnrollmentEpoch: enrollment, targetRouteEpoch: route)
}

@MainActor
private final class Fixture: WorkMobileSyncPlatformAPI, WorkMobileSyncTunnelAPI {
    let owner = UUID()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("work-peer-test-\(UUID().uuidString)")
    lazy var policyStore = WorkGraftFileMarkerStore(directory: directory)
    var time = start
    var hosts = [host()]
    var minted = assertion()
    var returnedEnvironment = "env"
    var verdict: Bridge.Probe? = .expired(event: 1)
    var reads = 0
    var mints = 0
    var exchanges = 0
    var delays: [Double] = []
    var snapshots: [Bridge.Snapshot] = []
    var hostError: Error?
    var mintError: Error?
    var tunnelError: Error?
    var beforeReturn: ((Bridge.Failure.Source, NativeDispatchGate) async -> Void)?

    func bridge(tunnel: (any WorkMobileSyncTunnelAPI)? = nil, jitter: Double = 1) -> Bridge {
        Bridge(generation: 7, owner: owner, platform: self, tunnel: tunnel ?? self, policyStore: policyStore,
               nowMs: { self.time }, sleep: { delay in await self.record(delay) },
               jitter: { jitter }, onSnapshot: { self.snapshots.append($0) })
    }

    private func record(_ delay: Double) { delays.append(delay) }

    func fetchWorkMobileSyncHosts(dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncHostsResponse {
        XCTAssertTrue(dispatchGate())
        reads += 1
        await beforeReturn?(.hosts, dispatchGate)
        if let hostError { throw hostError }
        return .init(revision: "001:opaque", hosts: hosts)
    }

    func mintWorkMobileSyncAssertion(targetDeviceServiceId: String,
                                    dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncAssertionResponse {
        XCTAssertTrue(dispatchGate())
        mints += 1
        await beforeReturn?(.assertion, dispatchGate)
        if let mintError { throw mintError }
        return minted
    }

    func exchangeDesktopPeer(originURL: URL, assertion: String,
                             dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncExchangeResponse {
        XCTAssertTrue(dispatchGate())
        XCTAssertEqual(assertion, jwt)
        XCTAssertEqual(originURL.absoluteString, minted.endpoint)
        exchanges += 1
        await beforeReturn?(.tunnel, dispatchGate)
        if let tunnelError { throw tunnelError }
        return .init(bootstrapToken: bootstrap, environmentId: returnedEnvironment, expiresAtMs: time + 120_000)
    }

    func establishBrowserSession(originURL: URL, bootstrapToken: String,
                                 dispatchGate: @escaping NativeDispatchGate) async throws -> WorkMobileSyncCookies {
        XCTFail("Browser session must never be established")
        throw WorkMobileSyncError.invalidResponse
    }

    func finish() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let policyFile = directory.appendingPathComponent("peer-policy.json")
        if let data = try? Data(contentsOf: policyFile) {
            clean(String(decoding: data, as: UTF8.self))
        }
        for snapshot in snapshots { _ = try json(snapshot) }
    }
}

@MainActor
@discardableResult
private func issue(_ bridge: Bridge, _ reason: Bridge.Reason = .firstPair,
                   probe: Bridge.Probe? = nil, tap: Bool = false) async throws -> Bridge.Issued {
    try await bridge.issueCredential(generation: 7, deviceServiceId: "mac", environmentId: "env",
                                     reason: reason, probeOutcome: probe, nativeReconnectTap: tap)
}

@MainActor
private func expect<T: Sendable>(
    _ code: Bridge.Code, source: Bridge.Failure.Source? = nil,
    platform: WorkMobileSyncServerErrorCode? = nil, _ work: @MainActor () async throws -> T
) async throws {
    do {
        _ = try await work()
        XCTFail("Expected \(code)")
    } catch let failure as Bridge.Failure {
        XCTAssertEqual(failure.code, code)
        if let source { XCTAssertEqual(failure.source, source) }
        XCTAssertEqual(failure.platformCode, platform)
        let payload = try json(failure)
        XCTAssertEqual(Set(payload.keys), ["ok", "code"])
        XCTAssertEqual(payload["ok"] as? Bool, false)
        XCTAssertEqual(payload["code"] as? String, code.rawValue)
        clean(failure.localizedDescription)
    }
}

final class WorkPeerBridgeTests: XCTestCase {
    @MainActor func testDiscoveryClosedSchemaNullsSafeIntegersAndLazyIssue() async throws {
        let f = Fixture()
        let unsafe: Int64 = 9_007_199_254_740_992
        f.hosts += [host("unknown", env: nil, endpoint: origin + "?secret=" + jwt, route: nil, expiry: nil),
                    host("unsafe", enrollment: unsafe), host("unsafe", route: unsafe), host("unsafe", expiry: unsafe)]
        let b = f.bridge()
        let snapshot = try await b.refreshHosts(reason: .discovery)
        let object = try json(snapshot)
        XCTAssertEqual(Set(object.keys), ["contract", "generation", "seq", "revision", "observedAtMs", "peers"])
        XCTAssertEqual(snapshot.contract, "atum.work.peers/1")
        XCTAssertEqual(snapshot.revision, "001:opaque")
        XCTAssertEqual(snapshot.generation, 7)
        XCTAssertEqual(snapshot.observedAtMs, start)
        XCTAssertEqual(snapshot.seq, 1)
        let rows = try XCTUnwrap(object["peers"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(Set(rows[0].keys), ["deviceServiceId", "displayName", "livenessState", "reachable", "status",
                                           "reconnectRequired", "environmentId", "httpBaseUrl", "wsBaseUrl",
                                           "enrollmentEpoch", "routeEpoch", "routeExpiresAtMs"])
        XCTAssertEqual(snapshot.peers[0].reconnectRequired, false)
        XCTAssertEqual(snapshot.peers[0].displayName, String(repeating: "M", count: 256))
        XCTAssertEqual(snapshot.peers[0].wsBaseUrl, "wss://mac.atumplatform.com")
        XCTAssertEqual(snapshot.peers[1].status, .unavailable)
        for key in ["httpBaseUrl", "wsBaseUrl", "environmentId", "routeEpoch", "routeExpiresAtMs"] {
            XCTAssertTrue(rows[1][key] is NSNull)
        }
        XCTAssertEqual(f.mints + f.exchanges, 0)
        let result = try await issue(b)
        let reply = try json(result, allowBootstrap: true)
        XCTAssertEqual(Set(reply.keys), ["ok", "credential"])
        let credential = try XCTUnwrap(reply["credential"] as? [String: Any])
        XCTAssertEqual(Set(credential.keys), ["bootstrapToken", "expiresAtMs", "environmentId", "httpBaseUrl",
                                             "deviceServiceId", "enrollmentEpoch", "routeEpoch"])
        XCTAssertEqual(credential["bootstrapToken"] as? String, bootstrap)
        clean(String(reflecting: result.credential))
        XCTAssertEqual(f.mints, 1)
        XCTAssertEqual(f.exchanges, 1)
        try f.finish()
    }

    @MainActor func testRejectsUntrustedOrStaleIdentityBeforeExchange() async throws {
        let f = Fixture()
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        for invalid in [assertion("wrong"), assertion(env: "wrong"), assertion(enrollment: 4),
                        assertion(endpoint: origin + "?token=" + header), assertion(expiry: start / 1000),
                        assertion(route: 4), assertion(endpoint: "https://other.atumplatform.com")] {
            f.minted = invalid
            try await expect(.unavailable) { try await issue(b) }
        }
        XCTAssertEqual(f.reads, 3)
        XCTAssertEqual(f.exchanges, 0)
        f.minted = assertion()
        f.returnedEnvironment = raw
        try await expect(.unavailable) { try await issue(b) }
        XCTAssertEqual(f.exchanges, 1)
        try f.finish()
    }

    @MainActor func testRouteRotationRefreshesOnceAndRevalidates() async throws {
        let f = Fixture()
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        let next = "https://other.atumplatform.com"
        f.hosts = [host(endpoint: next, route: 3)]
        f.minted = assertion(endpoint: next, route: 3)
        let result = try await issue(b)
        XCTAssertEqual(result.credential.httpBaseUrl, next)
        XCTAssertEqual(f.snapshots.map(\.seq), [1, 2])
        XCTAssertEqual(f.exchanges, 1)
        try f.finish()
    }

    @MainActor func testOfflineAndAmbiguousRegistryNeverMint() async throws {
        let f = Fixture()
        let b = f.bridge()
        for state in [WorkMobileSyncLivenessState.sleeping, .offline] {
            f.hosts = [host(state: state)]
            try await b.refreshHosts(reason: .discovery)
            try await expect(.offline) { try await issue(b) }
        }
        for rows in [[host(), host("other")], [host(env: "other")], [host(expiry: start)], []] {
            f.hosts = rows
            try await b.refreshHosts(reason: .discovery)
            try await expect(.unavailable) { try await issue(b) }
        }
        XCTAssertEqual(f.mints, 0)
        try f.finish()
    }

    @MainActor func testOfflineRevocationAfterExpiryAndAmbiguitySurviveReload() async throws {
        for verdict in [Bridge.Probe.revoked, .ambiguous] {
            let f = Fixture()
            var b = f.bridge()
            try await b.refreshHosts(reason: .discovery)
            try await issue(b)
            f.time += 3_601_000
            try await expect(.budgetExhausted, source: .probe) {
                try await issue(b, .renewalRejected, probe: verdict)
            }
            XCTAssertEqual(b.snapshot?.peers.first?.reconnectRequired, true)
            b.invalidate()
            b = f.bridge()
            let reloaded = try await b.refreshHosts(reason: .discovery)
            XCTAssertEqual(reloaded.peers.first?.reconnectRequired, true)
            for reason in [Bridge.Reason.expired, .firstPair, .credentialUnusable, .renewalRejected, .userReconnect] {
                try await expect(.budgetExhausted) { try await issue(b, reason, probe: .expired(event: 2)) }
            }
            XCTAssertEqual(f.exchanges, 1)
            try await issue(b, .userReconnect, tap: true)
            XCTAssertEqual(b.snapshot?.peers.first?.reconnectRequired, false)
            try await expect(.budgetExhausted) { try await issue(b, .userReconnect) }
            try await issue(b, .expired, probe: .expired(event: 2))
            XCTAssertEqual(f.exchanges, 3)
            try f.finish()
        }
    }

    @MainActor func testExplicitRevocationWithoutIssuanceAndFailedTapStayBlocked() async throws {
        let f = Fixture()
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        try b.requireReconnect(generation: 7, deviceServiceId: "mac", environmentId: "env")
        XCTAssertEqual(b.snapshot?.peers.first?.reconnectRequired, true)
        f.mintError = NSError(domain: raw, code: 1, userInfo: [NSLocalizedDescriptionKey: raw])
        try await expect(.unavailable, source: .assertion) { try await issue(b, .userReconnect, tap: true) }
        try await expect(.budgetExhausted) { try await issue(b) }
        XCTAssertEqual(f.exchanges, 0)
        f.mintError = nil
        try await issue(b, .userReconnect, tap: true)
        XCTAssertEqual(f.exchanges, 1)
        XCTAssertEqual(b.snapshot?.peers.first?.reconnectRequired, false)
        // saved.reconnectRequired is now cleared so subsequent automatic renewal works.
        try await issue(b, .expired, probe: .expired(event: 2))
        XCTAssertEqual(f.exchanges, 2)
        try f.finish()
    }

    @MainActor func testOnePerEventThreePerRollingHourAcrossReload() async throws {
        let f = Fixture()
        var b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        try await issue(b, .expired, probe: .expired(event: 1))
        try await expect(.budgetExhausted) { try await issue(b, .renewalRejected, probe: .expired(event: 1)) }
        f.time += 20_000
        try await issue(b, .renewalRejected, probe: .expired(event: 2))
        try await issue(b, .credentialUnusable, probe: .credentialUnusable(event: 3))
        b.invalidate()
        b = f.bridge()
        try await b.refreshHosts(reason: .foreground)
        f.time = start + 3_599_999
        try await expect(.budgetExhausted) { try await issue(b, .expired, probe: .expired(event: 4)) }
        XCTAssertEqual(f.mints, 3)
        f.time += 1
        try await issue(b, .expired, probe: .expired(event: 4))
        try await expect(.budgetExhausted) { try await issue(b, .expired, probe: .expired(event: 5)) }
        XCTAssertEqual(f.exchanges, 4)
        try f.finish()
    }

    @MainActor func testTunnel429CooldownAndBudgetArePerDevice() async throws {
        let f = Fixture()
        f.hosts.append(host("other", env: "other"))
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        f.tunnelError = WorkMobileSyncError.server(.rateLimited)
        try await expect(.rateLimited, source: .tunnel) { try await issue(b, .expired, probe: .expired(event: 1)) }
        f.tunnelError = nil
        f.time += 59_999
        try await expect(.rateLimited) { try await issue(b, .expired, probe: .expired(event: 2)) }
        f.minted = assertion("other", env: "other")
        f.returnedEnvironment = "other"
        _ = try await b.issueCredential(generation: 7, deviceServiceId: "other", environmentId: "other",
                                        reason: .expired, probeOutcome: .expired(event: 2))
        f.minted = assertion()
        f.returnedEnvironment = "env"
        f.time += 1
        try await expect(.budgetExhausted) { try await issue(b, .firstPair) }
        try await issue(b, .expired, probe: .expired(event: 2))
        XCTAssertEqual(f.exchanges, 3)
        try f.finish()
    }

    @MainActor func testFirstPairTransientTunnelFailureDoesNotSelfLockAutoPair() async throws {
        for transientError in [WorkMobileSyncError.transportUnavailable,
                               WorkMobileSyncError.server(.unavailable),
                               URLError(.timedOut) as Error] {
            let f = Fixture()
            let b = f.bridge()
            try await b.refreshHosts(reason: .discovery)
            let refreshed = AsyncStream<Void>.makeStream()
            f.beforeReturn = { hop, _ in if hop == .hosts { refreshed.continuation.finish() } }
            f.tunnelError = transientError
            try await expect(.unreachable, source: .tunnel) { try await issue(b, .firstPair) }
            XCTAssertEqual(f.exchanges, 1)
            // Let the immediate transportFailed discovery refresh settle before retrying.
            for await _ in refreshed.stream {}
            f.beforeReturn = nil
            // Retry first_pair after transient failure must succeed automatically (not budget_exhausted!).
            f.tunnelError = nil
            let issued = try await issue(b, .firstPair)
            XCTAssertEqual(issued.credential.bootstrapToken, bootstrap)
            XCTAssertEqual(f.exchanges, 2)
            // Once paired, subsequent first_pair for the same enrollmentEpoch IS blocked.
            try await expect(.budgetExhausted) { try await issue(b, .firstPair) }
            try f.finish()
        }
    }

    @MainActor func testProbeMustProveCorrectCauseAndClockSkewNeverMints() async throws {
        let f = Fixture()
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        for (verdict, code) in [(Bridge.Probe.clockSkew, Bridge.Code.unavailable), (.healthy, .unavailable),
                                (.denied, .denied), (.needsUpdate, .needsUpdate), (.restricted, .restricted),
                                (.credentialUnusable(event: 1), .unavailable)] {
            try await b.refreshHosts(reason: .discovery)
            try await expect(code, source: .probe) { try await issue(b, .expired, probe: verdict) }
            if case .clockSkew = verdict {
                try await expect(.unavailable, source: .probe) { try await issue(b, .expired, probe: verdict) }
            }
            if code == .needsUpdate { XCTAssertEqual(b.snapshot?.peers.first?.status, .needsUpdate) }
            if code == .restricted { XCTAssertEqual(b.snapshot?.peers.first?.status, .restricted) }
        }
        XCTAssertEqual(f.mints, 0)
        try f.finish()
    }

    @MainActor func testPlatformFailuresRetainSourceAndDenialsLatchUntilRefresh() async throws {
        let f = Fixture()
        let b = f.bridge()
        f.hostError = WorkMobileSyncError.server(.unavailable)
        try await expect(.unavailable, source: .hosts, platform: .unavailable) {
            try await b.refreshHosts(reason: .staleRoute)
        }
        f.hostError = nil
        for server in [WorkMobileSyncServerErrorCode.callerDenied, .capabilityOff, .companyHostRestricted,
                       .unauthenticated, .signerUnavailable, .unavailable, .rateLimited] {
            try await b.refreshHosts(reason: .discovery)
            f.mintError = WorkMobileSyncError.server(server)
            let code: Bridge.Code
            switch server {
            case .callerDenied, .capabilityOff: code = .denied
            case .companyHostRestricted: code = .restricted
            case .unauthenticated, .signerUnavailable, .unavailable: code = .unavailable
            case .rateLimited: code = .rateLimited
            default: code = .unavailable
            }
            try await expect(code, source: .assertion, platform: server) { try await issue(b) }
            if server == .companyHostRestricted { XCTAssertEqual(f.snapshots.last?.peers.first?.status, .restricted) }
            if [.denied, .restricted].contains(code) {
                f.mintError = nil
                try await expect(code, source: .assertion, platform: server) { try await issue(b) }
            }
        }
        XCTAssertEqual(f.exchanges, 0)
        try f.finish()
    }

    @MainActor func testTunnelUnauthenticatedPromptsReconnectDoesNotPoisonDenialsAndRecovers() async throws {
        let f = Fixture()
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        f.tunnelError = WorkMobileSyncError.server(.unauthenticated)
        try await expect(.budgetExhausted, source: .tunnel) { try await issue(b, .firstPair) }
        XCTAssertEqual(f.exchanges, 1)
        XCTAssertEqual(b.snapshot?.peers.first?.reconnectRequired, true)
        try await expect(.budgetExhausted) { try await issue(b, .firstPair) }
        // Tunnel 401/403 must never poison denials[]; explicit user reconnect recovers cleanly.
        f.tunnelError = nil
        try await issue(b, .userReconnect, tap: true)
        XCTAssertEqual(f.exchanges, 2)
        // Automatic renewal after reconnect succeeds without needing a snapshot refresh.
        try await issue(b, .expired, probe: .expired(event: 2))
        XCTAssertEqual(f.exchanges, 3)
        try f.finish()
    }

    @MainActor func testUserReconnectClearsCachedPlatformDenialAndRequeriesFresh() async throws {
        for server in [WorkMobileSyncServerErrorCode.capabilityOff, .callerDenied] {
            let f = Fixture()
            let b = f.bridge()
            try await b.refreshHosts(reason: .discovery)
            f.mintError = WorkMobileSyncError.server(server)
            try await expect(.denied, source: .assertion, platform: server) { try await issue(b, .firstPair) }
            // Automatic call remains short-circuited by cached Platform denial.
            let mintsAfterDenial = f.mints
            try await expect(.denied, source: .assertion, platform: server) { try await issue(b, .firstPair) }
            XCTAssertEqual(f.mints, mintsAfterDenial)
            // Explicit user reconnect with native tap clears stale denial and re-queries Platform fresh.
            f.mintError = nil
            try await issue(b, .userReconnect, tap: true)
            XCTAssertEqual(f.mints, mintsAfterDenial + 1)
            XCTAssertEqual(f.exchanges, 1)
            try f.finish()
        }
    }

    @MainActor func testConcurrentFlightMismatchAndRequireReconnectCancelNeverReturnDenied() async throws {
        let f = Fixture()
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        let pause = Pause()
        f.beforeReturn = { source, _ in if source == .assertion { await pause.stop() } }
        let first = Task { try await issue(b, .firstPair) }
        await pause.started()
        // Concurrent request with a different reason must fail retryably (.unavailable), never .denied.
        try await expect(.unavailable) { try await issue(b, .userReconnect, tap: true) }
        // requireReconnect cancelling an in-flight issuance returns .budgetExhausted, never .denied.
        try b.requireReconnect(generation: 7, deviceServiceId: "mac", environmentId: "env")
        try await expect(.budgetExhausted) { try await first.value }
        pause.resume()
        await Task.yield()
        XCTAssertEqual(f.exchanges, 0)
        try f.finish()
    }

    @MainActor func testBoundedBackoffForegroundResetBackgroundAndJitter() async throws {
        let f = Fixture()
        let b = f.bridge()
        f.hostError = WorkMobileSyncError.transportUnavailable
        try await expect(.unavailable, source: .hosts) { try await b.refreshHosts(reason: .transportFailed) }
        // Attempt 0 is immediate (0ms); subsequent retries back off [1, 2, 4, 8, 15]s.
        XCTAssertEqual(f.delays, [1, 2, 4, 8, 15])
        XCTAssertEqual(f.reads, 6)
        b.enterBackground()
        try await expect(.unavailable) { try await b.refreshHosts(reason: .networkRestored) }
        XCTAssertEqual(f.reads, 6)
        f.hostError = nil
        try await b.refreshHosts(reason: .foreground)
        XCTAssertEqual(f.reads, 7)
        XCTAssertEqual(f.delays.count, 5)
        for factor in [0.8, 1.2] {
            let fresh = f.bridge(jitter: factor)
            f.hostError = WorkMobileSyncError.transportUnavailable
            try await expect(.unavailable, source: .hosts) { try await fresh.refreshHosts(reason: .transportFailed) }
            XCTAssertEqual(f.delays.suffix(5), [1, 2, 4, 8, 15].map { $0 * factor })
        }
        XCTAssertEqual(f.exchanges, 0)
        try f.finish()
    }

    @MainActor func testConcurrentCallsShareReadAndMint() async throws {
        let f = Fixture()
        let b = f.bridge()
        for hop in [Bridge.Failure.Source.hosts, .assertion] {
            let pause = Pause()
            f.beforeReturn = { source, _ in if source == hop { await pause.stop() } }
            let run: @MainActor @Sendable () async throws -> String = {
                if hop == .hosts { return try await b.refreshHosts(reason: .discovery).revision }
                return try await issue(b).credential.environmentId
            }
            let first = Task { try await run() }
            await pause.started()
            let joined = AsyncStream<Void>.makeStream()
            let second = Task {
                joined.continuation.finish()
                return try await run()
            }
            for await _ in joined.stream {}
            pause.resume()
            let a = try await first.value
            let c = try await second.value
            XCTAssertEqual(a, c)
        }
        XCTAssertEqual(f.reads, 1)
        XCTAssertEqual(f.mints, 1)
        XCTAssertEqual(f.exchanges, 1)
        try f.finish()
    }

    @MainActor func testCorruptPolicyRecoveryDoesNotUnfenceOtherMacs() async throws {
        let f = Fixture()
        f.hosts.append(host("other", env: "other"))
        try f.policyStore.savePolicies([:])
        try Data("invalid".utf8).write(to: f.directory.appendingPathComponent("peer-policy.json"))
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        try await issue(b, .userReconnect, tap: true)
        b.invalidate()
        let next = try await f.bridge().refreshHosts(reason: .discovery)
        XCTAssertEqual(next.peers.map(\.reconnectRequired), [false, true])
        try f.finish()
    }

    @MainActor func testCancelledWaiterReturnsBeforeSharedReadCompletes() async throws {
        let f = Fixture()
        let b = f.bridge()
        let pause = Pause()
        f.beforeReturn = { _, _ in await pause.stop() }
        let first = Task { try await b.refreshHosts(reason: .discovery) }
        await pause.started()
        let joined = AsyncStream<Void>.makeStream()
        let second = Task {
            joined.continuation.finish()
            return try await b.refreshHosts(reason: .discovery)
        }
        for await _ in joined.stream {}
        first.cancel()
        try await expect(.unavailable) { try await first.value }
        pause.resume()
        _ = try await second.value
        XCTAssertEqual(f.reads, 1)
        try f.finish()
    }

    @MainActor func testOtherMacRevocationAndTransportRefreshKeepUnchangedExchange() async throws {
        let f = Fixture()
        f.hosts.append(host("other", env: "other"))
        let b = f.bridge()
        try await b.refreshHosts(reason: .discovery)
        let pause = Pause()
        f.beforeReturn = { hop, _ in if hop == .tunnel { await pause.stop() } }
        let request = Task { try await issue(b) }
        await pause.started()
        try b.requireReconnect(generation: 7, deviceServiceId: "other", environmentId: "other")
        try await b.refreshHosts(reason: .transportFailed)
        pause.resume()
        let issued = try await request.value
        XCTAssertEqual(issued.credential.environmentId, "env")
        XCTAssertEqual(f.exchanges, 1)
        try f.finish()
    }

    @MainActor func testGenerationBumpImmediatelyReleasesEveryHopAndFencesLateResponses() async throws {
        for hop in [Bridge.Failure.Source.hosts, .assertion, .tunnel] {
            let f = Fixture()
            let b = f.bridge()
            try await expect(.staleGeneration) {
                try await b.issueCredential(generation: 6, deviceServiceId: "mac", environmentId: "env", reason: .firstPair)
            }
            let pause = Pause()
            f.beforeReturn = { source, gate in
                if source == hop {
                    await pause.stop()
                    XCTAssertFalse(gate())
                }
            }
            let request = Task {
                try await b.refreshHosts(reason: .discovery)
                return try await issue(b)
            }
            await pause.started()
            b.invalidate()
            try await expect(.staleGeneration) { try await request.value }
            pause.resume()
            await Task.yield()
            XCTAssertNil(b.snapshot)
            XCTAssertEqual(f.exchanges, hop == .tunnel ? 1 : 0)
            try f.finish()
        }
    }

    @MainActor func testNewSnapshotSupersedesMintAndCancelledCallerGetsNoSecrets() async throws {
        for cancel in [false, true] {
            let f = Fixture()
            let b = f.bridge()
            try await b.refreshHosts(reason: .discovery)
            let pause = Pause()
            f.beforeReturn = { source, _ in if source == .assertion { await pause.stop() } }
            let request = Task { try await issue(b) }
            await pause.started()
            if cancel {
                request.cancel()
                try await expect(.unavailable) { try await request.value }
                pause.resume()
            } else {
                try await b.refreshHosts(reason: .networkRestored)
                pause.resume()
                try await expect(.unavailable) { try await request.value }
            }
            await Task.yield()
            XCTAssertEqual(f.exchanges, 0)
            try f.finish()
        }
    }

    @MainActor func testActualTunnelStatusAndNetworkFailuresScheduleDiscoveryOnly() async throws {
        for failure in ["502", "503", "522", "524", "530", "500", "timeout", "connect"] {
            let f = Fixture()
            let url = "https://mac-\(failure).atumplatform.com"
            f.minted = assertion(endpoint: url)
            f.hosts = [host(endpoint: url)]
            let b = f.bridge(tunnel: WorkMobileSyncClient(protocolClasses: [PeerHTTP.self]))
            try await b.refreshHosts(reason: .discovery)
            let refreshed = AsyncStream<Void>.makeStream()
            f.beforeReturn = { hop, _ in if hop == .hosts { refreshed.continuation.finish() } }
            try await expect(.unreachable, source: .tunnel) { try await issue(b) }
            for await _ in refreshed.stream {}
            XCTAssertEqual(f.reads, 2)
            XCTAssertEqual(f.delays, [], "transportFailed attempt 0 is immediate (0ms)")
            XCTAssertEqual(f.mints, 1)
            try f.finish()
        }
    }

    @MainActor func testRealClientBoundaryKeepsBearerHeadersAssertionAndErrorBodiesNative() async throws {
        let f = Fixture()
        let platform = NativeDomainClient(testAuthorization: { _ in mas }, protocolClasses: [PeerHTTP.self])
        let b = Bridge(generation: 7, owner: f.owner, platform: platform,
                       tunnel: WorkMobileSyncClient(protocolClasses: [PeerHTTP.self]), policyStore: f.policyStore,
                       nowMs: { start })
        let snapshot = try await b.refreshHosts(reason: .discovery)
        _ = try json(snapshot)
        let result = try await issue(b)
        _ = try json(result, allowBootstrap: true)
        for code in Bridge.Code.allCases {
            _ = try json(Bridge.Failure(code))
        }
        try f.finish()
    }
}

@MainActor
private final class Pause {
    private let signal = AsyncStream<Void>.makeStream()
    private var pending: CheckedContinuation<Void, Never>?

    func stop() async {
        await withCheckedContinuation {
            pending = $0
            signal.continuation.finish()
        }
    }

    func started() async { for await _ in signal.stream {} }
    func resume() { pending?.resume(); pending = nil }
}

/// Exercise the shipped status/transport mappings with no network access.
private final class PeerHTTP: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        var copy = request
        copy.setValue(header, forHTTPHeaderField: "X-Test")
        return copy
    }

    override func startLoading() {
        let url = request.url!
        var status = 200
        let data: Data
        if url.host == "api.atumplatform.com" {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + mas)
            if url.path.hasSuffix("/hosts") {
                XCTAssertEqual(request.httpMethod, "GET")
                data = try! JSONEncoder().encode(WorkMobileSyncHostsResponse(revision: "rev", hosts: [host()]))
            } else {
                XCTAssertTrue(url.path.hasSuffix("/assertion"))
                XCTAssertEqual(request.httpMethod, "POST")
                data = try! JSONEncoder().encode(assertion())
            }
        } else {
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(url.path, "/api/atum/desktop-peer/exchange")
            XCTAssertEqual(request.httpMethod, "POST")
            let label = url.host!.split(separator: ".")[0].split(separator: "-").last!
            if label == "timeout" || label == "connect" {
                let code: URLError.Code = label == "timeout" ? .timedOut : .cannotConnectToHost
                client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: [NSLocalizedDescriptionKey: raw]))
                return
            } else if let http = Int(label) {
                status = http
                data = Data(raw.utf8)
            } else {
                data = try! JSONEncoder().encode(WorkMobileSyncExchangeResponse(
                    bootstrapToken: bootstrap, environmentId: "env", expiresAtMs: start + 120_000
                ))
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json", "X-Test": header])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
