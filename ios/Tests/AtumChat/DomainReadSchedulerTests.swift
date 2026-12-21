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

        _ = scheduler.evaluateTier1(pendingDeepLink: false, at: start)
        let t1 = start.advanced(by: .milliseconds(1500))
        guard case let .runNow(pipelines, runFence) = scheduler.evaluateTier1(pendingDeepLink: false, at: t1) else {
            return XCTFail("Expected Tier 1 to run after initial delay")
        }
        for pipeline in pipelines {
            scheduler.complete(pipeline, succeeded: true, fence: runFence, at: t1)
        }

        // 30s later (< 60s TTL): foreground return runs Tier 0 only; Tier 1 is fresh.
        let t30 = t1.advanced(by: .seconds(30))
        XCTAssertEqual(scheduler.evaluateTier1(pendingDeepLink: false, at: t30), .skipAllFresh)

        // 61s after completion (> 60s TTL): foreground return schedules Tier 1 again.
        let t61 = t1.advanced(by: .seconds(61))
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

        _ = scheduler.evaluateTier1(pendingDeepLink: false, at: start)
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
        _ = scheduler.evaluateTier1(pendingDeepLink: false, at: t10)
        let decision = scheduler.evaluateTier1(pendingDeepLink: false, at: t10.advanced(by: .milliseconds(1500)))
        XCTAssertEqual(decision, .runNow([.assistantLifecycle], fence: fence))
    }

    func testPushTapDefersTier1UntilSettledOrBoundedCap() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        scheduler.beginPushHydration(roomID: "target", at: start)
        _ = scheduler.evaluateTier1(pendingDeepLink: false, at: start)

        // At 1.5s, initial delay passed, but pending deep link keeps Tier 1 deferred.
        let at1500 = start.advanced(by: .milliseconds(1500))
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: true, at: at1500),
            .deferFor(.milliseconds(400), reason: .pushHydration)
        )

        // Even after pendingDeepLink clears, pushHydrationWindow (6s) holds until endPushHydration or window expiry.
        let at2000 = start.advanced(by: .milliseconds(2000))
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: false, at: at2000),
            .deferFor(.milliseconds(400), reason: .pushHydration)
        )

        // Once chat finishes attaching and calls endPushHydration(), Tier 1 runs immediately.
        scheduler.endPushHydration(roomID: "previous")
        XCTAssertTrue(scheduler.isPushHydrationActive(pendingDeepLink: false, at: at2000))
        scheduler.endPushHydration(roomID: "target")
        XCTAssertEqual(
            scheduler.evaluateTier1(pendingDeepLink: false, at: start.advanced(by: .milliseconds(2100))),
            .runNow(DomainReadScheduler.Pipeline.tier1, fence: fence)
        )
    }

    func testPushTapNeverPermanentlyStarvesTier1PastBoundedCap() {
        let start = ContinuousClock.now
        let fence = DomainReadScheduler.Fence(accountGeneration: 1, sessionEpoch: 1)
        var scheduler = DomainReadScheduler(fence: fence)

        scheduler.beginPushHydration(roomID: "target", at: start)
        _ = scheduler.evaluateTier1(pendingDeepLink: false, at: start)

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

        XCTAssertFalse(scheduler.beginLazy(.agentRoster, at: start))
        for pipeline in DomainReadScheduler.Pipeline.tier2 {
            XCTAssertTrue(scheduler.beginLazy(pipeline, at: start))
            XCTAssertFalse(scheduler.beginLazy(pipeline, at: start, force: true))
            scheduler.complete(pipeline, succeeded: true, fence: fence, at: start)
            let later = start.advanced(by: .seconds(20))
            XCTAssertFalse(scheduler.beginLazy(pipeline, at: later))
            XCTAssertTrue(scheduler.beginLazy(pipeline, at: later, force: true))
            scheduler.complete(pipeline, succeeded: false, fence: fence, at: later)
            XCTAssertTrue(scheduler.beginLazy(pipeline, at: later), "Failed forced reads must invalidate the old TTL")
        }
    }

    func testLateCancelledFlightCannotRetireForegroundReplacement() {
        var scheduler = DomainReadScheduler()
        let start = ContinuousClock.now
        let retired = scheduler.fence
        scheduler.beginPushHydration(roomID: "target", at: start)
        _ = scheduler.evaluateTier1(pendingDeepLink: true, at: start)
        XCTAssertTrue(scheduler.beginLazy(.wallet, at: start))
        scheduler.recordExternalSuccess(.storeCatalog, at: start)
        scheduler.cancelPendingWork()
        XCTAssertFalse(scheduler.isPushHydrationActive(pendingDeepLink: false, at: start))
        XCTAssertTrue(scheduler.isFresh(.storeCatalog, at: start))
        XCTAssertTrue(scheduler.beginLazy(.wallet, at: start))
        scheduler.complete(.wallet, succeeded: true, fence: retired, at: start)
        XCTAssertFalse(scheduler.isFresh(.wallet, at: start))
        XCTAssertFalse(scheduler.beginLazy(.wallet, at: start, force: true))
        XCTAssertEqual(scheduler.evaluateTier1(pendingDeepLink: false, at: start.advanced(by: .seconds(2))),
                       .deferFor(.milliseconds(1500), reason: .initialDelay))
        scheduler.reset()
        XCTAssertFalse(scheduler.isFresh(.storeCatalog, at: start))
        XCTAssertTrue(scheduler.beginLazy(.wallet, at: start))
    }
}
