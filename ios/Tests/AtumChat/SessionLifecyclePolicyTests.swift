import XCTest
@testable import AtumChat

/// B9, B30, §2.8: foreground, background, network regain, the glyph.
final class SessionLifecyclePolicyTests: XCTestCase {
    private typealias Policy = SessionLifecyclePolicy

    func testForegroundStartsSyncAndWakesTheQueues() {
        var policy = Policy()
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.startSync, .wakeSendQueues(.foreground)])
    }

    func testARunningSyncIsNotStartedAgainButTheQueuesAreWoken() {
        var policy = Policy()
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)), [.wakeSendQueues(.foreground)])
    }

    func testBackgroundStopsSyncAfterTheGraceAndHoldsATaskMeanwhile() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.background, sessionIsCurrent: true)),
                       [.beginBackgroundTask, .scheduleBackgroundStop(after: Policy.backgroundGraceSeconds)])
        XCTAssertEqual(policy.handle(.backgroundGraceElapsed), [.stopSync, .endBackgroundTask])
        XCTAssertEqual(policy.handle(.backgroundGraceElapsed), [], "stopped once")
    }

    func testComingBackWithinTheGraceCancelsTheStopAndRefreshesDomainReads() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.cancelBackgroundStop, .endBackgroundTask, .refreshDomainReads, .wakeSendQueues(.foreground)])
        XCTAssertEqual(policy.handle(.backgroundGraceElapsed), [], "a late timer changes nothing")
    }

    func testAReturnAfterSyncStoppedStartsItAgainAndRefreshes() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        _ = policy.handle(.backgroundGraceElapsed)
        _ = policy.handle(.syncState(.terminated, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.refreshDomainReads, .startSync, .wakeSendQueues(.foreground)])
    }

    func testTheFirstActivationIsNotARefresh() {
        var policy = Policy()
        XCTAssertFalse(policy.handle(.scenePhase(.active, sessionIsCurrent: true)).contains(.refreshDomainReads))
        _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
        XCTAssertFalse(policy.handle(.scenePhase(.active, sessionIsCurrent: true)).contains(.refreshDomainReads),
                       "Control Center is not a return from the background")
    }

    func testForegroundRestartsAfterRequestedStopEvenWhenSDKStillReportsRunning() {
        for secondBackground in [false, true] {
            var policy = Policy()
            _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
            _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
            _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
            XCTAssertEqual(policy.handle(.backgroundGraceElapsed), [.stopSync, .endBackgroundTask])
            _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
            if secondBackground {
                _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
            }

            let foreground = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
            XCTAssertEqual(Array(foreground.suffix(2)), [.startSync, .wakeSendQueues(.foreground)])
            _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
            XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)), [.wakeSendQueues(.foreground)])
        }
    }

    func testNetworkRegainWakesTheQueues() {
        for lost in [Policy.SyncState.offline, .error] {
            var policy = Policy()
            _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
            _ = policy.handle(.syncState(lost, sessionIsCurrent: true))
            XCTAssertEqual(policy.handle(.syncState(.running, sessionIsCurrent: true)), [.wakeSendQueues(.syncRecovered)])
        }
        var policy = Policy()
        _ = policy.handle(.syncState(.idle, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.syncState(.running, sessionIsCurrent: true)), [],
                       "a first start is not a regain")
    }

    func testARegainDuringTheBackgroundGraceWakesTheQueuesButNotAfterSyncStopped() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.offline, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.syncState(.running, sessionIsCurrent: true)), [.wakeSendQueues(.syncRecovered)],
                       "pending sends get the network back inside the grace")
        _ = policy.handle(.syncState(.offline, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.backgroundGraceElapsed), [.stopSync, .endBackgroundTask])
        XCTAssertEqual(policy.handle(.syncState(.running, sessionIsCurrent: true)), [],
                       "sync stopped: nothing wakes in the background")
    }

    func testAnExpiredSessionNeverStartsSyncOrWakesQueues() {
        var policy = Policy()
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: false)), [])
        _ = policy.handle(.syncState(.offline, sessionIsCurrent: false))
        XCTAssertEqual(policy.handle(.syncState(.running, sessionIsCurrent: false)), [])
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: false))
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: false)),
                       [.cancelBackgroundStop, .endBackgroundTask, .refreshDomainReads],
                       "domain reads still refresh; the keep-alive renews the Matrix session")
    }

    func testQueuedBackgroundStopSurvivesAnExpiredForeground() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        _ = policy.handle(.backgroundGraceElapsed)
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: false)), [.refreshDomainReads])
        _ = policy.handle(.scenePhase(.inactive, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.startSync, .wakeSendQueues(.foreground)])
    }

    func testTheGlyphShowsOnlyWhileOfflineOrInError() {
        var policy = Policy()
        for (state, shows) in [(Policy.SyncState.idle, false), (.running, false), (.offline, true),
                               (.error, true), (.terminated, false)] {
            _ = policy.handle(.syncState(state, sessionIsCurrent: true))
            XCTAssertEqual(policy.showsConnectionGlyph, shows, "\(state)")
        }
    }

    func testRepeatedPhasesChangeNothing() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)), [])
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.scenePhase(.background, sessionIsCurrent: true)), [])
    }

    func testWillEnterForegroundWakesSyncEarlyAndCancelsBackgroundStopWithoutDuplicatingOnActive() {
        // Case 1: returning after sync stopped starts sync immediately on willEnterForeground
        // and does not issue a duplicate startSync when .active arrives milliseconds later.
        var stopped = Policy()
        _ = stopped.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = stopped.handle(.syncState(.running, sessionIsCurrent: true))
        _ = stopped.handle(.scenePhase(.background, sessionIsCurrent: true))
        XCTAssertEqual(stopped.handle(.backgroundGraceElapsed), [.stopSync, .endBackgroundTask])
        _ = stopped.handle(.syncState(.terminated, sessionIsCurrent: true))
        XCTAssertEqual(stopped.handle(.willEnterForeground(sessionIsCurrent: true)), [.startSync])
        XCTAssertEqual(stopped.handle(.willEnterForeground(sessionIsCurrent: true)), [])
        XCTAssertEqual(stopped.handle(.scenePhase(.inactive, sessionIsCurrent: true)), [])
        XCTAssertEqual(stopped.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.refreshDomainReads, .wakeSendQueues(.foreground)])

        // Case 2: returning within the grace period cancels the background stop on willEnterForeground.
        var withinGrace = Policy()
        _ = withinGrace.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = withinGrace.handle(.syncState(.running, sessionIsCurrent: true))
        _ = withinGrace.handle(.scenePhase(.background, sessionIsCurrent: true))
        XCTAssertEqual(withinGrace.handle(.willEnterForeground(sessionIsCurrent: true)),
                       [.cancelBackgroundStop, .endBackgroundTask])
        XCTAssertEqual(withinGrace.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.refreshDomainReads, .wakeSendQueues(.foreground)])
    }

    func testInterruptedEarlyForegroundSchedulesAnotherBackgroundStop() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        _ = policy.handle(.willEnterForeground(sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        XCTAssertEqual(policy.handle(.backgroundGraceElapsed), [.stopSync, .endBackgroundTask])
    }

    func testWillEnterForegroundWithExpiredSessionWaitsForCurrentSessionBeforeStartingSync() {
        var policy = Policy()
        _ = policy.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = policy.handle(.syncState(.running, sessionIsCurrent: true))
        _ = policy.handle(.scenePhase(.background, sessionIsCurrent: true))
        _ = policy.handle(.backgroundGraceElapsed)
        _ = policy.handle(.syncState(.terminated, sessionIsCurrent: false))
        XCTAssertEqual(policy.handle(.willEnterForeground(sessionIsCurrent: false)), [])
        XCTAssertTrue(policy.shouldResetRenewalBackoff)
        XCTAssertEqual(policy.handle(.scenePhase(.active, sessionIsCurrent: true)),
                       [.refreshDomainReads, .startSync, .wakeSendQueues(.foreground)])
        XCTAssertFalse(policy.shouldResetRenewalBackoff, "current session clears pending backoff reset")
    }

    func testForegroundReturnWithExpiredSessionSignalsSingleRenewalBackoffReset() {
        // Cold launch and Control Center (inactive -> active) are not background returns.
        var cold = Policy()
        _ = cold.handle(.scenePhase(.active, sessionIsCurrent: false))
        XCTAssertFalse(cold.shouldResetRenewalBackoff)
        _ = cold.handle(.scenePhase(.inactive, sessionIsCurrent: false))
        _ = cold.handle(.scenePhase(.active, sessionIsCurrent: false))
        XCTAssertFalse(cold.shouldResetRenewalBackoff)

        // Background -> willEnterForeground(false) arms the reset once; follow-up .active does not duplicate.
        var viaWillEnter = Policy()
        _ = viaWillEnter.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = viaWillEnter.handle(.scenePhase(.background, sessionIsCurrent: true))
        XCTAssertFalse(viaWillEnter.shouldResetRenewalBackoff)
        _ = viaWillEnter.handle(.willEnterForeground(sessionIsCurrent: false))
        XCTAssertTrue(viaWillEnter.shouldResetRenewalBackoff)
        XCTAssertTrue(viaWillEnter.consumeRenewalBackoffReset())
        XCTAssertFalse(viaWillEnter.consumeRenewalBackoffReset())
        _ = viaWillEnter.handle(.scenePhase(.inactive, sessionIsCurrent: false))
        _ = viaWillEnter.handle(.scenePhase(.active, sessionIsCurrent: false))
        XCTAssertFalse(viaWillEnter.shouldResetRenewalBackoff, "same foreground trip must not signal twice")

        // Background -> .active(false) directly (without willEnterForeground) also arms the reset.
        var viaActive = Policy()
        _ = viaActive.handle(.scenePhase(.active, sessionIsCurrent: true))
        _ = viaActive.handle(.scenePhase(.background, sessionIsCurrent: false))
        _ = viaActive.handle(.scenePhase(.active, sessionIsCurrent: false))
        XCTAssertTrue(viaActive.shouldResetRenewalBackoff)
        XCTAssertTrue(viaActive.consumeRenewalBackoffReset())

        // Interrupted return clears unconsumed signal on re-entering background and re-arms next return.
        var interrupted = Policy()
        _ = interrupted.handle(.scenePhase(.background, sessionIsCurrent: false))
        _ = interrupted.handle(.willEnterForeground(sessionIsCurrent: false))
        XCTAssertTrue(interrupted.shouldResetRenewalBackoff)
        _ = interrupted.handle(.scenePhase(.background, sessionIsCurrent: false))
        XCTAssertFalse(interrupted.shouldResetRenewalBackoff)
        _ = interrupted.handle(.willEnterForeground(sessionIsCurrent: false))
        XCTAssertTrue(interrupted.shouldResetRenewalBackoff)
    }
}
