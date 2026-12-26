import AtumChat
import Foundation
import os
import XCTest
@testable import AtumNativeAPI

/// Regression & performance-architecture proof for `REQ-SUBSCRIPTION-RELAY-10X-01` Mobile Slice 3A:
/// 1. Parallelized `readMachines` with independent per-source timeouts (0 plan starvation / timeout drops).
/// 2. Non-destructive `PhoneModelPickerWorkSelection.reload()` preserving verified state + explicit errors.
/// 3. Durable account-scoped SWR chip cache (`AgentModelBootstrapCache`) with 0 ms cold restore,
///    safe migration from legacy `ModelNameMemory`, and clean sign-out / account-switch wipe.
/// 4. Shared `LiveModelBootstrapStore` in-flight coalescing, immediate write invalidation,
///    account pre-warm, Slice 3B `fetchBootstrap`/`applyBootstrap` seam, and 4 s / 0 s cold hold cap.
@available(macOS 14.0, *)
@MainActor final class SubscriptionRelay10xBootstrapTests: XCTestCase {
    private struct TransientNetworkError: Error {}

    private let agentA = try! NativeID("11111111-1111-4111-8111-1111111111a1")
    private let agentB = try! NativeID("22222222-2222-4222-8222-2222222222b2")
    private let macAirID = try! NativeID("33333333-3333-4333-8333-3333333333c1")
    private let macMiniID = try! NativeID("44444444-4444-4444-8444-4444444444c2")

    // MARK: 1. Parallelized readMachines & Independent Per-Source Timeout (0 Starvation)

    func testParallelFourPlanReadsCompleteAtSingleRTTWithZeroTimeouts() async throws {
        // Simulates 4 independent plan machine reads at 600 ms RTT each under a 1.5 s per-source
        // timeout. Serial execution would take 2,400 ms+ and starve plans #3-#4; parallel execution
        // with independent per-source timeouts finishes in ~600 ms with 0 drops.
        let budget = PhoneModelPickerRead(sourceLimit: .milliseconds(1_500), overallLimit: .seconds(5))
        let clock = ContinuousClock()
        let start = clock.now
        let planIDs = ["codex", "claude", "antigravity", "opencode-go"]

        let results: [(String, Bool)] = await withTaskGroup(of: (String, Bool).self) { group in
            for plan in planIDs {
                group.addTask {
                    await Self.readPlanWithBudget(plan, budget: budget)
                }
            }
            var collected: [(String, Bool)] = []
            for await item in group { collected.append(item) }
            return collected
        }
        let elapsed = start.duration(to: clock.now)

        XCTAssertEqual(results.count, 4)
        XCTAssertTrue(results.allSatisfy(\.1), "0 plans should time out or drop: \(results)")
        XCTAssertLessThan(elapsed, .milliseconds(1_500),
                          "4 parallel 600 ms reads should complete near ~600 ms, not 2,400 ms+ (took \(elapsed))")
    }

    @MainActor private static func readPlanWithBudget(_ plan: String, budget: PhoneModelPickerRead) async -> (String, Bool) {
        let value: String? = await budget.withinSource {
            try? await Task.sleep(for: .milliseconds(600))
            return plan
        }
        return (plan, value == plan)
    }

