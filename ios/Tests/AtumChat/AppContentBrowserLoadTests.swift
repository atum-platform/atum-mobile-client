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
                     "frame load interrupted by a policy decision after commit")
        XCTAssertNil(AppContentLoadFailure.classify(domain: "WebKitErrorDomain", code: 102,
                                                    isHeld: true, hasCommittedDocument: false),
                     "an active policy hold is never downgraded into a load failure")
        XCTAssertEqual(AppContentLoadFailure.classify(domain: "WebKitErrorDomain", code: 102,
                                                      isHeld: false, hasCommittedDocument: false),
                       .loadFailed,
                       "an uncommitted terminal policy interruption must show native Retry, never a blank sheet")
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

    func testTerminalFirstResponseFailsInsteadOfLeavingSheetBlank() {
        // 204 No Content on the initial launch response -> native failure.
        var noContent = AppContentLoadState.minting()
        noContent.mintFinished(generation: 1, launched: true)
        XCTAssertEqual(
            noContent.consumeMainFrameResponse(statusCode: 204, canShowMIMEType: true,
                                               launchErrorHeader: nil, generation: 1),
            .loadFailed
        )
        XCTAssertEqual(noContent.phase, .failed(.loadFailed))
        XCTAssertFalse(noContent.showsProgress)

        // 205 Reset Content and unrenderable MIME type before commit -> native failure.
        var resetContent = AppContentLoadState.minting()
        resetContent.mintFinished(generation: 1, launched: true)
        XCTAssertEqual(
            resetContent.consumeMainFrameResponse(statusCode: 205, canShowMIMEType: true,
                                                  launchErrorHeader: nil, generation: 1),
            .loadFailed
        )

        var attachment = AppContentLoadState.minting()
        attachment.mintFinished(generation: 1, launched: true)
        XCTAssertEqual(
            attachment.consumeMainFrameResponse(statusCode: 200, canShowMIMEType: false,
                                                launchErrorHeader: nil, generation: 1),
            .loadFailed
        )

        // atum-launch-error takes precedence over 204 on the first launch response.
        var launchError = AppContentLoadState.minting()
        launchError.mintFinished(generation: 1, launched: true)
        XCTAssertEqual(
            launchError.consumeMainFrameResponse(statusCode: 204, canShowMIMEType: true,
                                                 launchErrorHeader: "unlinked", generation: 1),
            .launchError(.unlinked)
        )
        XCTAssertEqual(launchError.phase, .failed(.launchError(.unlinked)))

        // After a document is already revealed, a later 204 does not blank the live page.
        var revealed = AppContentLoadState.minting()
        revealed.mintFinished(generation: 1, launched: true)
        XCTAssertNil(revealed.consumeMainFrameResponse(statusCode: 200, canShowMIMEType: true,
                                                       launchErrorHeader: nil, generation: 1))
        revealed.committed(url: routeURL, initialURL: routeURL, isGET: true, generation: 1)
        XCTAssertNil(revealed.consumeMainFrameResponse(statusCode: 204, canShowMIMEType: true,
                                                       launchErrorHeader: nil, generation: 1))
        XCTAssertEqual(revealed.phase, .loading)
        XCTAssertTrue(AppContentLoadFailure.isUnrenderableMainFrameResponse(statusCode: 204, canShowMIMEType: true))
    }

    func testCloseInvalidatesPresentationAndBlocksLateMintOrDelegateEvents() {
        var state = AppContentLoadState.minting()
        let mintGen = state.generation
        state.close()
        XCTAssertTrue(state.isClosed)
        XCTAssertEqual(state.phase, .closed)
        XCTAssertFalse(state.showsProgress)
        XCTAssertNil(state.failure)
        XCTAssertNotEqual(state.generation, mintGen)

        // A mint completing after Close started cannot install a launch URL.
        XCTAssertFalse(state.mintFinished(generation: mintGen, launched: true))
        XCTAssertFalse(state.mintFinished(generation: state.generation, launched: true))
        XCTAssertEqual(state.phase, .closed)

        // Detached web-view events and fresh mint/load attempts are no-ops after Close.
        let attemptedMint = state.beginMint()
        let attemptedLoad = state.beginLoad(isLaunch: true)
        XCTAssertEqual(attemptedMint, state.generation)
        XCTAssertEqual(attemptedLoad, state.generation)
        state.committed(url: routeURL, initialURL: routeURL, isGET: true, generation: state.generation)
        state.didFinish(url: routeURL, initialURL: routeURL, generation: state.generation)
        XCTAssertFalse(state.fail(.loadFailed, generation: state.generation))
        XCTAssertFalse(state.revealed)
        XCTAssertEqual(state.phase, .closed)
        XCTAssertNil(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                               currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                               canRelaunch: true, phase: state.phase, isHeld: false))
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
        // Committed GET document on a replay-safe route with no provisional nav: reload in place.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .reloadInPlace)
        // Provisional redirect from a committed launch page to a query-free route:
        // WKWebView.url reports routeURL, but reload() would replay launchURL -> fresh mint.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: launchURL, committedInitialURL: launchURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false,
                                                 hasCommittedDocument: true, hasProvisionalNavigation: true),
                       .relaunch)
        XCTAssertNil(AppContentRecovery.reload(committedURL: launchURL, committedInitialURL: launchURL,
                                               currentURL: routeURL, launchURL: launchURL, initialURL: launchURL,
                                               canRelaunch: false, phase: .loading, isHeld: false,
                                               hasCommittedDocument: true, hasProvisionalNavigation: true))
        // Committed document whose original request URL was the launch URL (e.g. redirect or replaceState) -> fresh mint.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: launchURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .relaunch)
        // Provisional navigation in flight even from a safe committed route -> fresh mint.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false,
                                                 hasCommittedDocument: true, hasProvisionalNavigation: true),
                       .relaunch)
        // Non-GET committed request -> fresh mint.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false,
                                                 hasCommittedDocument: true, hasProvisionalNavigation: false,
                                                 committedRequestIsGET: false),
                       .relaunch)
        // Uncommitted document -> fresh mint.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false,
                                                 hasCommittedDocument: false),
                       .relaunch)
        // Still on the launch-code URL: a fresh signed launch, never reload().
        XCTAssertEqual(AppContentRecovery.reload(committedURL: launchURL, committedInitialURL: launchURL,
                                                 currentURL: launchURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .relaunch)
        XCTAssertEqual(AppContentRecovery.reload(committedURL: nil, committedInitialURL: nil,
                                                 currentURL: nil, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .loading, isHeld: false),
                       .relaunch)
        // A static signed URL with no relaunch: no Reload at all.
        XCTAssertNil(AppContentRecovery.reload(committedURL: launchURL, committedInitialURL: launchURL,
                                               currentURL: launchURL, launchURL: launchURL, initialURL: launchURL,
                                               canRelaunch: false, phase: .loading, isHeld: false))
        // Failed: Reload is the same fresh launch as Retry.
        XCTAssertEqual(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                                 currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                                 canRelaunch: true, phase: .failed(.contentProcessTerminated),
                                                 isHeld: false),
                       .relaunch)
        // Minting or held: no Reload (a hold returns only through its own action).
        XCTAssertNil(AppContentRecovery.reload(committedURL: nil, committedInitialURL: nil,
                                               currentURL: nil, launchURL: nil, initialURL: nil,
                                               canRelaunch: true, phase: .minting, isHeld: false))
        XCTAssertNil(AppContentRecovery.reload(committedURL: routeURL, committedInitialURL: routeURL,
                                               currentURL: routeURL, launchURL: launchURL, initialURL: nil,
                                               canRelaunch: true, phase: .loading, isHeld: true))
    }

    func testProvisionalNavigationStateLifecycle() {
        var state = AppContentLoadState.minting()
        state.mintFinished(generation: 1, launched: true)
        state.beginProvisionalNavigation(generation: 1)
        XCTAssertTrue(state.hasProvisionalNavigation)
        state.committed(url: launchURL, initialURL: launchURL, isGET: true, generation: 1)
        XCTAssertFalse(state.hasProvisionalNavigation)
        XCTAssertEqual(state.committedURL, launchURL)
        XCTAssertEqual(state.committedInitialURL, launchURL)
        XCTAssertTrue(state.committedRequestIsGET)

        // Client-side navigation starts: provisional flag flips true while committedURL stays launchURL.
        state.beginProvisionalNavigation(generation: 1)
        XCTAssertTrue(state.hasProvisionalNavigation)
        XCTAssertEqual(state.committedURL, launchURL)

        // Cancelled provisional nav clears the flag without altering committedURL.
        state.didCancelProvisionalNavigation(generation: 1)
        XCTAssertFalse(state.hasProvisionalNavigation)
        XCTAssertEqual(state.committedURL, launchURL)

        // New GET route commits and finishes.
        state.beginProvisionalNavigation(generation: 1)
        state.committed(url: routeURL, initialURL: routeURL, isGET: true, generation: 1)
        state.didFinish(url: routeURL, initialURL: routeURL, generation: 1)
        XCTAssertFalse(state.hasProvisionalNavigation)
        XCTAssertEqual(state.committedURL, routeURL)
        XCTAssertEqual(state.committedInitialURL, routeURL)
        XCTAssertTrue(state.finished)
    }

    func testNonGETNavigationLatchesMonotonicallyAcrossFragmentAndCommit() {
        var state = AppContentLoadState.minting()
        state.mintFinished(generation: 1, launched: true)
        state.committed(url: routeURL, initialURL: routeURL, isGET: true, generation: 1)
        XCTAssertTrue(state.committedRequestIsGET)

        // A POST form submission is allowed; a fragment click during the pending POST
        // cannot overwrite the latched non-GET state before the POST commits.
        state.noteNonGETMainFrameNavigation(generation: 1)
        state.beginProvisionalNavigation(generation: 1)
        state.committed(url: routeURL, initialURL: routeURL, isGET: true, generation: 1)
        XCTAssertTrue(state.hasObservedNonGETMainFrameNavigation)
        XCTAssertFalse(state.committedRequestIsGET)
        XCTAssertEqual(
            AppContentRecovery.reload(
                committedURL: state.committedURL,
                committedInitialURL: state.committedInitialURL,
                currentURL: routeURL,
                launchURL: launchURL,
                initialURL: nil,
                canRelaunch: true,
                phase: state.phase,
                isHeld: false,
                hasCommittedDocument: state.revealed,
                hasProvisionalNavigation: state.hasProvisionalNavigation,
                committedRequestIsGET: state.committedRequestIsGET
            ),
            .relaunch,
            "Reload after any non-GET navigation must launch afresh, never resubmit a POST"
        )

        // A fresh launch in a brand-new WebView resets the non-GET latch.
        let next = state.beginMint()
        XCTAssertFalse(state.hasObservedNonGETMainFrameNavigation)
        XCTAssertTrue(state.committedRequestIsGET)
        XCTAssertTrue(state.mintFinished(generation: next, launched: true))
    }

    func testSwipeDismissalBlocksPendingMintAndResumesOnCancel() {
        var state = AppContentLoadState.minting()
        let originalGen = state.generation

        // Interactive swipe dismissal starts while minting: generation advances and
        // isDismissing blocks the in-flight mint from installing a launch URL.
        state.beginDismissal()
        XCTAssertTrue(state.isDismissing)
        XCTAssertNotEqual(state.generation, originalGen)
        XCTAssertFalse(state.mintFinished(generation: originalGen, launched: true))
        XCTAssertFalse(state.mintFinished(generation: state.generation, launched: true))
        XCTAssertEqual(state.phase, .minting)

        // If the user cancels the swipe, cancelDismissal clears isDismissing and signals
        // the session to start a fresh mint.
        XCTAssertTrue(state.cancelDismissal())
        XCTAssertFalse(state.isDismissing)
        let resumedGen = state.beginMint()
        XCTAssertTrue(state.mintFinished(generation: resumedGen, launched: true))
        XCTAssertEqual(state.phase, .loading)

        // Starting dismissal while already loading preserves the loaded page if canceled,
        // and finalizes to .closed if completed.
        state.committed(url: routeURL, initialURL: routeURL, isGET: true, generation: resumedGen)
        state.beginDismissal()
        XCTAssertTrue(state.isDismissing)
        XCTAssertEqual(state.generation, resumedGen)
        XCTAssertFalse(state.cancelDismissal(), "already loading: no fresh mint needed on cancel")
        XCTAssertFalse(state.isDismissing)
        XCTAssertEqual(state.phase, .loading)

        // Starting dismissal after mintFinished() set .loading but BEFORE SwiftUI
        // mounts WKWebView invalidates the unmounted signed launch and resumes
        // with a fresh mint if the swipe is canceled.
        var unmounted = AppContentLoadState.minting()
        XCTAssertTrue(unmounted.mintFinished(generation: 1, launched: true))
        XCTAssertEqual(unmounted.phase, .loading)
        let preDismissGen = unmounted.generation
        unmounted.beginDismissal(invalidateUnmountedLoad: true)
        XCTAssertTrue(unmounted.isDismissing)
        XCTAssertNotEqual(unmounted.generation, preDismissGen)
        XCTAssertEqual(unmounted.phase, .minting)
        XCTAssertTrue(unmounted.cancelDismissal(), "canceled swipe after discarding unmounted launch must mint afresh")
        let freshAfterCancel = unmounted.beginMint()
        XCTAssertTrue(unmounted.mintFinished(generation: freshAfterCancel, launched: true))
        XCTAssertEqual(unmounted.phase, .loading)

        state.beginDismissal()
        state.close()
        XCTAssertTrue(state.isClosed)
        XCTAssertFalse(state.isDismissing)
        XCTAssertFalse(state.cancelDismissal())
    }
}

