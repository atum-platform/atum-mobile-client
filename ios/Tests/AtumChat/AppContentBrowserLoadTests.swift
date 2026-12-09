import Foundation
import XCTest
@testable import AtumChat

/// Stage A4-S1I: the in-app browser sheet's load, failure and recovery model
/// (`AppContentBrowserLoad.swift`). A one-time launch-code URL is never
/// reloaded; recovery is a fresh signed launch, a replay-safe static reopen,
/// or Close; stale events never change the live state.
final class AppContentBrowserLoadTests: XCTestCase {
    private let launchURL = URL(string: "https://app.example.test/atum/launch/panel?code=one-time")!
    private let routeURL = URL(string: "https://app.example.test/readings")!

    // MARK: atum-launch-error

    func testLaunchErrorHeaderMapsOntoDesktopVocabulary() {
        XCTAssertEqual(AppContentLaunchError(headerValue: "unlinked"), .unlinked)
        XCTAssertEqual(AppContentLaunchError(headerValue: "not_linked"), .unlinked)
        XCTAssertEqual(AppContentLaunchError(headerValue: "temporarily_unavailable"), .temporarilyUnavailable)
        XCTAssertEqual(AppContentLaunchError(headerValue: "app_credential_invalid"), .temporarilyUnavailable)
        XCTAssertEqual(AppContentLaunchError(headerValue: "launch_not_configured"), .temporarilyUnavailable)
        XCTAssertEqual(AppContentLaunchError(headerValue: "launch_replayed"), .launchFailed)
        XCTAssertEqual(AppContentLaunchError(headerValue: " Launch_Invalid "), .launchFailed)
        XCTAssertNil(AppContentLaunchError(headerValue: nil))
        XCTAssertNil(AppContentLaunchError(headerValue: "   "))
        XCTAssertEqual(AppContentLaunchError.headerName, "atum-launch-error")
    }

    func testLaunchErrorIsReadFromTheFirstMainFrameResponseOnly() {
        var state = AppContentLoadState.minting()
        XCTAssertTrue(state.mintFinished(generation: 1, launched: true))
        XCTAssertEqual(state.consumeLaunchResponse(headerValue: "launch_replayed", generation: 1), .launchFailed)
        XCTAssertEqual(state.phase, .failed(.launchError(.launchFailed)))
        XCTAssertFalse(state.showsProgress)

        // A clean first response is consumed; a later header is not honoured.
        var clean = AppContentLoadState.minting()
        clean.mintFinished(generation: 1, launched: true)
        XCTAssertNil(clean.consumeLaunchResponse(headerValue: nil, generation: 1))
        XCTAssertNil(clean.consumeLaunchResponse(headerValue: "unlinked", generation: 1))
        XCTAssertEqual(clean.phase, .loading)
    }

    func testLaunchErrorFromAStaleGenerationChangesNothing() {
        var state = AppContentLoadState.minting()
        state.mintFinished(generation: 1, launched: true)
        let next = state.beginMint()
        state.mintFinished(generation: next, launched: true)
        XCTAssertNil(state.consumeLaunchResponse(headerValue: "unlinked", generation: 1))
        XCTAssertEqual(state.phase, .loading)
        XCTAssertTrue(state.awaitingLaunchResponse)
    }

    // MARK: Load lifecycle

    func testMintingShowsAnIndeterminateHairlineThenFollowsProgress() {
        var state = AppContentLoadState.minting()
        XCTAssertEqual(state.phase, .minting)
        XCTAssertTrue(state.showsProgress)
        XCTAssertTrue(state.isIndeterminate)
        XCTAssertFalse(state.revealed)

        state.mintFinished(generation: 1, launched: true)
        XCTAssertTrue(state.isIndeterminate, "no WebKit progress yet")
        state.observeProgress(0.4, generation: 1)
        XCTAssertFalse(state.isIndeterminate)
        XCTAssertEqual(state.progress, 0.4)
        XCTAssertFalse(state.revealed, "hidden behind the ground until the first commit")
        state.committed(generation: 1)
        XCTAssertTrue(state.revealed)
        state.didFinish(generation: 1)
        XCTAssertFalse(state.showsProgress)
        XCTAssertEqual(state.progress, 1)
    }

