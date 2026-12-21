import AtumNativeAPI
import Foundation
import XCTest

@MainActor
final class LiveModelBootstrapWarmTTLTests: XCTestCase {
    private func makeEmptyAccount() -> PhoneSubscriptionAccount {
        PhoneSubscriptionAccount(
            chatGPT: nil,
            openCodeGo: nil,
            accountConnections: AccountConnections(connections: [])
        )
    }

    func testWarmAccountHonorsAccountWarmTTLForceInvalidationAndAccountSwitch() async throws {
        let suite = "LiveModelBootstrapWarmTTL.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var clock = ContinuousClock.now
        var fetchCalls = 0
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            accountWarmTTL: .seconds(60),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )
        let transport = ModelBootstrapTransport(
            readOffer: { _ in .unavailable },
            readDestination: { _ in .unavailable },
            readWorkSelection: { _, _ in WorkModelSelectionSnapshot(revision: 1, selection: nil) },
            readWorkEligibility: { _, _ in WorkPlanEligibilitySnapshot(plans: []) },
            readWorkMachines: { _, _ in [] },
            writeWorkSelection: { _, _, _, _ in .conflict },
            readAccount: {
                PhoneSubscriptionAccountReads(chatGPT: { nil }, openCodeGo: { nil }, accountConnections: { nil })
            },
            fetchBootstrap: { _, _, revision, _, _ in
                fetchCalls += 1
                if fetchCalls == 5 { XCTAssertNil(revision) }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [],
                    account: self.makeEmptyAccount(),
                    planMachines: [.codex: [], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                    snapshotRevision: Int64(fetchCalls)
                ))
            }
        )

        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // First warm populates account and every plan.
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 1)
        XCTAssertTrue(store.isAccountWarmFresh())

        // Foreground return at 45s (> 30s agent ttl, < 60s accountWarmTTL) does ZERO network work.
        clock = clock.advanced(by: .seconds(45))
        XCTAssertFalse(store.isAccountFresh())
        XCTAssertTrue(store.isAccountWarmFresh())
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 1, "warmAccount within accountWarmTTL must do zero network work")

        // Explicit `force: true` bypasses TTL immediately.
        await store.warmAccount(force: true)
        XCTAssertEqual(fetchCalls, 2)

        // `invalidateAccount()` clears warm TTL immediately.
        store.invalidateAccount()
        XCTAssertFalse(store.isAccountWarmFresh())
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 3)

        // After 61s (> 60s accountWarmTTL), warmAccount refreshes cleanly.
        clock = clock.advanced(by: .seconds(61))
        XCTAssertFalse(store.isAccountWarmFresh())
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 4)

        // A transient outage must bypass both the TTL and the old batch validator.
        store.applyBootstrap(.init(agents: [], account: makeEmptyAccount(),
                                   planMachineStates: [.antigravity: .unavailable]))
        XCTAssertFalse(store.isAccountWarmFresh())
        await store.recoverOnReconnect(warmAccountIfCold: false)
        XCTAssertEqual(fetchCalls, 5)
        XCTAssertTrue(store.isAccountWarmFresh())
        store.revokeWorkAccess()
        XCTAssertFalse(store.isAccountWarmFresh())
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 6)

        // Sign-out reset + account switch starts cold and warms fresh for the new account.
        store.reset(clearDurableCache: true, accountID: "@alice:atum.test")
        XCTAssertFalse(store.isAccountWarmFresh())
        store.bind(accountID: "@bob:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        XCTAssertFalse(store.isAccountWarmFresh())
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 7)
    }

    func testRecoverOnReconnectWithWarmAccountIfColdFalseDoesNotEagerlyWarmColdAccount() async throws {
        let suite = "LiveModelBootstrapWarmTTL.Reconnect.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var fetchCalls = 0
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            accountWarmTTL: .seconds(60),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: .disabled
        )
        let transport = ModelBootstrapTransport(
            readOffer: { _ in .unavailable },
            readDestination: { _ in .unavailable },
            readWorkSelection: { _, _ in WorkModelSelectionSnapshot(revision: 1, selection: nil) },
            readWorkEligibility: { _, _ in WorkPlanEligibilitySnapshot(plans: []) },
            readWorkMachines: { _, _ in [] },
            writeWorkSelection: { _, _, _, _ in .conflict },
            readAccount: {
                PhoneSubscriptionAccountReads(chatGPT: { nil }, openCodeGo: { nil }, accountConnections: { nil })
            },
            fetchBootstrap: { [weak store] _, _, _, _, _ in
                fetchCalls += 1
                if fetchCalls == 1 { store?.cancelAccountWarm() }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [],
                    account: self.makeEmptyAccount(),
                    planMachines: [.codex: [], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                    snapshotRevision: 1
                ))
            }
        )

        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // Foreground return before Tier 1 ran must not trigger an eager cold warmAccount.
        await store.recoverOnReconnect(activeAgentPrincipals: [], warmAccountIfCold: false)
        XCTAssertEqual(fetchCalls, 0)

        // Default `warmAccountIfCold: true` (network reconnect) still warms as before.
        await store.recoverOnReconnect(activeAgentPrincipals: [])
        XCTAssertEqual(fetchCalls, 1)
        XCTAssertFalse(store.isAccountWarmFresh(), "The cancelled response must not warm the next scene")
        await store.warmAccount()
        XCTAssertEqual(fetchCalls, 2)
        XCTAssertTrue(store.isAccountWarmFresh())
    }
}