/// Stage A4-S2I: one visible container reused across route switches, with a
/// fresh signed launch per intent (T1), full teardown on every continuity
/// boundary and zero parked views (T10), full continuation guards, and a
/// history floor.
final class AppContentContainerReuseTests: XCTestCase {
    private let firstLaunch = URL(string: "https://app.example.test/atum/launch/panel?code=first")!
    private let secondLaunch = URL(string: "https://app.example.test/atum/launch/panel?code=second")!
    private let otherOriginLaunch = URL(string: "https://other.example.test/atum/launch/panel?code=x")!
    private let authority = AppContentContainerAuthority(
        accountKey: "acct-key", accountGeneration: 3, appID: "app-id", bindingKey: "v1|linked")

    private var origin: LinkPolicy.HTTPSOrigin { AppContentBrowserPolicy(initialURL: firstLaunch).allowedOrigin! }

    /// A cold signed open: mint, admit, mount, load, commit.
    private func openCold() -> (AppContentContainerState, AppContentLoadState) {
        var container = AppContentContainerState()
        var load = AppContentLoadState.minting()
        container.beginColdIntent()
        let policy = AppContentBrowserPolicy(initialURL: firstLaunch)
        XCTAssertEqual(container.admit(authority: authority, origin: policy.allowedOrigin), .coldCreate(teardown: nil))
        container.mount(AppContentContainerIdentity(authority: authority, allowedOrigin: policy.allowedOrigin!))
        XCTAssertTrue(load.mintFinished(generation: load.generation, launched: true))
        load.committed(url: URL(string: "https://app.example.test/readings")!, generation: load.generation)
        container.noteCommit()
        load.didFinish(generation: load.generation)
        return (container, load)
    }

