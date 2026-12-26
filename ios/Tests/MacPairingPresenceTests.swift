import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-NF4B-COMPANION-BRIDGES-01: the iPhone asks for a Mac only when the
/// account read verifiably says there is none. Cold, loading, offline,
/// degraded and partly read states are `.unknown` (no bridge); any Mac, even
/// a stale one, is `.paired` (every bridge leaves). Synthetic values only.
@available(macOS 14.0, *)
@MainActor final class MacPairingPresenceTests: XCTestCase {
    private struct TransientNetworkError: Error {}

    private let macID = try! NativeID("33333333-3333-4333-8333-3333333333c1")

    private func registry(claudeDevices: [AccountConnectionDevice] = [],
                          openCodeGo: AccountConnectionStatus = .notConnected) -> AccountConnections {
        AccountConnections(connections: [
            AccountConnection(id: "codex", kind: .plan, status: .notConnected),
            AccountConnection(id: "claude", kind: .plan, status: claudeDevices.isEmpty ? .notConnected : .connected,
                              devices: claudeDevices),
            AccountConnection(id: "antigravity", kind: .plan, status: .notConnected),
            AccountConnection(id: "opencode_go", kind: .apiKey, status: openCodeGo),
        ])
    }

    private func device(stale: Bool) -> AccountConnectionDevice {
        AccountConnectionDevice(deviceServiceID: "33333333-3333-4333-8333-3333333333c1", displayName: "Studio Mac",
                                stale: stale, observedAt: 1_796_500_000_000)
    }

