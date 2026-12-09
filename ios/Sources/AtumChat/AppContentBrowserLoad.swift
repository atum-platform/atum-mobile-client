import Foundation

/// Stage A4-S1I: the pure load, failure and recovery model behind the in-app
/// browser sheet (`AppContentBrowser`). No WebKit, no SwiftUI: the view feeds
/// WebKit delegate and KVO events in, and reads what to draw and which
/// recovery is safe out.
///
/// Security invariants carried from A4-S0 and the A4 master spec (T1, §1):
/// - A one-time signed launch URL is never reloaded or replayed. Recovery from
///   a failure, a renderer crash or a launch error is a *fresh* signed launch
///   (a new mint) in a brand-new non-persistent `WKWebView`, or Close.
/// - Every event carries the load `generation` it belongs to; a stale event
///   (from a discarded web view or an abandoned mint) changes nothing.
/// - Policy holds (`AppContentBrowserPolicy.held`) are owned by the A4-S0
///   policy and are never downgraded into a launch error or a load failure.

/// The `atum-launch-error` landing header a catalog app's launch endpoint
/// sends instead of opening the page (desktop `electron/app-view/controller.ts`
/// `landingError`). Read only from the first main-frame response of a launch.
public enum AppContentLaunchError: String, Equatable, Sendable {
    /// `unlinked` / `not_linked`: the app account is not linked.
    case unlinked
    /// `temporarily_unavailable`, `app_credential_invalid`,
    /// `launch_not_configured`: the app cannot launch right now.
    case temporarilyUnavailable
    /// Any other value (`launch_invalid`, `launch_replayed`, ...): the launch
    /// itself was refused.
    case launchFailed

    public static let headerName = "atum-launch-error"

    /// Maps a header value onto the vocabulary; nil when absent or blank.
    public init?(headerValue: String?) {
        guard let raw = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        switch raw {
        case "unlinked", "not_linked":
            self = .unlinked
        case "temporarily_unavailable", "app_credential_invalid", "launch_not_configured":
            self = .temporarilyUnavailable
        default:
            self = .launchFailed
        }
    }
}

/// Why the sheet shows its native failure notice instead of web content.
public enum AppContentLoadFailure: Equatable, Sendable {
    /// The signed launch could not be minted (nil URL or request failure).
    case launchUnavailable
    /// The launch endpoint answered with `atum-launch-error`.
    case launchError(AppContentLaunchError)
    /// The device is offline or lost its connection.
    case offline
    /// The main-frame load failed for another reason.
    case loadFailed
    /// WebKit's web content process terminated (renderer crash / jetsam).
    case contentProcessTerminated

    public var isOffline: Bool { self == .offline }

    /// `NSURLErrorDomain` codes that mean the network is unreachable.
    static let offlineCodes: Set<Int> = [
        URLError.notConnectedToInternet.rawValue,
        URLError.networkConnectionLost.rawValue,
        URLError.dataNotAllowed.rawValue,
        URLError.internationalRoamingOff.rawValue,
        URLError.cannotFindHost.rawValue,
        URLError.cannotConnectToHost.rawValue,
        URLError.dnsLookupFailed.rawValue,
        URLError.timedOut.rawValue,
    ]

    /// `WebKitErrorFrameLoadInterruptedByPolicyChange`: our own policy
    /// cancellation (Layer 1/2, launch-error header), or WebKit aborting a
    /// non-committing response (`204`, attachment, unsupported MIME type).
    static let webKitPolicyInterruptedCode = 102
    static let webKitErrorDomain = "WebKitErrorDomain"

    /// A main-frame response that WebKit cannot commit as a document (`204 No
    /// Content`, `205 Reset Content`, or a MIME type WebKit cannot render).
    public static func isUnrenderableMainFrameResponse(statusCode: Int?, canShowMIMEType: Bool) -> Bool {
        if !canShowMIMEType { return true }
        if let statusCode, statusCode == 204 || statusCode == 205 { return true }
        return false
    }

