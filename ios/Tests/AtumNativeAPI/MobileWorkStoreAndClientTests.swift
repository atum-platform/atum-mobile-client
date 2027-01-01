import Foundation
import Observation
import XCTest
@testable import AtumNativeAPI

@MainActor
private final class ScriptedWorkPlatform: MobileWorkPlatformAPI {
    var response: MobileWorkNativeMeResponse?
    var beforeReply: (@MainActor (NativeDispatchGate) -> Void)?
    var calls = 0

    func meWithWorkCapabilities(for account: OIDCRestoredAccount?,
                                dispatchGate: @escaping NativeDispatchGate) async throws -> MobileWorkNativeMeResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        calls += 1
        beforeReply?(dispatchGate)
        guard let response else { throw URLError(.notConnectedToInternet) }
        return response
    }
}

@available(macOS 14.0, *)
@MainActor
final class MobileWorkStoreAndClientTests: XCTestCase {
    override func tearDown() {
        StubURLProtocol.state.reset()
        super.tearDown()
    }
    private let hostID = try! NativeID("11111111-1111-4111-8111-111111111111")
    private let ownerID = try! NativeID("22222222-2222-4222-8222-222222222222")

    private var account: OIDCRestoredAccount {
        .init(issuer: "https://auth.atum.test/", subject: "sub1", principal: ownerID)
    }

