import AtumChat
import XCTest

final class DomainReadSchedulerTests: XCTestCase {
    func testPipelinesPartitionCleanlyAcrossTiers() {
        let all = Set(DomainReadScheduler.Pipeline.allCases)
        let union = DomainReadScheduler.Pipeline.tier0
            .union(DomainReadScheduler.Pipeline.tier1)
            .union(DomainReadScheduler.Pipeline.tier2)
        XCTAssertEqual(all, union)
        XCTAssertTrue(DomainReadScheduler.Pipeline.tier0.isDisjoint(with: DomainReadScheduler.Pipeline.tier1))
        XCTAssertTrue(DomainReadScheduler.Pipeline.tier0.isDisjoint(with: DomainReadScheduler.Pipeline.tier2))
        XCTAssertTrue(DomainReadScheduler.Pipeline.tier1.isDisjoint(with: DomainReadScheduler.Pipeline.tier2))
        XCTAssertEqual(DomainReadScheduler.Pipeline.tier0, [.agentRoster, .apps])
        XCTAssertEqual(
            DomainReadScheduler.Pipeline.tier1,
            [.officialAccounts, .assistantLifecycle, .chatMemory, .modelBootstrapWarm]
        )
        XCTAssertEqual(
            DomainReadScheduler.Pipeline.tier2,
            [.storeCatalog, .wallet, .lookGallery, .appWorkspaces]
        )
        for p in DomainReadScheduler.Pipeline.tier0 { XCTAssertEqual(p.tier, .immediate) }
        for p in DomainReadScheduler.Pipeline.tier1 { XCTAssertEqual(p.tier, .deferred) }
        for p in DomainReadScheduler.Pipeline.tier2 { XCTAssertEqual(p.tier, .lazy) }
    }

    func testColdStartRunsOnlyTier0ImmediatelyAndDefersTier1By1500ms() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        let tier0 = scheduler.planTier0(trigger: .launch, at: start)
        XCTAssertEqual(tier0.pipelines, [.agentRoster, .apps])
        XCTAssertTrue(tier0.shouldScheduleTier1)
        XCTAssertEqual(tier0.fence, fence)

        // Immediately after launch, Tier 1 defers for 1.5s.
        let atStart = scheduler.evaluateTier1(pendingDeepLink: false, at: start)
        XCTAssertEqual(atStart, .deferFor(.milliseconds(1500), reason: .initialDelay))

        // At 1.0s, 500ms remains.
        let atOneSecond = scheduler.evaluateTier1(pendingDeepLink: false, at: start.advanced(by: .milliseconds(1000)))
        XCTAssertEqual(atOneSecond, .deferFor(.milliseconds(500), reason: .initialDelay))

        // At 1.5s, Tier 1 fires all 4 background pipelines.
        let at1500ms = scheduler.evaluateTier1(pendingDeepLink: false, at: start.advanced(by: .milliseconds(1500)))
        XCTAssertEqual(at1500ms, .runNow(DomainReadScheduler.Pipeline.tier1, fence: fence))