    /// Classifies a `didFailProvisionalNavigation` / `didFail` error. Nil means
    /// the error is not a user-visible failure (a cancellation the host or the
    /// policy caused, or a navigation the page itself superseded).
    ///
    /// When `isHeld` is false and no document has committed yet
    /// (`hasCommittedDocument == false`), a `WebKitErrorDomain` `102`
    /// interruption means WebKit aborted the initial load without committing a
    /// document (such as a null-body response), which would otherwise leave the
    /// sheet blank behind the ground: surface `.loadFailed` while preserving
    /// active policy holds.
    public static func classify(
        domain: String,
        code: Int,
        isHeld: Bool = false,
        hasCommittedDocument: Bool = true
    ) -> AppContentLoadFailure? {
        if domain == NSURLErrorDomain {
            if code == URLError.cancelled.rawValue { return nil }
            return offlineCodes.contains(code) ? .offline : .loadFailed
        }
        if domain == webKitErrorDomain, code == webKitPolicyInterruptedCode {
            return (!isHeld && !hasCommittedDocument) ? .loadFailed : nil
        }
        return .loadFailed
    }
}

/// The browser sheet's load lifecycle for one session. A new mint or a fresh
/// reopen starts a new `generation`; every event names the generation it came
/// from and stale events are ignored. Once closed, no continuation can revive
/// or mutate the session.
public struct AppContentLoadState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Waiting for a fresh signed launch URL; no web view is mounted.
        case minting
        /// A web view for this generation is loading or showing content.
        case loading
        /// Native failure notice; the web view for this generation is discarded.
        case failed(AppContentLoadFailure)
        /// Sheet dismissal began: terminal; no mint or delegate callback applies.
        case closed
    }

    public private(set) var phase: Phase
    public private(set) var generation: Int
    /// `WKWebView.estimatedProgress`, clamped to `0...1`.
    public private(set) var progress: Double
    /// The first main-frame commit happened: the web view may be shown over
    /// the ground (zero white flash before this point).
    public private(set) var revealed: Bool
    /// The main-frame load finished.
    public private(set) var finished: Bool
    /// The first main-frame response of a launch has not been inspected yet
    /// (`atum-launch-error` is read once per launch, like desktop's
    /// `expectedLanding` correlation).
    public private(set) var awaitingLaunchResponse: Bool
    /// A main-frame provisional navigation is currently in flight (`WKWebView.url`
    /// may reflect the provisional URL while `reload()` would still replay the
    /// previous committed document).
    public private(set) var hasProvisionalNavigation: Bool
    /// The URL of the last committed main-frame document (never provisional).
    public private(set) var committedURL: URL?
    /// The initial request URL of the last committed back-forward item, if known.
    public private(set) var committedInitialURL: URL?
    /// Whether a non-GET or form-submission main-frame navigation has been
    /// allowed in this `WKWebView` generation. Latched monotonically until a
    /// brand-new `WKWebView` is created so a concurrent fragment navigation or
    /// back/forward transition can never clear it and let `reload()` resubmit
    /// a POST body.
    public private(set) var hasObservedNonGETMainFrameNavigation: Bool
    /// Whether an interactive sheet dismissal is currently in progress. Blocks
    /// any pending mint from installing a launch URL while departing; cleared
    /// if the swipe is cancelled, or finalized by `close()`.
    public private(set) var isDismissing: Bool

    /// Whether the committed main-frame document is proven GET-only for this
    /// `WKWebView` generation.
    public var committedRequestIsGET: Bool { !hasObservedNonGETMainFrameNavigation }

    /// A state waiting for a signed launch (generation 1).
    public static func minting() -> AppContentLoadState {
        AppContentLoadState(phase: .minting, generation: 1, awaitingLaunchResponse: true)
    }

    /// A state loading a static, caller-supplied URL (generation 1).
    public static func loading(isLaunch: Bool) -> AppContentLoadState {
        AppContentLoadState(phase: .loading, generation: 1, awaitingLaunchResponse: isLaunch)
    }

    private init(phase: Phase, generation: Int, awaitingLaunchResponse: Bool) {
        self.phase = phase
        self.generation = generation
        self.progress = 0
        self.revealed = false
        self.finished = false
        self.awaitingLaunchResponse = awaitingLaunchResponse
        self.hasProvisionalNavigation = false
        self.committedURL = nil
        self.committedInitialURL = nil
        self.hasObservedNonGETMainFrameNavigation = false
        self.isDismissing = false
    }

    public var isClosed: Bool { phase == .closed }

    /// Starts a fresh signed launch: a new generation with no web view.
    /// No-op once closed or while dismissing.
    @discardableResult
    public mutating func beginMint() -> Int {
        guard phase != .closed, !isDismissing else { return generation }
        return restart(phase: .minting, awaitingLaunchResponse: true)
    }

    /// Starts a fresh load of a known URL in a brand-new web view.
    /// No-op once closed or while dismissing.
    @discardableResult
    public mutating func beginLoad(isLaunch: Bool) -> Int {
        guard phase != .closed, !isDismissing else { return generation }
        return restart(phase: .loading, awaitingLaunchResponse: isLaunch)
    }

    /// Interactive sheet dismissal started (for example, a swipe-down gesture).
    /// Immediately invalidates any in-flight mint or unmounted launch load so
    /// no signed URL can be installed or loaded into the departing sheet while
    /// allowing a canceled swipe to resume cleanly via `cancelDismissal()`.
    public mutating func beginDismissal(invalidateUnmountedLoad: Bool = false) {
        guard phase != .closed, !isDismissing else { return }
        isDismissing = true
        if phase == .minting {
            generation &+= 1
        } else if invalidateUnmountedLoad, phase == .loading {
            generation &+= 1
            phase = .minting
            progress = 0
            revealed = false
            finished = false
            awaitingLaunchResponse = true
            hasProvisionalNavigation = false
            committedURL = nil
            committedInitialURL = nil
            hasObservedNonGETMainFrameNavigation = false
        }
    }

    /// An interactive dismissal was canceled and the sheet sprang back.
    /// Returns `true` when the sheet was still minting and should start a fresh
    /// signed launch.
    @discardableResult
    public mutating func cancelDismissal() -> Bool {
        guard phase != .closed, isDismissing else { return false }
        isDismissing = false
        return phase == .minting
    }

    /// Marks the presentation closed synchronously when dismissal starts or
    /// finishes so no in-flight mint or detached web-view continuation can
    /// install content.
    public mutating func close() {
        guard phase != .closed else { return }
        generation &+= 1
        phase = .closed
        progress = 0
        revealed = false
        finished = false
        awaitingLaunchResponse = false
        hasProvisionalNavigation = false
        committedURL = nil
        committedInitialURL = nil
        hasObservedNonGETMainFrameNavigation = false
        isDismissing = false
    }

    /// The mint for `generation` returned. Returns false (and changes nothing)
    /// for a stale mint or one that finished after dismissal started or closed.
    @discardableResult
    public mutating func mintFinished(generation: Int, launched: Bool) -> Bool {
        guard !isDismissing, generation == self.generation, phase == .minting else { return false }
        if launched {
            phase = .loading
        } else {
            phase = .failed(.launchUnavailable)
        }
        return true
    }

    public mutating func noteNonGETMainFrameNavigation(generation: Int) {
        guard isLive(generation) else { return }
        hasObservedNonGETMainFrameNavigation = true
    }

    public mutating func beginProvisionalNavigation(generation: Int) {
        guard isLive(generation) else { return }
        hasProvisionalNavigation = true
    }

    public mutating func didCancelProvisionalNavigation(generation: Int) {
        guard isLive(generation) else { return }
        hasProvisionalNavigation = false
    }

    public mutating func observeProgress(_ value: Double, generation: Int) {
        guard isLive(generation) else { return }
        progress = min(max(value, 0), 1)
        if progress >= 1 { finished = true }
    }

    public mutating func committed(
        url: URL? = nil,
        initialURL: URL? = nil,
        isGET: Bool = true,
        generation: Int
    ) {
        guard isLive(generation) else { return }
        revealed = true
        hasProvisionalNavigation = false
        if let url { committedURL = url }
        committedInitialURL = initialURL
        if !isGET { hasObservedNonGETMainFrameNavigation = true }
    }

    public mutating func didFinish(
        url: URL? = nil,
        initialURL: URL? = nil,
        generation: Int
    ) {
        guard isLive(generation) else { return }
        revealed = true
        finished = true
        progress = 1
        hasProvisionalNavigation = false
        if let url { committedURL = url }
        if let initialURL { committedInitialURL = initialURL }
    }

    /// Inspects the first main-frame response of a launch for
    /// `atum-launch-error`. Returns the error when it should replace the page
    /// (the caller cancels the response and discards the web view); later
    /// responses of the same launch are never inspected.
    public mutating func consumeLaunchResponse(headerValue: String?, generation: Int) -> AppContentLaunchError? {
        guard isLive(generation), awaitingLaunchResponse else { return nil }
        awaitingLaunchResponse = false
        guard let error = AppContentLaunchError(headerValue: headerValue) else { return nil }
        phase = .failed(.launchError(error))
        hasProvisionalNavigation = false
        return error
    }

    /// Evaluates an allowed main-frame response before WebKit commits it:
    /// 1. Reads `atum-launch-error` on the first launch response only.
    /// 2. Converts terminal non-committing responses (`204`, `205`, or an
    ///    unrenderable MIME type) into `.loadFailed` when no document has been
    ///    revealed yet, so the sheet never stays blank behind the ground.
    public mutating func consumeMainFrameResponse(
        statusCode: Int?,
        canShowMIMEType: Bool,
        launchErrorHeader: String?,
        generation: Int
    ) -> AppContentLoadFailure? {
        guard isLive(generation) else { return nil }
        if let launchError = consumeLaunchResponse(headerValue: launchErrorHeader, generation: generation) {
            return .launchError(launchError)
        }
        if !revealed, AppContentLoadFailure.isUnrenderableMainFrameResponse(
            statusCode: statusCode,
            canShowMIMEType: canShowMIMEType
        ) {
            phase = .failed(.loadFailed)
            hasProvisionalNavigation = false
            return .loadFailed
        }
        return nil
    }

    /// A failure for `generation`. Returns true when the phase changed.
    @discardableResult
    public mutating func fail(_ failure: AppContentLoadFailure, generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        switch phase {
        case .minting, .loading:
            phase = .failed(failure)
            hasProvisionalNavigation = false
            return true
        case .failed, .closed:
            return false
        }
    }

    /// The 2 pt progress hairline is visible.
    public var showsProgress: Bool {
        switch phase {
        case .minting: true
        case .loading: !finished
        case .failed, .closed: false
        }
    }

    /// The hairline animates indeterminately (minting, or before WebKit
    /// reports any progress) instead of following `progress`.
    public var isIndeterminate: Bool {
        switch phase {
        case .minting: true
        case .loading: progress <= 0
        case .failed, .closed: false
        }
    }

    public var failure: AppContentLoadFailure? {
        if case let .failed(failure) = phase { return failure }
        return nil
    }

    private func isLive(_ generation: Int) -> Bool {
        generation == self.generation && phase == .loading
    }

    private mutating func restart(phase: Phase, awaitingLaunchResponse: Bool) -> Int {
        generation &+= 1
        self.phase = phase
        progress = 0
        revealed = false
        finished = false
        self.awaitingLaunchResponse = awaitingLaunchResponse
        hasProvisionalNavigation = false
        committedURL = nil
        committedInitialURL = nil
        hasObservedNonGETMainFrameNavigation = false
        isDismissing = false
        return generation
    }
}

