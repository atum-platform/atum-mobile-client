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