    // MARK: Reuse

    func testRouteSwitchInAHealthyContainerReusesItWithAFreshSignedIntent() {
        var (container, load) = openCold()
        XCTAssertEqual(container.containerGeneration, 1)
        let firstIntent = load.generation
        let staleToken = container.continuation(load: load, scopedToDocument: true)
        load.noteNonGETMainFrameNavigation(generation: firstIntent)
        XCTAssertFalse(load.committedRequestIsGET)

        XCTAssertTrue(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: false, isDismissing: false, hasLiveView: true))
        container.beginReuseIntent()
        let intent = load.beginMint()

        // Same container, new intent, reuse rung; a fresh mint is required.
        XCTAssertEqual(container.containerGeneration, 1)
        XCTAssertEqual(intent, firstIntent + 1)
        XCTAssertEqual(container.intentRung, .reuseNavigate)
        XCTAssertEqual(load.phase, .minting)
        XCTAssertTrue(container.painted, "the previous document stays painted (no white flash)")
        XCTAssertFalse(container.intentCommitted)
        // Per-intent state reset, including the POST latch.
        XCTAssertTrue(load.committedRequestIsGET)
        XCTAssertFalse(load.revealed)
        XCTAssertEqual(load.progress, 0)
        XCTAssertNil(load.committedURL)

        // Everything from the prior route is stale.
        XCTAssertFalse(container.accepts(staleToken, load: load))
        XCTAssertFalse(load.mintFinished(generation: firstIntent, launched: true))
        load.observeProgress(0.8, generation: firstIntent)
        load.committed(url: URL(string: "https://app.example.test/old")!, generation: firstIntent)
        load.didFinish(generation: firstIntent)
        XCTAssertEqual(load.progress, 0)
        XCTAssertNil(load.committedURL)
        XCTAssertFalse(load.finished)