/// Which recovery the sheet may run. Never `WKWebView.reload()` on a
/// one-time launch-code URL (master spec §1 item 3).
public enum AppContentRecovery: Equatable, Sendable {
    /// `WKWebView.reload()` on the current, replay-safe committed document.
    case reloadInPlace
    /// A fresh signed launch (new mint) in a brand-new web view.
    case relaunch
    /// Load the caller's static, replay-safe entry URL in a brand-new web view.
    case reopenInitial
    /// Nothing safe to retry: close the sheet.
    case close

    /// Resolves Reload against the live session state. Nil when no reload is
    /// offered (closed, held, minting, or nothing replay-safe to load).
    ///
    /// In-place `WKWebView.reload()` is allowed ONLY when the request WebKit
    /// would actually replay is proven safe:
    /// - A main-frame GET document has committed (`hasCommittedDocument`),
    /// - No provisional navigation is in flight (`!hasProvisionalNavigation`),
    /// - The committed URL (`committedURL`), its original request URL when
    ///   known (`committedInitialURL`), and the live `WKWebView.url`
    ///   (`currentURL`) are all replay-safe, and `currentURL` still matches
    ///   `committedURL` (same document ignoring fragment).
    /// Whenever any of those cannot be proven, Reload falls back to a fresh
    /// launch (or replay-safe reopen / nil) instead of replaying a committed
    /// one-time launch request.
    public static func reload(
        committedURL: URL?,
        committedInitialURL: URL? = nil,
        currentURL: URL?,
        launchURL: URL?,
        initialURL: URL?,
        canRelaunch: Bool,
        phase: AppContentLoadState.Phase,
        isHeld: Bool,
        hasCommittedDocument: Bool = true,
        hasProvisionalNavigation: Bool = false,
        committedRequestIsGET: Bool = true
    ) -> AppContentRecovery? {
        guard !isHeld else { return nil }
        switch phase {
        case .minting, .closed:
            return nil
        case .failed:
            let action = retry(canRelaunch: canRelaunch, initialURL: initialURL)
            return action == .close ? nil : action
        case .loading:
            if hasCommittedDocument,
               !hasProvisionalNavigation,
               committedRequestIsGET,
               let committedURL,
               let currentURL,
               sameDocument(currentURL, committedURL),
               isReloadInPlaceSafe(currentURL: committedURL, launchURL: launchURL),
               isReloadInPlaceSafe(currentURL: currentURL, launchURL: launchURL),
               committedInitialURL.map({ isReloadInPlaceSafe(currentURL: $0, launchURL: launchURL) }) ?? true {
                return .reloadInPlace
            }
            let action = retry(canRelaunch: canRelaunch, initialURL: initialURL)
            return action == .close ? nil : action
        }
    }

