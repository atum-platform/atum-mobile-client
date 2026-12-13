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
        hasCommittedDocument: Bool = true,
        isExpectedUncommittedIntent: Bool = false
    ) -> AppContentLoadFailure? {
        if domain == NSURLErrorDomain {
            if code == URLError.cancelled.rawValue {
                return (!isHeld && isExpectedUncommittedIntent) ? .loadFailed : nil
            }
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

    /// Starts an in-place reload of the committed document inside the live
    /// container, advancing `generation` (`intentID`) so a late `didFinish`
    /// from the prior document can never complete the reload or clear the
    /// provisional flag.
    @discardableResult
    public mutating func beginReload() -> Int {
        guard phase == .loading, !isDismissing else { return generation }
        generation &+= 1
        progress = 0
        finished = false
        awaitingLaunchResponse = false
        hasProvisionalNavigation = true
        return generation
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

// MARK: - REQ-APP-PAGE-UNIFIED-LAUNCH-01: a route button's start_param

/// Presentation-local route history above WebKit's per-route history floor.
/// Record only committed destinations, never signed URLs or launch parameters.
public struct AppContentRouteHistory: Sendable {
    public enum Back: Equatable, Sendable {
        case web
        case relaunch(String)
    }

    private var authority: AppContentContainerAuthority?
    private var routes: [String] = []

    public init() {}

    public mutating func committed(_ route: String, authority: AppContentContainerAuthority) {
        if self.authority != authority {
            routes.removeAll()
            self.authority = authority
        }
        guard routes.last != route else { return }
        routes.append(route)
    }

    public func back(webCanGoBack: Bool, current: String?,
                     authority: AppContentContainerAuthority?) -> Back? {
        if webCanGoBack { return .web }
        guard let authority, authority == self.authority, routes.last == current,
              routes.count > 1 else { return nil }
        return .relaunch(routes[routes.count - 2])
    }

    /// Consume the departure only for a native Back. The fresh commit then
    /// matches the new top. Forward switches and retries never pop history.
    public mutating func leaveCurrentRoute() {
        if routes.count > 1 { routes.removeLast() }
    }
}

/// A Bot API route button's `start_param` belongs to the one route the sheet
/// was opened for: its first launch and every Retry of it carry
/// `#atum_start_param=…` (`BotAPIRichMessage.launchURL`), and the first `⋯`
/// switch to another page drops it for the rest of the presentation, so it
/// never reaches another route (nor the opening route again).
public struct AppContentStartParamScope: Equatable, Sendable {
    public private(set) var startParam: String?

    public init(startParam: String?) {
        self.startParam = startParam
    }

    /// A route switch (`⋯`) away from the current route ends the scope.
    public mutating func noteRouteSwitch(from current: String?, to next: String) {
        if current != next { startParam = nil }
    }

    /// The URL the container loads for a freshly minted signed launch; nil
    /// when the parameter cannot be applied (the mint then counts as failed).
    public func target(for minted: URL) -> URL? {
        BotAPIRichMessage.launchURL(minted, startParam: startParam)
    }
}

// MARK: - Stage A4-S2I: one visible container, reused across route switches

/// The authority a signed container was opened under: who, which account
/// generation, which app, and which binding/version. Opaque keys only: the
/// values are compared in memory and never logged or sent anywhere.
public struct AppContentContainerAuthority: Equatable, Hashable, Sendable {
    /// An opaque per-account key (for example the account installation UUID).
    public let accountKey: String
    /// Bumped on every sign-in, sign-out and account hand-off.
    public let accountGeneration: UInt64
    /// The catalog app identifier.
    public let appID: String
    /// Binding/version continuity (for example `app_version_id` and link state).
    public let bindingKey: String

    public init(accountKey: String, accountGeneration: UInt64, appID: String, bindingKey: String) {
        self.accountKey = accountKey
        self.accountGeneration = accountGeneration
        self.appID = appID
        self.bindingKey = bindingKey
    }
}

/// The continuity identity of the one mounted `WKWebView`: its authority and
/// the exact allowed `https` origin of the signed launch it was created for.
public struct AppContentContainerIdentity: Equatable, Sendable {
    /// Nil for a static, caller-supplied entry (chat link, terms page): such a
    /// container is never reused for another intent.
    public let authority: AppContentContainerAuthority?
    public let allowedOrigin: LinkPolicy.HTTPSOrigin

    public init(authority: AppContentContainerAuthority?, allowedOrigin: LinkPolicy.HTTPSOrigin) {
        self.authority = authority
        self.allowedOrigin = allowedOrigin
    }
}

/// Why the visible container is destroyed (never parked).
public enum AppContentTeardownReason: Equatable, Sendable {
    /// Close or swipe dismissal.
    case closed
    /// A4-S0 `LinkPolicy` opaque hold.
    case policyHold
    /// Account, account generation, app, binding or origin continuity changed.
    case revoked
    /// The signed-in account went away.
    case accountUnavailable
    /// WebKit's content process terminated.
    case crashed
    /// A newer intent needs a fresh container (or a history-floor breach).
    case superseded
    /// A terminal launch or load failure.
    case failed(AppContentLoadFailure)

    public var telemetryOutcome: AppContentBrowserTelemetryOutcome {
        switch self {
        case .closed: .closed
        case .policyHold: .policyHold
        case .revoked: .revoked
        case .accountUnavailable: .accountUnavailable
        case .crashed: .crashed
        case .superseded: .superseded
        case let .failed(failure): AppContentBrowserTelemetryOutcome(failure: failure)
        }
    }
}

/// The full continuation guard every asynchronous WebKit or mint callback
/// carries: `{account, containerGeneration, intentID, documentID}`.
public struct AppContentContinuation: Equatable, Sendable {
    public let authority: AppContentContainerAuthority?
    public let containerGeneration: Int
    /// `AppContentLoadState.generation`: one per navigation intent.
    public let intentID: Int
    /// Nil when the callback is not scoped to one committed document.
    public let documentID: Int?

    public init(authority: AppContentContainerAuthority?, containerGeneration: Int, intentID: Int, documentID: Int? = nil) {
        self.authority = authority
        self.containerGeneration = containerGeneration
        self.intentID = intentID
        self.documentID = documentID
    }
}

/// Stage A4-S2I (master spec §3 Slice A4-S2, T1, T10): the identity of the
/// sheet's single visible `WKWebView`, kept separate from navigation intent.
///
/// - `containerGeneration` names the mounted `WKWebView` (its SwiftUI
///   identity). It changes only when a brand-new container is mounted.
/// - `AppContentLoadState.generation` is the `intentID` of each route launch,
///   and `documentID` counts committed documents inside the container.
///
/// A route switch inside a healthy container keeps the container
/// (`reuseNavigate`) but ALWAYS mints a fresh signed launch (T1). Any loss of
/// continuity (close, swipe dismissal with a pending launch, account or
/// generation change, app/origin/binding change, policy hold, content process
/// termination, terminal failure) destroys the container; the next intent is
/// a `coldCreate` in a new container. There is never a parked container.
public struct AppContentContainerState: Equatable, Sendable {
    /// What a minted launch URL may do with the container.
    public enum Admission: Equatable, Sendable {
        /// Load the fresh signed launch into the live container.
        case reuse
        /// Mount a brand-new container; when `teardown` is non-nil the live
        /// container must be destroyed first, for that reason.
        case coldCreate(teardown: AppContentTeardownReason?)
        /// Live authority is absent or no longer matches the authority under
        /// which this launch was minted: destroy any live container and reject
        /// the stale URL (the caller fails closed and requires a fresh mint
        /// under current authority).
        case reject(teardown: AppContentTeardownReason)
        /// The minted URL is not an admissible app origin: hold (A4-S0), and
        /// destroy any live container.
        case hold
    }

    /// Bumped on every mount. 0 until the first container exists.
    public private(set) var containerGeneration = 0
    /// Non-nil exactly while a container is mounted.
    public private(set) var identity: AppContentContainerIdentity?
    /// Bumped on every main-frame commit in the container.
    public private(set) var documentID = 0
    /// The current intent's rung.
    public private(set) var intentRung: AppContentBrowserTelemetryRung = .coldCreate
    /// The current intent committed its first document.
    public private(set) var intentCommitted = false
    /// The container has painted a committed document (a reuse switch keeps
    /// that paint on screen instead of flashing the ground).
    public private(set) var painted = false

    public init() {}

    public var isMounted: Bool { identity != nil }

    /// Whether a route switch may reuse the live container. Requires a mounted
    /// signed container whose authority still matches, a live view, no hold,
    /// no dismissal in progress, and a healthy phase (loading/ready, or a
    /// previous reuse switch still minting). A signed route-level Back
    /// (`isRouteReturn`) never reuses the container so returning to a
    /// previously visited route starts a clean WebKit history stack with no
    /// stale duplicate URL below the history floor.
    public static func canReuse(
        identity: AppContentContainerIdentity?,
        authority: AppContentContainerAuthority?,
        phase: AppContentLoadState.Phase,
        isHeld: Bool,
        isDismissing: Bool,
        hasLiveView: Bool,
        isRouteReturn: Bool = false
    ) -> Bool {
        guard !isRouteReturn,
              let identity,
              let mountedAuthority = identity.authority,
              let authority,
              mountedAuthority == authority,
              hasLiveView,
              !isHeld,
              !isDismissing else { return false }
        switch phase {
        case .loading, .minting: return true
        case .failed, .closed: return false
        }
    }

    /// A route switch the live container serves.
    public mutating func beginReuseIntent() {
        intentRung = .reuseNavigate
        intentCommitted = false
    }

    /// An intent that needs a brand-new container (the caller destroys any
    /// live one first with `teardown()`).
    public mutating func beginColdIntent() {
        intentRung = .coldCreate
        intentCommitted = false
    }

    /// A reload in place of the live document.
    public mutating func beginReloadIntent() {
        guard isMounted else { return }
        intentRung = .reloadInPlace
        intentCommitted = false
    }

    /// Decides what the freshly minted launch for the current intent may do.
    /// `origin` is the minted URL's admitted exact origin (nil when held);
    /// `authority` is re-read at mint completion, never the value captured
    /// at intent start, and must be non-nil and still match `requestedAuthority`
    /// (and, when reusing, the mounted container's authority).
    public func admit(
        authority: AppContentContainerAuthority?,
        requestedAuthority: AppContentContainerAuthority? = nil,
        origin: LinkPolicy.HTTPSOrigin?
    ) -> Admission {
        guard let origin else { return .hold }
        guard let authority else { return .reject(teardown: .accountUnavailable) }
        if let requestedAuthority, requestedAuthority != authority {
            return .reject(teardown: .revoked)
        }
        guard let identity else { return .coldCreate(teardown: nil) }
        if intentRung == .reuseNavigate {
            guard let mountedAuthority = identity.authority, mountedAuthority == authority else {
                return .reject(teardown: .revoked)
            }
            if identity.allowedOrigin != origin { return .coldCreate(teardown: .revoked) }
            return .reuse
        }
        return .coldCreate(teardown: .superseded)
    }

    /// Mounts a brand-new container. Returns its generation.
    @discardableResult
    public mutating func mount(_ identity: AppContentContainerIdentity) -> Int {
        containerGeneration &+= 1
        self.identity = identity
        intentRung = .coldCreate
        intentCommitted = false
        painted = false
        return containerGeneration
    }

    /// Destroys the live container. Returns false when none was mounted.
    @discardableResult
    public mutating func teardown() -> Bool {
        guard identity != nil else { return false }
        identity = nil
        intentCommitted = false
        painted = false
        return true
    }

    /// A main-frame commit of the current intent. Returns the new documentID.
    @discardableResult
    public mutating func noteCommit() -> Int {
        documentID &+= 1
        intentCommitted = true
        painted = true
        return documentID
    }

    /// Whether `token` still names the live container, intent and (when
    /// scoped) document. A stale mint, policy decision, response, KVO,
    /// commit, finish, failure or termination changes nothing.
    public func accepts(_ token: AppContentContinuation, load: AppContentLoadState) -> Bool {
        guard let identity,
              !load.isClosed,
              token.containerGeneration == containerGeneration,
              token.authority == identity.authority,
              token.intentID == load.generation else { return false }
        if let documentID = token.documentID, documentID != self.documentID { return false }
        return true
    }

    /// The guard for the live container's current intent and document.
    public func continuation(load: AppContentLoadState, scopedToDocument: Bool = false) -> AppContentContinuation {
        AppContentContinuation(
            authority: identity?.authority,
            containerGeneration: containerGeneration,
            intentID: load.generation,
            documentID: scopedToDocument ? documentID : nil
        )
    }
}

/// Stage A4-S2I: the back-forward floor of the reused container. A route
/// switch raises the floor above every history item the container held, and
/// a committed item that is the intent's one-time launch URL joins the floor,
/// so Back, Forward, edge swipes and page `history.go(-n)` never cross into a
/// prior route's documents or reload a launch code. `Item` is an opaque
/// history-item identity (the app uses `ObjectIdentifier` of
/// `WKBackForwardListItem`, retaining the items so identities are never
/// reused).
public struct AppContentHistoryFloor<Item: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var barrier: Set<Item> = []

    public init() {}

    /// A brand-new container: nothing below the floor.
    public mutating func reset() {
        barrier.removeAll()
    }

    /// A route switch inside the live container: every item it holds now
    /// (back list, current, forward list) sits below the new intent's floor.
    public mutating func raise(above items: [Item]) {
        barrier.formUnion(items)
    }

    /// A committed item whose URL is the intent's one-time launch URL is
    /// never a Back/Forward target.
    public mutating func noteCommitted(item: Item?, url: URL?, launchURL: URL?) {
        guard let item, let url, let launchURL,
              AppContentRecovery.sameDocument(url, launchURL) else { return }
        barrier.insert(item)
    }

    public func allowsBack(webKitCanGoBack: Bool, backItem: Item?) -> Bool {
        guard webKitCanGoBack, let backItem else { return false }
        return !barrier.contains(backItem)
    }

    public func allowsForward(webKitCanGoForward: Bool, forwardItem: Item?) -> Bool {
        guard webKitCanGoForward, let forwardItem else { return false }
        return !barrier.contains(forwardItem)
    }

    /// The committed document is below the floor (defence in depth after the
    /// action-level check).
    public func hasCrossed(currentItem: Item?) -> Bool {
        guard let currentItem else { return false }
        return barrier.contains(currentItem)
    }

    /// A main-frame back/forward action is admitted only when its target URL
    /// names at least one history item above the floor and no item below it
    /// (an ambiguous target fails closed).
    public func admitsBackForward(targetURL: URL?, history: [(item: Item, url: URL?)]) -> Bool {
        guard !barrier.isEmpty else { return true }
        guard let targetURL else { return false }
        let candidates = history.filter { $0.url == targetURL }
        guard !candidates.isEmpty else { return false }
        return !candidates.contains { barrier.contains($0.item) }
    }
}