    func testProgressIsClampedAndCompletesTheLoad() {
        var state = AppContentLoadState.loading(isLaunch: false)
        state.observeProgress(-1, generation: 1)
        XCTAssertEqual(state.progress, 0)
        state.observeProgress(3, generation: 1)
        XCTAssertEqual(state.progress, 1)
        XCTAssertFalse(state.showsProgress)
    }

    func testMintFailureBecomesTheNativeFailureNotice() {
        var state = AppContentLoadState.minting()
        XCTAssertTrue(state.mintFinished(generation: 1, launched: false))
        XCTAssertEqual(state.failure, .launchUnavailable)
        XCTAssertFalse(state.showsProgress)
    }

    func testAStaleMintNeverOpensOverAFreshOne() {
        var state = AppContentLoadState.minting()
        let fresh = state.beginMint()
        XCTAssertEqual(fresh, 2)
        XCTAssertFalse(state.mintFinished(generation: 1, launched: true))
        XCTAssertEqual(state.phase, .minting)
        XCTAssertTrue(state.mintFinished(generation: fresh, launched: true))
        XCTAssertFalse(state.mintFinished(generation: fresh, launched: false), "a mint finishes once")
        XCTAssertEqual(state.phase, .loading)
    }

    func testStaleWebViewEventsAreIgnored() {
        var state = AppContentLoadState.minting()
        state.mintFinished(generation: 1, launched: true)
        let fresh = state.beginLoad(isLaunch: true)
        state.observeProgress(0.9, generation: 1)
        state.committed(generation: 1)
        XCTAssertFalse(state.fail(.contentProcessTerminated, generation: 1))
        XCTAssertEqual(state.progress, 0)
        XCTAssertFalse(state.revealed)
        XCTAssertEqual(state.phase, .loading)
        XCTAssertEqual(state.generation, fresh)
    }

    // MARK: Failure classification and crash / offline recovery

    func testErrorClassification() {
        XCTAssertNil(AppContentLoadFailure.classify(domain: NSURLErrorDomain, code: URLError.cancelled.rawValue),
                     "our own policy cancellations are not failures")
        XCTAssertNil(AppContentLoadFailure.classify(domain: "WebKitErrorDomain", code: 102),
                     "frame load interrupted by a policy decision")
        XCTAssertEqual(AppContentLoadFailure.classify(domain: NSURLErrorDomain,
                                                      code: URLError.notConnectedToInternet.rawValue), .offline)
        XCTAssertEqual(AppContentLoadFailure.classify(domain: NSURLErrorDomain,
                                                      code: URLError.networkConnectionLost.rawValue), .offline)
        XCTAssertEqual(AppContentLoadFailure.classify(domain: NSURLErrorDomain,
                                                      code: URLError.timedOut.rawValue), .offline)
        XCTAssertEqual(AppContentLoadFailure.classify(domain: NSURLErrorDomain,
                                                      code: URLError.badServerResponse.rawValue), .loadFailed)
        XCTAssertEqual(AppContentLoadFailure.classify(domain: "WebKitErrorDomain", code: 101), .loadFailed)
        XCTAssertTrue(AppContentLoadFailure.offline.isOffline)
        XCTAssertFalse(AppContentLoadFailure.contentProcessTerminated.isOffline)
    }

    func testCrashAndOfflineFailOnceAndRecoverThroughAFreshLaunch() {
        var state = AppContentLoadState.minting()
        state.mintFinished(generation: 1, launched: true)
        state.committed(generation: 1)
        XCTAssertTrue(state.fail(.contentProcessTerminated, generation: 1))
        XCTAssertEqual(state.failure, .contentProcessTerminated)
        XCTAssertFalse(state.fail(.offline, generation: 1), "the first failure stands")
        XCTAssertEqual(AppContentRecovery.retry(canRelaunch: true, initialURL: nil), .relaunch)

        let fresh = state.beginMint()
        XCTAssertEqual(state.phase, .minting)
        XCTAssertFalse(state.revealed)
        XCTAssertTrue(state.awaitingLaunchResponse, "the fresh launch reads its landing header again")
        XCTAssertTrue(state.mintFinished(generation: fresh, launched: true))
        XCTAssertTrue(state.fail(.offline, generation: fresh))
        XCTAssertEqual(state.failure, .offline)
    }