        // The fresh launch for the same authority and origin loads in place.
        let policy = AppContentBrowserPolicy(initialURL: secondLaunch)
        XCTAssertEqual(container.admit(authority: authority, origin: policy.allowedOrigin), .reuse)
        XCTAssertTrue(load.mintFinished(generation: intent, launched: true))
        XCTAssertNil(load.consumeLaunchResponse(headerValue: "unlinked", generation: firstIntent),
                     "a stale atum-launch-error header is ignored")
        XCTAssertTrue(load.awaitingLaunchResponse)
        XCTAssertTrue(container.accepts(container.continuation(load: load), load: load))
        let document = container.noteCommit()
        XCTAssertTrue(container.intentCommitted)
        XCTAssertEqual(document, 2)
        XCTAssertEqual(container.containerGeneration, 1)
    }

    func testARapidSecondSwitchSupersedesTheFirstSwitchsPendingMint() {
        var (container, load) = openCold()
        container.beginReuseIntent()
        let first = load.beginMint()
        XCTAssertTrue(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: false, isDismissing: false, hasLiveView: true))
        container.beginReuseIntent()
        let second = load.beginMint()
        XCTAssertFalse(load.mintFinished(generation: first, launched: true))
        XCTAssertTrue(load.mintFinished(generation: second, launched: true))
        XCTAssertEqual(container.containerGeneration, 1)
    }

    func testReuseIsRefusedAcrossEveryContinuityBoundary() {
        let (container, load) = openCold()
        let identity = container.identity
        func reuse(identity: AppContentContainerIdentity? = identity,
                   authority: AppContentContainerAuthority? = authority,
                   phase: AppContentLoadState.Phase = load.phase,
                   held: Bool = false, dismissing: Bool = false, live: Bool = true) -> Bool {
            AppContentContainerState.canReuse(identity: identity, authority: authority, phase: phase,
                                              isHeld: held, isDismissing: dismissing, hasLiveView: live)
        }
        XCTAssertTrue(reuse())
        XCTAssertTrue(reuse(phase: .minting))
        // Account, account generation, app and binding/version changes.
        XCTAssertFalse(reuse(authority: AppContentContainerAuthority(
            accountKey: "other", accountGeneration: 3, appID: "app-id", bindingKey: "v1|linked")))
        XCTAssertFalse(reuse(authority: AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 4, appID: "app-id", bindingKey: "v1|linked")))
        XCTAssertFalse(reuse(authority: AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 3, appID: "other-app", bindingKey: "v1|linked")))
        XCTAssertFalse(reuse(authority: AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 3, appID: "app-id", bindingKey: "v2|linked")))
        XCTAssertFalse(reuse(authority: AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 3, appID: "app-id", bindingKey: "v1|unlinked")))
        XCTAssertFalse(reuse(authority: nil), "signed out")
        // No container, a static (unsigned) container, hold, dismissal, no view.
        XCTAssertFalse(reuse(identity: nil))
        XCTAssertFalse(reuse(identity: AppContentContainerIdentity(authority: nil, allowedOrigin: origin)))
        XCTAssertFalse(reuse(held: true))
        XCTAssertFalse(reuse(dismissing: true))
        XCTAssertFalse(reuse(live: false))
        // Terminal failures and closed sheets.
        XCTAssertFalse(reuse(phase: .failed(.contentProcessTerminated)))
        XCTAssertFalse(reuse(phase: .failed(.launchError(.launchFailed))))
        XCTAssertFalse(reuse(phase: .failed(.loadFailed)))
        XCTAssertFalse(reuse(phase: .closed))
    }

    func testMintAdmissionRejectsStaleOrWithdrawnAuthorityAndDemotesOriginChange() {
        var (container, _) = openCold()
        container.beginReuseIntent()
        let policy = AppContentBrowserPolicy(initialURL: secondLaunch)
        let bumped = AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 4, appID: "app-id", bindingKey: "v1|linked")
        // Withdrawn or changed authority rejects the stale minted URL outright
        // (never mounts or remounts it into a new container).
        XCTAssertEqual(container.admit(authority: bumped, requestedAuthority: authority, origin: policy.allowedOrigin),
                       .reject(teardown: .revoked))
        XCTAssertEqual(container.admit(authority: nil, requestedAuthority: authority, origin: policy.allowedOrigin),
                       .reject(teardown: .accountUnavailable))
        let otherOrigin = AppContentBrowserPolicy(initialURL: otherOriginLaunch).allowedOrigin
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: otherOrigin),
                       .coldCreate(teardown: .revoked), "exact allowed origin changed under same authority")
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: nil), .hold)

        // Even before any container is mounted (first mint), withdrawn or
        // changed authority must reject instead of mounting the stale URL.
        container.teardown()
        container.beginColdIntent()
        XCTAssertEqual(container.admit(authority: nil, requestedAuthority: authority, origin: policy.allowedOrigin),
                       .reject(teardown: .accountUnavailable))
        XCTAssertEqual(container.admit(authority: bumped, requestedAuthority: authority, origin: policy.allowedOrigin),
                       .reject(teardown: .revoked))
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: policy.allowedOrigin),
                       .coldCreate(teardown: nil))
    }

    func testInPlaceReloadAdvancesIntentIDSoOutgoingDidFinishCannotCompleteReload() {
        var (container, load) = openCold()
        let priorIntent = load.generation
        let reloadIntent = load.beginReload()
        container.beginReloadIntent()
        XCTAssertEqual(reloadIntent, priorIntent + 1)
        XCTAssertEqual(container.containerGeneration, 1)
        XCTAssertTrue(load.hasProvisionalNavigation)
        XCTAssertFalse(load.finished)
        XCTAssertTrue(load.revealed)
        XCTAssertFalse(load.awaitingLaunchResponse)

        // Late didFinish from the document being reloaded carries priorIntent
        // and must be ignored.
        load.didFinish(url: URL(string: "https://app.example.test/page-a")!, generation: priorIntent)
        XCTAssertTrue(load.hasProvisionalNavigation)
        XCTAssertFalse(load.finished)

        // Only the reload's own intent completes it.
        load.committed(url: URL(string: "https://app.example.test/page-a")!, generation: reloadIntent)
        load.didFinish(url: URL(string: "https://app.example.test/page-a")!, generation: reloadIntent)
        XCTAssertFalse(load.hasProvisionalNavigation)
        XCTAssertTrue(load.finished)
    }

    func testAbortedExpectedUncommittedIntentSurfacesLoadFailedInsteadOfHanging() {
        // An ordinary cancelled navigation is ignored, but NSURLErrorCancelled
        // on the active uncommitted intent navigation (e.g. aborted by an
        // outgoing document during a route switch) surfaces `.loadFailed`
        // unless a policy hold is active.
        XCTAssertNil(AppContentLoadFailure.classify(
            domain: NSURLErrorDomain, code: URLError.cancelled.rawValue,
            isHeld: false, hasCommittedDocument: false, isExpectedUncommittedIntent: false))
        XCTAssertEqual(AppContentLoadFailure.classify(
            domain: NSURLErrorDomain, code: URLError.cancelled.rawValue,
            isHeld: false, hasCommittedDocument: false, isExpectedUncommittedIntent: true), .loadFailed)
        XCTAssertNil(AppContentLoadFailure.classify(
            domain: NSURLErrorDomain, code: URLError.cancelled.rawValue,
            isHeld: true, hasCommittedDocument: false, isExpectedUncommittedIntent: true))
    }

    // MARK: Teardown

    func testEveryTeardownLeavesNoParkedContainerAndTheNextMountIsFresh() {
        let reasons: [AppContentTeardownReason] = [
            .closed, .policyHold, .revoked, .accountUnavailable, .crashed, .superseded,
            .failed(.launchError(.unlinked)), .failed(.loadFailed), .failed(.launchUnavailable),
        ]
        for reason in reasons {
            var (container, load) = openCold()
            let token = container.continuation(load: load, scopedToDocument: true)
            XCTAssertTrue(container.accepts(token, load: load))
            XCTAssertTrue(container.teardown(), "\(reason)")
            XCTAssertFalse(container.isMounted)
            XCTAssertNil(container.identity)
            XCTAssertFalse(container.painted)
            XCTAssertFalse(container.teardown(), "nothing parked to tear down twice")
            XCTAssertFalse(container.accepts(token, load: load), "stale callbacks after \(reason)")
            // The next intent is a cold create in a brand-new container.
            container.beginColdIntent()
            let intent = load.beginMint()
            XCTAssertFalse(container.accepts(token, load: load))
            XCTAssertEqual(container.admit(authority: authority, origin: origin), .coldCreate(teardown: nil))
            let generation = container.mount(AppContentContainerIdentity(authority: authority, allowedOrigin: origin))
            XCTAssertEqual(generation, 2)
            XCTAssertTrue(load.mintFinished(generation: intent, launched: true))
            XCTAssertFalse(container.accepts(token, load: load))
            XCTAssertTrue(container.accepts(container.continuation(load: load), load: load))
        }
    }

    func testTeardownReasonsMapOntoClosedTelemetryOutcomes() {
        XCTAssertEqual(AppContentTeardownReason.closed.telemetryOutcome, .closed)
        XCTAssertEqual(AppContentTeardownReason.policyHold.telemetryOutcome, .policyHold)
        XCTAssertEqual(AppContentTeardownReason.revoked.telemetryOutcome, .revoked)
        XCTAssertEqual(AppContentTeardownReason.accountUnavailable.telemetryOutcome, .accountUnavailable)
        XCTAssertEqual(AppContentTeardownReason.crashed.telemetryOutcome, .crashed)
        XCTAssertEqual(AppContentTeardownReason.superseded.telemetryOutcome, .superseded)
        XCTAssertEqual(AppContentTeardownReason.failed(.offline).telemetryOutcome, .networkOffline)
        XCTAssertEqual(AppContentTeardownReason.failed(.launchError(.temporarilyUnavailable)).telemetryOutcome,
                       .temporarilyUnavailable)
    }

    func testSwipeDismissalDuringAPendingReuseMintNeverLoadsIntoAView() {
        var (container, load) = openCold()
        container.beginReuseIntent()
        let intent = load.beginMint()
        load.beginDismissal()
        XCTAssertTrue(load.isDismissing)
        XCTAssertFalse(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: false, isDismissing: true, hasLiveView: true))
        // The session destroys the container at once; the mint is stale.
        XCTAssertTrue(container.teardown())
        XCTAssertFalse(load.mintFinished(generation: intent, launched: true))
        XCTAssertEqual(load.phase, .minting)
        // A canceled swipe restarts with a fresh cold launch.
        XCTAssertTrue(load.cancelDismissal())
        container.beginColdIntent()
        let fresh = load.beginMint()
        XCTAssertEqual(container.admit(authority: authority, origin: origin), .coldCreate(teardown: nil))
        XCTAssertEqual(container.mount(AppContentContainerIdentity(authority: authority, allowedOrigin: origin)), 2)
        XCTAssertTrue(load.mintFinished(generation: fresh, launched: true))
    }

    func testSwipeDismissalWithAMintedButUnloadedSwitchInvalidatesIt() {
        var (container, load) = openCold()
        container.beginReuseIntent()
        let intent = load.beginMint()
        XCTAssertTrue(load.mintFinished(generation: intent, launched: true))
        load.beginDismissal(invalidateUnmountedLoad: true)
        XCTAssertTrue(container.teardown())
        XCTAssertEqual(load.phase, .minting)
        XCTAssertNotEqual(load.generation, intent)
        load.committed(generation: intent)
        XCTAssertFalse(load.revealed)
    }

    func testCrashTerminalErrorAndHoldEndTheIntentAndRejectLaterCallbacks() {
        // Crash.
        var (container, load) = openCold()
        let token = container.continuation(load: load)
        XCTAssertTrue(load.fail(.contentProcessTerminated, generation: load.generation))
        container.teardown()
        XCTAssertFalse(container.accepts(token, load: load))
        XCTAssertFalse(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: false, isDismissing: false, hasLiveView: false))

        // atum-launch-error on a reuse switch's launch response.
        (container, load) = openCold()
        container.beginReuseIntent()
        let intent = load.beginMint()
        XCTAssertEqual(container.admit(authority: authority, origin: origin), .reuse)
        load.mintFinished(generation: intent, launched: true)
        XCTAssertEqual(load.consumeMainFrameResponse(statusCode: 200, canShowMIMEType: true,
                                                     launchErrorHeader: "launch_replayed", generation: intent),
                       .launchError(.launchFailed))
        container.teardown()
        XCTAssertFalse(container.accepts(container.continuation(load: load), load: load))

        // Policy hold during a reuse mint: the held policy is never reused.
        (container, load) = openCold()
        container.beginReuseIntent()
        _ = load.beginMint()
        XCTAssertFalse(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: true, isDismissing: false, hasLiveView: true))
        container.teardown()
        XCTAssertFalse(container.isMounted)
    }

    func testCloseIsTerminalAndRejectsEveryContinuation() {
        var (container, load) = openCold()
        let token = container.continuation(load: load, scopedToDocument: true)
        container.teardown()
        load.close()
        XCTAssertFalse(container.accepts(token, load: load))
        XCTAssertFalse(container.accepts(container.continuation(load: load), load: load))
        XCTAssertEqual(load.beginMint(), load.generation, "closed: no new intent")
    }

    // MARK: Continuation guard

    func testContinuationGuardChecksAccountContainerIntentAndDocument() {
        var (container, load) = openCold()
        let live = container.continuation(load: load, scopedToDocument: true)
        XCTAssertTrue(container.accepts(live, load: load))
        XCTAssertFalse(container.accepts(AppContentContinuation(
            authority: AppContentContainerAuthority(accountKey: "x", accountGeneration: 3, appID: "app-id", bindingKey: "v1|linked"),
            containerGeneration: live.containerGeneration, intentID: live.intentID, documentID: live.documentID), load: load))
        XCTAssertFalse(container.accepts(AppContentContinuation(
            authority: authority, containerGeneration: live.containerGeneration + 1,
            intentID: live.intentID, documentID: live.documentID), load: load))
        XCTAssertFalse(container.accepts(AppContentContinuation(
            authority: authority, containerGeneration: live.containerGeneration,
            intentID: live.intentID + 1, documentID: live.documentID), load: load))
        // A newer commit makes the older document's callbacks stale.
        container.noteCommit()
        XCTAssertFalse(container.accepts(live, load: load))
        XCTAssertTrue(container.accepts(AppContentContinuation(
            authority: authority, containerGeneration: live.containerGeneration,
            intentID: live.intentID), load: load), "intent-scoped callbacks are still current")
    }

    // MARK: History floor

    func testHistoryFloorBlocksBackIntoThePreviousRouteAndLaunchCodes() {
        var floor = AppContentHistoryFloor<Int>()
        let oldDoc = URL(string: "https://app.example.test/old")!
        let newDoc = URL(string: "https://app.example.test/new")!
        let deeper = URL(string: "https://app.example.test/new/detail")!
        XCTAssertTrue(floor.allowsBack(webKitCanGoBack: true, backItem: 1))
        XCTAssertTrue(floor.admitsBackForward(targetURL: oldDoc, history: [(item: 1, url: oldDoc)]))

        // Route switch: everything the container held goes below the floor.
        floor.raise(above: [1, 2, 3])
        // The fresh launch URL committed as a document joins the floor.
        floor.noteCommitted(item: 4, url: secondLaunch, launchURL: secondLaunch)
        floor.noteCommitted(item: 5, url: newDoc, launchURL: secondLaunch)
        XCTAssertEqual(floor.barrier, [1, 2, 3, 4])

        XCTAssertFalse(floor.allowsBack(webKitCanGoBack: true, backItem: 3))
        XCTAssertFalse(floor.allowsBack(webKitCanGoBack: true, backItem: 4), "never back onto a launch code")
        XCTAssertTrue(floor.allowsBack(webKitCanGoBack: true, backItem: 5))
        XCTAssertFalse(floor.allowsBack(webKitCanGoBack: false, backItem: 5))
        XCTAssertFalse(floor.allowsBack(webKitCanGoBack: true, backItem: nil))
        XCTAssertFalse(floor.allowsForward(webKitCanGoForward: true, forwardItem: 2))
        XCTAssertTrue(floor.allowsForward(webKitCanGoForward: true, forwardItem: 6))

        XCTAssertTrue(floor.hasCrossed(currentItem: 2))
        XCTAssertFalse(floor.hasCrossed(currentItem: 5))
        XCTAssertFalse(floor.hasCrossed(currentItem: nil))

        let history: [(item: Int, url: URL?)] = [(1, oldDoc), (3, oldDoc), (4, secondLaunch), (5, newDoc), (6, deeper)]
        XCTAssertTrue(floor.admitsBackForward(targetURL: newDoc, history: history))
        XCTAssertTrue(floor.admitsBackForward(targetURL: deeper, history: history))
        XCTAssertFalse(floor.admitsBackForward(targetURL: oldDoc, history: history), "history.go(-n) past the floor")
        XCTAssertFalse(floor.admitsBackForward(targetURL: secondLaunch, history: history))
        XCTAssertFalse(floor.admitsBackForward(targetURL: nil, history: history))
        XCTAssertFalse(floor.admitsBackForward(targetURL: URL(string: "https://app.example.test/unknown")!,
                                               history: history))
        // A target URL shared with a barrier item is ambiguous: fail closed.
        let ambiguous: [(item: Int, url: URL?)] = [(2, newDoc), (5, newDoc)]
        XCTAssertFalse(floor.admitsBackForward(targetURL: newDoc, history: ambiguous))

        floor.reset()
        XCTAssertTrue(floor.barrier.isEmpty)
        XCTAssertTrue(floor.allowsBack(webKitCanGoBack: true, backItem: 3))
    }

    func testColdContainerFloorStillExcludesItsLaunchURL() {
        var floor = AppContentHistoryFloor<Int>()
        floor.noteCommitted(item: 1, url: firstLaunch, launchURL: firstLaunch)
        floor.noteCommitted(item: 2, url: URL(string: "https://app.example.test/readings")!, launchURL: firstLaunch)
        XCTAssertFalse(floor.allowsBack(webKitCanGoBack: true, backItem: 1))
        XCTAssertFalse(floor.hasCrossed(currentItem: 2))
        floor.noteCommitted(item: 3, url: nil, launchURL: firstLaunch)
        floor.noteCommitted(item: nil, url: firstLaunch, launchURL: firstLaunch)
        floor.noteCommitted(item: 4, url: firstLaunch, launchURL: nil)
        XCTAssertEqual(floor.barrier, [1])
    }
}

/// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a Bot API route button's `start_param`
/// rides the opening route's launches (first and Retry) and never a `⋯`
/// switch, nor the opening route again after one.
final class AppContentStartParamScopeTests: XCTestCase {
    private let minted = URL(string: "https://app.example.test/atum/launch/panel?code=one-time")!

    func testStartParamRidesTheOpeningRouteAndItsRetry() throws {
        let scope = AppContentStartParamScope(startParam: "reading_42")
        let first = try XCTUnwrap(scope.target(for: minted))
        XCTAssertEqual(first.absoluteString, minted.absoluteString + "#atum_start_param=reading_42")
        // Retry re-mints the same route (`relaunch()` with no new route).
        let retried = try XCTUnwrap(scope.target(for: URL(string: "https://app.example.test/atum/launch/panel?code=two")!))
        XCTAssertEqual(retried.fragment, "atum_start_param=reading_42")
        // A no-op "switch" to the same route keeps it.
        var same = scope
        same.noteRouteSwitch(from: "readings", to: "readings")
        XCTAssertEqual(same.startParam, "reading_42")
    }

    func testRouteSwitchDropsTheStartParamForGood() throws {
        var scope = AppContentStartParamScope(startParam: "reading_42")
        scope.noteRouteSwitch(from: "readings", to: "library")
        XCTAssertNil(scope.startParam)
        XCTAssertEqual(scope.target(for: minted), minted, "the switched-to route loads its bare signed launch")
        // Switching back to the opening route does not resurrect it.
        scope.noteRouteSwitch(from: "library", to: "readings")
        XCTAssertNil(scope.startParam)
        XCTAssertNil(try XCTUnwrap(scope.target(for: minted)).fragment)
    }