    func testMeCapabilityHeaderReconciliationAndPreDispatchGate() async throws {
        StubURLProtocol.state.install { req in
            let url = try XCTUnwrap(req.url)
            XCTAssertEqual(url.path, "/api/matrix/v1/me")
            XCTAssertNil(req.value(forHTTPHeaderField: "x-atum-work-phone-contract"))
            XCTAssertEqual(req.value(forHTTPHeaderField: "x-atum-capabilities"), "1")
            let body = Data("""
                {"issuer":"https://auth.atum.test/","subject":"sub1","principal":"22222222-2222-4222-8222-222222222222","betaFeatures":true,"capabilities":{"revision":"rev-1","account":{"work_relay":{"contract":"atum.work-phone/1","entitled":true}},"companies":{}}}
                """.utf8)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!, body)
        }
        let client = NativeDomainClient(testAuthorization: { _ in "synthetic" },
                                        protocolClasses: [StubURLProtocol.self])
        let me = try await client.meWithWorkCapabilities(for: account)
        XCTAssertEqual(me.capabilities?.account.workRelay?.entitled, true)
        do {
            _ = try await client.meWithWorkCapabilities(for: account, dispatchGate: { false })
            XCTFail("A revoked generation dispatched")
        } catch is NativeDispatchBlocked {}
        XCTAssertEqual(StubURLProtocol.state.requests.count, 1)
        let other = OIDCRestoredAccount(issuer: account.issuer, subject: account.subject, principal: hostID)
        do {
            _ = try await client.meWithWorkCapabilities(for: other)
            XCTFail("Expected reconciliation to reject the wrong principal")
        } catch OIDCFailure.subjectMismatch {}
    }

    private func workMe(beta: Bool = true, entitled: Bool = true, principal: NativeID? = nil) -> MobileWorkNativeMeResponse {
        MobileWorkNativeMeResponse(issuer: "https://auth.atum.test/", subject: "sub1",
                                   principal: principal ?? ownerID, betaFeatures: beta,
                                   capabilities: .init(revision: "r1", account: .init(workRelay: .init(entitled: entitled))))
    }

    func testOnlyBoundDenialsCanClearTheGraft() async {
        let store = MobileWorkStore()
        let platform = ScriptedWorkPlatform()
        let unknown = MobileWorkNativeMeResponse(issuer: account.issuer, subject: account.subject,
                                                 principal: ownerID, betaFeatures: true, capabilities: nil)
        let foreign = MobileWorkNativeMeResponse(issuer: account.issuer, subject: "other",
                                                 principal: ownerID, betaFeatures: false, capabilities: nil)
        var denials = 0
        for response in [nil, unknown, foreign, workMe(principal: hostID), workMe(entitled: false, principal: hostID)] {
            platform.response = response
            store.bind(accountID: "a", account: account, platform: platform) { denials += 1 }
            await store.probe?.value
            XCTAssertNil(store.capabilities)
            XCTAssertEqual(denials, 0)
        }
        for response in [workMe(beta: false), workMe(entitled: false)] {
            platform.response = response
            store.bind(accountID: "a", account: account, platform: platform) { denials += 1 }
            await store.probe?.value
            XCTAssertNil(store.capabilities)
        }
        XCTAssertEqual(denials, 2)
        platform.beforeReply = { gate in
            store.reset()
            XCTAssertFalse(gate())
        }
        store.bind(accountID: "a", account: account, platform: platform) { denials += 1 }
        await store.probe?.value
        XCTAssertEqual(denials, 2)
        XCTAssertNil(store.accountID)
    }

    func testRepeatedCallbacksShareOneReadUntilResetOrClientReplacement() async {
        let store = MobileWorkStore()
        let platform = ScriptedWorkPlatform()
        platform.response = workMe()
        let observed = LockBox(false)
        withObservationTracking {
            _ = store.capabilities?.account.workRelay
        } onChange: { observed.set(true) }
        for _ in 0..<3 {
            store.bind(accountID: "a", account: account, platform: platform) { XCTFail() }
        }
        await store.probe?.value
        XCTAssertTrue(observed.get())
        XCTAssertEqual(store.capabilities?.account.workRelay?.entitled, true)
        let generation = store.accountGeneration
        store.bind(accountID: "a", account: account, platform: platform) { XCTFail() }
        XCTAssertNil(store.probe)
        XCTAssertEqual(platform.calls, 1)
        XCTAssertEqual(generation, store.accountGeneration)

        let next = ScriptedWorkPlatform()
        next.response = workMe()
        store.bind(accountID: "a", account: account, platform: next) { XCTFail() }
        XCTAssertNil(store.capabilities)
        XCTAssertNotEqual(generation, store.accountGeneration)
        await store.probe?.value
        XCTAssertEqual(next.calls, 1)
        XCTAssertNotNil(store.capabilities)
        store.reset()
        XCTAssertNil(store.capabilities)
    }

    func testOfflineAndAccountChangeFenceLateWorkEntitlement() async {
        let platform = ScriptedWorkPlatform()
        let store = MobileWorkStore()
        platform.response = workMe()
        platform.beforeReply = { gate in
            store.reset()
            XCTAssertFalse(gate())
        }
        store.bind(accountID: "a", account: account, platform: platform) { XCTFail() }
        await store.probe?.value
        XCTAssertNil(store.accountID)
        XCTAssertNil(store.capabilities)

        let next = ScriptedWorkPlatform()
        let other = OIDCRestoredAccount(issuer: account.issuer, subject: account.subject, principal: hostID)
        platform.beforeReply = { gate in
            store.bind(accountID: "b", account: other, platform: next) { XCTFail() }
            XCTAssertFalse(gate())
        }
        store.bind(accountID: "a", account: account, platform: platform) { XCTFail() }
        await store.probe?.value
        await store.probe?.value
        XCTAssertEqual(store.accountID, "b")
        XCTAssertNil(store.capabilities)
    }

    func testOwnerScopedPersistentWipeSurvivesRestartAndLeavesOthersAlone() async throws {
        let suite = "test.mobile-work.wipe.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let wipes = MobileWorkPendingWipeStore(defaults: defaults)
        let store = MobileWorkStore(pendingWipeStore: wipes)
        let platform = ScriptedWorkPlatform()
        platform.response = workMe()
        store.bind(accountID: "active", account: account, platform: platform) { XCTFail() }
        await store.probe?.value
        let calls = LockBox(0)
        let failing = InspectingKeyVault { _ in calls.modify { $0 += 1 }; return false }
        XCTAssertFalse(store.wipeForAccountDeletion(owner: "previous", vault: failing))
        XCTAssertEqual(calls.get(), 2)
        XCTAssertEqual(store.accountID, "active")
        XCTAssertNotNil(store.capabilities)
        let marker = wipes.storageKey(for: "previous")
        XCTAssertTrue(marker.hasPrefix("atum.mobile-work.pending-key-wipe.v1."))
        XCTAssertFalse(marker.contains("previous"))
        XCTAssertTrue(defaults.bool(forKey: marker))
        let restarted = MobileWorkStore(pendingWipeStore: .init(defaults: defaults))
        XCTAssertTrue(restarted.isKeyWipePending(for: "previous"))
        XCTAssertTrue(restarted.retryPendingKeyWipe(owner: "other", vault: failing))
        XCTAssertEqual(calls.get(), 2)
        let eventually = InspectingKeyVault { _ in calls.modify { $0 += 1 }; return calls.get() == 4 }
        XCTAssertTrue(restarted.retryPendingKeyWipe(owner: "previous", vault: eventually))
        XCTAssertFalse(restarted.isKeyWipePending(for: "previous"))
        XCTAssertTrue(store.wipeForAccountDeletion(owner: "active", vault: InspectingKeyVault { _ in true }))
        XCTAssertNil(store.accountID)
        XCTAssertNil(store.capabilities)
    }

    func testWipeForAccountDeletionPersistsPendingMarkerBeforeFirstVaultAttempt() throws {
        let suiteName = "atum.mobile-work.r2-p2-wipe.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let wipeStore = MobileWorkPendingWipeStore(defaults: defaults)
        let store = MobileWorkStore(pendingWipeStore: wipeStore)

        let sawPendingDuringAttempt = LockBox<Bool>(false)
        let vault = InspectingKeyVault { owner in
            sawPendingDuringAttempt.set(wipeStore.isWipePending(for: owner))
            return true
        }
        XCTAssertTrue(store.wipeForAccountDeletion(owner: ownerID.rawValue, vault: vault))
        XCTAssertTrue(sawPendingDuringAttempt.get(), "Owner digest must be persisted before first wipe attempt")
        XCTAssertFalse(store.isKeyWipePending(for: ownerID.rawValue))
    }
}

private final class LockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
    func modify(_ body: (inout Value) -> Void) { lock.withLock { body(&value) } }
}

private final class InspectingKeyVault: PhoneApprovalKeyVault, @unchecked Sendable {
    private let onWipe: @Sendable (String) -> Bool
    init(onWipe: @escaping @Sendable (String) -> Bool) { self.onWipe = onWipe }
    func store(for namespace: PhoneKeyNamespace) -> PhoneApprovalKeyStore { fatalError("No signing key needed") }
    func keysExist(for namespace: PhoneKeyNamespace) -> Bool { true }
    func wipe(owner: String) -> Bool { onWipe(owner) }
}