    // MARK: Safe reload vs fresh launch

    func testRetryNeverReplaysALaunchCodeURL() {
        XCTAssertEqual(AppContentRecovery.retry(canRelaunch: true, initialURL: launchURL), .relaunch)
        XCTAssertEqual(AppContentRecovery.retry(canRelaunch: false, initialURL: launchURL), .close)
        XCTAssertEqual(AppContentRecovery.retry(canRelaunch: false, initialURL: nil), .close)
        let terms = URL(string: "https://app.example.test/terms")!
        XCTAssertEqual(AppContentRecovery.retry(canRelaunch: false, initialURL: terms), .reopenInitial)
        let started = URL(string: "https://app.example.test/readings#atum_start_param=abc")!
        XCTAssertEqual(AppContentRecovery.retry(canRelaunch: false, initialURL: started), .close)
    }

    func testReloadInPlaceOnlyOnAReplaySafeDocument() {
        XCTAssertTrue(AppContentRecovery.isReloadInPlaceSafe(currentURL: routeURL, launchURL: launchURL))
        XCTAssertFalse(AppContentRecovery.isReloadInPlaceSafe(currentURL: launchURL, launchURL: launchURL))
        let launchWithHash = URL(string: launchURL.absoluteString + "#atum_start_param=x")!
        XCTAssertFalse(AppContentRecovery.isReloadInPlaceSafe(currentURL: launchWithHash, launchURL: launchURL))
        let staticEntry = URL(string: "https://app.example.test/terms")!
        XCTAssertFalse(AppContentRecovery.isReloadInPlaceSafe(currentURL: staticEntry, launchURL: staticEntry),
                       "the session's own entry URL is reopened, never reloaded in place")
        XCTAssertFalse(AppContentRecovery.isReloadInPlaceSafe(
            currentURL: URL(string: "https://app.example.test/readings?token=1")!, launchURL: launchURL))
        XCTAssertFalse(AppContentRecovery.isReloadInPlaceSafe(
            currentURL: URL(string: "https://app.example.test/auth/callback")!, launchURL: nil))
        XCTAssertFalse(AppContentRecovery.isReloadInPlaceSafe(
            currentURL: URL(string: "https://app.example.test/readings#atum_start_param=abc")!, launchURL: nil))
        XCTAssertTrue(AppContentRecovery.isReloadInPlaceSafe(
            currentURL: URL(string: "https://app.example.test/readings#/history")!, launchURL: launchURL))
    }

    func testReloadMenuDecision() {
        // On the routed page after the launch redirect: an in-place reload.
        XCTAssertEqual(AppContentRecovery.reload(currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .reloadInPlace)
        // Still on the launch-code URL: a fresh signed launch, never reload().
        XCTAssertEqual(AppContentRecovery.reload(currentURL: launchURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .relaunch)
        XCTAssertEqual(AppContentRecovery.reload(currentURL: nil, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .relaunch)
        // A static signed URL with no relaunch: no Reload at all.
        XCTAssertNil(AppContentRecovery.reload(currentURL: launchURL, launchURL: launchURL, initialURL: launchURL,
                                               canRelaunch: false, phase: .loading, isHeld: false))
        // Failed: Reload is the same fresh launch as Retry.
        XCTAssertEqual(AppContentRecovery.reload(currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .failed(.contentProcessTerminated),
                                                 isHeld: false),
                       .relaunch)
        // Minting or held: no Reload (a hold returns only through its own action).
        XCTAssertNil(AppContentRecovery.reload(currentURL: nil, launchURL: nil, initialURL: nil,
                                               canRelaunch: true, phase: .minting, isHeld: false))
        XCTAssertNil(AppContentRecovery.reload(currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                               canRelaunch: true, phase: .loading, isHeld: true))
    }
}