    func testWithoutStartParamTheMintedURLIsLoadedUnchanged() {
        XCTAssertEqual(AppContentStartParamScope(startParam: nil).target(for: minted), minted)
    }

    func testUnappliableStartParamFailsTheMintClosed() {
        // A malformed parameter, or a launch URL that already has a fragment or
        // is not https, never loads (`BotAPIRichMessage.launchURL`).
        XCTAssertNil(AppContentStartParamScope(startParam: "bad param!").target(for: minted))
        let scope = AppContentStartParamScope(startParam: "ok")
        XCTAssertNil(scope.target(for: URL(string: "https://app.example.test/launch#x")!))
        XCTAssertNil(scope.target(for: URL(string: "http://app.example.test/launch")!))
    }
}

final class AppContentRouteHistoryTests: XCTestCase {
    func testBackPrefersWebThenRelaunchesOnlyCommittedRoutesInTheSameBinding() {
        let a = AppContentContainerAuthority(accountKey: "a", accountGeneration: 1,
                                             appID: "app", bindingKey: "one")
        let b = AppContentContainerAuthority(accountKey: "a", accountGeneration: 2,
                                             appID: "app", bindingKey: "one")
        var history = AppContentRouteHistory()
        history.committed("reports-reader", authority: a)
        history.committed("chat", authority: a)
        history.committed("chat", authority: a)
        XCTAssertEqual(history.back(webCanGoBack: true, current: "chat", authority: a), .web)
        XCTAssertNil(history.back(webCanGoBack: false, current: "uncommitted", authority: a))
        XCTAssertNil(history.back(webCanGoBack: false, current: "chat", authority: nil))
        XCTAssertNil(history.back(webCanGoBack: false, current: "chat", authority: b))
        XCTAssertEqual(history.back(webCanGoBack: false, current: "chat", authority: a),
                       .relaunch("reports-reader"))
        history.leaveCurrentRoute()
        history.committed("reports-reader", authority: a)
        XCTAssertNil(history.back(webCanGoBack: false, current: "reports-reader", authority: a))
        history.committed("chat", authority: b)
        XCTAssertNil(history.back(webCanGoBack: false, current: "chat", authority: b))
        XCTAssertEqual(history.back(webCanGoBack: true, current: nil, authority: nil), .web)
    }