    func testWorkSelectionParallelizesReadMachinesWithIndependentSourceClockAfterEligibility() async throws {
        // Eligibility takes 600 ms, then 3 selectable plans each take 600 ms in `readMachines`.
        // Under a 1.1 s per-source limit and 4 s overall limit:
        // - Old serial shared 1.1 s clock starved plan #1 at 1.2 s and dropped plans #2-#3 immediately.
        // - Parallel `withTaskGroup` + independent per-source clock finishes in ~1.2 s total with 0 drops.
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
            ("antigravity", "selectable", [("gemini-3.1-pro", "Gemini 3.1 Pro")]),
        ])
        var requestedPlans = Set<AccountPlan>()
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agentA, calls: WorkSelectionCalls(
            read: { _, _ in
                try? await Task.sleep(for: .milliseconds(100))
                return WorkModelSelectionSnapshot(revision: 5, selection: nil)
            },
            readEligibility: { _, _ in
                try? await Task.sleep(for: .milliseconds(600))
                return eligible
            },
            write: { _, _, _, _ in .conflict },
            readMachines: { plan, _ in
                requestedPlans.insert(plan)
                try? await Task.sleep(for: .milliseconds(600))
                return [WorkPlanMachine(id: self.macAirID, plan: plan, name: "MacBook Air", online: true, models: nil)]
            }
        ), isCurrent: { true })

        let clock = ContinuousClock()
        let start = clock.now
        await picker.reload(within: PhoneModelPickerRead(sourceLimit: .milliseconds(1_100), overallLimit: .seconds(4)))
        let elapsed = start.duration(to: clock.now)

        XCTAssertEqual(requestedPlans, Set(AccountPlan.allCases))
        XCTAssertEqual(picker.value?.eligibilityState, .ready)
        for plan in AccountPlan.allCases {
            XCTAssertEqual(picker.value?.planMachines[plan]?.count, 1, "plan \(plan) was dropped")
            XCTAssertEqual(picker.value?.planMachineStates[plan], .ready, "plan \(plan) did not settle ready")
        }
        XCTAssertLessThan(elapsed, .milliseconds(1_900),
                          "eligibility (600 ms) + parallel readMachines (600 ms) should be ~1.2 s, not 2.4 s+ (took \(elapsed))")
    }

    // MARK: 2. Never Wipe Verified State on Transient Refresh Failure

    func testReloadPreservesVerifiedEligibilityAndMachinesOnTransientFailureWithExplicitErrorState() async throws {
        let codexChoice = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1"))
        let claudeChoice = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])
        let air = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: ["gpt-6.1"])
        let mini = WorkPlanMachine(id: macMiniID, plan: .claude, name: "Mac mini", online: true,
                                   models: ["claude-opus-5-5"])

        var failEligibility = false
        var failClaudeMachines = false
        var writeCalls = 0
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agentA, calls: WorkSelectionCalls(
            read: { _, _ in
                WorkModelSelectionSnapshot(revision: 7, selection: claudeChoice, efforts: [.low, .medium, .high])
            },
            readEligibility: { _, _ in
                if failEligibility { throw TransientNetworkError() }
                return eligible
            },
            write: { _, _, _, _ in
                writeCalls += 1
                return .conflict
            },
            readMachines: { plan, _ in
                if plan == .claude && failClaudeMachines { throw TransientNetworkError() }
                return plan == .codex ? [air] : [mini]
            }
        ), isCurrent: { true })

        // First load populates verified eligibility & machines.
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .ready)
        XCTAssertEqual(picker.value?.planEligibility, eligible)
        XCTAssertEqual(picker.value?.planMachines[.codex], [air])
        XCTAssertEqual(picker.value?.planMachines[.claude], [mini])
        XCTAssertFalse(picker.value?.isEligibilityStale ?? true)

        // Transient eligibility failure: last verified eligibility & machines MUST remain preserved
        // (never wiped to nil / error-as-empty), with explicit `.failed` / stale state and fail-closed writes.
        failEligibility = true
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .failed)
        XCTAssertEqual(picker.value?.isEligibilityStale, true)
        XCTAssertEqual(picker.value?.planEligibility, eligible, "must preserve verified eligibility on transient error")
        XCTAssertEqual(picker.value?.planMachines[.codex], [air], "must preserve verified machines on transient error")
        XCTAssertEqual(picker.value?.planMachines[.claude], [mini], "must preserve verified machines on transient error")
        XCTAssertEqual(picker.value?.planMachineStates[.codex], .failed)
        XCTAssertEqual(picker.value?.planMachineStates[.claude], .failed)
        XCTAssertEqual(picker.value?.eligibility, .unknown, "write eligibility must fail closed when stale")
        XCTAssertFalse(picker.rows.contains(where: \.selectable), "stale rows remain read-only")
        await picker.save(codexChoice)
        XCTAssertEqual(writeCalls, 0, "must never write against failed eligibility")

        // Partial machine failure (Claude machines fail, Codex succeeds): preserve Claude machines
        // with explicit per-plan `.failed` status while Codex updates to `.ready`.
        failEligibility = false
        failClaudeMachines = true
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .ready)
        XCTAssertEqual(picker.value?.planMachines[.codex], [air])
        XCTAssertEqual(picker.value?.planMachineStates[.codex], .ready)
        XCTAssertEqual(picker.value?.planMachines[.claude], [mini], "must preserve Claude machines on transient error")
        XCTAssertEqual(picker.value?.planMachineStates[.claude], .failed)
        XCTAssertEqual(picker.value?.failedMachinePlans, [.claude])
    }

    // MARK: 3. Durable Account-Scoped SWR Chip Cache & Safe Migration

    func testDurableChipCachePersistsFullFaceMigratesSafelyAndWipesOnAccountSwitchOrSignOut() throws {
        let suite = "SubscriptionRelay10xBootstrapTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let account1 = "@alice:atum.test"
        let account2 = "@bob:atum.test"
        let room = "!chat:atum.test"
        let scope1 = ModelPickerPreferencesStore.AgentScope(accountID: account1, roomID: room,
                                                            principal: agentA.rawValue)

        // Legacy `ModelPickerPreferencesStore` migration: reads safely without crashing.
        let legacyPrefs = ModelPickerPreferencesStore(defaults: defaults)
        legacyPrefs.remember(.init(model: "gpt-6.1", name: "GPT-6.1"), for: scope1)
        let cache = AgentModelBootstrapCache(defaults: defaults)
        let migrated = try XCTUnwrap(cache.snapshot(for: scope1))
        XCTAssertEqual(migrated.route, .rememberedOnly)
        XCTAssertEqual(migrated.chipShown, .remembered("GPT-6.1"))

        // Upgrade with full rich Work face (provider/plan + model + effort + machines + revision).
        let workSel = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        let workFace = PhoneModelPickerProjection.WorkFace(selection: workSel, name: "Claude Opus 5.5")
        let air = WorkPlanMachine(id: macAirID, plan: .claude, name: "MacBook Air", online: true, models: nil)
        let mini = WorkPlanMachine(id: macMiniID, plan: .claude, name: "Mac mini", online: false, models: nil)
        cache.remember(.work(workFace), effort: .high, machines: [air, mini], selectionRevision: 42,
                       accountID: account1, principal: agentA.rawValue)

        // Also persist a Cloud Atum face with reasoning effort for account2.
        let cloudFace = PhoneModelPickerProjection.ChipFace(name: "GPT-6 Luna", source: .atum,
                                                            model: ManagedModelLineup.defaultAlias, effort: .medium)
        cache.remember(.cloud(cloudFace), effort: .medium, selectionRevision: 9,
                       accountID: account2, principal: agentA.rawValue)

        // Cold launch simulation: new cache instance backed by same defaults restores full face at 0 ms.
        let relaunched = AgentModelBootstrapCache(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let restored1 = try XCTUnwrap(relaunched.snapshot(accountID: account1, principal: agentA.rawValue))
        XCTAssertEqual(restored1.displayName, "Claude Opus 5.5")
        XCTAssertEqual(restored1.route, .work(plan: .claude))
        XCTAssertEqual(restored1.providerMark, "work:claude")
        XCTAssertEqual(restored1.effort, .high)
        XCTAssertEqual(restored1.selectionRevision, 42)
        XCTAssertEqual(restored1.machinesSummary?.total, 2)
        XCTAssertEqual(restored1.machinesSummary?.online, 1)
        XCTAssertEqual(restored1.machinesSummary?.names, ["MacBook Air", "Mac mini"])

        let chip1 = try XCTUnwrap(restored1.chipShown)
        XCTAssertEqual(chip1, .work(workFace))
        XCTAssertEqual(PhoneModelPickerProjection.chipEffort(chip1, offer: nil), .high)

        // Account2 has its own isolated Cloud chip face + reasoning effort before any offer arrives!
        let restored2 = try XCTUnwrap(relaunched.snapshot(accountID: account2, principal: agentA.rawValue))
        XCTAssertEqual(restored2.providerMark, "cloud:atum")
        XCTAssertEqual(restored2.effort, .medium)
        let chip2 = try XCTUnwrap(restored2.chipShown)
        XCTAssertEqual(PhoneModelPickerProjection.chipEffort(chip2, offer: nil), .medium)

        // Degraded `.rememberedOnly` must never overwrite a rich entry.
        relaunched.save(AgentModelChipSnapshot(displayName: "Claude Opus 5.5", route: .rememberedOnly,
                                               model: "claude-opus-5-5"),
                        accountID: account1, principal: agentA.rawValue)
        XCTAssertEqual(relaunched.snapshot(accountID: account1, principal: agentA.rawValue)?.route,
                       .work(plan: .claude))

        // Retired monikers are rejected fail-closed.
        relaunched.save(AgentModelChipSnapshot(displayName: "Nguyệt Thực", route: .cloud(source: .atum),
                                               model: ManagedModelLineup.defaultAlias),
                        accountID: account1, principal: agentB.rawValue)
        XCTAssertNil(relaunched.snapshot(accountID: account1, principal: agentB.rawValue))

        // Account1 sign-out wipes ONLY account1 (including legacy keys) while leaving account2 intact.
        relaunched.clear(accountID: account1)
        XCTAssertNil(relaunched.snapshot(for: scope1))
        XCTAssertNil(legacyPrefs.resolvedModel(for: scope1))
        XCTAssertNotNil(relaunched.snapshot(accountID: account2, principal: agentA.rawValue))

        // Contextless full clear wipes all remaining accounts.
        relaunched.clear(accountID: nil)
        XCTAssertNil(relaunched.snapshot(accountID: account2, principal: agentA.rawValue))
    }

    // MARK: 4. Shared LiveModelBootstrapStore Coalescing, Invalidation, Slice 3B Hook & Cold Hold

    func testBootstrapStoreCoalescesConcurrentReadsInvalidatesOnWriteAndSupportsSlice3BHook() async throws {
        let suite = "SubscriptionRelay10xBootstrapStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = AgentModelBootstrapCache(defaults: defaults)

        var currentClock = ContinuousClock().now
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: cache, now: { currentClock })

        let offer = try makeOffer(agent: agentA, revision: 3)
        let destination = try makeDestination(agent: agentA, revision: 5)
        let selection = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .medium))
        let workSnap = WorkModelSelectionSnapshot(revision: 8, selection: selection, efforts: [.low, .medium, .high])
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])
        let air = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: ["gpt-6.1"])

        var bootstrapCalls = 0
        var workRevision: Int64 = 8

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                bootstrapCalls += 1
                try? await Task.sleep(for: .milliseconds(120))
                let target = principals.first ?? self.agentA
                let currentWork = WorkModelSelectionSnapshot(revision: workRevision, selection: selection,
                                                             efforts: [.low, .medium, .high])
                let record = AgentModelBootstrapRecord(
                    agentPrincipal: target,
                    offer: .value(offer),
                    destination: .value(destination),
                    workSelection: currentWork,
                    workSelectionState: .ready,
                    planEligibility: eligible,
                    planEligibilityState: .ready,
                    planMachines: [.codex: [air], .claude: []],
                    planMachineStates: [.codex: .ready, .claude: .ready],
                    revision: 12
                )
                return .batch(ModelBootstrapBatchResponse(
                    agents: [record],
                    account: includeAccount
                        ? PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                   accountConnections: AccountConnections(connections: []))
                        : nil,
                    planMachines: [.codex: [air], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                    snapshotRevision: 12
                ))
            },
            writeWorkSelection: { _, next, rev, _ in
                workRevision = rev + 1
                return .saved(WorkModelSelectionSnapshot(revision: workRevision, selection: next,
                                                         efforts: [.low, .medium, .high]))
            }
        )

        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // Concurrent calls across ComposerModelChip + PhoneConversationModelPicker + AssistantCard + Projections
        // MUST coalesce into a SINGLE consolidated in-flight bootstrap call!
        let targetAgent = agentA
        async let chipLoad = store.bootstrap(for: targetAgent)
        async let pickerLoad = store.bootstrap(for: targetAgent)
        async let cardLoad = store.bootstrap(for: targetAgent)
        async let projWork = store.workSelection(for: targetAgent)
        let (e1, e2, e3, w4) = await (chipLoad, pickerLoad, cardLoad, projWork)

        XCTAssertEqual(bootstrapCalls, 1, "concurrent reads must coalesce into one consolidated bootstrap call")
        XCTAssertEqual(e1.workSelection, workSnap)
        XCTAssertEqual(e2, e1)
        XCTAssertEqual(e3, e1)
        XCTAssertEqual(w4, workSnap)

        // Warm TTL hit (0 ms, 0 network calls) + shared picker hydrates instantly!
        _ = await store.bootstrap(for: agentA)
        _ = await store.workSelection(for: agentA)
        _ = await store.planMachines(for: .codex)
        XCTAssertEqual(bootstrapCalls, 1)

        let sharedPicker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        XCTAssertEqual(sharedPicker.value?.readySnapshot, workSnap, "shared picker hydrates immediately without reload")
        XCTAssertEqual(sharedPicker.value?.eligibilityState, .ready)
        XCTAssertEqual(sharedPicker.value?.planMachines[.codex], [air])

        // Durable chip cache was populated automatically -> 0 s cold hold!
        let durableFace = store.durableChipFace(for: agentA)
        XCTAssertEqual(durableFace?.name, "GPT-6.1")
        XCTAssertEqual(PhoneModelPickerProjection.chipEffort(durableFace, offer: nil), .medium)
        XCTAssertFalse(WorkStartupHold.holdsChip(expectsWork: true, picked: false, firstReadLanded: false,
                                                 graceOver: false, hasCachedFace: durableFace != nil))
        XCTAssertTrue(WorkStartupHold.holdsChip(expectsWork: true, picked: false, firstReadLanded: false,
                                                graceOver: false, hasCachedFace: false))
        XCTAssertEqual(WorkStartupHold.grace, .seconds(4))

        // A foreground refresh sees a changed selection inside the TTL.
        // All icons on one plan still share one account machine read.
        workRevision = 9
        async let pickerRefresh: Void = sharedPicker.reload()
        async let refreshed = store.workSelection(for: targetAgent, revalidate: true)
        async let firstMac = store.planMachines(for: .codex, revalidate: true)
        async let secondMac = store.planMachines(for: .codex, revalidate: true)
        let (updated, first, second) = await (refreshed, firstMac, secondMac)
        await pickerRefresh
        XCTAssertEqual(sharedPicker.value?.readySnapshot?.revision, 9)
        XCTAssertEqual(updated?.revision, 9)
        XCTAssertEqual(first, second)
        XCTAssertEqual(bootstrapCalls, 3, "revalidation refreshes agent once and coalesces concurrent plan machine reads")

        // Immediate invalidation on write: next bootstrap refreshes immediately even before TTL expires.
        let nextChoice = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        store.recordWorkSelection(WorkModelSelectionSnapshot(revision: 9, selection: nextChoice,
                                                             efforts: [.low, .medium, .high]),
                                  for: agentA)
        XCTAssertFalse(store.isAgentFresh(agentA), "write must immediately invalidate agent TTL")
        _ = await store.bootstrap(for: agentA)
        XCTAssertEqual(bootstrapCalls, 4, "invalidated agent must fetch fresh after write")

        // TTL expiry also triggers fresh read.
        currentClock = currentClock.advanced(by: .seconds(31))
        XCTAssertFalse(store.isAgentFresh(agentA))

        // Consent revocation fails closed and retires shared Work pickers immediately.
        store.revokeWorkAccess()
        XCTAssertNil(sharedPicker.value, "consent revocation must retire shared Work picker")

        // Account sign-out wipes both memory and durable cache.
        store.reset(clearDurableCache: true, accountID: "@alice:atum.test")
        XCTAssertNil(store.entry(for: agentA))
        XCTAssertNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentA.rawValue))
    }

    // MARK: 5. Sol Round 1 P1 Regressions (#2-#5)

    func testP1_2_AccountSwitchPurgesDepartingDurableCacheFencesLateAckAndReturnsEmptyEntry() async throws {
        let suite = "SubscriptionRelay10xP1_2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = AgentModelBootstrapCache(defaults: defaults)
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: cache)

        let aliceOffer = try makeOffer(agent: agentA, revision: 1)
        let aliceDest = try makeDestination(agent: agentA, revision: 1)
        let aliceChoice = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .high))
        let aliceWork = WorkModelSelectionSnapshot(revision: 2, selection: aliceChoice, efforts: [.low, .medium, .high])
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])

        let bobOffer = try makeOffer(agent: agentA, revision: 99)
        let bobDest = try makeDestination(agent: agentA, revision: 99)
        let bobChoice = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .low))
        let bobWork = WorkModelSelectionSnapshot(revision: 10, selection: bobChoice, efforts: [.low, .medium, .high])
        let bobEligible = try decodeEligibility([("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")])])

        var releaseAliceBootstrap: CheckedContinuation<Void, Never>?
        let aliceTransport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                await withCheckedContinuation { releaseAliceBootstrap = $0 }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(aliceOffer),
                        destination: .value(aliceDest),
                        workSelection: aliceWork,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )
        let bobTransport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(bobOffer),
                        destination: .value(bobDest),
                        workSelection: bobWork,
                        workSelectionState: .ready,
                        planEligibility: bobEligible,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        // Pre-seed Alice's durable cache.
        cache.remember(
            .work(.init(selection: aliceChoice, name: "GPT-6.1")),
            effort: .high, selectionRevision: 2, accountID: "@alice:atum.test", principal: agentA.rawValue
        )
        XCTAssertNotNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentA.rawValue))

        // Start Alice's bootstrap (stalls waiting on `releaseAliceBootstrap`).
        store.bind(accountID: "@alice:atum.test", transport: aliceTransport, allowsWorkReads: { true }, isCurrent: { true })
        let aliceTask = Task { await store.bootstrap(for: agentA) }
        while releaseAliceBootstrap == nil { await Task.yield() }

        // Switch to Bob while Alice's bootstrap is in flight!
        store.bind(accountID: "@bob:atum.test", transport: bobTransport, allowsWorkReads: { true }, isCurrent: { true })
        // Departing account Alice's durable cache MUST be purged cleanly on switch.
        XCTAssertNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentA.rawValue),
                     "departing account durable cache must be purged on account switch")

        // Load Bob's entry into the store.
        let bobEntry = await store.bootstrap(for: agentA)
        XCTAssertEqual(bobEntry.workSelection, bobWork)

        // Release Alice's late bootstrap response: MUST return EMPTY entry (never Bob's entry!)
        // and MUST NOT overwrite Bob's state or durable cache.
        releaseAliceBootstrap?.resume()
        let cancelledAliceEntry = await aliceTask.value
        XCTAssertNil(cancelledAliceEntry.offer, "cancelled/retired bootstrap must return empty entry, never Bob's")
        XCTAssertNil(cancelledAliceEntry.workSelection, "cancelled/retired bootstrap must return empty entry, never Bob's")
        XCTAssertEqual(store.entry(for: agentA)?.workSelection, bobWork)
        XCTAssertEqual(store.durableChipFace(for: agentA)?.name, "Claude Opus 5.5")

        // AI consent revocation suppresses rich durable Work faces and blocks late Work completions.
        var consentAllowed = true
        var releaseWorkRead: CheckedContinuation<Void, Never>?
        let consentTransport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                await withCheckedContinuation { releaseWorkRead = $0 }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(bobOffer),
                        destination: .value(bobDest),
                        workSelection: bobWork,
                        workSelectionState: .ready,
                        planEligibility: bobEligible,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )
        store.bind(accountID: "@bob:atum.test", transport: consentTransport,
                   allowsWorkReads: { consentAllowed }, isCurrent: { true })
        XCTAssertEqual(store.durableChipFace(for: agentA)?.name, "Claude Opus 5.5")

        let consentTask = Task { await store.bootstrap(for: agentA, force: true) }
        while releaseWorkRead == nil { await Task.yield() }
        consentAllowed = false
        store.revokeWorkAccess()
        XCTAssertNil(store.durableChipFace(for: agentA),
                     "revoked AI consent must suppress rich durable Work face")

        releaseWorkRead?.resume()
        let postRevoke = await consentTask.value
        XCTAssertNil(postRevoke.workSelection, "late Work completion after consent revocation must not land")
        XCTAssertNil(store.entry(for: agentA)?.workSelection)
    }

    func testP1_3_SharedWorkPickerUsesAccountGateAndPerWriteSheetLifetimeGate() async throws {
        let suite = "SubscriptionRelay10xP1_3.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults))

        let codex = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .medium))
        let claude = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        let claudeHigh = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])

        var revision: Int64 = 4
        var currentSelection: WorkModelSelection = codex
        var writeDispatches = 0
        var gateInsideWrite: Bool?
        var releasePendingAuth: CheckedContinuation<Void, Never>?
        var holdFirstWrite = true

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .unavailable,
                        destination: .unavailable,
                        workSelection: WorkModelSelectionSnapshot(revision: revision, selection: currentSelection,
                                                                  efforts: [.low, .medium, .high]),
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            },
            writeWorkSelection: { _, next, rev, isCurrent in
                if holdFirstWrite {
                    holdFirstWrite = false
                    await withCheckedContinuation { releasePendingAuth = $0 }
                }
                gateInsideWrite = isCurrent()
                guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
                writeDispatches += 1
                revision = rev + 1
                currentSelection = next
                // Real server `work_selection_set` reply omits `efforts`!
                return .saved(WorkModelSelectionSnapshot(revision: revision, selection: next, efforts: []))
            }
        )

        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)

        // Sheet 1 obtains the shared picker and starts a write, then dismisses while auth is pending.
        let sharedPicker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        var sheet1Open = true
        let sheet1Write = Task {
            await sharedPicker.save(claude, isWriteCurrent: { sheet1Open })
        }
        while releasePendingAuth == nil { await Task.yield() }
        sheet1Open = false
        releasePendingAuth?.resume()
        await sheet1Write.value

        XCTAssertEqual(gateInsideWrite, false, "dismissed sheet gate must cancel pending authorization/write")
        XCTAssertEqual(writeDispatches, 0, "dismissed sheet must never dispatch write bytes")
        XCTAssertNotNil(sharedPicker.value, "dismissing sheet 1 must NOT retire the shared account/agent picker")
        XCTAssertEqual(sharedPicker.value?.saveState, .idle, "shared picker must not be wedged in .saving")

        // Sheet 2 reuses the SAME shared picker with its own live sheet gate for both model & effort writes.
        let sheet2Picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        XCTAssertTrue(sheet2Picker === sharedPicker)
        let sheet2Open = true
        await sheet2Picker.save(claude, isWriteCurrent: { sheet2Open })
        XCTAssertEqual(writeDispatches, 1)
        XCTAssertEqual(sheet2Picker.value?.readySnapshot?.selection, claude)
        XCTAssertEqual(sheet2Picker.value?.readySnapshot?.efforts, [.low, .medium, .high],
                       "effort levels must survive model switch")

        await sheet2Picker.changeEffort(to: .high, isWriteCurrent: { sheet2Open })
        XCTAssertEqual(writeDispatches, 2)
        XCTAssertEqual(sheet2Picker.value?.readySnapshot?.selection, claudeHigh)
        XCTAssertEqual(sheet2Picker.value?.readySnapshot?.efforts, [.low, .medium, .high])
    }

    func testP1_4_PreservesBaseEffortsAcrossWorkSavesInvalidatesPreWriteReadsAndConsentWrites() async throws {
        let suite = "SubscriptionRelay10xP1_4.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = AgentModelBootstrapCache(defaults: defaults)
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: cache)

        let codex = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .low))
        let claude = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        let claudeHigh = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])

        var revision: Int64 = 5
        var currentSelection = codex
        var readCount = 0
        var releaseSlowPreWriteRead: CheckedContinuation<Void, Never>?
        var holdNextRead = false

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                readCount += 1
                let capturedRev = revision
                let capturedSel = currentSelection
                if holdNextRead {
                    holdNextRead = false
                    await withCheckedContinuation { releaseSlowPreWriteRead = $0 }
                }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .unavailable,
                        destination: .unavailable,
                        workSelection: WorkModelSelectionSnapshot(revision: capturedRev, selection: capturedSel,
                                                                  efforts: [.low, .medium, .high]),
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            },
            writeWorkSelection: { _, next, rev, _ in
                revision = rev + 1
                currentSelection = next
                // Real `WorkModelSelectionWriteReply` returns `efforts: []`!
                return .saved(WorkModelSelectionSnapshot(revision: revision, selection: next, efforts: []))
            }
        )

        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)
        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        XCTAssertEqual(picker.value?.readySnapshot?.efforts, [.low, .medium, .high])

        // Start a slow pre-write read, then perform a Work save before it finishes.
        holdNextRead = true
        let preWriteReadTask = Task { await store.workSelection(for: agentA, force: true) }
        while releaseSlowPreWriteRead == nil { await Task.yield() }

        await picker.save(claude)
        // `base.efforts` MUST be preserved on BOTH the shared picker and the store entry!
        XCTAssertEqual(picker.value?.readySnapshot?.selection, claude)
        XCTAssertEqual(picker.value?.readySnapshot?.efforts, [.low, .medium, .high],
                       "performSave must preserve base.efforts after save")
        XCTAssertEqual(store.entry(for: agentA)?.workSelection?.efforts, [.low, .medium, .high],
                       "store entry must record reconciled snapshot with preserved base.efforts")
        XCTAssertNotNil(PhoneModelPickerProjection.workThinking(picker.value),
                        "thinking-level control must stay available after Work model save")

        // Release the stale pre-write read: it was cancelled by the write and must NOT overwrite newer selection!
        releaseSlowPreWriteRead?.resume()
        let staleResult = await preWriteReadTask.value
        XCTAssertNil(staleResult, "pre-write in-flight read must be cancelled on write")
        XCTAssertEqual(store.entry(for: agentA)?.workSelection?.selection, claude)

        // Effort change immediately works using the preserved efforts!
        await picker.changeEffort(to: .high)
        XCTAssertEqual(picker.value?.readySnapshot?.selection, claudeHigh)
        XCTAssertEqual(picker.value?.readySnapshot?.efforts, [.low, .medium, .high])
        XCTAssertEqual(store.entry(for: agentA)?.workSelection?.selection, claudeHigh)
        XCTAssertEqual(store.durableChipFace(for: agentA)?.name, "Claude Opus 5.5")

        // PR #153 Work account consent revoke invalidation: invalidates TTL + clears durable Work face
        // while leaving Cloud durable faces for other agents untouched.
        let cloudFace = PhoneModelPickerProjection.ChipFace(
            name: "GPT-6 Luna", source: .atum, model: ManagedModelLineup.defaultAlias, effort: .medium
        )
        cache.remember(.cloud(cloudFace), effort: .medium, accountID: "@alice:atum.test", principal: agentB.rawValue)
        store.invalidateAccount()
        store.clearDurableWorkFaces()
        XCTAssertFalse(store.isAgentFresh(agentA), "consent change must invalidate agent TTL immediately")
        XCTAssertFalse(store.isAccountFresh(), "consent change must invalidate account TTL immediately")
        XCTAssertNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentA.rawValue),
                     "revoking Work account consent must purge durable .work face")
        XCTAssertNotNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentB.rawValue),
                        "cloud durable faces must remain intact when clearing Work faces")
    }

    // MARK: 6. Consolidated Wire Decoder & NativeDomainClient.agentModelBootstrap (200 / 304 / 404 / 501)

    func testSlice3B_BootstrapClientDecodesFull200Handles304AndFallsBackOn404And501() async throws {
        let nowMs: Int64 = 1_765_000_000_000
        let fullPayload = try makeBootstrapWireJSON(agent: agentA, revision: 42, nowMs: nowMs)

        let client = makeBootstrapTestClient([
            .init(status: 200, headers: ["Content-Type": "application/json", "ETag": "\"boot-v42\""], body: fullPayload),
            .init(status: 304, headers: [:], body: Data()),
            .init(status: 404, headers: ["Content-Type": "application/json"], body: Data(#"{"error":"not_found"}"#.utf8)),
            .init(status: 501, headers: ["Content-Type": "application/json"], body: Data(#"{"error":"not_implemented"}"#.utf8)),
        ])

        // 1. 200 OK full batch
        let outcome200 = try await client.agentModelBootstrap(
            principals: [agentA], includeAccount: true, sinceRevision: nil, etag: nil
        )
        guard case let .batch(batch) = outcome200 else {
            return XCTFail("expected .batch, got \(outcome200)")
        }
        XCTAssertEqual(batch.snapshotRevision, 42)
        XCTAssertEqual(batch.etag, "\"boot-v42\"")
        XCTAssertEqual(batch.agents.count, 1)
        let record = try XCTUnwrap(batch.agents.first)
        XCTAssertEqual(record.agentPrincipal, agentA)
        XCTAssertEqual(record.workSelection?.revision, 11)
        XCTAssertEqual(record.workSelection?.selection?.plan, .codex)
        XCTAssertEqual(record.workSelection?.selection?.model, "gpt-6.1")
        XCTAssertEqual(record.workSelection?.efforts, [.low, .medium, .high])
        XCTAssertEqual(record.homePlacementSummary?.locationKind, .mac)
        XCTAssertEqual(record.homePlacementSummary?.deviceServiceID, macAirID)
        XCTAssertEqual(record.planMachines[.codex]?.first?.liveness, .online)
        XCTAssertEqual(record.planMachines[.codex]?.first?.livenessSource, .heartbeat)
        XCTAssertEqual(record.planMachines[.codex]?.first?.avgRttMs, 38)
        XCTAssertEqual(record.planMachines[.codex]?.first?.online, true)
        XCTAssertEqual(batch.planMachines[.claude]?.first?.liveness, .sleeping)
        XCTAssertEqual(batch.planMachines[.claude]?.first?.online, false)
        XCTAssertEqual(batch.account?.accountConnectionsState, .ready)

        // Verify query params & headers on first request.
        let req1 = try XCTUnwrap(BootstrapURLProtocolStub.requests.first)
        XCTAssertEqual(req1.url?.path, "/api/matrix/v1/agents/model-bootstrap")
        XCTAssertTrue(req1.url?.query?.contains("principals=\(agentA.rawValue)") == true)
        XCTAssertTrue(req1.url?.query?.contains("includeAccount=1") == true)

        // 2. 304 Not Modified (with NO Content-Type header!) + If-None-Match + sinceRevision
        let outcome304 = try await client.agentModelBootstrap(
            principals: [agentA], includeAccount: false, sinceRevision: 42, etag: "\"boot-v42\""
        )
        XCTAssertEqual(outcome304, .notModified)
        let req2 = try XCTUnwrap(BootstrapURLProtocolStub.requests.dropFirst().first)
        XCTAssertEqual(req2.value(forHTTPHeaderField: "If-None-Match"), "\"boot-v42\"")
        XCTAssertTrue(req2.url?.query?.contains("sinceRevision=42") == true)

        // 3. 404 Not Found -> .unsupported
        let outcome404 = try await client.agentModelBootstrap(principals: [agentA], includeAccount: true)
        XCTAssertEqual(outcome404, .unsupported)

        // 4. 501 Not Implemented -> .unsupported
        let outcome501 = try await client.agentModelBootstrap(principals: [agentA], includeAccount: true)
        XCTAssertEqual(outcome501, .unsupported)
    }

    func testSlice3B_BootstrapWireRejectsForbiddenSecretFieldsAndUnsupportedPreservesCachedReadOnly() async throws {
        let nowMs: Int64 = 1_765_000_000_000
        let validData = try makeBootstrapWireJSON(agent: agentA, revision: 1, nowMs: nowMs)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: validData) as? [String: Any])
        obj["accessToken"] = "leak"
        let secretData = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertThrowsError(try AgentModelBootstrapWire.decode(from: secretData))

        // Sole-reader contract: 404/501 (.unsupported) preserves cached verified state read-only
        // without latching permanently, and recovers cleanly once model-bootstrap responds again.
        let suite = "SubscriptionRelay10xUnsupported.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )

        let offerV1 = try makeOffer(agent: agentA, revision: 2)
        let offerV2 = try makeOffer(agent: agentA, revision: 3)
        let destination = try makeDestination(agent: agentA, revision: 2)
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        var bootstrapAttempts = 0
        var returnUnsupported = false
        var currentOffer = offerV1
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                bootstrapAttempts += 1
                if returnUnsupported { return .unsupported }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(currentOffer),
                        destination: .value(destination),
                        workSelection: WorkModelSelectionSnapshot(revision: 2, selection: nil),
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        let initial = await store.bootstrap(for: agentA)
        XCTAssertEqual(bootstrapAttempts, 1)
        XCTAssertEqual(initial.offer, offerV1)
        XCTAssertTrue(initial.isOfferAuthoritativeForWrite)
        XCTAssertTrue(initial.isDestinationAuthoritativeForWrite)

        // Expire TTL and receive `.unsupported` -> cached offer/destination stay visible read-only (no latch!).
        clock = clock.advanced(by: .seconds(35))
        returnUnsupported = true
        let degraded = await store.bootstrap(for: agentA)
        XCTAssertEqual(bootstrapAttempts, 2)
        XCTAssertEqual(degraded.offer, offerV1)
        XCTAssertEqual(degraded.destination, destination)
        XCTAssertEqual(degraded.offerState, .ready, "passive SWR preserves cached offer display without flashing error")
        XCTAssertFalse(degraded.isOfferAuthoritativeForWrite, "unsupported refresh must revoke write authority")
        XCTAssertFalse(degraded.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(degraded.needsRevalidation)

        // Next call STILL hits consolidated model-bootstrap (zero permanent unsupported latch!) and heals.
        returnUnsupported = false
        currentOffer = offerV2
        let healed = await store.bootstrap(for: agentA)
        XCTAssertEqual(bootstrapAttempts, 3)
        XCTAssertEqual(healed.offer, offerV2)
        XCTAssertTrue(healed.isOfferAuthoritativeForWrite)
        XCTAssertTrue(healed.isDestinationAuthoritativeForWrite)
        XCTAssertFalse(healed.needsRevalidation)
    }

    func testSlice3B_ScopedETag304WorkSnapshotAccountConnectionsAnd64FactCap() async throws {
        let nowMs: Int64 = 1_765_000_000_000
        let baseData = try makeBootstrapWireJSON(agent: agentA, revision: 7, nowMs: nowMs)
        var baseObj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var acct = try XCTUnwrap(baseObj["accountSnapshot"] as? [String: Any])

        // 1. Valid WorkSnapshotAccountConnectionsSchema (Work/model providers only: codex + opencode_go)
        acct["accountConnections"] = [
            "profile": "atum.account-connections/1",
            "connections": [
                [
                    "id": "codex", "kind": "plan", "provider": "codex", "custody": "device",
                    "status": "connected",
                    "devices": [[
                        "deviceServiceId": macAirID.rawValue, "displayName": "MacBook Air",
                        "status": "connected", "observedAt": nowMs - 5_000,
                    ]],
                    "models": [["id": "gpt-6.1", "displayName": "GPT-6.1"]],
                    "reach": ["chat": "relay", "work": "native", "agents": "all"],
                ],
                [
                    "id": "opencode_go", "kind": "apiKey", "provider": "opencode_go", "custody": "cloud",
                    "status": "connected",
                    "models": [["id": "kimi-k2.5", "displayName": "Kimi K2.5"]],
                    "reach": ["chat": "direct", "work": "none", "agents": "all"],
                ],
            ],
        ]
        baseObj["accountSnapshot"] = acct
        let validConnsData = try JSONSerialization.data(withJSONObject: baseObj)
        let decodedValid = try AgentModelBootstrapWire.decode(from: validConnsData)
        XCTAssertEqual(decodedValid.accountSnapshot?.accountConnections.connections.count, 2)

        for key in ["models", "devices"] {
            var registry = try XCTUnwrap(acct["accountConnections"] as? [String: Any])
            var rows = try XCTUnwrap(registry["connections"] as? [[String: Any]])
            var values = try XCTUnwrap(rows[0][key] as? [[String: Any]])
            values[0]["extra"] = true
            rows[0][key] = values
            registry["connections"] = rows
            var snapshot = acct
            snapshot["accountConnections"] = registry
            var changed = baseObj
            changed["accountSnapshot"] = snapshot
            let data = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try AgentModelBootstrapWire.decode(from: data))
        }

        // 2. Rejects Google / non-model integration in accountSnapshot.accountConnections
        var googleAcct = acct
        googleAcct["accountConnections"] = [
            "profile": "atum.account-connections/1",
            "connections": [[
                "id": "google", "kind": "integration", "provider": "google", "custody": "cloud",
                "status": "connected",
                "reach": ["chat": "none", "work": "none", "agents": "all"],
            ]],
        ]
        var googleObj = baseObj
        googleObj["accountSnapshot"] = googleAcct
        let googleData = try JSONSerialization.data(withJSONObject: googleObj)
        XCTAssertThrowsError(try AgentModelBootstrapWire.decode(from: googleData),
                             "accountSnapshot.accountConnections must reject Google / non-model integrations")

        // 3. Per-plan facts cap: 64 facts succeed, 65 facts fail.
        func makeFacts(count: Int) -> [[String: Any]] {
            (0..<count).map { index in
                let id = String(format: "33333333-3333-4333-8333-%012x", index + 1)
                return [
                    "deviceServiceId": id, "provider": "codex", "status": "connected",
                    "observedAt": nowMs - 5_000, "displayName": "Mac \(index + 1)",
                    "liveness": "online", "livenessSource": "heartbeat",
                    "lastHeartbeatAt": nowMs - 2_000, "avgRttMs": 25,
                ]
            }
        }
        var plans64 = try XCTUnwrap(acct["plans"] as? [String: Any])
        var codex64 = try XCTUnwrap(plans64["codex"] as? [String: Any])
        codex64["facts"] = makeFacts(count: 64)
        codex64["rankedMachines"] = []
        plans64["codex"] = codex64
        var acct64 = acct
        acct64["plans"] = plans64
        var obj64 = baseObj
        obj64["accountSnapshot"] = acct64
        let decoded64 = try AgentModelBootstrapWire.decode(from: JSONSerialization.data(withJSONObject: obj64))
        XCTAssertEqual(decoded64.accountSnapshot?.codex.facts.count, 64)

        codex64["facts"] = makeFacts(count: 65)
        plans64["codex"] = codex64
        acct64["plans"] = plans64
        obj64["accountSnapshot"] = acct64
        XCTAssertThrowsError(
            try AgentModelBootstrapWire.decode(from: JSONSerialization.data(withJSONObject: obj64)),
            "more than 64 facts per plan must be rejected"
        )

        // 4. LiveModelBootstrapStore scopes ETag per (principals, includeAccount) and sends If-None-Match -> 304.
        let suite = "SubscriptionRelay10xETag.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = ContinuousClock().now
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults),
                                            now: { clock })

        let offerA = try makeOffer(agent: agentA, revision: 3)
        let destA = try makeDestination(agent: agentA, revision: 3)
        let offerB = try makeOffer(agent: agentB, revision: 3)
        let destB = try makeDestination(agent: agentB, revision: 3)
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        var seenCalls: [(principals: [NativeID], includeAccount: Bool, etag: String?)] = []

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, etag, _ in
                seenCalls.append((principals, includeAccount, etag))
                if principals == [self.agentA], includeAccount, etag == "\"etag-a-acct\"" {
                    return .notModified
                }
                let target = principals.first ?? self.agentA
                let record = AgentModelBootstrapRecord(
                    agentPrincipal: target,
                    offer: .value(target == self.agentA ? offerA : offerB),
                    destination: .value(target == self.agentA ? destA : destB),
                    workSelection: WorkModelSelectionSnapshot(revision: 3, selection: nil),
                    workSelectionState: .ready,
                    planEligibility: eligible,
                    planEligibilityState: .ready,
                    revision: 7
                )
                let responseETag = target == self.agentA
                    ? (includeAccount ? "\"etag-a-acct\"" : "\"etag-a-only\"")
                    : "\"etag-b\""
                return .batch(ModelBootstrapBatchResponse(
                    agents: [record],
                    account: includeAccount
                        ? PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                   accountConnections: AccountConnections(connections: []))
                        : nil,
                    snapshotRevision: 7,
                    etag: responseETag
                ))
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // First load for agentA (includeAccount: true) stores "etag-a-acct".
        _ = await store.bootstrap(for: agentA)
        XCTAssertEqual(seenCalls.count, 1)
        XCTAssertNil(seenCalls[0].etag)

        // Agent B does NOT send agentA's ETag!
        _ = await store.bootstrap(for: agentB)
        XCTAssertEqual(seenCalls.count, 2)
        XCTAssertEqual(seenCalls[1].principals, [agentB])
        XCTAssertNil(seenCalls[1].etag, "agentB must never send agentA's ETag")

        // After TTL expires (> 30 s), agentA (includeAccount: true) sends exact "etag-a-acct" and handles 304!
        clock = clock.advanced(by: .seconds(31))
        let refreshedA = await store.bootstrap(for: agentA)
        XCTAssertEqual(seenCalls.count, 3)
        XCTAssertEqual(seenCalls[2].principals, [agentA])
        XCTAssertEqual(seenCalls[2].includeAccount, true)
        XCTAssertEqual(seenCalls[2].etag, "\"etag-a-acct\"")
        XCTAssertEqual(refreshedA.offer, offerA)
        XCTAssertTrue(store.isAgentFresh(agentA), "304 Not Modified must refresh agent TTL")
    }

    // MARK: 7. Sol Round 2 Blockers (P1 #1-#4) & P2 Cleanups (#1-#2)

    func testSolR2_P1_1_DecodesFull0606PayloadWithAllNineEffortsExtendedEffortAndOpenCodeGoSelection() throws {
        let nowMs: Int64 = 1_796_500_000_000
        let allNineEfforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "ultrathink"]
        let baseData = try makeBootstrapWireJSON(agent: agentA, revision: 99, nowMs: nowMs)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        let agents = try XCTUnwrap(obj["agents"] as? [[String: Any]])
        var agentAObj = try XCTUnwrap(agents.first)

        // Agent A: realistic 0606 payload with ALL 9 frozen efforts + extended effort "xhigh" + Mac pin
        agentAObj["workSelection"] = [
            "revision": 14,
            "selection": [
                "provider": "atum-work",
                "plan": "codex",
                "model": "gpt-6.1",
                "effort": "xhigh",
                "deviceServiceId": macAirID.rawValue,
            ],
            "efforts": allNineEfforts,
        ]

        // Agent B: realistic 0606 payload with ALL 9 frozen efforts + OpenCode Go 1.6 selection
        let agentBData = try makeBootstrapWireJSON(agent: agentB, revision: 99, nowMs: nowMs)
        let agentBRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: agentBData) as? [String: Any])
        var agentBObj = try XCTUnwrap((agentBRoot["agents"] as? [[String: Any]])?.first)
        agentBObj["workSelection"] = [
            "revision": 6,
            "selection": [
                "provider": "atum-work",
                "plan": "opencode-go",
                "model": "opencode-go/deepseek-v4.1-flash",
                "deviceServiceId": macAirID.rawValue,
            ],
            "efforts": allNineEfforts,
        ]
        agentBObj["planEligibility"] = [
            "plans": [
                ["plan": "codex", "status": "connect", "models": [], "machines": []],
                ["plan": "claude", "status": "connect", "models": [], "machines": []],
                ["plan": "antigravity", "status": "connect", "models": [], "machines": []],
                [
                    "plan": "opencode-go",
                    "status": "selectable",
                    "models": [["id": "opencode-go/deepseek-v4.1-flash", "displayName": "DeepSeek V4.1 Flash"]],
                    "machines": [macAirID.rawValue],
                ],
            ],
        ]
        obj["agents"] = [agentAObj, agentBObj]

        // AccountSnapshot codex fact model carries extended efforts + defaultEffort, and opencode-go carries native model ID.
        var acct = try XCTUnwrap(obj["accountSnapshot"] as? [String: Any])
        var plans = try XCTUnwrap(acct["plans"] as? [String: Any])
        var codexPlan = try XCTUnwrap(plans["codex"] as? [String: Any])
        var codexFacts = try XCTUnwrap(codexPlan["facts"] as? [[String: Any]])
        codexFacts[0]["models"] = [[
            "id": "gpt-6.1",
            "displayName": "GPT-6.1",
            "efforts": ["low", "medium", "high", "xhigh", "ultra", "ultrathink"],
            "defaultEffort": "xhigh",
        ]]
        codexPlan["facts"] = codexFacts
        plans["codex"] = codexPlan
        plans["opencode-go"] = [
            "consent": [
                "provider": "opencode-go",
                "state": "on",
                "alsoWhenScheduled": false,
                "devices": [macAirID.rawValue],
            ],
            "facts": [[
                "deviceServiceId": macAirID.rawValue,
                "provider": "opencode-go",
                "status": "connected",
                "observedAt": nowMs - 10_000,
                "displayName": "MacBook Air",
                "liveness": "online",
                "livenessSource": "heartbeat",
                "lastHeartbeatAt": nowMs - 5_000,
                "models": [["id": "opencode-go/deepseek-v4.1-flash", "displayName": "DeepSeek V4.1 Flash"]],
            ]],
            "rankedMachines": [macAirID.rawValue],
        ]
        acct["plans"] = plans
        obj["accountSnapshot"] = acct

        let data = try JSONSerialization.data(withJSONObject: obj)
        let wire = try AgentModelBootstrapWire.decode(from: data)
        XCTAssertEqual(wire.agents.count, 2)

        let entryA = wire.agents[0]
        XCTAssertEqual(entryA.rawWorkEfforts.map(\.rawValue), allNineEfforts)
        XCTAssertEqual(entryA.rawWorkSelection?.plan, "codex")
        XCTAssertEqual(entryA.rawWorkSelection?.effort, .xhigh)
        XCTAssertEqual(entryA.rawWorkSelection?.deviceServiceID, macAirID)
        XCTAssertFalse(entryA.hasUnsupportedPhoneWorkSelection)

        let entryB = wire.agents[1]
        XCTAssertEqual(entryB.rawWorkEfforts.map(\.rawValue), allNineEfforts)
        XCTAssertEqual(entryB.rawWorkSelection?.plan, "opencode-go")
        XCTAssertEqual(entryB.rawWorkSelection?.model, "opencode-go/deepseek-v4.1-flash")
        XCTAssertNil(entryB.rawWorkSelection?.effort)
        XCTAssertTrue(entryB.hasUnsupportedPhoneWorkSelection)

        let batch = try wire.toBatchResponse(etag: "\"v99\"", now: Date(timeIntervalSince1970: Double(nowMs) / 1000))
        let recA = batch.agents[0]
        XCTAssertEqual(recA.workSelectionState, .ready)
        XCTAssertEqual(recA.workSelection?.revision, 14)
        XCTAssertEqual(recA.workSelection?.selection?.plan, .codex)
        XCTAssertEqual(recA.workSelection?.selection?.model, "gpt-6.1")
        XCTAssertNil(recA.workSelection?.selection?.effort, "extended effort projects cleanly to nil in 3-level UI controls")
        XCTAssertEqual(recA.workSelection?.efforts, [.low, .medium, .high])

        let recB = batch.agents[1]
        XCTAssertNil(recB.workSelection, "opencode-go selection must not falsely confirm cloud selection as ready/nil")
        XCTAssertEqual(recB.workSelectionState, .unavailable)
        XCTAssertEqual(recB.planEligibilityState, .ready)

        // Strict schema checks: opencode-go selection with an effort field must fail closed.
        var badGoObj = obj
        var badAgentB = agentBObj
        badAgentB["workSelection"] = [
            "revision": 6,
            "selection": [
                "provider": "atum-work",
                "plan": "opencode-go",
                "model": "opencode-go/deepseek-v4.1-flash",
                "effort": "high",
            ],
            "efforts": allNineEfforts,
        ]
        badGoObj["agents"] = [agentAObj, badAgentB]
        XCTAssertThrowsError(
            try AgentModelBootstrapWire.decode(from: JSONSerialization.data(withJSONObject: badGoObj)),
            "opencode-go selection with effort must be rejected per WorkRelaySelectionBody16Schema"
        )
    }

    func testSolR2_P1_2_AgentOnlyBootstrapPreservesCachedOnlineMacsAndNeverFabricatesOfflineMachines() async throws {
        let nowMs: Int64 = 1_796_500_000_000
        let nowDate = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let suite = "SubscriptionRelay10xP1_2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fullData = try makeBootstrapWireJSON(agent: agentA, revision: 20, nowMs: nowMs)
        let fullObj = try XCTUnwrap(JSONSerialization.jsonObject(with: fullData) as? [String: Any])

        // 1. Account-only payload for warmAccount (`agents: []`, full `accountSnapshot` with MacBook Air online).
        var accountOnlyObj = fullObj
        accountOnlyObj["agents"] = []
        let accountBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: accountOnlyObj)
        ).toBatchResponse(etag: "\"acct-20\"", now: nowDate)

        // 2. Agent-only payload (`accountSnapshot` omitted, ranked bare UUID `[macAirID]`).
        var agentOnlyObj = fullObj
        agentOnlyObj.removeValue(forKey: "accountSnapshot")
        let agentOnlyBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: agentOnlyObj)
        ).toBatchResponse(etag: "\"agentA-20\"", now: nowDate)

        // Verify wire conversion itself NEVER synthesizes fake `.offline` machines when accountSnapshot is absent.
        let wireRec = try XCTUnwrap(agentOnlyBatch.agents.first)
        XCTAssertEqual(wireRec.rankedMachineIDs[.codex], [macAirID])
        XCTAssertTrue(wireRec.planMachines[.codex]?.isEmpty ?? true,
                      "agent-only wire batch must not fabricate offline machines without facts")
        XCTAssertEqual(wireRec.planMachineStates[.codex], .unavailable,
                       "unresolved ranked UUIDs must not be marked .ready")

        // 3. Agent-only payload referencing a brand-new unknown Mac UUID with no facts anywhere.
        let unknownMacID = try NativeID("99999999-9999-4999-8999-999999999999")
        var unknownAgentObj = agentOnlyObj
        let unknownAgents = try XCTUnwrap(unknownAgentObj["agents"] as? [[String: Any]])
        var unknownRow = unknownAgents[0]
        unknownRow["agentPrincipal"] = agentB.rawValue
        var unknownOffer = try XCTUnwrap(unknownRow["cloudOffer"] as? [String: Any])
        unknownOffer["agentPrincipal"] = agentB.rawValue
        unknownRow["cloudOffer"] = unknownOffer
        var unknownDest = try XCTUnwrap(unknownRow["destinations"] as? [String: Any])
        unknownDest["agentPrincipal"] = agentB.rawValue
        unknownRow["destinations"] = unknownDest
        unknownRow["planEligibility"] = [
            "plans": [
                [
                    "plan": "codex",
                    "status": "selectable",
                    "models": [["id": "gpt-6.1", "displayName": "GPT-6.1"]],
                    "machines": [unknownMacID.rawValue],
                ],
                ["plan": "claude", "status": "unavailable", "models": [], "machines": []],
                ["plan": "antigravity", "status": "connect", "models": [], "machines": []],
                ["plan": "opencode-go", "status": "connect", "models": [], "machines": []],
            ],
        ]
        unknownAgentObj["agents"] = [unknownRow]
        let unknownAgentOnlyBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: unknownAgentObj)
        ).toBatchResponse(etag: "\"agentB-20\"", now: nowDate)

        var fetchLog: [(principals: [NativeID], includeAccount: Bool)] = []
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults))
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                fetchLog.append((principals, includeAccount))
                if principals.isEmpty {
                    return .batch(accountBatch)
                }
                if principals == [self.agentA] {
                    return .batch(agentOnlyBatch)
                }
                if principals == [self.agentB], !includeAccount {
                    return .batch(unknownAgentOnlyBatch)
                }
                // Follow-up includeAccount=1 also lacks a fact for unknownMacID.
                return .batch(unknownAgentOnlyBatch)
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // Warm account first so cached MacBook Air facts are fresh.
        await store.warmAccount()
        XCTAssertEqual(store.accountPlanMachines[.codex]?.first?.online, true)
        XCTAssertEqual(store.accountPlanMachines[.codex]?.first?.liveness, .online)

        // Agent A bootstrap runs with includeAccount=0 and MUST preserve MacBook Air's live/online status!
        let entryA = await store.bootstrap(for: agentA)
        XCTAssertEqual(fetchLog.count, 2, "resolved from fresh cached account facts with zero extra follow-up")
        XCTAssertEqual(fetchLog[1].includeAccount, false)
        XCTAssertEqual(entryA.planMachineStates[.codex], .ready)
        XCTAssertEqual(entryA.planMachines[.codex]?.count, 1)
        XCTAssertEqual(entryA.planMachines[.codex]?.first?.id, macAirID)
        XCTAssertEqual(entryA.planMachines[.codex]?.first?.name, "MacBook Air")
        XCTAssertEqual(entryA.planMachines[.codex]?.first?.online, true)
        XCTAssertEqual(entryA.planMachines[.codex]?.first?.liveness, .online)
        XCTAssertEqual(entryA.planMachines[.codex]?.first?.avgRttMs, 38)

        let pickerA = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        let rowsA = PhoneModelPickerProjection.workRows(state: pickerA.value)
        let rowA = try XCTUnwrap(rowsA.first { $0.id.plan == .codex && $0.id.model == "gpt-6.1" })
        XCTAssertTrue(rowA.selectable)
        XCTAssertFalse(rowA.macsOff, "reachable Mac must never be marked offline by agent-only bootstrap")

        // Agent B references unknownMacID: store attempts follow-up fetch, and when still missing
        // NEVER synthesizes an offline machine or marks the plan ready/macsOff.
        let entryB = await store.bootstrap(for: agentB)
        XCTAssertTrue(fetchLog.contains { $0.principals == [agentB] && $0.includeAccount == true },
                      "missing ranked UUID triggers bounded includeAccount=1 refresh")
        XCTAssertFalse(entryB.planMachines[.codex]?.contains { $0.id == unknownMacID } ?? false,
                       "missing fact must NEVER synthesize a fake offline machine")
        XCTAssertEqual(entryB.planMachineStates[.codex], .unavailable,
                       "missing fact must keep liveness unconfirmed (.unavailable), not .ready")
        let pickerB = try XCTUnwrap(store.sharedWorkSelection(for: agentB))
        let rowsB = PhoneModelPickerProjection.workRows(state: pickerB.value)
        let rowB = try XCTUnwrap(rowsB.first { $0.id.plan == .codex && $0.id.model == "gpt-6.1" })
        XCTAssertTrue(rowB.selectable)
        XCTAssertFalse(rowB.macsOff, "unconfirmed missing fact must not grey out selectable models as macsOff")
    }

    func testL5_ConsolidatedBootstrapReclaimsFullOverallDeadlineWithoutSubBudgetCutoff() async throws {
        let suite = "SubscriptionRelay10xL5Budget.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let offer = try makeOffer(agent: agentA, revision: 6)
        let destination = try makeDestination(agent: agentA, revision: 6)
        let selection = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .high))
        let workSnap = WorkModelSelectionSnapshot(revision: 6, selection: selection, efforts: [.low, .medium, .high])
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        let macAir = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: nil,
                                     liveness: .online, livenessSource: .heartbeat, lastHeartbeatAt: 1_765_000_000_000)

        var simulatedDelay: Duration = .milliseconds(500)
        var clock = ContinuousClock.now
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                try await Task.sleep(for: simulatedDelay)
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: workSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        planMachines: [.codex: [macAir]],
                        planMachineStates: [.codex: .ready],
                        revision: 6
                    )],
                    account: includeAccount
                        ? PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                   accountConnections: AccountConnections(connections: []))
                        : nil,
                    planMachines: [.codex: [macAir]],
                    planMachineStates: [.codex: .ready],
                    snapshotRevision: 6
                ))
            }
        )

        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // 1. Slow healthy cellular request (500 ms) exceeds the retired `overallLimit / 3` (300 ms)
        //    cap AND `sourceLimit` (350 ms), but stays inside `overallLimit` (900 ms) -> MUST SUCCEED!
        let slowHealthyBudget = PhoneModelPickerRead(sourceLimit: .milliseconds(350), overallLimit: .milliseconds(900))
        let entry = await store.bootstrap(for: agentA, budget: slowHealthyBudget)
        XCTAssertEqual(entry.offer, offer, "consolidated bootstrap must receive the full overallLimit, not cut off at overallLimit / 3")
        XCTAssertEqual(entry.offerState, .ready)
        XCTAssertEqual(entry.destination, destination)
        XCTAssertEqual(entry.destinationState, .ready)
        XCTAssertEqual(entry.workSelection, workSnap)
        XCTAssertEqual(entry.workSelectionState, .ready)
        XCTAssertEqual(entry.planEligibilityState, .ready)
        XCTAssertEqual(entry.planMachines[.codex], [macAir])
        XCTAssertEqual(entry.planMachineStates[.codex], .ready)
        XCTAssertTrue(entry.isOfferAuthoritativeForWrite)
        XCTAssertTrue(entry.isDestinationAuthoritativeForWrite)

        // 2. Truly hung request exceeding `overallLimit` times out cleanly at `overallDeadline`
        //    and preserves last verified cached state read-only without flashing error.
        clock = clock.advanced(by: .seconds(35))
        simulatedDelay = .seconds(5)
        let start = ContinuousClock().now
        let timedOut = await store.bootstrap(for: agentA, budget: PhoneModelPickerRead(overallLimit: .milliseconds(150)))
        let elapsed = start.duration(to: ContinuousClock().now)
        XCTAssertLessThan(elapsed, .milliseconds(500), "hung consolidated bootstrap must time out at overallDeadline")
        XCTAssertEqual(timedOut.offer, offer)
        XCTAssertEqual(timedOut.destination, destination)
        XCTAssertEqual(timedOut.offerState, .ready)
        XCTAssertEqual(timedOut.destinationState, .ready)
        XCTAssertFalse(timedOut.isOfferAuthoritativeForWrite)
        XCTAssertFalse(timedOut.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(timedOut.needsRevalidation)
    }

    func testL5_SolR1P1_ReconnectWarmsDegradedAccountEvenWhenActiveAgentIsFresh() async throws {
        let suite = "SubscriptionRelay10xL5Reconnect.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let offer = try makeOffer(agent: agentA, revision: 1)
        let destination = try makeDestination(agent: agentA, revision: 1)
        let selection = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .medium))
        let workSnap = WorkModelSelectionSnapshot(revision: 1, selection: selection, efforts: [.low, .medium, .high])
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        let macAir = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: nil,
                                     liveness: .online, livenessSource: .heartbeat, lastHeartbeatAt: 1_765_000_000_000)

        let clock = ContinuousClock.now
        var accountWarmCalls = 0
        var failAccountWarm = false
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                if principals.isEmpty && includeAccount {
                    accountWarmCalls += 1
                    if failAccountWarm {
                        struct OfflineError: Error {}
                        throw OfflineError()
                    }
                    return .batch(ModelBootstrapBatchResponse(
                        agents: [],
                        account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                           accountConnections: AccountConnections(connections: [])),
                        planMachines: [.codex: [macAir]],
                        planMachineStates: [.codex: .ready],
                        snapshotRevision: 2
                    ))
                }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: workSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        planMachines: [.codex: [macAir]],
                        planMachineStates: [.codex: .ready],
                        revision: 1
                    )],
                    account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                       accountConnections: AccountConnections(connections: [])),
                    planMachines: [.codex: [macAir]],
                    planMachineStates: [.codex: .ready],
                    snapshotRevision: 1
                ))
            }
        )

        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        let initial = await store.bootstrap(for: agentA)
        XCTAssertEqual(initial.offerState, .ready)

        failAccountWarm = true
        await store.warmAccount(force: true)
        XCTAssertEqual(accountWarmCalls, 1)
        XCTAssertTrue(store.entries[agentA]?.isFresh(at: clock, ttl: .seconds(30)) == true)

        failAccountWarm = false
        await store.recoverOnReconnect(activeAgentPrincipals: [agentA])
        XCTAssertEqual(accountWarmCalls, 2,
                       "reconnect must still warm degraded account facts even when the active agent entry is fresh")
    }

    func testL5_SolR1P1_FailedRankedDeviceRecoveryMarksDegradedAndRetriesWithAccount() async throws {
        let suite = "SubscriptionRelay10xL5Ranked.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let offer = try makeOffer(agent: agentA, revision: 1)
        let destination = try makeDestination(agent: agentA, revision: 1)
        let selection = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .medium))
        let workSnap = WorkModelSelectionSnapshot(revision: 1, selection: selection, efforts: [.low, .medium, .high])
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        let macAir = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: nil,
                                     liveness: .online, livenessSource: .heartbeat, lastHeartbeatAt: 1_765_000_000_000)
        let newMacID = try NativeID("00000000-0000-4000-8000-000000000099")
        let newMac = WorkPlanMachine(id: newMacID, plan: .codex, name: "Mac Studio", online: true, models: nil,
                                     liveness: .online, livenessSource: .heartbeat, lastHeartbeatAt: 1_765_000_000_000)

        let clock = ContinuousClock.now
        var failRankedFollowUp = true
        var includeAccountCalls: [Bool] = []
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                includeAccountCalls.append(includeAccount)
                if principals.isEmpty && includeAccount {
                    return .batch(ModelBootstrapBatchResponse(
                        agents: [],
                        account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                           accountConnections: AccountConnections(connections: [])),
                        planMachines: Dictionary(uniqueKeysWithValues: AccountPlan.allCases.map { ($0, $0 == .codex ? [macAir] : []) }),
                        planMachineStates: Dictionary(uniqueKeysWithValues: AccountPlan.allCases.map { ($0, .ready) }),
                        snapshotRevision: 1
                    ))
                }
                if includeAccount {
                    if failRankedFollowUp {
                        struct TimeoutError: Error {}
                        throw TimeoutError()
                    }
                    return .batch(ModelBootstrapBatchResponse(
                        agents: [AgentModelBootstrapRecord(
                            agentPrincipal: self.agentA,
                            offer: .value(offer),
                            destination: .value(destination),
                            workSelection: workSnap,
                            workSelectionState: .ready,
                            planEligibility: eligible,
                            planEligibilityState: .ready,
                            rankedMachineIDs: [.codex: [newMacID]],
                            revision: 2
                        )],
                        account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                           accountConnections: AccountConnections(connections: [])),
                        planMachines: Dictionary(uniqueKeysWithValues: AccountPlan.allCases.map { ($0, $0 == .codex ? [macAir, newMac] : []) }),
                        planMachineStates: Dictionary(uniqueKeysWithValues: AccountPlan.allCases.map { ($0, .ready) }),
                        snapshotRevision: 2
                    ))
                }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: workSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        rankedMachineIDs: [.codex: [newMacID]],
                        revision: 1
                    )],
                    account: nil,
                    planMachines: [:],
                    planMachineStates: [:],
                    snapshotRevision: 1
                ))
            }
        )

        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        await store.warmAccount(force: true)

        let degraded = await store.bootstrap(for: agentA)
        XCTAssertEqual(degraded.planMachineStates[.codex], .unavailable)
        XCTAssertTrue(degraded.degradedDomains.contains(.planMachines(.codex)),
                      "missing ranked machine fact must mark planMachines(.codex) degraded")
        XCTAssertTrue(degraded.needsRevalidation)
        XCTAssertFalse(degraded.isFresh(at: clock, ttl: .seconds(30)),
                       "unresolved ranked machine entry must not be considered fresh")

        failRankedFollowUp = false
        let callsBeforeRetry = includeAccountCalls.count
        let healed = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(Array(includeAccountCalls.dropFirst(callsBeforeRetry)), [true],
                       "next non-forced bootstrap must request includeAccount=1 directly to resolve missing ranked facts")
        XCTAssertEqual(healed.planMachineStates[.codex], .ready)
        XCTAssertEqual(healed.planMachines[.codex]?.map(\.id), [newMacID])
        XCTAssertFalse(healed.needsRevalidation)
        XCTAssertTrue(healed.isFresh(at: clock, ttl: .seconds(30)))
    }

    func testSolR2_P1_4_LateWorkAckAfterSheetDismissalOrAIConsentRevocationNeverEntersPlaceProjection() async throws {
        let suite = "SubscriptionRelay10xP1_4.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let choice1 = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .high))
        let choice2 = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.2", effort: .medium))
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1"), ("gpt-6.2", "GPT-6.2")]),
        ])

        var sheetOpen = true
        var aiConsentAllowed = true
        var pendingWriteContinuation: CheckedContinuation<WorkModelSelectionWriteResult, any Error>?
        var projectionCallbacks: [(NativeID, WorkModelSelectionSnapshot, NativeDispatchGate)] = []
        let placeLedger = AgentPlaceWorkReadbackLedger<NativeID>()

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .unavailable,
                        destination: .unavailable,
                        workSelection: WorkModelSelectionSnapshot(revision: 10, selection: nil, efforts: [.low, .medium, .high]),
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            },
            writeWorkSelection: { _, _, _, _ in
                try await withCheckedThrowingContinuation { cont in
                    pendingWriteContinuation = cont
                }
            }
        )

        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults))
        store.bind(
            accountID: "@alice:atum.test",
            transport: transport,
            allowsWorkReads: { aiConsentAllowed },
            onWorkSelectionSaved: { principal, snapshot, liveFence in
                projectionCallbacks.append((principal, snapshot, liveFence))
            },
            isCurrent: { true }
        )
        _ = await store.bootstrap(for: agentA)
        let picker1 = try XCTUnwrap(store.sharedWorkSelection(for: agentA))

        // Scenario 1: Sheet is dismissed while Work write is in flight.
        let dismissedSaveTask = Task { @MainActor in
            await picker1.save(choice1, isWriteCurrent: { sheetOpen })
        }
        while pendingWriteContinuation == nil { await Task.yield() }
        sheetOpen = false
        pendingWriteContinuation?.resume(returning: .saved(WorkModelSelectionSnapshot(revision: 11, selection: choice1)))
        pendingWriteContinuation = nil
        await dismissedSaveTask.value

        XCTAssertTrue(projectionCallbacks.isEmpty,
                      "late Work ack after sheet dismissal must NEVER invoke place projection publication")
        XCTAssertNil(placeLedger.workReadbacks[agentA])
        XCTAssertNil(placeLedger.places[agentA])
        XCTAssertNil(store.entry(for: agentA)?.workSelection?.selection)

        // Scenario 2: AI consent is revoked while Work write is in flight.
        sheetOpen = true
        _ = await store.bootstrap(for: agentA, force: true)
        let picker2 = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        let revokedSaveTask = Task { @MainActor in
            await picker2.save(choice1, isWriteCurrent: { sheetOpen })
        }
        while pendingWriteContinuation == nil { await Task.yield() }
        aiConsentAllowed = false
        store.revokeWorkAccess()
        placeLedger.revokeWorkAccess()
        pendingWriteContinuation?.resume(returning: .saved(WorkModelSelectionSnapshot(revision: 12, selection: choice1)))
        pendingWriteContinuation = nil
        await revokedSaveTask.value

        XCTAssertTrue(projectionCallbacks.isEmpty,
                      "late Work ack after AI consent revocation must NEVER invoke place projection publication")
        XCTAssertNil(placeLedger.workReadbacks[agentA])
        XCTAssertNil(placeLedger.places[agentA])

        // Scenario 3: Save completes while open/consented, triggering projection read,
        // and THEN sheet dismisses (or consent revokes) BEFORE the projection network read settles.
        aiConsentAllowed = true
        sheetOpen = true
        _ = await store.bootstrap(for: agentA, force: true)
        let picker3 = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        let openSaveTask = Task { @MainActor in
            await picker3.save(choice2, isWriteCurrent: { sheetOpen })
        }
        while pendingWriteContinuation == nil { await Task.yield() }
        pendingWriteContinuation?.resume(returning: .saved(WorkModelSelectionSnapshot(revision: 13, selection: choice2)))
        pendingWriteContinuation = nil
        await openSaveTask.value

        XCTAssertEqual(projectionCallbacks.count, 1)
        let (cbPrincipal, cbSnapshot, liveFence) = try XCTUnwrap(projectionCallbacks.first)
        XCTAssertEqual(cbPrincipal, agentA)
        XCTAssertEqual(cbSnapshot.revision, 13)
        XCTAssertTrue(liveFence())

        // Starting loadPlace checks canAcceptWorkUpdate WITHOUT recording workReadbacks before network I/O!
        XCTAssertTrue(placeLedger.canAcceptWorkUpdate(cbSnapshot, for: agentA, isCurrent: liveFence))
        XCTAssertNil(placeLedger.workReadbacks[agentA],
                     "loadPlace must NEVER record workReadbacks before network reads settle")

        // Sheet dismisses mid-place-read -> liveFence turns false -> adopt refuses to touch projection state.
        sheetOpen = false
        XCTAssertFalse(liveFence())
        let adoptedAfterDismiss = placeLedger.adopt(
            place: .mac(name: "MacBook Air", machine: .laptop, online: true),
            work: cbSnapshot,
            for: agentA,
            isCurrent: liveFence
        )
        XCTAssertFalse(adoptedAfterDismiss)
        XCTAssertNil(placeLedger.workReadbacks[agentA],
                     "work readback must never enter projection state after sheet dismissal")
        XCTAssertNil(placeLedger.places[agentA])

        // Re-open sheet, then revoke AI consent mid-place-read -> liveFence turns false -> adopt refuses.
        sheetOpen = true
        aiConsentAllowed = false
        store.revokeWorkAccess()
        XCTAssertFalse(liveFence())
        let adoptedAfterRevoke = placeLedger.adopt(
            place: .mac(name: "MacBook Air", machine: .laptop, online: true),
            work: cbSnapshot,
            for: agentA,
            isCurrent: liveFence
        )
        XCTAssertFalse(adoptedAfterRevoke)
        XCTAssertNil(placeLedger.workReadbacks[agentA],
                     "work readback must never enter projection state after AI consent revocation")
        XCTAssertNil(placeLedger.places[agentA])
    }

    func testSolR2_P2_1_ScopedSinceRevisionPerScopeAndNonJSON404And501Unsupported() async throws {
        // Part A: Non-JSON 404 (HTML proxy page / empty body) and non-JSON 501 (text/plain) -> .unsupported
        let client = makeBootstrapTestClient([
            .init(status: 404, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html>404</html>".utf8)),
            .init(status: 404, headers: [:], body: Data()),
            .init(status: 501, headers: ["Content-Type": "text/plain"], body: Data("Not Implemented".utf8)),
        ])
        let html404 = try await client.agentModelBootstrap(principals: [agentA], includeAccount: true)
        XCTAssertEqual(html404, .unsupported, "HTML 404 must map to .unsupported, not invalidResponse")
        let empty404 = try await client.agentModelBootstrap(principals: [agentA], includeAccount: true)
        XCTAssertEqual(empty404, .unsupported, "empty-header 404 must map to .unsupported")
        let text501 = try await client.agentModelBootstrap(principals: [agentA], includeAccount: true)
        XCTAssertEqual(text501, .unsupported, "text/plain 501 must map to .unsupported")

        // Part B: Store scopes `sinceRevision` alongside `etag` per `(principals, includeAccount)`.
        let suite = "SubscriptionRelay10xP2_1.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = ContinuousClock().now
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults),
                                            now: { clock })

        let offerA = try makeOffer(agent: agentA, revision: 4)
        let destA = try makeDestination(agent: agentA, revision: 4)
        let offerB = try makeOffer(agent: agentB, revision: 4)
        let destB = try makeDestination(agent: agentB, revision: 4)
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        let account = PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                               accountConnections: AccountConnections(connections: []))

        var calls: [(principals: [NativeID], includeAccount: Bool, sinceRevision: Int64?, etag: String?)] = []
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, sinceRevision, etag, _ in
                calls.append((principals, includeAccount, sinceRevision, etag))
                if principals.isEmpty, includeAccount {
                    if sinceRevision == 10, etag == "\"acct-10\"" {
                        return .notModified
                    }
                    return .batch(ModelBootstrapBatchResponse(
                        agents: [],
                        account: account,
                        planMachines: [.codex: [], .claude: [], .antigravity: []],
                        planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready],
                        snapshotRevision: 10,
                        etag: "\"acct-10\""
                    ))
                }
                if principals == [self.agentA], !includeAccount {
                    if sinceRevision == 55, etag == "\"agentA-55\"" {
                        return .notModified
                    }
                    return .batch(ModelBootstrapBatchResponse(
                        agents: [AgentModelBootstrapRecord(
                            agentPrincipal: self.agentA,
                            offer: .value(offerA),
                            destination: .value(destA),
                            workSelection: WorkModelSelectionSnapshot(revision: 4, selection: nil),
                            workSelectionState: .ready,
                            planEligibility: eligible,
                            planEligibilityState: .ready,
                            revision: 55
                        )],
                        snapshotRevision: 55,
                        etag: "\"agentA-55\""
                    ))
                }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: self.agentB,
                        offer: .value(offerB),
                        destination: .value(destB),
                        workSelection: WorkModelSelectionSnapshot(revision: 4, selection: nil),
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        revision: 77
                    )],
                    snapshotRevision: 77,
                    etag: "\"agentB-77\""
                ))
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // 1. warmAccount caches (sinceRevision: 10, etag: "\"acct-10\"") under ([], true).
        await store.warmAccount()
        // 2. agentA (includeAccount: false) caches (sinceRevision: 55, etag: "\"agentA-55\"") under ([agentA], false).
        _ = await store.bootstrap(for: agentA)
        // 3. agentB (includeAccount: false) must NOT inherit agentA's or account's sinceRevision/etag.
        _ = await store.bootstrap(for: agentB)
        XCTAssertNil(calls[2].sinceRevision)
        XCTAssertNil(calls[2].etag)

        // 4. After TTL expires, warmAccount sends ITS OWN scope's sinceRevision=10 (NOT 55 or 77!) and gets 304!
        clock = clock.advanced(by: .seconds(31))
        await store.warmAccount()
        XCTAssertEqual(calls[3].principals, [])
        XCTAssertEqual(calls[3].includeAccount, true)
        XCTAssertEqual(calls[3].sinceRevision, 10, "account scope must use its own sinceRevision, not agentA/agentB's")
        XCTAssertEqual(calls[3].etag, "\"acct-10\"")

        // 5. Now account is fresh again; agentA re-validates under ([agentA], false) with ITS OWN sinceRevision=55!
        _ = await store.bootstrap(for: agentA)
        XCTAssertEqual(calls[4].principals, [agentA])
        XCTAssertEqual(calls[4].includeAccount, false)
        XCTAssertEqual(calls[4].sinceRevision, 55)
        XCTAssertEqual(calls[4].etag, "\"agentA-55\"")
    }

    func testSolR2_P2_2_StrictClaudeProviderSpellingInWorkSnapshotAccountConnections() throws {
        let nowMs: Int64 = 1_796_500_000_000
        let baseData = try makeBootstrapWireJSON(agent: agentA, revision: 8, nowMs: nowMs)
        let baseObj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        let baseAcct = try XCTUnwrap(baseObj["accountSnapshot"] as? [String: Any])

        func makeConnectionsPayload(id: String, provider: String) -> [String: Any] {
            [
                "profile": "atum.account-connections/1",
                "connections": [[
                    "id": id,
                    "kind": "plan",
                    "provider": provider,
                    "custody": "device",
                    "status": "connected",
                    "devices": [[
                        "deviceServiceId": macMiniID.rawValue,
                        "displayName": "Mac mini",
                        "status": "connected",
                        "observedAt": nowMs - 5_000,
                    ]],
                    "models": [["id": "claude-sonnet-4.6", "displayName": "Claude Sonnet 4.6"]],
                    "reach": ["chat": "relay", "work": "native", "agents": "all"],
                ]],
            ]
        }

        // 1. Canonical id="claude", provider="claude" succeeds in strict WorkSnapshotAccountConnectionsSchema.
        var canonicalAcct = baseAcct
        canonicalAcct["accountConnections"] = makeConnectionsPayload(id: "claude", provider: "claude")
        var canonicalObj = baseObj
        canonicalObj["accountSnapshot"] = canonicalAcct
        let decoded = try AgentModelBootstrapWire.decode(from: JSONSerialization.data(withJSONObject: canonicalObj))
        XCTAssertEqual(decoded.accountSnapshot?.accountConnections.connections.first?.id, "claude")
        XCTAssertEqual(decoded.accountSnapshot?.accountConnections.connections.first?.plan, .claude)

        // 2. Legacy provider="claude-plan" on a "claude" row MUST be rejected by strict snapshot decoder.
        var mismatchAcct = baseAcct
        mismatchAcct["accountConnections"] = makeConnectionsPayload(id: "claude", provider: "claude-plan")
        var mismatchObj = baseObj
        mismatchObj["accountSnapshot"] = mismatchAcct
        XCTAssertThrowsError(
            try AgentModelBootstrapWire.decode(from: JSONSerialization.data(withJSONObject: mismatchObj)),
            "WorkSnapshotAccountConnectionsSchema must reject provider='claude-plan' on a 'claude' row"
        )

        // 3. Legacy id="claude-plan", provider="claude-plan" MUST also be rejected by strict snapshot decoder.
        var legacyPlanAcct = baseAcct
        legacyPlanAcct["accountConnections"] = makeConnectionsPayload(id: "claude-plan", provider: "claude-plan")
        var legacyPlanObj = baseObj
        legacyPlanObj["accountSnapshot"] = legacyPlanAcct
        XCTAssertThrowsError(
            try AgentModelBootstrapWire.decode(from: JSONSerialization.data(withJSONObject: legacyPlanObj)),
            "WorkSnapshotAccountConnectionsSchema must reject id/provider='claude-plan'"
        )

        // 4. Legacy AccountConnections registry decoder outside bootstrap stays unchanged and still accepts claude-plan.
        let legacyRegistryData = try JSONSerialization.data(
            withJSONObject: makeConnectionsPayload(id: "claude", provider: "claude-plan")
        )
        let legacyDecoded = try NativeAPI.decode(AccountConnections.self, from: legacyRegistryData)
        XCTAssertEqual(legacyDecoded.connections.first?.plan, .claude)
    }

    func testSolR3_P1_1_WarmPickerClearsCloudConfirmationAfterOpenCodeGoBootstrap() async throws {
        let nowMs: Int64 = 1_796_500_000_000
        let nowDate = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let suite = "SubscriptionRelay10xR3P1_1.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 1. First bootstrap confirms a cloud selection (`selection: nil`, `readState: .ready`).
        let baseData = try makeBootstrapWireJSON(agent: agentA, revision: 10, nowMs: nowMs)
        var cloudObj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var cloudAgents = try XCTUnwrap(cloudObj["agents"] as? [[String: Any]])
        cloudAgents[0]["workSelection"] = [
            "revision": 10,
            "selection": NSNull(),
            "efforts": ["low", "medium", "high"],
        ]
        cloudObj["agents"] = cloudAgents
        let cloudBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: cloudObj)
        ).toBatchResponse(etag: "\"cloud-10\"", now: nowDate)

        // 2. Next bootstrap reports an `opencode-go` selection (unsupported on phone Work controls).
        var goObj = try XCTUnwrap(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        goObj["snapshotRevision"] = 11
        var goAgents = try XCTUnwrap(goObj["agents"] as? [[String: Any]])
        goAgents[0]["workSelection"] = [
            "revision": 11,
            "selection": [
                "provider": "atum-work",
                "plan": "opencode-go",
                "model": "opencode-go/deepseek-v4.1-flash",
            ],
            "efforts": ["low", "medium", "high"],
        ]
        goObj["agents"] = goAgents
        let goBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: goObj)
        ).toBatchResponse(etag: "\"go-11\"", now: nowDate)

        var fetchCount = 0
        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(ttl: .seconds(30), durableCache: AgentModelBootstrapCache(defaults: defaults),
                                            now: { clock })
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { _, _, revision, tag, _ in
                fetchCount += 1
                if fetchCount == 3 {
                    XCTAssertEqual(revision, 11)
                    XCTAssertEqual(tag, #""go-11""#)
                    return .notModified
                }
                return .batch(fetchCount == 1 ? cloudBatch : goBatch)
            }
        )
        store.bind(accountID: "acct-r3-1", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        _ = await store.bootstrap(for: agentA, force: true)
        XCTAssertNotNil(picker.value?.readySnapshot)
        XCTAssertTrue(
            PhoneModelPickerProjection.cloudSelectionConfirmed(work: picker.value, expectsWork: true),
            "warm picker starts with confirmed cloud selection"
        )

        clock = clock.advanced(by: .seconds(31))
        _ = await store.bootstrap(for: agentA, force: true)
        XCTAssertEqual(picker.value?.readState, .unavailable)
        XCTAssertNil(picker.value?.readySnapshot)
        XCTAssertFalse(
            PhoneModelPickerProjection.cloudSelectionConfirmed(work: picker.value, expectsWork: true),
            "warm picker must not keep cloud confirmed after an opencode-go Work selection"
        )
        clock = clock.advanced(by: .seconds(31))
        let refreshed = await store.bootstrap(for: agentA)
        XCTAssertEqual(fetchCount, 3)
        XCTAssertEqual(refreshed.workSelectionState, .unavailable)
        XCTAssertTrue(refreshed.isSettled, "304 must preserve an unsupported selection without reopening loading")
    }

    func testSolR3_P1_2_SuccessfulSaveFollowedByComposerRecordConfirmedSelectionPreservesPlaceFence() async throws {
        let choice = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1", effort: .high))
        let initial = WorkModelSelectionSnapshot(revision: 5, selection: nil, efforts: [.low, .medium, .high])
        let saved = WorkModelSelectionSnapshot(revision: 6, selection: choice, efforts: [])
        let eligibility = try decodeEligibility([
            (AccountPlan.codex.rawValue, "selectable", [("gpt-6.1", "GPT-6.1")]),
        ])

        let sheetCurrent = OSAllocatedUnfairLock(initialState: true)
        var capturedFence: NativeDispatchGate?
        var capturedSaved: WorkModelSelectionSnapshot?
        let picker = PhoneModelPickerWorkSelection(
            agentPrincipal: agentA,
            readSelection: { _ in initial },
            readEligibility: { _ in eligibility },
            writeSelection: { _, _, _ in .saved(saved) },
            readMachines: { _, _ in [] },
            isCurrent: { true },
            onSaveCompleted: { snapshot, fence in
                capturedSaved = snapshot
                capturedFence = fence
            }
        )
        await picker.reload()
        await picker.save(choice, isWriteCurrent: { sheetCurrent.withLock { $0 } })

        let confirmed = try XCTUnwrap(picker.value?.readySnapshot)
        XCTAssertEqual(confirmed.revision, 6)
        XCTAssertEqual(confirmed.selection, choice)
        XCTAssertEqual(confirmed.efforts, [.low, .medium, .high])
        XCTAssertEqual(capturedSaved, confirmed)

        // Mirrors PhoneModelPicker.chooseWork -> onWorkSelection(saved) -> Composer.adopt(workSelection:).
        picker.recordConfirmedSelection(confirmed)

        let fence = try XCTUnwrap(capturedFence)
        XCTAssertTrue(
            fence(),
            "echoing the already-saved snapshot on the shared picker must not invalidate the save's place refresh fence"
        )

        // Closing the sheet still invalidates the fence immediately.
        sheetCurrent.withLock { $0 = false }
        XCTAssertFalse(fence())
    }

    func testSolR3_P2_ExpiredAccountFactsAreNotAdoptedAsCurrentDuringAgentOnlyBootstrap() async throws {
        let nowMs: Int64 = 1_796_500_000_000
        let nowDate = Date(timeIntervalSince1970: Double(nowMs) / 1000)
        let suite = "SubscriptionRelay10xR3P2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fullData = try makeBootstrapWireJSON(agent: agentA, revision: 30, nowMs: nowMs)
        let fullObj = try XCTUnwrap(JSONSerialization.jsonObject(with: fullData) as? [String: Any])
        var accountOnlyObj = fullObj
        accountOnlyObj["agents"] = []
        let accountBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: accountOnlyObj)
        ).toBatchResponse(etag: "\"acct-30\"", now: nowDate)

        var agentOnlyObj = fullObj
        agentOnlyObj.removeValue(forKey: "accountSnapshot")
        let agentOnlyBatch = try AgentModelBootstrapWire.decode(
            from: JSONSerialization.data(withJSONObject: agentOnlyObj)
        ).toBatchResponse(etag: "\"agentA-30\"", now: nowDate)

        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock }
        )
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                if principals.isEmpty {
                    return .batch(accountBatch)
                }
                if !includeAccount {
                    // Simulate account facts expiring while the agent-only request is in flight.
                    clock = clock.advanced(by: .seconds(35))
                    return .batch(agentOnlyBatch)
                }
                // Follow-up recovery fails so we verify expired facts are not presented as current.
                throw TransientNetworkError()
            }
        )
        store.bind(accountID: "acct-r3-p2", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        await store.warmAccount(force: true)
        XCTAssertEqual(store.accountPlanMachineStates[.codex], .ready)

        let entry = await store.bootstrap(for: agentA, force: true)
        XCTAssertEqual(
            entry.planMachineStates[.codex],
            .unavailable,
            "expired account facts must not be adopted as .ready during an agent-only bootstrap"
        )
    }

    // MARK: 8. Mobile Relay 10x Full Reliability & SWR Regressions (REQ-MOBILE-RELAY-10X-FULL-01)

    func testMobileRelay10x_TransientOfferDestinationWorkAndAccountFailuresNeverFlashErrorOverValidCachedModel() async throws {
        let suite = "MobileRelay10x.SWR.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = AgentModelBootstrapCache(defaults: defaults)
        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: cache,
            now: { clock },
            retryPolicy: .disabled
        )

        let offer = try makeOffer(agent: agentA, revision: 5)
        let destination = try makeDestination(agent: agentA, revision: 5)
        let claudeChoice = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        let workSnap = WorkModelSelectionSnapshot(revision: 9, selection: claudeChoice, efforts: [.low, .medium, .high])
        let eligible = try decodeEligibility([
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])
        let mini = WorkPlanMachine(id: macMiniID, plan: .claude, name: "Mac mini", online: true,
                                   models: ["claude-opus-5-5"])
        let enabledRelay = try NativeAPI.decode(ChatGPTRelayStatus.self, from: JSONSerialization.data(withJSONObject: [
            "profile": "atum.chatgpt-relay/1", "revision": 3, "state": "enabled",
            "deviceServiceId": macAirID.rawValue, "selectedAt": 1_765_000_000,
            "models": [[
                "id": "gpt-6.1", "displayName": "GPT-6.1", "efforts": ["low", "medium", "high"],
                "defaultEffort": "medium", "contextBudget": 200_000, "outputBudget": 32_000,
            ]],
        ]))
        let connectedGo = try NativeAPI.decode(ProviderConnectionsStatus.self, from: JSONSerialization.data(withJSONObject: [
            "profile": "atum.provider-connections/1", "revision": 2,
            "connections": [[
                "provider": "opencode_go", "state": "connected", "revision": 2,
                "models": [[
                    "id": "glm-5.2", "displayName": "GLM 5.2", "efforts": ["high"],
                    "defaultEffort": "high", "contextBudget": 200_000, "outputBudget": 32_000,
                ]],
                "modelPolicy": "subscription", "connectedAt": 1_765_000_000, "keyVersion": 1,
            ]],
        ]))
        let registry = AccountConnections(connections: [])

        var failAll = false
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                if failAll { throw TransientNetworkError() }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: workSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        planMachines: [.claude: [mini]],
                        planMachineStates: [.claude: .ready]
                    )],
                    account: includeAccount
                        ? PhoneSubscriptionAccount(chatGPT: enabledRelay, openCodeGo: connectedGo,
                                                   accountConnections: registry)
                        : nil,
                    planMachines: [.claude: [mini]],
                    planMachineStates: [.claude: .ready]
                ))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        let initial = await store.bootstrap(for: agentA)
        XCTAssertEqual(initial.offerState, .ready)
        XCTAssertEqual(initial.destinationState, .ready)
        XCTAssertEqual(initial.workSelectionState, .ready)
        XCTAssertEqual(initial.planEligibilityState, .ready)
        XCTAssertEqual(store.accountState.value?.chatGPTState, .ready)
        XCTAssertEqual(store.accountState.value?.openCodeGoState, .ready)
        XCTAssertEqual(store.accountState.value?.accountConnectionsState, .ready)
        XCTAssertTrue(store.isAgentFresh(agentA))
        XCTAssertTrue(store.isAccountFresh())

        // Expire TTL and fail EVERY backend endpoint transiently (simulating transient hiccup while texting works).
        clock = clock.advanced(by: .seconds(35))
        failAll = true
        let degraded = await store.bootstrap(for: agentA)

        // All verified snapshots & ready states MUST be preserved (zero error flash on chip or picker!).
        XCTAssertEqual(degraded.offer, offer)
        XCTAssertEqual(degraded.offerState, .ready)
        XCTAssertEqual(degraded.destination, destination)
        XCTAssertEqual(degraded.destinationState, .ready)
        XCTAssertEqual(degraded.workSelection, workSnap)
        XCTAssertEqual(degraded.workSelectionState, .ready)
        XCTAssertEqual(degraded.planEligibility, eligible)
        XCTAssertEqual(degraded.planEligibilityState, .ready)
        XCTAssertEqual(degraded.planMachines[.claude], [mini])
        XCTAssertEqual(degraded.planMachineStates[.claude], .ready)
        XCTAssertTrue(degraded.isStale)
        XCTAssertTrue(degraded.needsRevalidation)
        XCTAssertFalse(store.isAgentFresh(agentA))
        XCTAssertEqual(degraded.degradedDomains, [.offer, .destination, .workSelection, .planEligibility, .planMachines(.claude)])

        // Verified subscription account data MUST NOT be wiped or flipped to .failed on transient refresh failure.
        XCTAssertEqual(store.accountState.value?.chatGPT, enabledRelay)
        XCTAssertEqual(store.accountState.value?.chatGPTState, .ready)
        XCTAssertEqual(store.accountState.value?.openCodeGo, connectedGo)
        XCTAssertEqual(store.accountState.value?.openCodeGoState, .ready)
        XCTAssertEqual(store.accountState.value?.accountConnections, registry)
        XCTAssertEqual(store.accountState.value?.accountConnectionsState, .ready)
        XCTAssertTrue(store.accountState.hasDegradedSources)
        XCTAssertFalse(store.isAccountFresh(), "degraded account must not masquerade as fresh")
        let placeRead = await store.workSelection(for: agentA, revalidate: true)
        XCTAssertNil(placeRead, "a degraded selection may render but cannot verify the assistant's place")

        // Chip warning & cold error MUST stay nil/false over the valid active model!
        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        let workFace = try XCTUnwrap(PhoneModelPickerProjection.workFace(claudeChoice, reported: [], state: picker.value))
        let shown: PhoneModelPickerProjection.ChipShown = .work(workFace)
        XCTAssertNil(PhoneModelPickerProjection.chipWorkRelayGreyed(.claude, state: picker.value, hasCachedModel: true))
        XCTAssertNil(PhoneModelPickerProjection.chipWarning(
            shown,
            greyed: PhoneModelPickerProjection.chipWorkRelayGreyed(.claude, state: picker.value, hasCachedModel: true),
            lastFallback: nil,
            names: ManagedModelNames(offer: degraded.offer)
        ))
        XCTAssertFalse(PhoneModelPickerProjection.shouldShowChipColdError(
            shown: shown,
            destinationReadState: degraded.destinationState,
            workReadState: degraded.workSelectionState,
            workHasSnapshot: degraded.workSelection != nil,
            expectsWork: true,
            aiConsentAllowed: true,
            retryingSilently: false
        ))

        // Direct PhoneModelPickerWorkSelection transient eligibility failure over verified eligibility
        // MUST NOT flash .unavailable warning on the chip either.
        var failDirectElig = false
        let directPicker = PhoneModelPickerWorkSelection(agentPrincipal: agentA, calls: WorkSelectionCalls(
            read: { _, _ in workSnap },
            readEligibility: { _, _ in
                if failDirectElig { throw TransientNetworkError() }
                return eligible
            },
            write: { _, _, _, _ in .conflict }
        ), isCurrent: { true })
        await directPicker.reload()
        failDirectElig = true
        await directPicker.reload()
        XCTAssertEqual(directPicker.value?.eligibilityState, .failed)
        XCTAssertEqual(directPicker.value?.isEligibilityStale, true)
        XCTAssertNil(PhoneModelPickerProjection.workRelayGreyed(.claude, state: directPicker.value),
                     "stale verified selectable eligibility must not grey out a working plan")
        XCTAssertNil(PhoneModelPickerProjection.chipWorkRelayGreyed(.claude, state: directPicker.value, hasCachedModel: true))

        // Cold-launch durable SWR cache face + transient eligibility failure (planEligibility == nil)
        // MUST NOT flash a danger warning glyph on the chip either.
        let coldFailPicker = PhoneModelPickerWorkSelection(agentPrincipal: agentA, calls: WorkSelectionCalls(
            read: { _, _ in throw TransientNetworkError() },
            readEligibility: { _, _ in throw TransientNetworkError() },
            write: { _, _, _, _ in .conflict }
        ), isCurrent: { true })
        await coldFailPicker.reload()
        XCTAssertNil(PhoneModelPickerProjection.chipWorkRelayGreyed(.claude, state: coldFailPicker.value, hasCachedModel: true),
                     "durable cached Work chip face must not flash danger glyph on cold eligibility blip")
        XCTAssertEqual(PhoneModelPickerProjection.chipWorkRelayGreyed(.claude, state: coldFailPicker.value, hasCachedModel: false),
                       .unavailable, "without any cached model, cold eligibility failure remains honest")

        // Display-only cloud confirmation keeps cloud model visible during transient work refresh failures,
        // while strict write confirmation (`cloudSelectionConfirmed`) still fails closed.
        var failDirectWork = false
        let cloudPicker = PhoneModelPickerWorkSelection(agentPrincipal: agentA, calls: WorkSelectionCalls(
            read: { _, _ in
                if failDirectWork { throw TransientNetworkError() }
                return WorkModelSelectionSnapshot(revision: 4, selection: nil)
            },
            readEligibility: { _, _ in eligible },
            write: { _, _, _, _ in .conflict }
        ), isCurrent: { true })
        await cloudPicker.reload()
        failDirectWork = true
        await cloudPicker.reload()
        XCTAssertEqual(cloudPicker.value?.readState, .failed)
        XCTAssertFalse(PhoneModelPickerProjection.cloudSelectionConfirmed(work: cloudPicker.value, expectsWork: true))
        XCTAssertTrue(PhoneModelPickerProjection.cloudFaceConfirmedForDisplay(work: cloudPicker.value, expectsWork: true))
    }

    func testMobileRelay10x_PartialReadResiliencePreservesHealthyPortionAndNeverCollapsesPicker() async throws {
        let suite = "MobileRelay10x.Partial.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )

        let offerV1 = try makeOffer(agent: agentA, revision: 1)
        let destV1 = try makeDestination(agent: agentA, revision: 1)
        let destV2 = try makeDestination(agent: agentA, revision: 2)
        let codexChoice = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1"))
        let workV1 = WorkModelSelectionSnapshot(revision: 1, selection: nil)
        let workV2 = WorkModelSelectionSnapshot(revision: 2, selection: codexChoice)
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])
        let air = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: nil)
        let mini = WorkPlanMachine(id: macMiniID, plan: .claude, name: "Mac mini", online: true, models: nil)

        let phase = OSAllocatedUnfairLock(initialState: 1)
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                let isPhase1 = phase.withLock { $0 } == 1
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: isPhase1 ? .value(offerV1) : .failed,
                        destination: isPhase1 ? .value(destV1) : .value(destV2),
                        workSelection: isPhase1 ? workV1 : workV2,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        planMachines: isPhase1 ? [.codex: [air], .claude: [mini]] : [.codex: [air]],
                        planMachineStates: isPhase1
                            ? [.codex: .ready, .claude: .ready]
                            : [.codex: .ready, .claude: .failed]
                    ),
                ]))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)

        // Phase 2: offer & claude machines fail transiently while destination, workSelection, and codex succeed.
        clock = clock.advanced(by: .seconds(35))
        phase.withLock { $0 = 2 }
        let partial = await store.bootstrap(for: agentA)

        // Healthy updates land immediately!
        XCTAssertEqual(partial.destination, destV2)
        XCTAssertEqual(partial.destinationState, .ready)
        XCTAssertEqual(partial.workSelection, workV2)
        XCTAssertEqual(partial.workSelectionState, .ready)
        XCTAssertEqual(partial.planMachines[.codex], [air])
        XCTAssertEqual(partial.planMachineStates[.codex], .ready)

        // Failed portions preserve verified snapshots cleanly without erroring out the picker.
        XCTAssertEqual(partial.offer, offerV1)
        XCTAssertEqual(partial.offerState, .ready)
        XCTAssertEqual(partial.planMachines[.claude], [mini])
        XCTAssertEqual(partial.planMachineStates[.claude], .ready)
        XCTAssertEqual(partial.degradedDomains, [.offer, .planMachines(.claude)])
        XCTAssertTrue(partial.hasVerifiedModelData)
    }

    func testMobileRelay10x_SilentExponentialBackoffRetryRecoversOnceBackendSucceeds() async throws {
        // 1. Verify RetryPolicy exponential backoff + bounded jitter math.
        let policy = LiveModelBootstrapStore.RetryPolicy(
            maxAttempts: 3, baseDelay: .milliseconds(100), maxDelay: .milliseconds(350), jitterFactor: 0.25
        )
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 0.5), .milliseconds(100))
        XCTAssertEqual(policy.delay(forAttempt: 2, randomUnit: 0.5), .milliseconds(200))
        XCTAssertEqual(policy.delay(forAttempt: 3, randomUnit: 0.5), .milliseconds(350), "clamped to maxDelay")
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 0.0), .milliseconds(75), "lower jitter bound -25%")
        XCTAssertEqual(policy.delay(forAttempt: 1, randomUnit: 1.0), .milliseconds(125), "upper jitter bound +25%")

        // 2. Verify silent background retry recovers on attempt #2 without flashing cold error.
        let suite = "MobileRelay10x.RetryRecover.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let offer = try makeOffer(agent: agentA, revision: 12)
        let destination = try makeDestination(agent: agentA, revision: 12)
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        let workSnap = WorkModelSelectionSnapshot(revision: 12, selection: nil)

        var offerAttempts = 0
        var recordedDelays: [Duration] = []
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: policy,
            sleep: { delay in
                recordedDelays.append(delay)
                await Task.yield()
            },
            randomUnit: { 0.5 }
        )

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                offerAttempts += 1
                // Fail initial attempt (1) and first retry (2), succeed on second retry (3).
                if offerAttempts < 3 { throw TransientNetworkError() }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: workSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        let initial = await store.bootstrap(for: agentA)
        XCTAssertEqual(initial.offerState, .failed)
        XCTAssertTrue(store.isRetrying(agentA), "bounded silent retry must be scheduled after transient failure")
        XCTAssertFalse(PhoneModelPickerProjection.shouldShowChipColdError(
            shown: nil,
            destinationReadState: initial.destinationState,
            workReadState: initial.workSelectionState,
            workHasSnapshot: false,
            expectsWork: true,
            aiConsentAllowed: true,
            retryingSilently: store.isRetrying(agentA)
        ), "cold chip must wait quietly during bounded silent retries instead of flashing error immediately")

        await store.waitForPendingRetry(for: agentA)

        XCTAssertFalse(store.isRetrying(agentA))
        XCTAssertEqual(recordedDelays, [.milliseconds(100), .milliseconds(200)],
                       "exponential backoff delays must double across attempts and stop once healed")
        XCTAssertEqual(offerAttempts, 3)
        let healed = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertEqual(healed.offer, offer)
        XCTAssertEqual(healed.offerState, .ready)
        XCTAssertEqual(healed.destination, destination)
        XCTAssertEqual(healed.destinationState, .ready)
        XCTAssertEqual(healed.workSelection, workSnap)
        XCTAssertEqual(healed.workSelectionState, .ready)
        XCTAssertFalse(healed.needsRevalidation)
        XCTAssertTrue(store.isAgentFresh(agentA))
    }

    func testMobileRelay10x_ColdFailureWithEmptyCacheReportsHonestErrorAfterRetryExhaustion() async throws {
        let suite = "MobileRelay10x.ColdFail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var attempts = 0
        var delays: [Duration] = []
        let policy = LiveModelBootstrapStore.RetryPolicy(
            maxAttempts: 2, baseDelay: .milliseconds(50), maxDelay: .milliseconds(200), jitterFactor: 0
        )
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: policy,
            sleep: { delay in
                delays.append(delay)
                await Task.yield()
            },
            randomUnit: { 0.5 }
        )

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { _, _, _, _, _ in
                attempts += 1
                throw TransientNetworkError()
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)
        await store.waitForPendingRetry(for: agentA)

        // Bounded: 1 initial attempt + 2 silent retries = 3 total.
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(delays, [.milliseconds(50), .milliseconds(100)])
        XCTAssertFalse(store.isRetrying(agentA))

        let entry = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertNil(entry.offer)
        XCTAssertNil(entry.destination)
        XCTAssertNil(entry.workSelection)
        XCTAssertEqual(entry.offerState, .failed)
        XCTAssertEqual(entry.destinationState, .failed)
        XCTAssertEqual(entry.workSelectionState, .failed)
        XCTAssertEqual(entry.planEligibilityState, .failed)
        XCTAssertFalse(entry.hasVerifiedModelData)
        XCTAssertTrue(PhoneModelPickerProjection.shouldShowChipColdError(
            shown: nil,
            destinationReadState: entry.destinationState,
            workReadState: entry.workSelectionState,
            workHasSnapshot: false,
            expectsWork: true,
            aiConsentAllowed: true,
            retryingSilently: store.isRetrying(agentA)
        ), "cold failure with empty cache must report honest error after retries exhaust")
    }

    func testMobileRelay10x_FailedExplicitUserSaveStillSurfacesHonestError() async throws {
        let suite = "MobileRelay10x.ExplicitSaveFail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: .disabled
        )

        let codex = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1"))
        let claude = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5"))
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
            ("claude", "selectable", [("claude-opus-5-5", "Claude Opus 5.5")]),
        ])

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .unavailable,
                        destination: .unavailable,
                        workSelection: WorkModelSelectionSnapshot(revision: 4, selection: codex),
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            },
            writeWorkSelection: { _, _, _, _ in throw TransientNetworkError() }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)
        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        XCTAssertEqual(picker.value?.readySnapshot?.selection, codex)

        // Explicit user save fails -> MUST surface honest `.failed(.other)` saveState, never silently lie.
        await picker.save(claude)
        XCTAssertEqual(picker.value?.saveState, .failed(.other),
                       "explicit user save failure must remain honest and actionable")
        XCTAssertEqual(picker.value?.snapshot?.selection, codex,
                       "failed user save must keep the last verified model instead of pretending the new pick landed")
    }

    func testMobileRelay10x_ReconnectAndForegroundRecoveryHealsDegradedStateAndCancelsBackoffSleep() async throws {
        let suite = "MobileRelay10x.Reconnect.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let offerV1 = try makeOffer(agent: agentA, revision: 1)
        let offerV2 = try makeOffer(agent: agentA, revision: 2)
        let destV1 = try makeDestination(agent: agentA, revision: 1)
        let destV2 = try makeDestination(agent: agentA, revision: 2)
        let workV1 = WorkModelSelectionSnapshot(revision: 1, selection: nil)
        let workV2 = WorkModelSelectionSnapshot(revision: 2, selection: try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1")))
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])
        let registry = AccountConnections(connections: [])

        var clock = ContinuousClock.now
        var sleepCancelled = false
        var sleepEntered = false
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .init(maxAttempts: 3, baseDelay: .seconds(10), maxDelay: .seconds(30), jitterFactor: 0),
            sleep: { _ in
                sleepEntered = true
                try await withTaskCancellationHandler {
                    try await Task.sleep(for: .seconds(30))
                } onCancel: {
                    Task { @MainActor in sleepCancelled = true }
                }
            }
        )

        var backendMode = 1 // 1 = v1 ok, 2 = transient outage, 3 = recovered v2
        var recoveredReads = 0
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, _, _, _ in
                if backendMode == 2 { throw TransientNetworkError() }
                if backendMode == 3 { recoveredReads += 1 }
                let target = principals.first ?? self.agentA
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: target,
                        offer: .value(backendMode == 3 ? offerV2 : offerV1),
                        destination: .value(backendMode == 3 ? destV2 : destV1),
                        workSelection: backendMode == 3 ? workV2 : workV1,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    )],
                    account: includeAccount
                        ? PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil, accountConnections: registry)
                        : nil,
                    planMachines: [.codex: [], .claude: [], .antigravity: []],
                    planMachineStates: [.codex: .ready, .claude: .ready, .antigravity: .ready]
                ))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)

        // Expire TTL and fail transiently -> entry stays healthy-looking (SWR) while silent retry sleeps.
        clock = clock.advanced(by: .seconds(35))
        backendMode = 2
        let degraded = await store.bootstrap(for: agentA)
        XCTAssertEqual(degraded.offer, offerV1)
        XCTAssertEqual(degraded.offerState, .ready)
        XCTAssertTrue(degraded.needsRevalidation)
        for _ in 0..<50 where !sleepEntered { await Task.yield() }
        XCTAssertTrue(sleepEntered, "silent retry should be waiting in backoff sleep")

        // Network/foreground recovers -> single-flight `recoverOnReconnect` cancels backoff sleep and heals immediately!
        backendMode = 3
        let target = agentA
        async let r1: Void = store.recoverOnReconnect(activeAgentPrincipals: [target])
        async let r2: Void = store.recoverOnReconnect(activeAgentPrincipals: [target])
        _ = await (r1, r2)
        for _ in 0..<20 where !sleepCancelled { await Task.yield() }

        XCTAssertTrue(sleepCancelled, "reconnect recovery must cancel delayed backoff sleep immediately")
        XCTAssertEqual(recoveredReads, 1, "concurrent reconnect recoveries must coalesce single-flight")
        let healed = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertEqual(healed.offer, offerV2)
        XCTAssertEqual(healed.destination, destV2)
        XCTAssertEqual(healed.workSelection, workV2)
        XCTAssertFalse(healed.needsRevalidation)
        XCTAssertTrue(store.isAgentFresh(agentA))
        XCTAssertTrue(store.isAccountFresh())
        XCTAssertFalse(store.accountState.hasDegradedSources)
    }

    func testMobileRelay10x_SignOutAccountSwitchAndConsentRevocationCancelPendingRetriesAndClearCache() async throws {
        let suite = "MobileRelay10x.Fencing.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = AgentModelBootstrapCache(defaults: defaults)

        let aliceChoice = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        let aliceWorkFace = PhoneModelPickerProjection.WorkFace(selection: aliceChoice, name: "Claude Opus 5.5")
        let cloudFace = PhoneModelPickerProjection.ChipFace(
            name: "GPT-6 Luna", source: .atum, model: ManagedModelLineup.defaultAlias, effort: .medium
        )

        var sleepContinuations: [CheckedContinuation<Void, any Error>] = []
        var aliceReadCalls = 0
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: cache,
            retryPolicy: .init(maxAttempts: 3, baseDelay: .seconds(5), maxDelay: .seconds(10), jitterFactor: 0),
            sleep: { _ in
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        sleepContinuations.append(cont)
                    }
                } onCancel: {
                    Task { @MainActor in
                        while !sleepContinuations.isEmpty {
                            sleepContinuations.removeFirst().resume(throwing: CancellationError())
                        }
                    }
                }
            }
        )

        let failingAliceTransport = ModelBootstrapTransport(
            fetchBootstrap: { _, _, _, _, _ in
                aliceReadCalls += 1
                throw TransientNetworkError()
            }
        )

        // 1. Sign-out cancels pending retry & clears durable cache.
        cache.remember(.work(aliceWorkFace), effort: .high, selectionRevision: 5,
                       accountID: "@alice:atum.test", principal: agentA.rawValue)
        store.bind(accountID: "@alice:atum.test", transport: failingAliceTransport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)
        for _ in 0..<50 where sleepContinuations.isEmpty { await Task.yield() }
        XCTAssertTrue(store.isRetrying(agentA))
        let readsBeforeSignOut = aliceReadCalls

        store.reset(clearDurableCache: true, accountID: "@alice:atum.test")
        await Task.yield()
        XCTAssertFalse(store.isRetrying(agentA))
        XCTAssertNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentA.rawValue))
        XCTAssertEqual(aliceReadCalls, readsBeforeSignOut, "sign-out must prevent cancelled retry from firing reads")

        // 2. Account switch cancels Alice's pending retry & purges Alice's durable cache.
        cache.remember(.work(aliceWorkFace), effort: .high, selectionRevision: 6,
                       accountID: "@alice:atum.test", principal: agentA.rawValue)
        store.bind(accountID: "@alice:atum.test", transport: failingAliceTransport, allowsWorkReads: { true }, isCurrent: { true })
        _ = await store.bootstrap(for: agentA)
        for _ in 0..<50 where sleepContinuations.isEmpty { await Task.yield() }
        XCTAssertTrue(store.isRetrying(agentA))
        let readsBeforeSwitch = aliceReadCalls

        let bobOffer = try makeOffer(agent: agentA, revision: 20)
        let bobTransport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(bobOffer),
                        destination: .unavailable,
                        workSelection: WorkModelSelectionSnapshot(revision: 20, selection: nil),
                        workSelectionState: .ready,
                        planEligibility: try self.decodeEligibility([]),
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )
        store.bind(accountID: "@bob:atum.test", transport: bobTransport, allowsWorkReads: { true }, isCurrent: { true })
        await Task.yield()
        XCTAssertFalse(store.isRetrying(agentA))
        XCTAssertNil(cache.snapshot(accountID: "@alice:atum.test", principal: agentA.rawValue))
        XCTAssertEqual(aliceReadCalls, readsBeforeSwitch, "account switch must prevent Alice's retry from firing")

        // 3. AI consent revocation cancels pending retry, retires Work pickers, & clears durable .work face (keeping .cloud).
        var consentAllowed = true
        cache.remember(.work(aliceWorkFace), effort: .high, selectionRevision: 7,
                       accountID: "@bob:atum.test", principal: agentA.rawValue)
        cache.remember(.cloud(cloudFace), effort: .medium, selectionRevision: 7,
                       accountID: "@bob:atum.test", principal: agentB.rawValue)
        store.bind(accountID: "@bob:atum.test", transport: failingAliceTransport,
                   allowsWorkReads: { consentAllowed }, isCurrent: { true })
        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        _ = await store.bootstrap(for: agentA)
        for _ in 0..<50 where sleepContinuations.isEmpty { await Task.yield() }
        XCTAssertTrue(store.isRetrying(agentA))
        let readsBeforeRevoke = aliceReadCalls

        consentAllowed = false
        store.revokeWorkAccess()
        store.clearDurableWorkFaces()
        await Task.yield()
        XCTAssertFalse(store.isRetrying(agentA))
        XCTAssertNil(picker.value, "consent revocation must retire shared Work picker")
        XCTAssertNil(store.durableChipFace(for: agentA))
        XCTAssertNil(cache.snapshot(accountID: "@bob:atum.test", principal: agentA.rawValue))
        XCTAssertNotNil(cache.snapshot(accountID: "@bob:atum.test", principal: agentB.rawValue),
                        "clearing Work faces must preserve cloud faces")
        XCTAssertEqual(aliceReadCalls, readsBeforeRevoke, "consent revocation must cancel pending retry immediately")
    }

    // MARK: 6. Sol r1 Round 2 P1 Regressions (#1-#3)

    func testSolR1P1_1_FailedForcedRetryAndPassiveRefreshKeepDisplayVisibleWhileRefusingWriteConfirmation() async throws {
        let suite = "MobileRelay10x.SolR1P1_1.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )

        let offer = try makeOffer(agent: agentA, revision: 6)
        let destination = try makeDestination(agent: agentA, revision: 6)
        // Cached `nil` Work selection (cloud answering) — the exact trap where stale `.ready`
        // previously fooled `cloudSelectionConfirmed` into returning `true`!
        let nilWorkSnap = WorkModelSelectionSnapshot(revision: 6, selection: nil)
        let eligible = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
        ])
        let air = WorkPlanMachine(id: macAirID, plan: .codex, name: "MacBook Air", online: true, models: ["gpt-6.1"])
        let codexChoice = try XCTUnwrap(WorkModelSelection(plan: .codex, model: "gpt-6.1"))

        var failAll = false
        var writeCalls = 0
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                if failAll { throw TransientNetworkError() }
                return .batch(ModelBootstrapBatchResponse(
                    agents: [AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: nilWorkSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready,
                        planMachines: [.codex: [air]],
                        planMachineStates: [.codex: .ready]
                    )],
                    planMachines: [.codex: [air]],
                    planMachineStates: [.codex: .ready]
                ))
            },
            writeWorkSelection: { _, _, _, _ in
                writeCalls += 1
                return .conflict
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        let initial = await store.bootstrap(for: agentA)
        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        XCTAssertTrue(initial.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(initial.isWorkSelectionAuthoritativeForWrite)
        XCTAssertTrue(initial.isPlanEligibilityAuthoritativeForWrite)
        XCTAssertTrue(PhoneModelPickerProjection.cloudSelectionConfirmed(work: picker.value, expectsWork: true))

        // 1. Passive refresh failure (`force: false`) after TTL expiry:
        //    - Cached data stays visible for SWR display (no chip error flash).
        //    - Write authority fails closed (`cloudSelectionConfirmed == false`,
        //      `isDestinationAuthoritativeForWrite == false`, `picker.value?.readySnapshot == nil`,
        //      `picker.value?.eligibility == .unknown`, work rows non-selectable).
        clock = clock.advanced(by: .seconds(35))
        failAll = true
        let passiveDegraded = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(passiveDegraded.offer, offer)
        XCTAssertEqual(passiveDegraded.destination, destination)
        XCTAssertEqual(passiveDegraded.workSelection, nilWorkSnap)
        XCTAssertEqual(passiveDegraded.destinationState, .ready, "passive SWR preserves chip display state")
        XCTAssertFalse(passiveDegraded.isDestinationAuthoritativeForWrite,
                       "degraded cached destination must not be authoritative for writes")
        XCTAssertFalse(passiveDegraded.isWorkSelectionAuthoritativeForWrite)
        XCTAssertFalse(passiveDegraded.isPlanEligibilityAuthoritativeForWrite)
        XCTAssertEqual(picker.value?.isSelectionStale, true)
        XCTAssertNil(picker.value?.readySnapshot, "stale Work selection must not expose readySnapshot")
        XCTAssertFalse(PhoneModelPickerProjection.cloudSelectionConfirmed(work: picker.value, expectsWork: true),
                       "cached nil Work selection must NOT confirm cloud writes after failed refresh")
        XCTAssertTrue(PhoneModelPickerProjection.cloudFaceConfirmedForDisplay(work: picker.value, expectsWork: true),
                      "display-only SWR chip keeps cloud model visible without flashing error")
        XCTAssertEqual(picker.value?.eligibility, .unknown)
        XCTAssertTrue(picker.rows.allSatisfy { !$0.selectable }, "degraded Work rows remain read-only")
        await picker.save(codexChoice)
        XCTAssertEqual(writeCalls, 0, "must never dispatch write against degraded eligibility")

        // 2. Explicit Retry failure (`force: true`):
        //    - Cached data stays preserved for display (no blank screen).
        //    - Explicit failure state surfaces (`.failed`), AND all write gates fail closed!
        let forcedFailed = await store.bootstrap(for: agentA, force: true)
        XCTAssertEqual(forcedFailed.offer, offer, "cached offer stays visible for SWR display")
        XCTAssertEqual(forcedFailed.destination, destination, "cached destination stays visible for SWR display")
        XCTAssertEqual(forcedFailed.workSelection, nilWorkSnap, "cached Work snapshot stays visible")
        XCTAssertEqual(forcedFailed.destinationState, .failed,
                       "failed force: true retry must not leave stale destination labeled .ready")
        XCTAssertEqual(forcedFailed.workSelectionState, .failed,
                       "failed force: true retry must not leave stale Work selection labeled .ready")
        XCTAssertEqual(forcedFailed.planEligibilityState, .failed)
        XCTAssertFalse(forcedFailed.isDestinationAuthoritativeForWrite)
        XCTAssertFalse(forcedFailed.isWorkSelectionAuthoritativeForWrite)
        XCTAssertEqual(picker.value?.readState, .failed)
        XCTAssertEqual(picker.value?.isSelectionStale, true)
        XCTAssertNil(picker.value?.readySnapshot)
        XCTAssertFalse(PhoneModelPickerProjection.cloudSelectionConfirmed(work: picker.value, expectsWork: true),
                       "failed force: true retry must refuse write confirmation even for cached nil Work selection")
        XCTAssertTrue(PhoneModelPickerProjection.cloudFaceConfirmedForDisplay(work: picker.value, expectsWork: true))
        let cloudDest = try ManagedModelDestinationID("cloud")
        let readOnlyRows = PhoneModelPickerProjection.conversation(
            offer: forcedFailed.offer, destination: forcedFailed.destination,
            destinationID: cloudDest, destinationReady: forcedFailed.isDestinationAuthoritativeForWrite
        )
        XCTAssertFalse(readOnlyRows.isEmpty, "cached lineup stays visible on failed retry")
        XCTAssertTrue(readOnlyRows.allSatisfy { !$0.selectable && !$0.selected },
                      "stale destination after failed retry must render read-only and unchecked")

        // 3. Subsequent fresh Retry (`force: true`) succeeds -> write authority cleanly restored!
        failAll = false
        let healed = await store.bootstrap(for: agentA, force: true)
        XCTAssertTrue(healed.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(healed.isWorkSelectionAuthoritativeForWrite)
        XCTAssertTrue(healed.isPlanEligibilityAuthoritativeForWrite)
        XCTAssertEqual(picker.value?.isSelectionStale, false)
        XCTAssertEqual(picker.value?.readySnapshot, nilWorkSnap)
        XCTAssertTrue(PhoneModelPickerProjection.cloudSelectionConfirmed(work: picker.value, expectsWork: true))
    }

    func testSolR1P1_2_ColdPartialFailureWithNilWorkAndEmptyEligibilitySurfacesFailureNotInfiniteProgress() async throws {
        let suite = "MobileRelay10x.SolR1P1_2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var attempts = 0
        let policy = LiveModelBootstrapStore.RetryPolicy(
            maxAttempts: 2, baseDelay: .milliseconds(25), maxDelay: .milliseconds(100), jitterFactor: 0
        )
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: policy,
            sleep: { _ in await Task.yield() },
            randomUnit: { 0.5 }
        )

        let emptyEligibility = try decodeEligibility([
            ("codex", "connect", []),
            ("claude", "unavailable", []),
        ])
        let nilWorkSnap = WorkModelSelectionSnapshot(revision: 1, selection: nil)

        // Cold start: offer + destination fail, Work returns `nil` selection, eligibility has 0 selectable rows.
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                attempts += 1
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .failed,
                        destination: .failed,
                        workSelection: nilWorkSnap,
                        workSelectionState: .ready,
                        planEligibility: emptyEligibility,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })
        let initial = await store.bootstrap(for: agentA)

        // MUST NOT treat `nil` Work selection + empty eligibility as renderable picker content!
        XCTAssertEqual(initial.workSelection, nilWorkSnap)
        XCTAssertEqual(initial.planEligibility, emptyEligibility)
        XCTAssertFalse(initial.hasRenderableModelContent,
                       "nil Work selection + empty eligibility yields 0 picker rows and is NOT renderable content")
        XCTAssertFalse(initial.hasVerifiedModelData,
                       "hasVerifiedModelData must not mask empty cold partial failure as usable content")
        XCTAssertTrue(store.isRetrying(agentA), "bounded silent retry runs for failed offer/destination")

        // Wait for bounded retries to exhaust (1 initial + 2 retries = 3).
        await store.waitForPendingRetry(for: agentA)
        XCTAssertEqual(attempts, 3)
        XCTAssertFalse(store.isRetrying(agentA))

        let exhausted = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertEqual(exhausted.offerState, .failed)
        XCTAssertEqual(exhausted.destinationState, .failed)
        XCTAssertFalse(exhausted.hasRenderableModelContent,
                       "after retry exhaustion with 0 renderable rows, picker must transition to Retry failure state")
        XCTAssertFalse(exhausted.hasVerifiedModelData)
        let picker = try XCTUnwrap(store.sharedWorkSelection(for: agentA))
        XCTAssertTrue(picker.rows.isEmpty, "0 work rows to render")

        // Contrast: once an actual selectable Work model lands, `hasRenderableModelContent` becomes true.
        let selectableEligibility = try decodeEligibility([
            ("codex", "selectable", [("gpt-6.1", "GPT-6.1")]),
        ])
        store.applyBootstrap(ModelBootstrapBatchResponse(agents: [
            AgentModelBootstrapRecord(
                agentPrincipal: agentA,
                planEligibility: selectableEligibility,
                planEligibilityState: .ready
            ),
        ]))
        let withWorkRow = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertTrue(withWorkRow.hasRenderableModelContent)
        XCTAssertFalse(picker.rows.isEmpty)
    }

    func testSolR1P1_3_PresentationTeardownCancelsRetriesAndCancelledDeferNeverClearsReplacementTask() async throws {
        let suite = "MobileRelay10x.SolR1P1_3.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Part A: Presentation / room teardown via `acquireRetryInterest` / `releaseRetryInterest`
        // cancels active retries immediately and prevents late-finishing reads from spawning orphans.
        var sleepCount = 0
        var sleepContinuations: [CheckedContinuation<Void, any Error>] = []
        var readCalls = 0
        let storeA = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: .init(maxAttempts: 3, baseDelay: .seconds(5), maxDelay: .seconds(10), jitterFactor: 0),
            sleep: { _ in
                sleepCount += 1
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        sleepContinuations.append(cont)
                    }
                } onCancel: {
                    Task { @MainActor in
                        while !sleepContinuations.isEmpty {
                            sleepContinuations.removeFirst().resume(throwing: CancellationError())
                        }
                    }
                }
            }
        )

        var holdOfferRead = false
        var releaseOfferRead: CheckedContinuation<Void, Never>?
        let failingTransport = ModelBootstrapTransport(
            fetchBootstrap: { _, _, _, _, _ in
                readCalls += 1
                if holdOfferRead {
                    await withCheckedContinuation { releaseOfferRead = $0 }
                }
                throw TransientNetworkError()
            }
        )

        storeA.bind(accountID: "@minh:atum.test", transport: failingTransport, allowsWorkReads: { true }, isCurrent: { true })

        // Two co-owners (e.g. Composer + Picker sheet): releasing only the picker keeps retry alive
        // while Composer is still mounted; releasing Composer cancels the retry immediately.
        let composerLease = storeA.acquireRetryInterest(for: agentA)
        let pickerLease = storeA.acquireRetryInterest(for: agentA)
        _ = await storeA.bootstrap(for: agentA)
        for _ in 0..<50 where sleepCount == 0 { await Task.yield() }
        XCTAssertTrue(storeA.isRetrying(agentA))

        storeA.releaseRetryInterest(pickerLease, for: agentA)
        XCTAssertTrue(storeA.isRetrying(agentA), "retry stays active while composer still holds a lease")

        let readsBeforeComposerLeave = readCalls
        storeA.releaseRetryInterest(composerLease, for: agentA)
        await Task.yield()
        XCTAssertFalse(storeA.isRetrying(agentA), "releasing last presentation lease must cancel pending retry immediately")
        XCTAssertEqual(readCalls, readsBeforeComposerLeave)

        // Teardown DURING an in-flight failing bootstrap must NOT schedule an orphaned retry when it finishes!
        let sheetLease = storeA.acquireRetryInterest(for: agentA)
        holdOfferRead = true
        let inFlightTask = Task { await storeA.bootstrap(for: agentA, force: true) }
        while releaseOfferRead == nil { await Task.yield() }
        storeA.releaseRetryInterest(sheetLease, for: agentA)
        holdOfferRead = false
        releaseOfferRead?.resume()
        _ = await inFlightTask.value
        XCTAssertFalse(storeA.isRetrying(agentA),
                       "bootstrap finishing after presentation teardown must not schedule an orphaned retry")

        // Part B: Cancelled retry task's `defer` MUST NOT clear a replacement retry task's handle
        // or `retryingAgents` entry within the SAME account generation!
        var sleep1Entered = false
        var sleep1Cancelled = false
        var releaseSleep1Exit: CheckedContinuation<Void, Never>?
        var releaseSleep2: CheckedContinuation<Void, any Error>?
        var sleepIndex = 0
        var shouldHeal = false
        let offer = try makeOffer(agent: agentA, revision: 9)
        let destination = try makeDestination(agent: agentA, revision: 9)
        let workSnap = WorkModelSelectionSnapshot(revision: 9, selection: nil)
        let eligible = try decodeEligibility([("codex", "selectable", [("gpt-6.1", "GPT-6.1")])])

        let storeB = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: .init(maxAttempts: 2, baseDelay: .milliseconds(50), maxDelay: .milliseconds(100), jitterFactor: 0),
            sleep: { _ in
                sleepIndex += 1
                let idx = sleepIndex
                if idx == 1 {
                    // Task 1: observe cancellation, then DELIBERATELY delay exit so Task 2 is already
                    // installed in `agentRetryTasks[agentA]` before Task 1's `defer` runs!
                    sleep1Entered = true
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { cont in
                            releaseSleep1Exit = cont
                        }
                    } onCancel: {
                        Task { @MainActor in sleep1Cancelled = true }
                    }
                    throw CancellationError()
                } else {
                    try await withCheckedThrowingContinuation { cont in
                        releaseSleep2 = cont
                    }
                }
            }
        )

        let raceTransport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                if !shouldHeal { throw TransientNetworkError() }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(offer),
                        destination: .value(destination),
                        workSelection: workSnap,
                        workSelectionState: .ready,
                        planEligibility: eligible,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        storeB.bind(accountID: "@minh:atum.test", transport: raceTransport, allowsWorkReads: { true }, isCurrent: { true })

        // 1. Initial failure schedules Retry Task 1 (blocks in sleep #1).
        _ = await storeB.bootstrap(for: agentA)
        for _ in 0..<50 where !sleep1Entered { await Task.yield() }
        XCTAssertTrue(storeB.isRetrying(agentA))

        // 2. Forced retry fails in the SAME generation -> cancels Task 1 (still paused before its `defer`)
        //    and installs Replacement Retry Task 2!
        _ = await storeB.bootstrap(for: agentA, force: true)
        for _ in 0..<50 where !sleep1Cancelled || releaseSleep2 == nil { await Task.yield() }
        XCTAssertTrue(sleep1Cancelled)
        XCTAssertNotNil(releaseSleep2, "replacement retry task #2 must be running")
        XCTAssertTrue(storeB.isRetrying(agentA))

        // 3. Now let cancelled Task 1 exit and execute its `defer`!
        releaseSleep1Exit?.resume()
        releaseSleep1Exit = nil
        for _ in 0..<20 { await Task.yield() }

        // Task 2's handle & `retryingAgents` membership MUST remain intact!
        XCTAssertTrue(storeB.isRetrying(agentA),
                      "cancelled Task 1's defer must NEVER clear replacement Task 2's retrying state")

        // 4. Backend recovers -> resume Task 2 and confirm `waitForPendingRetry` awaits Task 2 cleanly to heal!
        shouldHeal = true
        let waitTask = Task { await storeB.waitForPendingRetry(for: agentA) }
        releaseSleep2?.resume()
        releaseSleep2 = nil
        await waitTask.value

        XCTAssertFalse(storeB.isRetrying(agentA))
        XCTAssertEqual(storeB.entry(for: agentA)?.offer, offer)
        XCTAssertTrue(storeB.isAgentFresh(agentA))
    }

    // MARK: 7. Sol r2 Round 3 Residual P1 Regressions (#1-#2)

    func testSolR2P1_1_OfferFailureWhileDestinationSucceedsKeepsCachedRowsReadOnlyAndRefusesWrites() async throws {
        let suite = "MobileRelay10x.SolR2P1_1.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )

        let offerV1 = try makeOffer(agent: agentA, revision: 6)
        let offerV2 = try makeOffer(agent: agentA, revision: 9)
        let destV1 = try makeDestination(agent: agentA, revision: 6)
        let destV2 = try makeDestination(agent: agentA, revision: 7)
        let destV3 = try makeDestination(agent: agentA, revision: 8)
        let destV4 = try makeDestination(agent: agentA, revision: 9)
        let nilWorkSnap = WorkModelSelectionSnapshot(revision: 6, selection: nil)
        let emptyEligibility = try decodeEligibility([])
        let cloudDest = try ManagedModelDestinationID("cloud")

        var offerMode = 1 // 1 = offerV1, 0 = fail, 2 = offerV2
        var currentDest = destV1
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                let offerResult: PhoneModelPickerReadResult<ManagedModelSnapshot>
                switch offerMode {
                case 1: offerResult = .value(offerV1)
                case 2: offerResult = .value(offerV2)
                default: offerResult = .failed
                }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: offerResult,
                        destination: .value(currentDest),
                        workSelection: nilWorkSnap,
                        workSelectionState: .ready,
                        planEligibility: emptyEligibility,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // Baseline: both offer & destination fresh -> Atum writes authorized in both pickers.
        let initial = await store.bootstrap(for: agentA)
        XCTAssertTrue(initial.isOfferAuthoritativeForWrite)
        XCTAssertTrue(initial.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(initial.isAtumWritable)
        XCTAssertEqual(initial.authoritativeOffer, offerV1)
        XCTAssertEqual(initial.authoritativeCloudEligibleAliases, Set(ManagedModelLineup.servedAliases))

        // 1. Passive refresh (`force: false`) after TTL expiry: destination succeeds (rev 7), offer FAILS.
        clock = clock.advanced(by: .seconds(35))
        offerMode = 0
        currentDest = destV2
        let passivePartial = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(passivePartial.offer, offerV1, "cached offer stays preserved for SWR display")
        XCTAssertEqual(passivePartial.destination, destV2)
        XCTAssertTrue(passivePartial.isDestinationAuthoritativeForWrite)
        XCTAssertFalse(passivePartial.isOfferAuthoritativeForWrite,
                       "stale cached offer must not remain write-authoritative after failed refresh")
        XCTAssertNil(passivePartial.authoritativeOffer)
        XCTAssertFalse(passivePartial.isAtumWritable,
                       "conversation picker must require fresh offer authority alongside destination")
        XCTAssertTrue(passivePartial.authoritativeCloudEligibleAliases.isEmpty,
                      "card picker must not adopt stale offer eligibility when offer refresh fails")

        let passiveConvRows = PhoneModelPickerProjection.conversation(
            offer: passivePartial.offer, destination: passivePartial.destination,
            destinationID: cloudDest, destinationReady: passivePartial.isAtumWritable,
            names: ManagedModelNames(offer: passivePartial.offer)
        )
        XCTAssertFalse(passiveConvRows.isEmpty, "cached Atum rows remain visible for SWR display")
        XCTAssertTrue(passiveConvRows.allSatisfy { !$0.selectable && !$0.selected },
                      "cached Atum rows stay read-only while offer is degraded")

        let passiveCardRows = PhoneModelPickerProjection.destination(
            destV2, destination: cloudDest,
            cloudEligibleAliases: passivePartial.authoritativeCloudEligibleAliases,
            destinationReady: passivePartial.isDestinationAuthoritativeForWrite,
            names: ManagedModelNames(offer: passivePartial.offer)
        )
        XCTAssertFalse(passiveCardRows.isEmpty, "card picker keeps cached offer names visible")
        XCTAssertTrue(passiveCardRows.allSatisfy { !$0.selectable },
                      "card picker refuses Atum writes when offer is degraded even though destination succeeded")

        // 2. Explicit Retry (`force: true`): destination succeeds (rev 8), offer FAILS.
        currentDest = destV3
        let forcedPartial = await store.bootstrap(for: agentA, force: true)
        XCTAssertEqual(forcedPartial.offer, offerV1, "cached offer stays visible on failed Retry")
        XCTAssertEqual(forcedPartial.offerState, .failed)
        XCTAssertTrue(forcedPartial.degradedDomains.contains(.offer))
        XCTAssertEqual(forcedPartial.destination, destV3)
        XCTAssertEqual(forcedPartial.destinationState, .ready)
        XCTAssertTrue(forcedPartial.isDestinationAuthoritativeForWrite)
        XCTAssertFalse(forcedPartial.isOfferAuthoritativeForWrite)
        XCTAssertNil(forcedPartial.authoritativeOffer)
        XCTAssertFalse(forcedPartial.isAtumWritable)
        XCTAssertTrue(forcedPartial.authoritativeCloudEligibleAliases.isEmpty)

        let forcedConvRows = PhoneModelPickerProjection.conversation(
            offer: forcedPartial.offer, destination: forcedPartial.destination,
            destinationID: cloudDest, destinationReady: forcedPartial.isAtumWritable,
            names: ManagedModelNames(offer: forcedPartial.offer)
        )
        XCTAssertFalse(forcedConvRows.isEmpty)
        XCTAssertTrue(forcedConvRows.contains { $0.displayName == "GPT-6 Luna" })
        XCTAssertTrue(forcedConvRows.allSatisfy { !$0.selectable && !$0.selected })

        let forcedCardRows = PhoneModelPickerProjection.destination(
            destV3, destination: cloudDest,
            cloudEligibleAliases: forcedPartial.authoritativeCloudEligibleAliases,
            destinationReady: forcedPartial.isDestinationAuthoritativeForWrite,
            names: ManagedModelNames(offer: forcedPartial.offer)
        )
        XCTAssertTrue(forcedCardRows.contains { $0.displayName == "GPT-6 Luna" })
        XCTAssertTrue(forcedCardRows.allSatisfy { !$0.selectable })
        XCTAssertFalse(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.hardAlias, snapshot: destV3, destination: cloudDest,
            cloudEligibleAliases: forcedPartial.authoritativeCloudEligibleAliases,
            names: ManagedModelNames(offer: forcedPartial.offer)
        ))

        // 3. Subsequent fresh Retry (`force: true`) succeeds for BOTH offer (rev 9) & destination (rev 9).
        offerMode = 2
        currentDest = destV4
        let healed = await store.bootstrap(for: agentA, force: true)
        XCTAssertTrue(healed.isOfferAuthoritativeForWrite)
        XCTAssertTrue(healed.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(healed.isAtumWritable)
        XCTAssertEqual(healed.authoritativeOffer, offerV2)
        XCTAssertEqual(healed.authoritativeCloudEligibleAliases, Set(ManagedModelLineup.servedAliases))
        XCTAssertTrue(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.hardAlias, snapshot: destV4, destination: cloudDest,
            cloudEligibleAliases: healed.authoritativeCloudEligibleAliases,
            names: ManagedModelNames(offer: healed.offer)
        ))
    }

    func testSolR3P1_UnavailableRetryKeepsCachedOfferAndDestinationReadOnly() async throws {
        let suite = "MobileRelay10x.SolR3P1.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var clock = ContinuousClock.now
        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            now: { clock },
            retryPolicy: .disabled
        )

        let offerV1 = try makeOffer(agent: agentA, revision: 6)
        let offerV2 = try makeOffer(agent: agentA, revision: 10)
        let destV1 = try makeDestination(agent: agentA, revision: 6)
        let destV2 = try makeDestination(agent: agentA, revision: 7)
        let destV3 = try makeDestination(agent: agentA, revision: 8)
        let destV4 = try makeDestination(agent: agentA, revision: 9)
        let nilWorkSnap = WorkModelSelectionSnapshot(revision: 6, selection: nil)
        let emptyEligibility = try decodeEligibility([])
        let cloudDest = try ManagedModelDestinationID("cloud")

        var offerOutcome: PhoneModelPickerReadResult<ManagedModelSnapshot> = .value(offerV1)
        var destOutcome: PhoneModelPickerReadResult<ManagedModelDestinationSnapshot> = .value(destV1)
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: offerOutcome,
                        destination: destOutcome,
                        workSelection: nilWorkSnap,
                        workSelectionState: .ready,
                        planEligibility: emptyEligibility,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // Baseline: fresh offer & destination -> Atum writes authorized.
        let initial = await store.bootstrap(for: agentA)
        XCTAssertTrue(initial.isOfferAuthoritativeForWrite)
        XCTAssertTrue(initial.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(initial.isAtumWritable)

        // 1. Passive refresh fails offer while destination succeeds -> cached offer stays read-only.
        clock = clock.advanced(by: .seconds(35))
        offerOutcome = .failed
        destOutcome = .value(destV2)
        let failedOffer = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(failedOffer.offer, offerV1)
        XCTAssertTrue(failedOffer.degradedDomains.contains(.offer))
        XCTAssertFalse(failedOffer.isOfferAuthoritativeForWrite)
        XCTAssertFalse(failedOffer.isAtumWritable)

        // 2. Next silent retry returns `.unavailable` for offer while destination refreshes ->
        //    must NOT clear `.offer` degradation while retaining the stale cached offer.
        clock = clock.advanced(by: .seconds(35))
        offerOutcome = .unavailable
        destOutcome = .value(destV3)
        let unavailableOfferRetry = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(unavailableOfferRetry.offer, offerV1, "cached offer remains visible for SWR display")
        XCTAssertEqual(unavailableOfferRetry.destination, destV3)
        XCTAssertTrue(unavailableOfferRetry.degradedDomains.contains(.offer),
                      "unavailable retry must not clear offer degradation while stale cached offer is retained")
        XCTAssertFalse(unavailableOfferRetry.isOfferAuthoritativeForWrite)
        XCTAssertNil(unavailableOfferRetry.authoritativeOffer)
        XCTAssertFalse(unavailableOfferRetry.isAtumWritable)
        XCTAssertTrue(unavailableOfferRetry.authoritativeCloudEligibleAliases.isEmpty)

        // 3. Symmetric check: destination returns `.unavailable` while offer succeeds ->
        //    retained cached destination stays degraded and read-only.
        clock = clock.advanced(by: .seconds(35))
        offerOutcome = .value(offerV2)
        destOutcome = .unavailable
        let unavailableDestRetry = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(unavailableDestRetry.offer, offerV2)
        XCTAssertEqual(unavailableDestRetry.destination, destV3)
        XCTAssertTrue(unavailableDestRetry.isOfferAuthoritativeForWrite)
        XCTAssertTrue(unavailableDestRetry.degradedDomains.contains(.destination),
                      "unavailable retry must keep cached destination degraded until a fresh value lands")
        XCTAssertFalse(unavailableDestRetry.isDestinationAuthoritativeForWrite)
        XCTAssertFalse(unavailableDestRetry.isAtumWritable)

        // 4. Fresh `.value` for both offer and destination restores full write authority.
        clock = clock.advanced(by: .seconds(35))
        offerOutcome = .value(offerV2)
        destOutcome = .value(destV4)
        let healed = await store.bootstrap(for: agentA, force: false)
        XCTAssertEqual(healed.offer, offerV2)
        XCTAssertEqual(healed.destination, destV4)
        XCTAssertTrue(healed.degradedDomains.isEmpty)
        XCTAssertTrue(healed.isOfferAuthoritativeForWrite)
        XCTAssertTrue(healed.isDestinationAuthoritativeForWrite)
        XCTAssertTrue(healed.isAtumWritable)
        XCTAssertTrue(PhoneModelPickerProjection.canSelectAtumModel(
            ManagedModelLineup.hardAlias, snapshot: destV4, destination: cloudDest,
            cloudEligibleAliases: healed.authoritativeCloudEligibleAliases,
            names: ManagedModelNames(offer: healed.offer)
        ))

        // 5. Cold `.unavailable` (when nothing was cached) still resolves to `.unavailable` without spurious degradation.
        offerOutcome = .unavailable
        destOutcome = .unavailable
        let coldUnavailable = await store.bootstrap(for: agentB, force: false)
        XCTAssertNil(coldUnavailable.offer)
        XCTAssertNil(coldUnavailable.destination)
        XCTAssertEqual(coldUnavailable.offerState, .unavailable)
        XCTAssertEqual(coldUnavailable.destinationState, .unavailable)
        XCTAssertTrue(coldUnavailable.degradedDomains.isEmpty)
    }

    func testSolR2P1_2_ForcedRetryWithZeroRowsSettlesFailedAndObservedEntryChangesOnRetryExhaustion() async throws {
        let suite = "MobileRelay10x.SolR2P1_2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var sleepContinuations: [CheckedContinuation<Void, any Error>] = []
        var shouldHeal = false
        let healedOffer = try makeOffer(agent: agentA, revision: 12)
        let healedDest = try makeDestination(agent: agentA, revision: 12)
        let healedWork = WorkModelSelectionSnapshot(revision: 12, selection: nil)
        let emptyEligibility = try decodeEligibility([])

        let store = LiveModelBootstrapStore(
            ttl: .seconds(30),
            durableCache: AgentModelBootstrapCache(defaults: defaults),
            retryPolicy: .init(maxAttempts: 2, baseDelay: .milliseconds(25), maxDelay: .milliseconds(50), jitterFactor: 0),
            sleep: { _ in
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        sleepContinuations.append(cont)
                    }
                } onCancel: {
                    Task { @MainActor in
                        while !sleepContinuations.isEmpty {
                            sleepContinuations.removeFirst().resume(throwing: CancellationError())
                        }
                    }
                }
            },
            randomUnit: { 0.5 }
        )

        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, _, _, _, _ in
                if !shouldHeal { throw TransientNetworkError() }
                return .batch(ModelBootstrapBatchResponse(agents: [
                    AgentModelBootstrapRecord(
                        agentPrincipal: principals.first ?? self.agentA,
                        offer: .value(healedOffer),
                        destination: .value(healedDest),
                        workSelection: healedWork,
                        workSelectionState: .ready,
                        planEligibility: emptyEligibility,
                        planEligibilityState: .ready
                    ),
                ]))
            }
        )

        store.bind(accountID: "@minh:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        func drainScheduledRetries() async {
            while store.isRetrying(agentA) {
                if !sleepContinuations.isEmpty {
                    sleepContinuations.removeFirst().resume()
                }
                await Task.yield()
            }
        }

        // 1. Initial cold load fails with zero rows -> silent retry starts (`isRetrying == true`).
        let coldEntry = await store.bootstrap(for: agentA, force: false)
        for _ in 0..<50 where sleepContinuations.isEmpty { await Task.yield() }
        XCTAssertFalse(coldEntry.hasRenderableModelContent)
        XCTAssertTrue(coldEntry.isRetrying)
        XCTAssertGreaterThan(coldEntry.retryRevision, 0)
        XCTAssertEqual(
            coldEntry.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: true),
            .loading,
            "initial cold load waits in .loading during bounded silent retry"
        )

        // Exhaust initial silent retries -> observed `AgentEntry` MUST change and settle to `.failed`.
        await drainScheduledRetries()
        await store.waitForPendingRetry(for: agentA)
        let afterInitialExhaust = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertNotEqual(afterInitialExhaust, coldEntry,
                          "retry exhaustion must mutate observed AgentEntry so .onChange(of: entry) always fires")
        XCTAssertFalse(afterInitialExhaust.isRetrying)
        XCTAssertGreaterThan(afterInitialExhaust.retryRevision, coldEntry.retryRevision)
        XCTAssertEqual(
            afterInitialExhaust.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: true),
            .failed
        )

        // 2. Explicit forced Retry (`force: true`) fails repeatedly with zero rows:
        //    - Card picker MUST settle directly to `.failed` (NEVER put explicit failed Retry back into `.loading`!).
        //    - When background retries later exhaust on repeated identical failures, observed `AgentEntry` STILL changes.
        let forced1 = await store.bootstrap(for: agentA, force: true)
        for _ in 0..<50 where sleepContinuations.isEmpty { await Task.yield() }
        XCTAssertFalse(forced1.hasRenderableModelContent)
        XCTAssertEqual(forced1.destinationState, .failed)
        XCTAssertTrue(forced1.isRetrying)
        XCTAssertGreaterThan(forced1.retryRevision, afterInitialExhaust.retryRevision)
        XCTAssertEqual(
            forced1.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: false),
            .failed,
            "explicit forced Retry failing with zero rows must settle immediately to .failed, never spin"
        )

        await drainScheduledRetries()
        await store.waitForPendingRetry(for: agentA)
        let afterForced1Exhaust = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertNotEqual(afterForced1Exhaust, forced1,
                          "exhaustion after repeated identical forced failures must still mutate observed AgentEntry")
        XCTAssertFalse(afterForced1Exhaust.isRetrying)
        XCTAssertGreaterThan(afterForced1Exhaust.retryRevision, forced1.retryRevision)
        XCTAssertEqual(
            afterForced1Exhaust.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: false),
            .failed
        )
        XCTAssertEqual(
            afterForced1Exhaust.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: true),
            .failed
        )

        // 3. Second repeated explicit forced Retry (`force: true`) also failing identically -> still `.failed`, never hangs.
        let forced2 = await store.bootstrap(for: agentA, force: true)
        for _ in 0..<50 where sleepContinuations.isEmpty { await Task.yield() }
        XCTAssertTrue(forced2.isRetrying)
        XCTAssertGreaterThan(forced2.retryRevision, afterForced1Exhaust.retryRevision)
        XCTAssertEqual(
            forced2.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: false),
            .failed
        )
        await drainScheduledRetries()
        await store.waitForPendingRetry(for: agentA)
        let afterForced2Exhaust = try XCTUnwrap(store.entry(for: agentA))
        XCTAssertNotEqual(afterForced2Exhaust, forced2)
        XCTAssertFalse(afterForced2Exhaust.isRetrying)
        XCTAssertEqual(
            afterForced2Exhaust.cardDestinationReadState(hasRenderableContent: false, allowSilentRetryLoading: true),
            .failed
        )

        // 4. Subsequent Retry once backend recovers -> cleanly settles to `.ready` with renderable content.
        shouldHeal = true
        let healed = await store.bootstrap(for: agentA, force: true)
        XCTAssertTrue(healed.hasRenderableModelContent)
        XCTAssertFalse(healed.isRetrying)
        XCTAssertEqual(
            healed.cardDestinationReadState(hasRenderableContent: true, allowSilentRetryLoading: false),
            .ready
        )
    }

    // MARK: Fixtures

    private func makeBootstrapTestClient(_ replies: [BootstrapURLProtocolStub.Reply]) -> NativeDomainClient {
        BootstrapURLProtocolStub.reset(replies)
        return NativeDomainClient(
            testAuthorization: { _ in "owner-bootstrap-fixture" },
            protocolClasses: [BootstrapURLProtocolStub.self]
        )
    }

    private func makeBootstrapWireJSON(agent: NativeID, revision: Int64, nowMs: Int64) throws -> Data {
        let digest = String(repeating: "a", count: 64)
        func offerRow(_ alias: String, _ name: String, _ providerModel: String) -> [String: Any] {
            [
                "alias": alias, "displayName": name, "providerModel": providerModel,
                "contextBudget": 120_000, "outputBudget": 16_384,
                "efforts": ["low", "medium", "high"], "defaultEffort": "medium",
                "cost": ["currency": "USD", "inputPerMtok": "1.00", "outputPerMtok": "2.00",
                         "maxTurnMicroProtons": 1],
                "eligibility": ["state": "ready"], "inputModalities": ["text"], "supportsTools": true,
            ]
        }
        let cloudOffer: [String: Any] = [
            "profile": "atum.model-choice/1.1", "agentPrincipal": agent.rawValue,
            "revision": 3, "source": "saved", "policyVersion": "2026-12-06.1", "policyDigest": digest,
            "choice": ["v": 2, "source": "atum", "model": ManagedModelLineup.defaultAlias, "effort": "medium"],
            "models": [
                offerRow(ManagedModelLineup.defaultAlias, "GPT-6 Luna", "openai/gpt-6-luna"),
                offerRow(ManagedModelLineup.hardAlias, "GPT-6.1 Terra", "openai/gpt-6.1-terra"),
            ],
            "runtimes": [["runtime": "cloud"]],
            "grant": ["profile": "atum.model-grant/1", "state": "active",
                      "alias": ManagedModelLineup.defaultAlias, "model": ManagedModelLineup.defaultAlias,
                      "effort": "medium", "policyDigest": digest, "contextBudget": 120_000,
                      "outputBudget": 16_384, "maxTurnMicroProtons": 1],
        ]
        let destinations: [String: Any] = [
            "profile": "atum.model-choice/1.5", "agentPrincipal": agent.rawValue,
            "revision": 5, "policyDigest": String(repeating: "b", count: 64),
            "recommended": ["source": "atum", "model": ManagedModelLineup.defaultAlias, "effort": "medium"],
            "choices": [],
            "dailyCap": ["dailyProtons": 0, "timeZone": "Asia/Ho_Chi_Minh",
                         "warningPercent": 80, "counts": "atum_billed_only"],
            "spend": ["day": "2026-12-06", "usedProtons": 0, "state": "normal", "notice": "none"],
        ]
        let accountSnapshot: [String: Any] = [
            "profile": "atum.work-account-snapshot/1",
            "issuedAt": nowMs,
            "snapshotRevision": revision,
            "accountConsent": [
                "state": "on",
                "alsoWhenScheduled": true,
                "revision": 2,
                "grantedAt": nowMs - 60_000,
                "pausedPlans": [],
            ],
            "plans": [
                "codex": [
                    "consent": ["provider": "codex", "state": "on", "alsoWhenScheduled": true, "devices": []],
                    "facts": [[
                        "deviceServiceId": macAirID.rawValue,
                        "provider": "codex",
                        "status": "connected",
                        "observedAt": nowMs - 10_000,
                        "displayName": "MacBook Air",
                        "liveness": "online",
                        "livenessSource": "heartbeat",
                        "lastHeartbeatAt": nowMs - 5_000,
                        "avgRttMs": 38,
                        "models": [["id": "gpt-6.1", "displayName": "GPT-6.1",
                                    "efforts": ["low", "medium", "high"], "defaultEffort": "medium"]],
                    ]],
                    "rankedMachines": [macAirID.rawValue],
                ],
                "claude": [
                    "consent": ["provider": "claude", "state": "on", "alsoWhenScheduled": true, "devices": []],
                    "facts": [[
                        "deviceServiceId": macMiniID.rawValue,
                        "provider": "claude",
                        "status": "connected",
                        "observedAt": nowMs - 10_000,
                        "displayName": "Mac mini",
                        "liveness": "sleeping",
                        "livenessSource": "heartbeat",
                        "lastHeartbeatAt": nowMs - 12_000,
                    ]],
                    "rankedMachines": [macMiniID.rawValue],
                ],
                "antigravity": [
                    "consent": ["provider": "antigravity", "state": "off", "alsoWhenScheduled": false, "devices": []],
                    "facts": [],
                    "rankedMachines": [],
                ],
                "opencode-go": [
                    "consent": ["provider": "opencode-go", "state": "off", "alsoWhenScheduled": false, "devices": []],
                    "facts": [],
                    "rankedMachines": [],
                ],
            ],
            "accountConnections": [
                "profile": "atum.account-connections/1",
                "connections": [],
            ],
            "subscriptions": [
                "chatGptRelay": [
                    "profile": "atum.chatgpt-relay/1",
                    "revision": 0,
                    "state": "disabled",
                    "models": [],
                ],
                "openCodeGo": [
                    "profile": "atum.provider-connections/1",
                    "revision": 0,
                    "connections": [[
                        "provider": "opencode_go",
                        "state": "disconnected",
                        "revision": 0,
                        "models": [],
                        "modelPolicy": "none",
                    ]],
                ],
            ],
        ]
        let payload: [String: Any] = [
            "profile": "atum.agent-model-bootstrap/1",
            "issuedAt": nowMs,
            "snapshotRevision": revision,
            "agents": [[
                "agentPrincipal": agent.rawValue,
                "cloudOffer": cloudOffer,
                "destinations": destinations,
                "workSelection": [
                    "revision": 11,
                    "selection": [
                        "provider": "atum-work",
                        "plan": "codex",
                        "model": "gpt-6.1",
                        "effort": "high",
                    ],
                    "efforts": ["low", "medium", "high"],
                ],
                "planEligibility": [
                    "plans": [
                        [
                            "plan": "codex",
                            "status": "selectable",
                            "models": [["id": "gpt-6.1", "displayName": "GPT-6.1"]],
                            "machines": [macAirID.rawValue],
                        ],
                        ["plan": "claude", "status": "unavailable", "models": [], "machines": []],
                        ["plan": "antigravity", "status": "connect", "models": [], "machines": []],
                        ["plan": "opencode-go", "status": "connect", "models": [], "machines": []],
                    ],
                ],
                "homePlacementSummary": [
                    "locationKind": "mac",
                    "deviceServiceId": macAirID.rawValue,
                    "homeEpoch": 2,
                    "placementRevision": 7,
                    "moveInProgress": false,
                ],
            ]],
            "accountSnapshot": accountSnapshot,
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private func decodeEligibility(_ rows: [(String, String, [(String, String)])]) throws
        -> WorkPlanEligibilitySnapshot {
        let plans: [[String: Any]] = rows.map { plan, status, models in
            [
                "plan": plan,
                "status": status,
                "models": models.map { ["id": $0.0, "displayName": $0.1] },
            ]
        }
        return try NativeAPI.decode(WorkPlanEligibilitySnapshot.self,
                                    from: JSONSerialization.data(withJSONObject: ["plans": plans]))
    }

    private func makeOffer(agent: NativeID, revision: Int) throws -> ManagedModelSnapshot {
        let digest = String(repeating: "a", count: 64)
        func row(_ alias: String, _ name: String, _ providerModel: String) -> [String: Any] {
            [
                "alias": alias, "displayName": name, "providerModel": providerModel,
                "contextBudget": 120_000, "outputBudget": 16_384,
                "efforts": ["low", "medium", "high"], "defaultEffort": "medium",
                "cost": ["currency": "USD", "inputPerMtok": "1.00", "outputPerMtok": "2.00",
                         "maxTurnMicroProtons": 1],
                "eligibility": ["state": "ready"], "inputModalities": ["text"], "supportsTools": true,
            ]
        }
        return try NativeAPI.decode(ManagedModelSnapshot.self, from: JSONSerialization.data(withJSONObject: [
            "profile": "atum.model-choice/1.1", "agentPrincipal": agent.rawValue,
            "revision": revision, "source": "saved", "policyVersion": "2026-12-06.1", "policyDigest": digest,
            "choice": ["v": 2, "source": "atum", "model": ManagedModelLineup.defaultAlias, "effort": "medium"],
            "models": [
                row(ManagedModelLineup.defaultAlias, "GPT-6 Luna", "openai/gpt-6-luna"),
                row(ManagedModelLineup.hardAlias, "GPT-6.1 Terra", "openai/gpt-6.1-terra"),
            ],
            "runtimes": [["runtime": "cloud"]],
            "grant": ["profile": "atum.model-grant/1", "state": "active",
                      "alias": ManagedModelLineup.defaultAlias, "model": ManagedModelLineup.defaultAlias,
                      "effort": "medium", "policyDigest": digest, "contextBudget": 120_000,
                      "outputBudget": 16_384, "maxTurnMicroProtons": 1],
        ]))
    }

    private func makeDestination(agent: NativeID, revision: Int) throws -> ManagedModelDestinationSnapshot {
        try NativeAPI.decode(ManagedModelDestinationSnapshot.self, from: JSONSerialization.data(withJSONObject: [
            "profile": "atum.model-choice/1.5", "agentPrincipal": agent.rawValue,
            "revision": revision, "policyDigest": String(repeating: "b", count: 64),
            "recommended": ["source": "atum", "model": ManagedModelLineup.defaultAlias, "effort": "medium"],
            "choices": [],
            "dailyCap": ["dailyProtons": 0, "timeZone": "Asia/Ho_Chi_Minh",
                         "warningPercent": 80, "counts": "atum_billed_only"],
            "spend": ["day": "2026-12-06", "usedProtons": 0, "state": "normal", "notice": "none"],
        ]))
    }
}

private final class BootstrapURLProtocolStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private struct State: Sendable {
        var queue: [Reply] = []
        var requests: [URLRequest] = []
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var requests: [URLRequest] {
        state.withLock(\.requests)
    }

    static func reset(_ replies: [Reply]) {
        state.withLock {
            $0.queue = replies
            $0.requests = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply: Reply? = Self.state.withLock {
            $0.requests.append(request)
            return $0.queue.isEmpty ? nil : $0.queue.removeFirst()
        }
        guard let url = request.url, let reply,
              let response = HTTPURLResponse(url: url, statusCode: reply.status,
                                             httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty {
            client?.urlProtocol(self, didLoad: reply.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
