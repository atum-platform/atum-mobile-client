import AtumChat
import Foundation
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
                group.addTask { @MainActor in
                    let value: String? = await budget.withinSource {
                        try? await Task.sleep(for: .milliseconds(600))
                        return plan
                    }
                    return (plan, value == plan)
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

        var offerCalls = 0
        var destCalls = 0
        var workSelCalls = 0
        var workEligCalls = 0
        var machineCalls: [AccountPlan: Int] = [:]
        var accountCalls = 0
        var workRevision: Int64 = 8

        let transport = ModelBootstrapTransport(
            readOffer: { _ in
                offerCalls += 1
                try? await Task.sleep(for: .milliseconds(120))
                return .value(offer)
            },
            readDestination: { _ in
                destCalls += 1
                try? await Task.sleep(for: .milliseconds(120))
                return .value(destination)
            },
            readWorkSelection: { _, _ in
                workSelCalls += 1
                try? await Task.sleep(for: .milliseconds(120))
                return WorkModelSelectionSnapshot(revision: workRevision, selection: selection,
                                                  efforts: [.low, .medium, .high])
            },
            readWorkEligibility: { _, _ in
                workEligCalls += 1
                try? await Task.sleep(for: .milliseconds(120))
                return eligible
            },
            readWorkMachines: { plan, _ in
                machineCalls[plan, default: 0] += 1
                try? await Task.sleep(for: .milliseconds(120))
                return plan == .codex ? [air] : []
            },
            writeWorkSelection: { _, next, rev, _ in
                workRevision = rev + 1
                return .saved(WorkModelSelectionSnapshot(revision: workRevision, selection: next,
                                                         efforts: [.low, .medium, .high]))
            },
            readAccount: {
                PhoneSubscriptionAccountReads(
                    chatGPT: {
                        accountCalls += 1
                        try? await Task.sleep(for: .milliseconds(120))
                        return nil
                    },
                    openCodeGo: { nil },
                    accountConnections: { AccountConnections(connections: []) }
                )
            }
        )

        store.bind(accountID: "@alice:atum.test", transport: transport, allowsWorkReads: { true }, isCurrent: { true })

        // Concurrent calls across ComposerModelChip + PhoneConversationModelPicker + AssistantCard + Projections
        // MUST coalesce into a SINGLE in-flight fan-out!
        async let chipLoad = store.bootstrap(for: agentA)
        async let pickerLoad = store.bootstrap(for: agentA)
        async let cardLoad = store.bootstrap(for: agentA)
        async let projWork = store.workSelection(for: agentA)
        let (e1, e2, e3, w4) = await (chipLoad, pickerLoad, cardLoad, projWork)

        XCTAssertEqual(offerCalls, 1, "offer read must coalesce")
        XCTAssertEqual(destCalls, 1, "destination read must coalesce")
        XCTAssertEqual(workSelCalls, 1, "work selection read must coalesce across chip/picker/card/projections")
        XCTAssertEqual(workEligCalls, 1, "work eligibility read must coalesce")
        XCTAssertEqual(accountCalls, 1, "account read must coalesce")
        XCTAssertEqual(machineCalls[.codex], 1, "codex machines read must coalesce")
        XCTAssertEqual(machineCalls[.claude], 1, "claude machines read must coalesce")
        XCTAssertEqual(e1.workSelection, workSnap)
        XCTAssertEqual(e2, e1)
        XCTAssertEqual(e3, e1)
        XCTAssertEqual(w4, workSnap)

        // Warm TTL hit (0 ms, 0 network calls) + shared picker hydrates instantly!
        _ = await store.bootstrap(for: agentA)
        _ = await store.workSelection(for: agentA)
        _ = await store.planMachines(for: .codex)
        XCTAssertEqual(offerCalls, 1)
        XCTAssertEqual(workSelCalls, 1)
        XCTAssertEqual(machineCalls[.codex], 1)

        let sharedPicker = try XCTUnwrap(store.sharedWorkSelection(for: agentA, isCurrent: { true }))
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

        // Immediate invalidation on write: next bootstrap refreshes immediately even before TTL expires.
        let nextChoice = try XCTUnwrap(WorkModelSelection(plan: .claude, model: "claude-opus-5-5", effort: .high))
        store.recordWorkSelection(WorkModelSelectionSnapshot(revision: 9, selection: nextChoice,
                                                             efforts: [.low, .medium, .high]),
                                  for: agentA)
        XCTAssertFalse(store.isAgentFresh(agentA), "write must immediately invalidate agent TTL")
        _ = await store.bootstrap(for: agentA)
        XCTAssertEqual(offerCalls, 2, "invalidated agent must fetch fresh after write")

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

        // Slice 3B hook: when `fetchBootstrap` returns `.batch`, ZERO legacy endpoint calls fire.
        var batchCalls = 0
        var legacyCalls = 0
        let batchTransport = ModelBootstrapTransport(
            readOffer: { _ in legacyCalls += 1; return .failed },
            readDestination: { _ in legacyCalls += 1; return .failed },
            readWorkSelection: { _, _ in legacyCalls += 1; throw TransientNetworkError() },
            readWorkEligibility: { _, _ in legacyCalls += 1; throw TransientNetworkError() },
            readWorkMachines: { _, _ in legacyCalls += 1; throw TransientNetworkError() },
            writeWorkSelection: { _, _, _, _ in .conflict },
            readAccount: {
                PhoneSubscriptionAccountReads(chatGPT: { legacyCalls += 1; return nil },
                                              openCodeGo: { legacyCalls += 1; return nil },
                                              accountConnections: { legacyCalls += 1; return nil })
            },
            fetchBootstrap: { principals, _, _, _ in
                batchCalls += 1
                let record = AgentModelBootstrapRecord(
                    agentPrincipal: principals.first ?? self.agentA,
                    offer: .value(offer),
                    destination: .value(destination),
                    workSelection: workSnap,
                    workSelectionState: .ready,
                    planEligibility: eligible,
                    planEligibilityState: .ready,
                    planMachines: [.codex: [air]],
                    planMachineStates: [.codex: .ready],
                    revision: 12
                )
                return .batch(ModelBootstrapBatchResponse(
                    agents: [record],
                    account: PhoneSubscriptionAccount(chatGPT: nil, openCodeGo: nil,
                                                      accountConnections: AccountConnections(connections: [])),
                    planMachines: [.codex: [air]],
                    planMachineStates: [.codex: .ready],
                    snapshotRevision: 12
                ))
            }
        )
        store.bind(accountID: "@alice:atum.test", transport: batchTransport, allowsWorkReads: { true },
                   isCurrent: { true })
        let batchEntry = await store.bootstrap(for: agentA)
        XCTAssertEqual(batchCalls, 1)
        XCTAssertEqual(legacyCalls, 0, "Slice 3B single-call bootstrap must bypass legacy fan-out")
        XCTAssertEqual(batchEntry.workSelection, workSnap)
        XCTAssertEqual(batchEntry.offer, offer)
        XCTAssertEqual(batchEntry.destination, destination)
        XCTAssertEqual(store.durableChipFace(for: agentA)?.name, "GPT-6.1")
    }

    // MARK: Fixtures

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
