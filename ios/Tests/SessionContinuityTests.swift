import XCTest
@testable import AtumNativeAPI

final class SessionContinuityTests: XCTestCase {
    private typealias Policy = MobileSessionContinuityPolicy
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    func testCustodyReadsAreClassifiedByWhatCustodyThrows() {
        let expiry = now.addingTimeInterval(100)
        XCTAssertEqual(Policy.custodyGrant { expiry }, .ready(expiresAt: expiry))
        // A spend journaled and never finished, an unfinished preparation, a
        // record from another installation: custody refuses.
        for failure in [MatrixCustodyFailure.refreshRequired, .interruptedPreparation, .recoveryRequired, .invalidIdentity] {
            XCTAssertEqual(Policy.custodyGrant { throw failure }, .refused, "\(failure)")
        }
        XCTAssertEqual(Policy.custodyGrant { throw OIDCGrantFailure.reauthenticationRequired }, .refused)
        XCTAssertEqual(Policy.custodyGrant { throw MatrixCustodyFailure.storageUnavailable }, .unreadable)
        XCTAssertEqual(Policy.custodyGrant { throw OIDCGrantFailure.storageUnavailable }, .unreadable)
    }

    // MARK: Automatic retries

    func testLiveNotificationRefreshIsTransientInsteadOfExpiredSession() {
        for failure in [MatrixRefreshFailure.busy, .unavailable, .keychainLocked] {
            XCTAssertEqual(MobileSessionContinuityPolicy.custodyGrant { throw failure }, .unreadable)
        }
        XCTAssertEqual(MobileSessionContinuityPolicy.custodyGrant {
            throw OIDCGrantFailure.refreshInterrupted
        }, .refused)
    }

    // MARK: Launch

    func testAnAccountServiceFailureAtLaunchNeverHidesTheChats() {
        XCTAssertEqual(Policy.outcome(for: .domain(recordPresent: true)), .productWithoutDomain)
        XCTAssertEqual(Policy.outcome(for: .domain(recordPresent: nil)), .productWithoutDomain,
                       "an unreadable record is not a reason to block the chats")
        XCTAssertEqual(Policy.outcome(for: .domain(recordPresent: false)), .productWithoutDomain,
                       "no record: Home stays open and offers domain-only sign-in inline")
    }

    func testALaunchWithNoMatrixSessionIsRetriedNotLocked() {
        XCTAssertEqual(Policy.outcome(for: .matrix(custody: nil)), .retryLaunch)
        XCTAssertEqual(Policy.outcome(for: .matrix(custody: .unreadable)), .retryLaunch)
        XCTAssertEqual(Policy.outcome(for: .matrix(custody: .ready(expiresAt: now))), .retryLaunch)
    }

    func testARefusingCustodyAtLaunchIsAnExpiredSessionNotANetworkProblem() {
        let outcome = Policy.outcome(for: .matrix(custody: .refused))
        XCTAssertEqual(outcome, .sessionExpired)
        XCTAssertFalse(Policy.retriesLaunch(outcome, now: now, lastAttemptAt: nil),
                       "no automatic retries: only the person's Thử lại reads custody again")
    }

    func testForegroundRetriesOfAFailedLaunchAreSpaced() {
        let spacing = Policy.launchRetrySpacingSeconds
        XCTAssertGreaterThan(spacing, 0)
        XCTAssertTrue(Policy.retriesLaunch(.retryLaunch, now: now, lastAttemptAt: nil))
        XCTAssertFalse(Policy.retriesLaunch(.retryLaunch, now: now, lastAttemptAt: now.addingTimeInterval(-spacing / 2)))
        XCTAssertTrue(Policy.retriesLaunch(.retryLaunch, now: now, lastAttemptAt: now.addingTimeInterval(-spacing)))
        XCTAssertTrue(Policy.retriesLaunch(.retryLaunch, now: now, lastAttemptAt: now.addingTimeInterval(60)),
                      "a clock that moved backwards never strands the retry")
    }
}