    /// A complete, ready, non-degraded read with no Mac anywhere.
    private func zeroMacs() -> MacPairingPresence.Inputs {
        .init(scopeCurrent: true, accountConnections: registry(), accountConnectionsState: .ready,
              chatGPTState: .unavailable,
              planMachines: [.codex: [], .claude: [], .antigravity: []],
              planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready])
    }

    // MARK: The rule

    func testAVerifiedZeroMacReadIsConfirmedNone() {
        XCTAssertEqual(MacPairingPresence.resolve(zeroMacs()), .confirmedNone)
        var noMachineReads = zeroMacs()
        noMachineReads.planMachines = [:]
        noMachineReads.planMachineStates = [:]
        XCTAssertEqual(MacPairingPresence.resolve(noMachineReads), .confirmedNone)
    }

    func testColdLoadingOfflineDegradedAndPartialReadsAreUnknown() {
        XCTAssertEqual(MacPairingPresence.resolve(.init(scopeCurrent: false)), .unknown, "signed out")
        XCTAssertEqual(MacPairingPresence.resolve(.init(scopeCurrent: true)), .unknown, "cold: nothing read")

        for state in [PhoneModelPickerReadState.loading, .failed, .unavailable] {
            var inputs = zeroMacs()
            inputs.accountConnectionsState = state
            XCTAssertEqual(MacPairingPresence.resolve(inputs), .unknown, "registry \(state)")
        }
        var missing = zeroMacs()
        missing.accountConnections = nil
        XCTAssertEqual(MacPairingPresence.resolve(missing), .unknown, "no registry")

        var degraded = zeroMacs()
        degraded.accountConnectionsDegraded = true
        XCTAssertEqual(MacPairingPresence.resolve(degraded), .unknown, "a stale refresh never claims zero Macs")

        var degradedChatGPT = zeroMacs()
        degradedChatGPT.chatGPTDegraded = true
        XCTAssertEqual(MacPairingPresence.resolve(degradedChatGPT), .unknown, "degraded ChatGPT read")

        var degradedMachines = zeroMacs()
        degradedMachines.planMachinesDegraded = true
        XCTAssertEqual(MacPairingPresence.resolve(degradedMachines), .unknown, "degraded cached empty plan machines")

        var inFlight = zeroMacs()
        inFlight.readsInFlight = true
        XCTAssertEqual(MacPairingPresence.resolve(inFlight), .unknown, "reads still in flight")

        var missingExpected = zeroMacs()
        missingExpected.planMachineStates = [.codex: .ready, .claude: .ready]
        missingExpected.expectedPlans = Set(AccountPlan.allCases)
        XCTAssertEqual(MacPairingPresence.resolve(missingExpected), .unknown, "missing expected plan read")

        var offline = zeroMacs()
        offline.isOffline = true
        XCTAssertEqual(MacPairingPresence.resolve(offline), .unknown, "offline never confirms zero Macs")

        var pairedWhileOfflineAndDegraded = zeroMacs()
        pairedWhileOfflineAndDegraded.accountConnections = registry(claudeDevices: [device(stale: true)])
        pairedWhileOfflineAndDegraded.isOffline = true
        pairedWhileOfflineAndDegraded.readsInFlight = true
        pairedWhileOfflineAndDegraded.planMachinesDegraded = true
        XCTAssertEqual(MacPairingPresence.resolve(pairedWhileOfflineAndDegraded), .paired,
                       "paired short-circuit survives offline, in-flight, and degraded states")

        for state in [PhoneModelPickerReadState.loading, .failed] {
            var chatGPT = zeroMacs()
            chatGPT.chatGPTState = state
            XCTAssertEqual(MacPairingPresence.resolve(chatGPT), .unknown, "ChatGPT \(state)")
            var machines = zeroMacs()
            machines.planMachineStates[.antigravity] = state
            XCTAssertEqual(MacPairingPresence.resolve(machines), .unknown, "machines \(state)")
        }
        var noChatGPTRead = zeroMacs()
        noChatGPTRead.chatGPTState = nil
        XCTAssertEqual(MacPairingPresence.resolve(noChatGPTRead), .unknown, "partial account read")

        var signedOut = zeroMacs()
        signedOut.scopeCurrent = false
        XCTAssertEqual(MacPairingPresence.resolve(signedOut), .unknown, "a departed account's facts never count")
    }

    func testAnyMacIsPairedEvenStaleOrWhileOtherReadsAreUnsettled() {
        for stale in [false, true] {
            var inputs = zeroMacs()
            inputs.accountConnections = registry(claudeDevices: [device(stale: stale)])
            XCTAssertEqual(MacPairingPresence.resolve(inputs), .paired, "stale \(stale)")
        }
        var chatGPT = zeroMacs()
        chatGPT.chatGPTEnabled = true
        XCTAssertEqual(MacPairingPresence.resolve(chatGPT), .paired, "ChatGPT relayed by a Mac")

        var machine = zeroMacs()
        machine.planMachines[.claude] = [WorkPlanMachine(id: macID, plan: .claude, name: "Studio Mac",
                                                         online: false, models: nil)]
        XCTAssertEqual(MacPairingPresence.resolve(machine), .paired, "an offline plan machine")

        var agent = zeroMacs()
        agent.agentOnMac = true
        XCTAssertEqual(MacPairingPresence.resolve(agent), .paired, "an assistant homed on a Mac")

        // A verified Mac wins while another source is still loading or failed.
        var mixed = MacPairingPresence.Inputs(scopeCurrent: true, accountConnectionsState: .failed,
                                              chatGPTEnabled: true, chatGPTState: .ready,
                                              planMachineStates: [.claude: .loading])
        XCTAssertEqual(MacPairingPresence.resolve(mixed), .paired)
        mixed.chatGPTEnabled = false
        XCTAssertEqual(MacPairingPresence.resolve(mixed), .unknown)
    }

    func testTheRoutinesBridgeStepsAsideForACloudPlan() {
        XCTAssertTrue(LiveModelBootstrapStore.hasRoutineSubscription(presence: .paired, account: nil))
        XCTAssertFalse(LiveModelBootstrapStore.hasRoutineSubscription(presence: .confirmedNone, account: nil))
        let none = PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil, accountConnections: registry())
        XCTAssertFalse(LiveModelBootstrapStore.hasRoutineSubscription(presence: .confirmedNone, account: none))
        let cloud = PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                             accountConnections: registry(openCodeGo: .connected))
        XCTAssertTrue(LiveModelBootstrapStore.hasRoutineSubscription(presence: .confirmedNone, account: cloud),
                      "OpenCode Go connected in the cloud runs routines without a Mac")
    }

    // MARK: The live store

    private func transport(registry: @escaping @MainActor @Sendable () throws -> AccountConnections?) -> ModelBootstrapTransport {
        ModelBootstrapTransport(
            fetchBootstrap: { _, _, _, _, _ in
                let connections = try registry()
                return .batch(ModelBootstrapBatchResponse(
                    agents: [],
                    account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil, accountConnections: connections),
                    planMachines: [.codex: [], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                    snapshotRevision: 1
                ))
            }
        )
    }

    func testTheLiveStoreIsHonestAcrossLoadPairingFailureAndAccountSwitch() async throws {
        let suite = "MacPairingPresence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults))
        XCTAssertEqual(store.macPairingPresence, .unknown, "unbound")

        var answer: AccountConnections? = registry()
        var fails = false
        store.bind(accountID: "@alice:atum.test",
                   transport: transport { if fails { throw TransientNetworkError() }; return answer },
                   allowsWorkReads: { true }, isCurrent: { true })
        XCTAssertEqual(store.macPairingPresence, .unknown, "cold: bound but not read yet")

        await store.warmAccount()
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)
        XCTAssertFalse(store.hasRoutineSubscription)

        // A Mac pairs (even one the platform has not heard from in a day).
        answer = registry(claudeDevices: [device(stale: true)])
        await store.warmAccount(force: true)
        XCTAssertEqual(store.macPairingPresence, .paired)
        XCTAssertTrue(store.hasRoutineSubscription)

        // Offline: the failed refresh never turns into "no Mac".
        answer = registry()
        fails = true
        await store.warmAccount(force: true)
        XCTAssertNotEqual(store.macPairingPresence, .confirmedNone)

        // Sign-out, then another account: nothing carries over.
        store.reset(clearDurableCache: true, accountID: "@alice:atum.test")
        XCTAssertEqual(store.macPairingPresence, .unknown)
        fails = false
        store.bind(accountID: "@bob:atum.test", transport: transport { answer }, allowsWorkReads: { true },
                   isCurrent: { true })
        XCTAssertEqual(store.macPairingPresence, .unknown, "the new account starts cold")
        await store.warmAccount()
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)
    }

    func testAFailedFirstReadIsUnknown() async throws {
        let suite = "MacPairingPresence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults))
        store.bind(accountID: "@alice:atum.test", transport: transport { throw TransientNetworkError() },
                   allowsWorkReads: { true }, isCurrent: { true })
        await store.warmAccount()
        XCTAssertEqual(store.macPairingPresence, .unknown, "offline on a cold start never nags")
    }

    func testDegradedCachedEmptyPlanMachinesAndOfflineFailClosedInLiveStore() async throws {
        let suite = "MacPairingPresence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = ContinuousClock().now
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults),
                                            now: { now }, retryPolicy: .disabled)
        var failClaudeMachines = false
        let customTransport = ModelBootstrapTransport(
            fetchBootstrap: { _, _, _, _, _ in
                if failClaudeMachines {
                    return .batch(ModelBootstrapBatchResponse(
                        agents: [],
                        account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                          accountConnections: self.registry()),
                        planMachines: [.codex: [], .antigravity: []],
                        planMachineStates: [.codex: .ready, .claude: .failed, .antigravity: .ready],
                        snapshotRevision: 2
                    ))
                }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [],
                    account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                      accountConnections: self.registry()),
                    planMachines: [.codex: [], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                    snapshotRevision: 1
                ))
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: customTransport,
                   allowsWorkReads: { true }, isCurrent: { true })
        await store.warmAccount()
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)

        // Advance past TTL and fail a non-forced planMachines refresh: SWR keeps
        // `.ready` on the cached empty list, but degradedAccountPlans must fail closed.
        now = now.advanced(by: .seconds(60))
        failClaudeMachines = true
        _ = await store.planMachines(for: .claude, force: false)
        XCTAssertEqual(store.accountPlanMachineStates[.claude], .ready, "SWR preserves cached empty state")
        XCTAssertEqual(store.macPairingPresence, .unknown, "degraded cached empty plan machines never confirm zero Macs")

        // Recover, then test offline flag fails closed while paired still wins.
        failClaudeMachines = false
        _ = await store.planMachines(for: .claude, force: true)
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)
        store.isOffline = true
        XCTAssertEqual(store.macPairingPresence, .unknown)
        store.isOffline = false
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)
        store.applyBootstrap(.init(agents: [], planMachineStates: [.claude: .unavailable]))
        XCTAssertEqual(store.macPairingPresence, .unknown, "an unavailable plan cannot verify cached empty machines")
        await store.recoverOnReconnect(warmAccountIfCold: false)
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)
    }

    func testAccountRefreshStartedBeforeConnectCannotEraseLandedMac() async throws {
        let store = LiveModelBootstrapStore(retryPolicy: .disabled)
        let paired = registry(claudeDevices: [device(stale: false)])
        var connectDuringRead = false
        store.bind(accountID: "alice", transport: transport { [weak store] in
            if connectDuringRead { store?.recordAccountConnectionsLanded(paired) }
            return self.registry()
        }, isCurrent: { true })
        await store.warmAccount()
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)
        connectDuringRead = true
        await store.warmAccount(force: true)
        XCTAssertEqual(store.accountState.value?.accountConnections, paired)
        XCTAssertEqual(store.macPairingPresence, .paired)
        XCTAssertFalse(store.isAccountWarmFresh())
    }

    func testConsolidatedIncludeAccountRefreshFailsClosedWhileSuspended() async throws {
        let suite = "MacPairingPresence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let agentID = try NativeID("11111111-1111-4111-8111-1111111111a1")
        var now = ContinuousClock().now
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults),
                                            now: { now }, retryPolicy: .disabled)

        var suspendContinuation: CheckedContinuation<ModelBootstrapFetchOutcome, Never>?
        var startedConsolidated = false
        let batchTransport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                if !principals.isEmpty && includeAccount {
                    startedConsolidated = true
                    return await withCheckedContinuation { continuation in
                        suspendContinuation = continuation
                    }
                }
                let emptyAccount = PhoneSubscriptionAccount(
                    chatGPT: nil, openCodeGo: nil,
                    accountConnections: self.registry()
                )
                return .batch(ModelBootstrapBatchResponse(
                    agents: [],
                    account: emptyAccount,
                    planMachines: [.codex: [], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                    snapshotRevision: 1
                ))
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: batchTransport,
                   allowsWorkReads: { true }, isCurrent: { true })
        await store.warmAccount()
        XCTAssertEqual(store.macPairingPresence, .confirmedNone)

        // Age the empty snapshot past TTL, then start an agent bootstrap that
        // fetches fresh account + plan-machine facts (`includeAccount: true`).
        now = now.advanced(by: .seconds(60))
        let refreshTask = Task { @MainActor in
            await store.bootstrap(for: agentID)
        }
        for _ in 0..<200 where !startedConsolidated {
            await Task.yield()
        }
        XCTAssertTrue(startedConsolidated, "consolidated bootstrap should have started")
        XCTAssertTrue(store.isPairingReadInFlight, "consolidated includeAccount refresh must mark reads in flight")
        XCTAssertEqual(store.macPairingPresence, .unknown,
                       "stale empty snapshot must not stay .confirmedNone while consolidated refresh is pending")

        // Resume with a batch that discovers a Mac on Claude.
        let pairedAccount = PhoneSubscriptionAccount(
            chatGPT: nil, openCodeGo: nil,
            accountConnections: registry(claudeDevices: [device(stale: false)])
        )
        let batch = ModelBootstrapBatchResponse(
            agents: [],
            account: pairedAccount,
            planMachines: [.codex: [], .claude: [], .antigravity: []],
            planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
            snapshotRevision: 2
        )
        suspendContinuation?.resume(returning: .batch(batch))
        _ = await refreshTask.value
        XCTAssertFalse(store.isPairingReadInFlight)
        XCTAssertEqual(store.macPairingPresence, .paired)
    }
}