        // While in-flight, re-evaluating skips rather than double-firing.
        let whileInFlight = scheduler.evaluateTier1(pendingDeepLink: false, at: start.advanced(by: .milliseconds(1600)))
        XCTAssertEqual(whileInFlight, .skipAllFresh)
    }

    func testForegroundReturnWithinTTLSkipsTier1AndRetriesAfterExpiry() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        _ = scheduler.planTier0(trigger: .launch, at: start)
        let t1 = start.advanced(by: .milliseconds(1500))
        guard case let .runNow(pipelines, runFence) = scheduler.evaluateTier1(pendingDeepLink: false, at: t1) else {
            return XCTFail("Expected Tier 1 to run after initial delay")
        }
        for pipeline in pipelines {
            scheduler.complete(pipeline, succeeded: true, fence: runFence, at: t1)
        }

        // 30s later (< 60s TTL): foreground return runs Tier 0 only; Tier 1 is fresh.
        let t30 = t1.advanced(by: .seconds(30))
        let fgWithinTTL = scheduler.planTier0(trigger: .foregroundReturn, at: t30)
        XCTAssertEqual(fgWithinTTL.pipelines, [.agentRoster, .apps])
        XCTAssertFalse(fgWithinTTL.shouldScheduleTier1)
        XCTAssertEqual(scheduler.evaluateTier1(pendingDeepLink: false, at: t30), .skipAllFresh)

        // 61s after completion (> 60s TTL): foreground return schedules Tier 1 again.
        let t61 = t1.advanced(by: .seconds(61))
        let fgAfterTTL = scheduler.planTier0(trigger: .foregroundReturn, at: t61)
        XCTAssertTrue(fgAfterTTL.shouldScheduleTier1)
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: false, at: t61),
            .deferFor(.milliseconds(1500), reason: .initialDelay)
        )
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: false, at: t61.advanced(by: .milliseconds(1500))),
            .runNow(DomainReadScheduler.Pipeline.tier1, fence: fence)
        )
    }

    func testFailedPipelineDoesNotPoisonTTL() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        _ = scheduler.planTier0(trigger: .launch, at: start)
        let t1 = start.advanced(by: .milliseconds(1500))
        guard case let .runNow(_, runFence) = scheduler.evaluateTier1(pendingDeepLink: false, at: t1) else {
            return XCTFail("Expected Tier 1 to run")
        }
        scheduler.complete(.officialAccounts, succeeded: true, fence: runFence, at: t1)
        scheduler.complete(.assistantLifecycle, succeeded: false, fence: runFence, at: t1)
        scheduler.complete(.chatMemory, succeeded: true, fence: runFence, at: t1)
        scheduler.complete(.modelBootstrapWarm, succeeded: true, fence: runFence, at: t1)

        // Next foreground return within TTL retries ONLY the failed pipeline.
        let t10 = t1.advanced(by: .seconds(10))
        let plan = scheduler.planTier0(trigger: .foregroundReturn, at: t10)
        XCTAssertTrue(plan.shouldScheduleTier1)
        let decision = scheduler.evaluateTier1(pendingDeepLink: false, at: t10.advanced(by: .milliseconds(1500)))
        XCTAssertEqual(decision, .runNow([.assistantLifecycle], fence: fence))
    }

    func testPushTapDefersTier1UntilSettledOrBoundedCap() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        scheduler.beginPushHydration(at: start)
        _ = scheduler.planTier0(trigger: .foregroundReturn, at: start)

        // At 1.5s, initial delay passed, but pending deep link keeps Tier 1 deferred.
        let at1500 = start.advanced(by: .milliseconds(1500))
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: true, at: at1500),
            .deferFor(.milliseconds(400), reason: .pushHydration)
        )

        // Even after pendingDeepLink clears, pushHydrationWindow (3s) holds until endPushHydration or window expiry.
        let at2000 = start.advanced(by: .milliseconds(2000))
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: false, at: at2000),
            .deferFor(.milliseconds(400), reason: .pushHydration)
        )

        // Once chat finishes attaching and calls endPushHydration(), Tier 1 runs immediately.
        scheduler.endPushHydration()
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: false, at: start.advanced(by: .milliseconds(2100))),
            .runNow(DomainReadScheduler.Pipeline.tier1, fence: fence)
        )
    }

    func testPushTapNeverPermanentlyStarvesTier1PastBoundedCap() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        scheduler.beginPushHydration(at: start)
        _ = scheduler.planTier0(trigger: .foregroundReturn, at: start)

        // At 5.8s with pendingDeepLink still true, only 200ms remains before the 6s cap.
        let at5800 = start.advanced(by: .milliseconds(5800))
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: true, at: at5800),
            .deferFor(.milliseconds(200), reason: .pushHydration)
        )

        // At 6.0s cap, Tier 1 runs even though pendingDeepLink is still true.
        let at6000 = start.advanced(by: .seconds(6))
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: true, at: at6000),
            .runNow(DomainReadScheduler.Pipeline.tier1, fence: fence)
        )
    }

    func testTier2LazyReadsHonorTTLDeduplicateTabSwitchesAndHonorForceRefresh() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        // First Store tab open starts storeCatalog + wallet (and ignores any non-lazy pipeline passed accidentally).
        let first = scheduler.beginLazy([.storeCatalog, .wallet, .agentRoster], at: start)
        XCTAssertEqual(first, .init(pipelines: [.storeCatalog, .wallet], fence: fence))

        // Concurrent/re-entrant switch while in-flight is coalesced (nil).
        XCTAssertNil(scheduler.beginLazy([.storeCatalog, .wallet], at: start.advanced(by: .milliseconds(100))))

        // Complete both at t=1s.
        let t1 = start.advanced(by: .seconds(1))
        scheduler.complete(.storeCatalog, succeeded: true, fence: fence, at: t1)
        scheduler.complete(.wallet, succeeded: true, fence: fence, at: t1)

        // Switching tabs 20s later does zero HTTP work.
        XCTAssertNil(scheduler.beginLazy([.storeCatalog, .wallet], at: t1.advanced(by: .seconds(20))))

        // Explicit pull-to-refresh (`force: true`) bypasses TTL immediately.
        let forced = scheduler.beginLazy([.storeCatalog, .wallet], at: t1.advanced(by: .seconds(20)), force: true)
        XCTAssertEqual(forced, .init(pipelines: [.storeCatalog, .wallet], fence: fence))
        scheduler.complete(.storeCatalog, succeeded: true, fence: fence, at: t1.advanced(by: .seconds(21)))
        scheduler.complete(.wallet, succeeded: true, fence: fence, at: t1.advanced(by: .seconds(21)))

        // Look gallery is independent and still cold on first picker open.
        let lookPlan = scheduler.beginLazy([.lookGallery], at: t1.advanced(by: .seconds(25)))
        XCTAssertEqual(lookPlan, .init(pipelines: [.lookGallery], fence: fence))
    }

    func testAccountSwitchAndSignOutWipeTTLsWhileSessionRenewalPreservesFreshTTLs() {
        let start = ContinuousClock.now
        let fence1 = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence1)

        // Complete Tier 1 & Tier 2 under account 1, session 1.
        _ = scheduler.planTier0(trigger: .launch, at: start)
        let t1 = start.advanced(by: .milliseconds(1500))
        _ = scheduler.evaluateTier1(pendingDeepLink: false, at: t1)
        for p in DomainReadScheduler.Pipeline.tier1 {
            scheduler.complete(p, succeeded: true, fence: fence1, at: t1)
        }
        _ = scheduler.beginLazy([.storeCatalog], at: t1)
        scheduler.complete(.storeCatalog, succeeded: true, fence: fence1, at: t1)

        // Start a wallet read that will be orphaned across session renewal.
        _ = scheduler.beginLazy([.wallet], at: t1)

        // Same account, bumped sessionEpoch (runtime swap): clears in-flight, preserves fresh TTLs.
        let fence1Session2 = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 2)
        scheduler.activate(fence: fence1Session2)
        XCTAssertFalse(scheduler.isCurrent(fence1))
        XCTAssertTrue(scheduler.isCurrent(fence1Session2))

        // Late completion from old session 1 is ignored.
        scheduler.complete(.wallet, succeeded: true, fence: fence1, at: t1.advanced(by: .seconds(5)))
        XCTAssertFalse(scheduler.isFresh(.wallet, at: t1.advanced(by: .seconds(5))))
        XCTAssertTrue(scheduler.isFresh(.storeCatalog, at: t1.advanced(by: .seconds(5))))
        XCTAssertEqual(scheduler.evaluateTier1(pendingDeepLink: false, at: t1.advanced(by: .seconds(5))), .skipAllFresh)

        // Account switch (accountGeneration 2) wipes ALL TTLs and push state.
        scheduler.beginPushHydration(at: t1.advanced(by: .seconds(6)))
        let fence2 = DomainReadScheduler.Fence(accountGeneration: 2, sessionEpoch: 1)
        scheduler.activate(fence: fence2)
        XCTAssertFalse(scheduler.isFresh(.storeCatalog, at: t1.advanced(by: .seconds(6))))
        XCTAssertFalse(scheduler.isFresh(.officialAccounts, at: t1.advanced(by: .seconds(6))))
        XCTAssertFalse(scheduler.isPushHydrationActive(pendingDeepLink: false, at: t1.advanced(by: .seconds(6))))

        // Sign-out reset wipes everything and advances generation when no next fence is passed.
        scheduler.reset()
        XCTAssertEqual(scheduler.fence.accountGeneration, 3)
        XCTAssertEqual(scheduler.fence.sessionEpoch, 0)
    }
}