    func testSignedRouteBackSelectsColdCreateSoInPageBackFromDetailSucceeds() {
        let authority = AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 3, appID: "app-id", bindingKey: "v1|linked")
        let reportsLaunch = URL(string: "https://app.example.test/atum/launch/panel?code=reports-1")!
        let chatLaunch = URL(string: "https://app.example.test/atum/launch/panel?code=chat-2")!
        let reportsReturnLaunch = URL(string: "https://app.example.test/atum/launch/panel?code=reports-3")!
        let reportsURL = URL(string: "https://app.example.test/reports")!
        let chatURL = URL(string: "https://app.example.test/chat")!
        let reportDetailURL = URL(string: "https://app.example.test/reports/42")!
        let origin = AppContentBrowserPolicy(initialURL: reportsLaunch).allowedOrigin!

        var container = AppContentContainerState()
        var load = AppContentLoadState.minting()
        var floor = AppContentHistoryFloor<Int>()
        var routes = AppContentRouteHistory()

        // 1. Open Reports (cold create, container generation 1).
        container.beginColdIntent()
        let openIntent = load.beginMint()
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: origin),
                       .coldCreate(teardown: nil))
        XCTAssertEqual(container.mount(AppContentContainerIdentity(authority: authority, allowedOrigin: origin)), 1)
        XCTAssertTrue(load.mintFinished(generation: openIntent, launched: true))
        floor.noteCommitted(item: 1, url: reportsLaunch, launchURL: reportsLaunch)
        floor.noteCommitted(item: 2, url: reportsURL, launchURL: reportsLaunch)
        container.noteCommit()
        load.committed(url: reportsURL, generation: openIntent)
        routes.committed("reports", authority: authority)

        // 2. Switch to Chat via `⋯` (reuses container 1; Reports moves below the history floor).
        XCTAssertTrue(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: false, isDismissing: false, hasLiveView: true))
        floor.raise(above: [1, 2])
        container.beginReuseIntent()
        let chatIntent = load.beginMint()
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: origin), .reuse)
        XCTAssertTrue(load.mintFinished(generation: chatIntent, launched: true))
        floor.noteCommitted(item: 3, url: chatLaunch, launchURL: chatLaunch)
        floor.noteCommitted(item: 4, url: chatURL, launchURL: chatLaunch)
        container.noteCommit()
        load.committed(url: chatURL, generation: chatIntent)
        routes.committed("chat", authority: authority)

        // WebKit Back is blocked by the floor; native Back resolves to a signed route return.
        let canGoBackInChat = floor.allowsBack(webKitCanGoBack: true, backItem: 3)
        XCTAssertFalse(canGoBackInChat)
        XCTAssertEqual(routes.back(webCanGoBack: canGoBackInChat, current: "chat", authority: authority),
                       .relaunch("reports"))

        // If container 1 were reused for the return, the older Reports URL below
        // the floor would make in-page Back from a detail page fail closed.
        let reusedDuplicateHistory: [(item: Int, url: URL?)] = [
            (1, reportsLaunch), (2, reportsURL), (3, chatLaunch), (4, chatURL), (5, reportsURL),
        ]
        XCTAssertFalse(floor.admitsBackForward(targetURL: reportsURL, history: reusedDuplicateHistory))

        // 3. Signed route-level Back to Reports must select cold-create, even
        // when authority, origin, phase and live view all still match.
        routes.leaveCurrentRoute()
        XCTAssertFalse(AppContentContainerState.canReuse(
            identity: container.identity, authority: authority, phase: load.phase,
            isHeld: false, isDismissing: false, hasLiveView: true, isRouteReturn: true))
        XCTAssertTrue(container.teardown())
        floor.reset()
        container.beginColdIntent()
        let returnIntent = load.beginMint()

        // Authority and origin checks stay intact on the cold-create return path.
        let revoked = AppContentContainerAuthority(
            accountKey: "acct-key", accountGeneration: 4, appID: "app-id", bindingKey: "v1|linked")
        XCTAssertEqual(container.admit(authority: revoked, requestedAuthority: authority, origin: origin),
                       .reject(teardown: .revoked))
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: nil), .hold)
        XCTAssertEqual(container.admit(authority: authority, requestedAuthority: authority, origin: origin),
                       .coldCreate(teardown: nil))

        XCTAssertEqual(container.mount(AppContentContainerIdentity(authority: authority, allowedOrigin: origin)), 2)
        XCTAssertTrue(load.mintFinished(generation: returnIntent, launched: true))
        floor.noteCommitted(item: 10, url: reportsReturnLaunch, launchURL: reportsReturnLaunch)
        floor.noteCommitted(item: 11, url: reportsURL, launchURL: reportsReturnLaunch)
        container.noteCommit()
        load.committed(url: reportsURL, generation: returnIntent)
        routes.committed("reports", authority: authority)
        XCTAssertFalse(floor.allowsBack(webKitCanGoBack: true, backItem: 10),
                       "cold container still blocks Back onto its one-time launch URL")
        XCTAssertNil(routes.back(webCanGoBack: false, current: "reports", authority: authority))

        // 4. Open a report detail inside Reports, then tap in-page Back.
        let freshHistory: [(item: Int, url: URL?)] = [(10, reportsReturnLaunch), (11, reportsURL)]
        let canGoBackFromDetail = floor.allowsBack(webKitCanGoBack: true, backItem: 11)
        XCTAssertTrue(canGoBackFromDetail)
        XCTAssertEqual(routes.back(webCanGoBack: canGoBackFromDetail, current: "reports", authority: authority), .web)
        XCTAssertTrue(floor.admitsBackForward(targetURL: reportsURL, history: freshHistory))
        XCTAssertFalse(floor.admitsBackForward(targetURL: reportsReturnLaunch, history: freshHistory))
        XCTAssertFalse(floor.hasCrossed(currentItem: 11))
        XCTAssertNotEqual(reportDetailURL, reportsURL)
    }
}