    /// The failure notice's one Retry: a fresh signed launch when the sheet
    /// can mint one, else the caller's replay-safe static entry, else Close.
    public static func retry(canRelaunch: Bool, initialURL: URL?) -> AppContentRecovery {
        if canRelaunch { return .relaunch }
        if let initialURL, isReplaySafe(initialURL) { return .reopenInitial }
        return .close
    }

    /// The live document may be reloaded in place: it is not the launch URL,
    /// carries no query (launch codes, private parameters), no launch/auth
    /// path segment (`AppContentBrowserPolicy.isDirectReturnSafe`) and no
    /// `#atum_start_param=` fragment.
    public static func isReloadInPlaceSafe(currentURL: URL, launchURL: URL?) -> Bool {
        if let launchURL, sameDocument(currentURL, launchURL) { return false }
        return isReplaySafe(currentURL)
    }

    static func isReplaySafe(_ url: URL) -> Bool {
        guard AppContentBrowserPolicy.isDirectReturnSafe(url: url) else { return false }
        let fragment = URLComponents(url: url, resolvingAgainstBaseURL: true)?.fragment?.lowercased() ?? ""
        return !fragment.contains("atum_start_param")
    }

    /// Same document ignoring the fragment.
    public static func sameDocument(_ lhs: URL, _ rhs: URL) -> Bool {
        var left = URLComponents(url: lhs, resolvingAgainstBaseURL: true)
        var right = URLComponents(url: rhs, resolvingAgainstBaseURL: true)
        left?.fragment = nil
        right?.fragment = nil
        return left?.url == right?.url
    }
}
